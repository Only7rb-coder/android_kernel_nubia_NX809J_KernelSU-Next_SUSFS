#!/usr/bin/env bash
# Package built ARM64 GKI Image into AnyKernel3 flashable ZIP, Image.gz,
# optional AVB-signed v4 boot.img, and SHA256SUMS.txt.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

IMAGE_PATH=""
OUT_DIR=""
KERNEL_FULL_VER=""
VARIANT="ksun-susfs"
OS_PATCH_LEVEL="2025-06"
KSU_VERSION=""
KSU_TAG=""
KSU_UAPI_VERSION=""
SUSFS_VERSION=""
NOMOUNT_VERSION=""
KERNEL_WS=""
BUILD_BOOT_IMG="true"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --image) IMAGE_PATH="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --kernel-ver) KERNEL_FULL_VER="$2"; shift 2 ;;
    --variant) VARIANT="$2"; shift 2 ;;
    --patch-level) OS_PATCH_LEVEL="$2"; shift 2 ;;
    --ksu-version) KSU_VERSION="$2"; shift 2 ;;
    --ksu-tag) KSU_TAG="$2"; shift 2 ;;
    --ksu-uapi-version) KSU_UAPI_VERSION="$2"; shift 2 ;;
    --susfs-version) SUSFS_VERSION="$2"; shift 2 ;;
    --nomount-version) NOMOUNT_VERSION="$2"; shift 2 ;;
    --kernel-ws) KERNEL_WS="$2"; shift 2 ;;
    --build-boot-img) BUILD_BOOT_IMG="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

[ -f "$IMAGE_PATH" ] || { echo "ERROR: Image not found at $IMAGE_PATH" >&2; exit 1; }
[ -n "$OUT_DIR" ] || { echo "ERROR: --out-dir required" >&2; exit 2; }
[ -n "$KERNEL_FULL_VER" ] || { echo "ERROR: --kernel-ver required" >&2; exit 2; }

mkdir -p "$OUT_DIR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

case "$VARIANT" in
  ksun-susfs) TAG_SUFFIX="KSUN_SUSFS" ;;
  vanilla)    TAG_SUFFIX="Vanilla" ;;
  *)          TAG_SUFFIX="$VARIANT" ;;
esac

ZIP_NAME="AK3_NX809J_Android16_${KERNEL_FULL_VER}_${TAG_SUFFIX}.zip"
IMG_GZ_NAME="Image_${KERNEL_FULL_VER}_${TAG_SUFFIX}.gz"
BOOT_IMG_NAME="boot_NX809J_Android16_${KERNEL_FULL_VER}_${TAG_SUFFIX}.img"

# 1. Stage AnyKernel3 directory
cp -a "$REPO_ROOT/anykernel3/." "$WORK/ak3/"
cp "$IMAGE_PATH" "$WORK/ak3/Image"
if [ "$VARIANT" = "vanilla" ]; then
  sed -i 's|^kernel\.string=.*|kernel.string=NX809J Android 16 GKI 6.12 (Vanilla GKI)|' "$WORK/ak3/anykernel.sh"
  sed -i 's|Done! Reboot system and open KernelSU-Next Manager\.|Done! Reboot system (Vanilla GKI 6.12 installed).|' "$WORK/ak3/anykernel.sh"
fi

{
  echo "Kernel   : ${KERNEL_FULL_VER}-android16 (${OS_PATCH_LEVEL}, 4K GKI)"
  echo "Variant  : ${TAG_SUFFIX}"
  if [ "$VARIANT" = "ksun-susfs" ]; then
    echo "KSU-Next : ${KSU_TAG:-dev} (code ${KSU_VERSION:-unknown}, UAPI v${KSU_UAPI_VERSION:-5}, Inline Hooks + Magic Mount)"
    echo "SUSFS    : ${SUSFS_VERSION:-v2.4.0}"
    echo "NoMount  : ${NOMOUNT_VERSION:-v2.3.1} (built-in CONFIG_NOMOUNT=y)"
  else
    echo "Root     : None (Vanilla GKI)"
  fi
  if [[ "${SOURCE_DATE_EPOCH:-}" =~ ^[0-9]+$ ]]; then
    echo "Built    : $(LC_ALL=C date -u -d "@${SOURCE_DATE_EPOCH}" '+%Y-%m-%d %H:%M UTC')"
  else
    echo "Built    : $(LC_ALL=C date -u '+%Y-%m-%d %H:%M UTC')"
  fi
} > "$WORK/ak3/build_info.txt"

chmod 0755 "$WORK/ak3/anykernel.sh" "$WORK/ak3/META-INF/com/google/android/update-binary"
chmod 0755 "$WORK/ak3/tools/"*

echo "[*] Creating AnyKernel3 zip: $ZIP_NAME"
(
  cd "$WORK/ak3"
  zip -r9 "$OUT_DIR/$ZIP_NAME" . -x '*.git*'
)

# 2. Produce compressed Image.gz
echo "[*] Creating compressed kernel image: $IMG_GZ_NAME"
gzip -9 -c "$IMAGE_PATH" > "$OUT_DIR/$IMG_GZ_NAME"

# 3. Optional pure GKI v4 boot.img (AVB ALGORITHM NONE hash footer, 96MB NX809J boot partition)
if [ "$BUILD_BOOT_IMG" = "true" ]; then
  echo "[*] Packing pure GKI v4 boot.img: $BOOT_IMG_NAME"
  PATCH_YM="$OS_PATCH_LEVEL"
  [[ "$PATCH_YM" =~ ^[0-9]{4}-[0-9]{2}$ ]] || PATCH_YM="$(date -u +%Y-%m)"
  python3 "$REPO_ROOT/scripts/mkbootimg_v4.py" \
    "$IMAGE_PATH" \
    "$OUT_DIR/$BOOT_IMG_NAME" \
    --os-version "16.0.0" \
    --os-patch-level "$PATCH_YM"

  # Locate avbtool in AOSP kernel workspace or system PATH
  AVBTOOL=""
  if [ -n "$KERNEL_WS" ] && [ -d "$KERNEL_WS" ]; then
    AVBTOOL="$(find "$KERNEL_WS/prebuilts" "$KERNEL_WS/build" "$KERNEL_WS/external" \
      -maxdepth 6 \( -name avbtool -o -name avbtool.py \) -type f 2>/dev/null | head -n1 || true)"
  fi
  if [ -z "$AVBTOOL" ] && command -v avbtool >/dev/null 2>&1; then
    AVBTOOL="$(command -v avbtool)"
  fi

  if [ -n "$AVBTOOL" ]; then
    echo "[*] Signing $BOOT_IMG_NAME with AVB hash footer (96MB, ALGORITHM NONE) using $AVBTOOL"
    AVB_RUNNER=("$AVBTOOL")
    [[ "$AVBTOOL" == *.py ]] && AVB_RUNNER=(python3 "$AVBTOOL")
    "${AVB_RUNNER[@]}" add_hash_footer \
      --image "$OUT_DIR/$BOOT_IMG_NAME" \
      --partition_name boot \
      --partition_size 100663296 \
      --algorithm NONE \
      --prop "com.android.build.boot.os_version:16" \
      --prop "com.android.build.boot.security_patch:${PATCH_YM}-05"
    echo "[+] AVB hash footer applied to $BOOT_IMG_NAME"
  else
    echo "[!] avbtool not found; $BOOT_IMG_NAME left as unsigned GKI v4 boot image (prefer AnyKernel3 ZIP for flashing)"
  fi
fi

# 4. Generate SHA256SUMS.txt
echo "[*] Generating SHA256SUMS.txt"
(
  cd "$OUT_DIR"
  SUM_FILES=("$ZIP_NAME" "$IMG_GZ_NAME")
  [ -f "$BOOT_IMG_NAME" ] && SUM_FILES+=("$BOOT_IMG_NAME")
  sha256sum "${SUM_FILES[@]}" > SHA256SUMS.txt
  cat SHA256SUMS.txt
)

echo "[+] Packaging complete in $OUT_DIR"
