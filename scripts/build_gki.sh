#!/usr/bin/env bash
# Unified GKI 6.12 build orchestrator for Nubia RedMagic 11 Pro (NX809J / canoe / qwjujube).
# Works identically for local builds and GitHub Actions CI.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Ensure git identity is always defined on fresh CI runners (needed by repo, cherry-pick, commit)
export GIT_AUTHOR_NAME="${GIT_AUTHOR_NAME:-NX809J Kernel CI}"
export GIT_AUTHOR_EMAIL="${GIT_AUTHOR_EMAIL:-ci@nx809j-kernel.local}"
export GIT_COMMITTER_NAME="${GIT_COMMITTER_NAME:-$GIT_AUTHOR_NAME}"
export GIT_COMMITTER_EMAIL="${GIT_COMMITTER_EMAIL:-$GIT_AUTHOR_EMAIL}"
if ! git config --global user.name >/dev/null 2>&1; then
  git config --global user.name "$GIT_AUTHOR_NAME"
fi
if ! git config --global user.email >/dev/null 2>&1; then
  git config --global user.email "$GIT_AUTHOR_EMAIL"
fi

# Defaults
OS_PATCH_LEVEL="2025-06"        # 6.12.23 — exact stock NX809J baseline
STOCK_TAG=""                    # auto-defaults to android16-6.12-2025-06_r8 for 2025-06
VARIANT="ksun-susfs"            # ksun-susfs | vanilla
BRAND_NAME=""                   # empty = stock KMI version string (max compatibility & stealth)
KEEP_KMI="true"                 # preserve -android16-<KMI_GEN> when BRAND_NAME is set
WORK_DIR="${WORK_DIR:-$REPO_ROOT/work}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/dist}"
BUILD_BOOT_IMG="true"
SPOOF_CONFIG_GZ="true"
SKIP_SYNC="false"
# Audited reproducible defaults (pass 'latest' to track upstream HEAD)
KSU_COMMIT="ca03c0f9b08dbf74694f3f5480bb39c9df3c43f2"
KSU_UAPI_VERSION="5"            # 5 = matches official released KernelSU-Next Manager v3.4.2 / v3.4.2-spoofed; use 'upstream' for dev UAPI
SUSFS_COMMIT="89d77f3575e626ee6ad9f820de5b8ee24ca87951"
NOMOUNT_COMMIT="6849f00a342b80338fb4398765f75f014dbcd557"

usage() {
  cat <<'EOF'
Usage: scripts/build_gki.sh [options]

Options:
  --patch-level <YYYY-MM|lts>   Android 16 6.12 GKI patch level (default: 2025-06 -> 6.12.23 stock baseline)
  --stock-tag <tag>             Explicit AOSP release tag for common/ (auto: android16-6.12-2025-06_r8 on 2025-06)
  --variant <ksun-susfs|vanilla> Build variant (default: ksun-susfs)
  --brand <string>              Optional kernel branding suffix (default: empty = stock KMI string)
  --keep-kmi <true|false>       Keep stock KMI generation suffix when branding (default: true)
  --work-dir <path>             Build workspace directory (default: ./work)
  --out-dir <path>              Output artifacts directory (default: ./dist)
  --build-boot-img <true|false> Also pack GKI v4 boot.img alongside AnyKernel3 ZIP (default: true)
  --spoof-config-gz <true|false> Spoof /proc/config.gz with clean stock GKI config (default: true)
  --ksu-commit <sha|latest>     Pin KernelSU-Next (dev-susfs) commit (default: audited pin; 'latest' = HEAD)
  --ksu-uapi-version <N|upstream> KernelSU-Next UAPI version to advertise (default: 5 for v3.4.2 manager)
  --susfs-commit <sha|latest>   Pin susfs4ksu (gki-android16-6.12) commit (default: audited pin; 'latest' = HEAD)
  --nomount-commit <sha|tag|latest> Pin maxsteeel/nomount commit/tag (default: audited pin; 'latest' = HEAD)
  --skip-sync                   Reuse already-synced kernel workspace (local incremental rebuilds)
  -h, --help                    Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --patch-level) OS_PATCH_LEVEL="$2"; shift 2 ;;
    --stock-tag) STOCK_TAG="$2"; shift 2 ;;
    --variant) VARIANT="$2"; shift 2 ;;
    --brand) BRAND_NAME="$2"; shift 2 ;;
    --keep-kmi) KEEP_KMI="$2"; shift 2 ;;
    --work-dir) WORK_DIR="$2"; shift 2 ;;
    --out-dir) OUT_DIR="$2"; shift 2 ;;
    --build-boot-img) BUILD_BOOT_IMG="$2"; shift 2 ;;
    --spoof-config-gz) SPOOF_CONFIG_GZ="$2"; shift 2 ;;
    --ksu-commit) KSU_COMMIT="$2"; shift 2 ;;
    --ksu-uapi-version) KSU_UAPI_VERSION="$2"; shift 2 ;;
    --susfs-commit) SUSFS_COMMIT="$2"; shift 2 ;;
    --nomount-commit) NOMOUNT_COMMIT="$2"; shift 2 ;;
    --skip-sync) SKIP_SYNC="true"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 2 ;;
  esac
done

# Auto-pin exact stock RedMagic 11 Pro (NX809J) AOSP GKI tag for 2025-06
if [ "$OS_PATCH_LEVEL" = "2025-06" ] && [ -z "$STOCK_TAG" ]; then
  STOCK_TAG="android16-6.12-2025-06_r8"
fi

case "$VARIANT" in
  ksun-susfs|vanilla) ;;
  *) echo "ERROR: --variant must be 'ksun-susfs' or 'vanilla' (got: $VARIANT)" >&2; exit 2 ;;
esac

retry() {
  local n=0
  until [ "$n" -ge 5 ]; do
    "$@" && return 0
    n=$((n + 1))
    echo "[!] Retry $n/5 failed for: $*" >&2
    sleep 5
  done
  return 1
}

mkdir -p "$WORK_DIR" "$OUT_DIR"
WORK_DIR="$(cd "$WORK_DIR" && pwd)"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
KERNEL_WS="$WORK_DIR/kernel"
mkdir -p "$KERNEL_WS" "$WORK_DIR/bin"
export PATH="$WORK_DIR/bin:$PATH"

# ---------------------------------------------------------------------------
# 1. Install Google git-repo if missing
# ---------------------------------------------------------------------------
if ! command -v repo >/dev/null 2>&1; then
  echo "[*] Downloading git-repo launcher..."
  retry curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o "$WORK_DIR/bin/repo"
  chmod +x "$WORK_DIR/bin/repo"
fi

# ---------------------------------------------------------------------------
# 2. Sync AOSP Android 16 GKI 6.12 manifest
# ---------------------------------------------------------------------------
FORMATTED_BRANCH="android16-6.12-${OS_PATCH_LEVEL}"
if [ "$SKIP_SYNC" != "true" ]; then
  echo "=================================================================="
  echo "[*] Syncing AOSP GKI manifest: common-${FORMATTED_BRANCH}"
  echo "=================================================================="
  cd "$KERNEL_WS"

  export GIT_CONFIG_COUNT=2
  export GIT_CONFIG_KEY_0=http.lowSpeedLimit
  export GIT_CONFIG_VALUE_0=1024
  export GIT_CONFIG_KEY_1=http.lowSpeedTime
  export GIT_CONFIG_VALUE_1=60

  MAX_RETRIES=5
  RETRY_DELAYS=(15 30 60 120 240)
  REPO_SYNC_JOBS="${REPO_SYNC_JOBS:-16}"
  REPO_CHECKOUT_JOBS="${REPO_CHECKOUT_JOBS:-$(nproc)}"

  attempt=1
  while [ "$attempt" -le "$MAX_RETRIES" ]; do
    echo "[*] Sync attempt $attempt/$MAX_RETRIES..."
    if repo init -u https://android.googlesource.com/kernel/manifest -b "common-${FORMATTED_BRANCH}" --depth=1; then
      DEFAULT_MANIFEST=".repo/manifests/default.xml"
      REMOTE_BRANCH="$(git ls-remote https://android.googlesource.com/kernel/common "${FORMATTED_BRANCH}" || true)"
      TAG_FALLBACK=""
      if [ -n "$STOCK_TAG" ]; then
        echo "[*] Pinning exact stock AOSP GKI release tag: ${STOCK_TAG}"
        sed -i "/path=\"common\"/ s|revision=\"[^\"]*\"|revision=\"refs/tags/${STOCK_TAG}\"|" "$DEFAULT_MANIFEST"
        TAG_FALLBACK="$STOCK_TAG"
      elif grep -q "deprecated/" <<< "$REMOTE_BRANCH"; then
        echo "[*] Rewriting manifest for deprecated/${FORMATTED_BRANCH}"
        sed -i "s|\"${FORMATTED_BRANCH}\"|\"deprecated/${FORMATTED_BRANCH}\"|g" "$DEFAULT_MANIFEST"
      elif [ -z "$REMOTE_BRANCH" ]; then
        LATEST_TAG="$(git ls-remote https://android.googlesource.com/kernel/common "refs/tags/${FORMATTED_BRANCH}_r*" 2>/dev/null \
          | awk '{print $2}' | grep -v '\^{}$' | sed 's|refs/tags/||' \
          | awk -F'_r' '{print $NF+0, $0}' | sort -n | tail -n 1 | cut -d' ' -f2- || true)"
        if [ -n "$LATEST_TAG" ]; then
          echo "[*] Branch head retired; pinning release tag ${LATEST_TAG}"
          sed -i "/path=\"common\"/ s|revision=\"${FORMATTED_BRANCH}\"|revision=\"refs/tags/${LATEST_TAG}\"|" "$DEFAULT_MANIFEST"
          TAG_FALLBACK="$LATEST_TAG"
        fi
      fi

      SYNC_TAG_FLAGS="--no-tags"
      [ -n "$TAG_FALLBACK" ] && SYNC_TAG_FLAGS=""
      SYNC_START="$(date +%s)"
      if timeout 25m repo sync -c --current-branch --no-clone-bundle $SYNC_TAG_FLAGS \
           --jobs-checkout="$REPO_CHECKOUT_JOBS" -j"$REPO_SYNC_JOBS"; then
        echo "[+] AOSP GKI sync completed in $(( $(date +%s) - SYNC_START ))s"
        break
      fi
    fi
    if [ "$attempt" -lt "$MAX_RETRIES" ]; then
      DELAY="${RETRY_DELAYS[$((attempt - 1))]}"
      echo "[!] Sync failed; cleaning workspace and retrying in ${DELAY}s..." >&2
      find "$KERNEL_WS" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
      sleep "$DELAY"
    else
      echo "ERROR: All $MAX_RETRIES repo sync attempts failed." >&2
      exit 1
    fi
    attempt=$((attempt + 1))
  done

  unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GIT_CONFIG_KEY_1 GIT_CONFIG_VALUE_1
fi

COMMON="$KERNEL_WS/common"
[ -d "$COMMON" ] || { echo "ERROR: $COMMON missing after sync" >&2; exit 1; }

# Make --skip-sync idempotent across repeated local builds or variant switches
if [ "$SKIP_SYNC" = "true" ]; then
  LAST_SUBJ="$(git -C "$COMMON" log -1 --pretty=%s 2>/dev/null || true)"
  if [[ "$LAST_SUBJ" == "NX809J: Integrate "* ]]; then
    echo "[*] --skip-sync: resetting prior '${LAST_SUBJ}' commit for clean re-integration"
    git -C "$COMMON" reset --hard HEAD~1
    git -C "$COMMON" clean -fd
  else
    git -C "$COMMON" checkout -- . 2>/dev/null || true
  fi
fi

# Extract kernel version & KMI generation from synced tree
K_VER="$(awk '/^VERSION =/{print $3; exit}' "$COMMON/Makefile")"
K_PATCH="$(awk '/^PATCHLEVEL =/{print $3; exit}' "$COMMON/Makefile")"
K_SUB="$(awk '/^SUBLEVEL =/{print $3; exit}' "$COMMON/Makefile")"
KERNEL_FULL_VER="${K_VER}.${K_PATCH}.${K_SUB}"
KMI_GEN="$(grep -h '^KMI_GENERATION=' "$COMMON/build.config.common" "$COMMON/build.config.constants" 2>/dev/null | head -n1 | cut -d= -f2 || true)"
KERNEL_SOURCE_COMMIT="$(git -C "$COMMON" rev-parse HEAD 2>/dev/null || echo unknown)"

echo "[+] Synced GKI kernel: ${KERNEL_FULL_VER} (android16-6.12, KMI=${KMI_GEN:-unknown}, commit=${KERNEL_SOURCE_COMMIT:0:12})"

# ---------------------------------------------------------------------------
# 3. Deterministic build timestamp (exported into Kleaf build.config)
# ---------------------------------------------------------------------------
STOCK_SCM_SUFFIX=""
if [ "$OS_PATCH_LEVEL" = "2025-06" ] && [ "$STOCK_TAG" = "android16-6.12-2025-06_r8" ]; then
  # Exact byte-for-byte stock NX809J (RedMagic 11 Pro) GKI identity from Google certified r8:
  # 6.12.23-android16-5-gf1bdb13583da-ab13761046-4k (kleaf@build-host) #1 SMP PREEMPT Wed Jul  9 10:22:53 UTC 2025
  STOCK_SCM_SUFFIX="-gf1bdb13583da-ab13761046"
  export SOURCE_DATE_EPOCH="1752056573"
  export KBUILD_BUILD_TIMESTAMP="Wed Jul  9 10:22:53 UTC 2025"
else
  STOCK_SCM_SUFFIX="-g${KERNEL_SOURCE_COMMIT:0:12}"
  COMMIT_EPOCH="$(git -C "$COMMON" log -1 --pretty=%ct 2>/dev/null || true)"
  if [[ "$COMMIT_EPOCH" =~ ^[0-9]+$ ]] && [ "$COMMIT_EPOCH" -gt 0 ]; then
    export SOURCE_DATE_EPOCH="$COMMIT_EPOCH"
  elif [[ "$OS_PATCH_LEVEL" =~ ^[0-9]{4}-[0-9]{2}$ ]]; then
    export SOURCE_DATE_EPOCH="$(date -u -d "${OS_PATCH_LEVEL}-05 04:20:00 UTC" +%s)"
  else
    export SOURCE_DATE_EPOCH="$(date -u +%s)"
  fi
  export KBUILD_BUILD_TIMESTAMP="$(LC_ALL=C date -u -d "@${SOURCE_DATE_EPOCH}")"
fi
export KBUILD_BUILD_USER="kleaf"
export KBUILD_BUILD_HOST="build-host"
export KBUILD_BUILD_VERSION="1"
export GIT_AUTHOR_DATE="$(date -u -d "@${SOURCE_DATE_EPOCH}" '+%Y-%m-%dT%H:%M:%SZ')"
export GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"
echo "[*] Build timestamp: $KBUILD_BUILD_TIMESTAMP (epoch=$SOURCE_DATE_EPOCH, scm=${STOCK_SCM_SUFFIX})"

# ---------------------------------------------------------------------------
# 4. Host GLIBC >= 2.38 resolve_btfids fix
# ---------------------------------------------------------------------------
GLIBC_VER="$(ldd --version 2>/dev/null | head -n1 | awk '{print $NF}' || echo 0)"
if [ "$(printf '%s\n' "2.38" "$GLIBC_VER" | sort -V | head -n1)" = "2.38" ]; then
  BTF_MK="$COMMON/tools/bpf/resolve_btfids/Makefile"
  if [ -f "$BTF_MK" ] && grep -q '\$(Q)\$(MAKE) -C \$(SUBCMD_SRC) OUTPUT=\$(abspath \$(dir \$@))\/ \$(abspath \$@)' "$BTF_MK"; then
    sed -i '/\$(Q)\$(MAKE) -C \$(SUBCMD_SRC) OUTPUT=\$(abspath \$(dir \$@))\/ \$(abspath \$@)/s//$(Q)$(MAKE) -C $(SUBCMD_SRC) EXTRA_CFLAGS="$(CFLAGS)" OUTPUT=$(abspath $(dir $@))\/ $(abspath $@)/' "$BTF_MK"
    echo "[+] Applied GLIBC >= 2.38 EXTRA_CFLAGS fix to resolve_btfids/Makefile"
  fi
fi

# ---------------------------------------------------------------------------
# 5. Initialize NX809J Kconfig fragment (base zero-drift GKI options)
# ---------------------------------------------------------------------------
FRAG_FILE="$COMMON/nx809j_defconfig.fragment"
: > "$FRAG_FILE"
(
  cd "$COMMON"
  python3 "$REPO_ROOT/patches/append_fragment.py" \
    "$REPO_ROOT/config/nx809j_gki.fragment" \
    --dest "$FRAG_FILE" \
    --label nx809j-gki-base
)

# ---------------------------------------------------------------------------
# 6. Spoof /proc/config.gz with clean stock GKI config (stealth & parity)
# ---------------------------------------------------------------------------
if [ "$SPOOF_CONFIG_GZ" = "true" ]; then
  echo "[*] Configuring clean stock /proc/config.gz..."
  STOCK_TMP="$WORK_DIR/stock_defconfig"
  rm -f "$STOCK_TMP"
  if [ "$K_SUB" = "23" ] && [ -s "$REPO_ROOT/config/stock_6.12.23_nx809j.config" ]; then
    echo "[+] Using verified stock NX809J 6.12.23 config for /proc/config.gz"
    cp "$REPO_ROOT/config/stock_6.12.23_nx809j.config" "$STOCK_TMP"
  else
    IMG_TMP="$WORK_DIR/prebuilt-kernel-6.12-gz"
    BASE_URL="https://android.googlesource.com/kernel/prebuilts/6.12/arm64"
    for REF in "refs/heads/main" "refs/heads/android16-release"; do
      if curl -fsSL --retry 3 --max-time 300 "${BASE_URL}/+/${REF}/kernel-6.12-gz?format=TEXT" | base64 -d > "$IMG_TMP" && [ -s "$IMG_TMP" ]; then
        if sh "$COMMON/scripts/extract-ikconfig" "$IMG_TMP" > "$STOCK_TMP" 2>/dev/null && grep -q "Kernel Configuration" "$STOCK_TMP"; then
          echo "[+] Extracted official AOSP 6.12 stock config from ${REF}"
          break
        fi
      fi
      rm -f "$IMG_TMP" "$STOCK_TMP"
    done
    rm -f "$IMG_TMP"
    if [ ! -s "$STOCK_TMP" ] && [ -s "$REPO_ROOT/config/stock_6.12.23_nx809j.config" ]; then
      echo "[!] Falling back to committed stock_6.12.23_nx809j.config"
      cp "$REPO_ROOT/config/stock_6.12.23_nx809j.config" "$STOCK_TMP"
    fi
  fi

  if [ -s "$STOCK_TMP" ] && grep -q "Kernel Configuration" "$STOCK_TMP"; then
    mkdir -p "$COMMON/arch/arm64/configs"
    cp "$STOCK_TMP" "$COMMON/arch/arm64/configs/stock_defconfig"
    # Keep the header comment version aligned with the built 6.12.x sublevel
    sed -i "s|^# Linux/arm64 [0-9]\+\.[0-9]\+\.[0-9]\+ Kernel Configuration|# Linux/arm64 ${KERNEL_FULL_VER} Kernel Configuration|" "$COMMON/arch/arm64/configs/stock_defconfig"
    if grep -qF '$(obj)/config_data: $(KCONFIG_CONFIG) FORCE' "$COMMON/kernel/Makefile"; then
      sed -i 's|$(obj)/config_data: $(KCONFIG_CONFIG) FORCE|$(obj)/config_data: arch/arm64/configs/stock_defconfig FORCE|' "$COMMON/kernel/Makefile"
      echo "[+] Patched kernel/Makefile: /proc/config.gz will serve clean stock config"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 7. Integrate KernelSU-Next + SUSFS v2.4.0+ (Inline Hooks + Magic Mount)
# ---------------------------------------------------------------------------
KSU_VERSION=""
KSU_TAG=""
KSU_RESOLVED_COMMIT=""
KSU_UPSTREAM_BASE=""
SUSFS_VERSION=""
SUSFS_RESOLVED_COMMIT=""
NOMOUNT_VERSION=""
NOMOUNT_RESOLVED_COMMIT=""

if [ "$VARIANT" = "ksun-susfs" ]; then
  echo "=================================================================="
  echo "[*] Integrating KernelSU-Next (dev-susfs) + SUSFS v2.4.0+ + NoMount (6.12)"
  echo "=================================================================="
  cd "$KERNEL_WS"

  # 7a. Clone KernelSU-Next (pershoot dev-susfs tracks KernelSU-Next/KernelSU-Next dev with inline SUSFS)
  KSUN_DIR="$KERNEL_WS/KernelSU-Next"
  rm -rf "$KSUN_DIR" "$COMMON/drivers/kernelsu"
  retry git clone https://github.com/pershoot/KernelSU-Next.git -b dev-susfs "$KSUN_DIR"
  if [ -n "$KSU_COMMIT" ] && [ "$KSU_COMMIT" != "latest" ]; then
    if ! git -C "$KSUN_DIR" cat-file -e "${KSU_COMMIT}^{commit}" 2>/dev/null; then
      echo "[*] Fetching pinned KernelSU-Next commit ${KSU_COMMIT} explicitly..."
      retry git -C "$KSUN_DIR" fetch origin "$KSU_COMMIT"
    fi
    git -C "$KSUN_DIR" checkout --detach "$KSU_COMMIT"
  fi
  KSU_RESOLVED_COMMIT="$(git -C "$KSUN_DIR" rev-parse HEAD)"

  # Compute deterministic KSU_VERSION against upstream dev merge-base
  git -C "$KSUN_DIR" fetch --tags origin dev 2>/dev/null || true
  KSU_UPSTREAM_BASE="$(git -C "$KSUN_DIR" merge-base HEAD refs/remotes/origin/dev 2>/dev/null || echo "$KSU_RESOLVED_COMMIT")"
  KSU_COUNT="$(git -C "$KSUN_DIR" rev-list --count "$KSU_UPSTREAM_BASE")"
  KSU_TAG="$(git -C "$KSUN_DIR" describe --tags --abbrev=0 "$KSU_UPSTREAM_BASE" 2>/dev/null || echo "dev")"
  KSU_VERSION="$((30000 + KSU_COUNT))"
  echo "[+] KernelSU-Next commit : ${KSU_RESOLVED_COMMIT:0:12} (upstream dev base ${KSU_UPSTREAM_BASE:0:12})"
  echo "[+] KernelSU-Next version: ${KSU_VERSION} (tag ${KSU_TAG})"

  # Pin KSU_VERSION in Kbuild so detached/sandboxed Kleaf builds report exact version
  KBUILD="$KSUN_DIR/kernel/Kbuild"
  if [ -f "$KBUILD" ] && ! grep -q '^# NX809J CI: deterministic KSU_VERSION' "$KBUILD"; then
    {
      echo ""
      echo "# NX809J CI: deterministic KSU_VERSION"
      echo "KSU_VERSION := ${KSU_VERSION}"
      echo "KSU_VERSION_FALLBACK := ${KSU_VERSION}"
      echo "KSU_VERSION_TAG := ${KSU_TAG}"
      echo "KSU_VERSION_TAG_FALLBACK := ${KSU_TAG}"
    } >> "$KBUILD"
  fi

  # Soften mrproper config guard if present
  if grep -q 'KernelSU requires either CONFIG_KPROBES' "$KBUILD"; then
    sed -i 's/$(error "KernelSU requires either CONFIG_KPROBES=y or CONFIG_KSU_SUSFS=y")/$(warning "KernelSU requires either CONFIG_KPROBES=y or CONFIG_KSU_SUSFS=y")/' "$KBUILD"
  fi

  # Align KernelSU-Next UAPI version with official released Manager APK (default: 5 for v3.4.2 / v3.4.2-spoofed)
  if [ "$KSU_UAPI_VERSION" != "upstream" ] && [[ "$KSU_UAPI_VERSION" =~ ^[0-9]+$ ]]; then
    UAPI_HDR="$KSUN_DIR/uapi/supercall.h"
    DISPATCH_C="$KSUN_DIR/kernel/supercall/dispatch.c"
    if [ -f "$UAPI_HDR" ]; then
      sed -i -E "s|^static const __u32 KERNEL_SU_UAPI_VERSION = [0-9]+;|static const __u32 KERNEL_SU_UAPI_VERSION = ${KSU_UAPI_VERSION};|" "$UAPI_HDR"
      grep -q "KERNEL_SU_UAPI_VERSION = ${KSU_UAPI_VERSION};" "$UAPI_HDR" || {
        echo "ERROR: Failed to patch KERNEL_SU_UAPI_VERSION in $UAPI_HDR" >&2
        exit 1
      }
      echo "[+] Set KERNEL_SU_UAPI_VERSION = ${KSU_UAPI_VERSION} (matches released Manager APK)"
    fi
    if [ "$KSU_UAPI_VERSION" -le 5 ] && [ -f "$DISPATCH_C" ] && grep -q 'KSU_GET_INFO_FLAG_PREINIT' "$DISPATCH_C"; then
      sed -i 's|if (ksu_preinit_enabled_param() && !ksu_late_loaded)|if (KERNEL_SU_UAPI_VERSION >= 6 \&\& ksu_preinit_enabled_param() \&\& !ksu_late_loaded)|' "$DISPATCH_C"
      echo "[+] Guarded UAPI v6 PREINIT flag in supercall/dispatch.c for strict UAPI v${KSU_UAPI_VERSION} parity"
    fi
  fi

  # Symlink into kernel/common/drivers/kernelsu
  REL_KSU="$(realpath --relative-to="$COMMON/drivers" "$KSUN_DIR/kernel")"
  ln -s "$REL_KSU" "$COMMON/drivers/kernelsu"
  grep -q 'obj-$(CONFIG_KSU) += kernelsu/' "$COMMON/drivers/Makefile" \
    || printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> "$COMMON/drivers/Makefile"
  grep -q 'source "drivers/kernelsu/Kconfig"' "$COMMON/drivers/Kconfig" \
    || sed -i '/endmenu/i source "drivers/kernelsu/Kconfig"' "$COMMON/drivers/Kconfig"

  # 7b. Clone latest SUSFS (simonpunk/susfs4ksu gki-android16-6.12) + pershoot KSUN coexistence commits
  SUSFS_DIR="$WORK_DIR/susfs4ksu"
  rm -rf "$SUSFS_DIR"
  retry git clone --depth=10 -b gki-android16-6.12 https://gitlab.com/simonpunk/susfs4ksu.git "$SUSFS_DIR"
  if [ -n "$SUSFS_COMMIT" ] && [ "$SUSFS_COMMIT" != "latest" ]; then
    retry git -C "$SUSFS_DIR" fetch --depth=1 origin "$SUSFS_COMMIT"
    git -C "$SUSFS_DIR" checkout --detach "$SUSFS_COMMIT"
  fi
  SUSFS_RESOLVED_COMMIT="$(git -C "$SUSFS_DIR" rev-parse HEAD)"

  # Apply pershoot's two minimal fs/susfs.c coexistence commits (no-features guard + toolkit coexistence)
  retry git -C "$SUSFS_DIR" fetch --depth=2 https://gitlab.com/pershoot/susfs4ksu.git \
    6387756d64b3ab9ececefc4523627a9ee05a7519 \
    161c058fed5544a6573d87124f346dadd5c4962d
  git -C "$SUSFS_DIR" cherry-pick 6387756d64b3ab9ececefc4523627a9ee05a7519
  git -C "$SUSFS_DIR" cherry-pick 161c058fed5544a6573d87124f346dadd5c4962d

  SUSFS_VERSION="$(grep -E '^#define SUSFS_VERSION' "$SUSFS_DIR/kernel_patches/include/linux/susfs.h" | awk '{print $3}' | tr -d '"')"
  echo "[+] SUSFS commit : ${SUSFS_RESOLVED_COMMIT:0:12} (version ${SUSFS_VERSION})"

  # 7c. Copy SUSFS kernel sources & apply 6.12 inline hooks patch cleanly
  cp "$SUSFS_DIR/kernel_patches/fs/"* "$COMMON/fs/"
  cp "$SUSFS_DIR/kernel_patches/include/linux/"* "$COMMON/include/linux/"
  cp "$SUSFS_DIR/kernel_patches/50_add_susfs_in_gki-android16-6.12.patch" "$COMMON/"

  cd "$COMMON"
  python3 "$REPO_ROOT/patches/susfs_guard_priority_helpers.py" fs/susfs.c
  python3 "$REPO_ROOT/patches/susfs_restore_context.py" 50_add_susfs_in_gki-android16-6.12.patch "$COMMON"
  python3 "$REPO_ROOT/patches/apply_susfs_compat.py" "$COMMON" 50_add_susfs_in_gki-android16-6.12.patch
  python3 "$REPO_ROOT/patches/susfs_fdinfo_fanotify_arity.py" "$COMMON"
  python3 "$REPO_ROOT/patches/fix_selinux_hide.py" "$KERNEL_WS"

  # Fallback VMA_PAD_START macro on older 6.12 sublevels without pgsize_migration header
  if grep -q 'VMA_PAD_START(' fs/proc/task_mmu.c && ! grep -qE '#include <linux/pgsize_migration(_inline)?\.h>|define VMA_PAD_START' fs/proc/task_mmu.c; then
    sed -i '1a #ifndef VMA_PAD_START\n#define VMA_PAD_START(vma) ((vma)->vm_end)\n#endif' fs/proc/task_mmu.c
    echo "[+] Added VMA_PAD_START fallback in fs/proc/task_mmu.c"
  fi

  # 7d. Integrate built-in NoMount (maxsteeel/nomount, CONFIG_NOMOUNT=y)
  NOMOUNT_DIR="$WORK_DIR/nomount"
  rm -rf "$NOMOUNT_DIR" "$COMMON/fs/nomount"
  retry git clone https://github.com/maxsteeel/nomount.git "$NOMOUNT_DIR"
  if [ -n "$NOMOUNT_COMMIT" ] && [ "$NOMOUNT_COMMIT" != "latest" ]; then
    if ! git -C "$NOMOUNT_DIR" cat-file -e "${NOMOUNT_COMMIT}^{commit}" 2>/dev/null; then
      echo "[*] Fetching pinned NoMount commit ${NOMOUNT_COMMIT} explicitly..."
      retry git -C "$NOMOUNT_DIR" fetch origin "$NOMOUNT_COMMIT"
    fi
    git -C "$NOMOUNT_DIR" checkout --detach "$NOMOUNT_COMMIT"
  fi
  NOMOUNT_RESOLVED_COMMIT="$(git -C "$NOMOUNT_DIR" rev-parse HEAD)"
  NOMOUNT_COMMITS="$(git -C "$NOMOUNT_DIR" rev-list --count HEAD)"
  NOMOUNT_VERSION="$(git -C "$NOMOUNT_DIR" describe --tags --abbrev=0 2>/dev/null || echo "v2.3.1")"
  echo "[+] NoMount commit : ${NOMOUNT_RESOLVED_COMMIT:0:12} (tag ${NOMOUNT_VERSION}, commits=${NOMOUNT_COMMITS})"

  mkdir -p "$COMMON/fs/nomount"
  cp -f "$NOMOUNT_DIR/kernel/src/"* "$COMMON/fs/nomount/"
  # Pin NOMOUNT_COMMIT_COUNT directly in Makefile so hermetic Kleaf sandbox doesn't need .git
  python3 - "$COMMON/fs/nomount/Makefile" "$NOMOUNT_COMMITS" <<'PY'
import re, sys
path, count = sys.argv[1], sys.argv[2]
src = open(path, "r", encoding="utf-8").read()
src = re.sub(r'NOMOUNT_COMMITS\s*:=\s*\$\(shell[\s\S]*?\)\n', f'NOMOUNT_COMMITS := {count}\n', src, count=1)
open(path, "w", encoding="utf-8").write(src)
PY
  grep -q 'obj-$(CONFIG_NOMOUNT) += nomount/' "$COMMON/fs/Makefile" \
    || printf '\nobj-$(CONFIG_NOMOUNT) += nomount/\n' >> "$COMMON/fs/Makefile"
  if ! grep -q 'source "fs/nomount/Kconfig"' "$COMMON/fs/Kconfig"; then
    awk '
      /^endmenu/ { last_match = NR }
      { lines[NR] = $0 }
      END {
        for (i = 1; i <= NR; i++) {
          if (i == last_match) print "source \"fs/nomount/Kconfig\""
          print lines[i]
        }
      }
    ' "$COMMON/fs/Kconfig" > "$COMMON/fs/Kconfig.tmp" && mv "$COMMON/fs/Kconfig.tmp" "$COMMON/fs/Kconfig"
  fi

  # 7e. Stealth hardening: silence NoMount/SUSFS boot dmesg + hide NoMount symbols in kallsyms
  # Security, memory-safety & concurrency hardening (NoMount TOCTOU/keyctl, SUSFS fsnotify leak, KSUN uts_sem/klog)
  python3 "$REPO_ROOT/patches/harden_kernel.py" "$COMMON" "$KSUN_DIR"
  python3 "$REPO_ROOT/patches/harden_stealth.py" "$COMMON"

  # Remove patch file before git commit & verify zero rejects
  rm -f "$COMMON/50_add_susfs_in_gki-android16-6.12.patch"
  REJ_FILES="$(find "$COMMON" "$KSUN_DIR" -name '*.rej' 2>/dev/null || true)"
  if [ -n "$REJ_FILES" ]; then
    echo "ERROR: Patch rejects detected:" >&2
    echo "$REJ_FILES" >&2
    exit 1
  fi

  # 7f. Append KernelSU-Next + SUSFS + NoMount Kconfig fragment
  python3 "$REPO_ROOT/patches/append_fragment.py" \
    "$REPO_ROOT/config/ksun_susfs.fragment" \
    --dest "$FRAG_FILE" \
    --label ksun-susfs
fi

# Prune any undeclared fragment symbols once all patches/subsystems have landed
(
  cd "$COMMON"
  python3 "$REPO_ROOT/patches/append_fragment.py" --prune --dest "$FRAG_FILE"
)

# ---------------------------------------------------------------------------
# 8. Optional kernel branding (default empty = exact stock KMI version string)
# ---------------------------------------------------------------------------
if [ -n "$BRAND_NAME" ]; then
  cd "$COMMON"
  if [ "$KEEP_KMI" = "true" ] && [ -n "$KMI_GEN" ]; then
    if grep -q 'scm_version}"' scripts/setlocalversion; then
      sed -i '$d' scripts/setlocalversion
      echo "echo \"${K_VER}.${K_PATCH}.${K_SUB}-android16-${KMI_GEN}-${BRAND_NAME}\"" >> scripts/setlocalversion
    else
      sed -i '$d' scripts/setlocalversion
      echo "echo \"-${BRAND_NAME}\"" >> scripts/setlocalversion
    fi
  else
    sed -i '$d' scripts/setlocalversion
    echo "echo \"${K_VER}.${K_PATCH}.${K_SUB}-android16-${BRAND_NAME}\"" >> scripts/setlocalversion
  fi
  chmod +x scripts/setlocalversion
  echo "[*] Applied kernel branding: $(tail -n1 scripts/setlocalversion)"
fi

# ---------------------------------------------------------------------------
# 9. Remove Bazel protected exports & clean -dirty flags for Kleaf
# ---------------------------------------------------------------------------
cd "$KERNEL_WS"
rm -rf common/android/abi_gki_protected_exports_*
if grep -q '"protected_exports_list"' common/BUILD.bazel; then
  perl -pi -e 's/^\s*"protected_exports_list"\s*:\s*"android\/abi_gki_protected_exports_aarch64",\s*$//;' common/BUILD.bazel
fi
if grep -q '^protected_modules = ' common/modules.bzl; then
  sed -i 's/protected_modules = \[.*\]/protected_modules = []/' common/modules.bzl
fi
if grep -q 'protected_module_names_list' common/BUILD.bazel; then
  perl -pi -e 's/^\s*protected_module_names_list\s*=\s*":[A-Za-z0-9_]*_protected_module_names",\s*$//;' common/BUILD.bazel
fi

if [ -f build/kernel/kleaf/impl/stamp.bzl ]; then
  EFFECTIVE_SCM_SUFFIX="$STOCK_SCM_SUFFIX"
  [ -n "$BRAND_NAME" ] && EFFECTIVE_SCM_SUFFIX=""
  python3 - build/kernel/kleaf/impl/stamp.bzl "$EFFECTIVE_SCM_SUFFIX" "$SOURCE_DATE_EPOCH" <<'PY'
import shutil, sys
from pathlib import Path
path, scm_suffix, epoch = sys.argv[1], sys.argv[2], sys.argv[3]
orig = Path(path + ".nx809j.orig")
if not orig.exists():
    shutil.copy2(path, orig)
src = orig.read_text(encoding="utf-8")
if "echo '-maybe-dirty'" not in src:
    raise SystemExit(f"ERROR: expected echo '-maybe-dirty' not found in {path}")
src = src.replace("echo '-maybe-dirty'", f"echo '{scm_suffix}'")
if "export SOURCE_DATE_EPOCH=0" not in src:
    raise SystemExit(f"ERROR: expected export SOURCE_DATE_EPOCH=0 not found in {path}")
src = src.replace("export SOURCE_DATE_EPOCH=0", f"export SOURCE_DATE_EPOCH={epoch}")
open(path, "w", encoding="utf-8").write(src)
print(f"[+] Patched {path}: scm_suffix='{scm_suffix}', SOURCE_DATE_EPOCH={epoch}")
PY
fi
if [ -f build/kernel/_setup_env.sh ]; then
  sed -i 's|^export KBUILD_BUILD_USER=build-user$|export KBUILD_BUILD_USER=kleaf|' build/kernel/_setup_env.sh
fi
sed -i 's/-dirty//' common/scripts/setlocalversion

# Inject deterministic timestamp into Kleaf build.config.gki.aarch64
BUILD_CFG="$COMMON/build.config.gki.aarch64"
if [ -f "$BUILD_CFG" ] && ! grep -q 'NX809J reproducible timestamp' "$BUILD_CFG"; then
  printf '\n# NX809J reproducible timestamp\nexport SOURCE_DATE_EPOCH=%q\nexport KBUILD_BUILD_TIMESTAMP=%q\n' \
    "$SOURCE_DATE_EPOCH" "$KBUILD_BUILD_TIMESTAMP" >> "$BUILD_CFG"
fi

# Commit common/ changes so Kleaf scmversion stays clean (no -dirty)
git -C "$COMMON" add -A
git -C "$COMMON" diff --cached --quiet || git -C "$COMMON" commit -q -m "NX809J: Integrate ${VARIANT} (clean stamp)"

# ---------------------------------------------------------------------------
# 10. Compile GKI kernel via Google Kleaf (ThinLTO via --config=fast)
# ---------------------------------------------------------------------------
echo "=================================================================="
echo "[*] Compiling android16-6.12 (${KERNEL_FULL_VER}) with Kleaf (--config=fast / ThinLTO)"
echo "=================================================================="
cd "$KERNEL_WS"

BAZEL_CACHE_FLAGS=()
if [ -n "${BAZEL_DISK_CACHE:-}" ]; then
  mkdir -p "$BAZEL_DISK_CACHE"
  BAZEL_CACHE_FLAGS+=(--disk_cache="$BAZEL_DISK_CACHE")
fi
if [ -n "${BAZEL_REPO_CACHE:-}" ]; then
  mkdir -p "$BAZEL_REPO_CACHE"
  BAZEL_CACHE_FLAGS+=(--repository_cache="$BAZEL_REPO_CACHE")
fi

BUILD_START="$(date +%s)"
tools/bazel build \
  --config=fast \
  --jobs="$(nproc)" \
  "${BAZEL_CACHE_FLAGS[@]}" \
  --defconfig_fragment=//common:nx809j_defconfig.fragment \
  //common:kernel_aarch64
echo "[+] Kleaf build succeeded in $(( $(date +%s) - BUILD_START ))s"

IMAGE_PATH="$KERNEL_WS/bazel-bin/common/kernel_aarch64/Image"
[ -f "$IMAGE_PATH" ] || { echo "ERROR: Built Image not found at $IMAGE_PATH" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 11. Verify resolved .config, 4K pages, KSUN/SUSFS symbols, and KMI ABI Gate
# ---------------------------------------------------------------------------
CONFIG_OUT="$KERNEL_WS/bazel-bin/common/kernel_aarch64_config/out_dir/.config"
if [ ! -f "$CONFIG_OUT" ]; then
  CONFIG_OUT="$(find -L "$KERNEL_WS/bazel-bin/common" -maxdepth 4 -name .config -type f 2>/dev/null | head -n1 || true)"
fi
[ -f "$CONFIG_OUT" ] || { echo "ERROR: Built .config not found" >&2; exit 1; }

cp "$CONFIG_OUT" "$OUT_DIR/built.config"
grep -qx 'CONFIG_ARM64_4K_PAGES=y' "$CONFIG_OUT" || { echo "ERROR: CONFIG_ARM64_4K_PAGES=y missing!" >&2; exit 1; }
python3 "$REPO_ROOT/patches/verify_fragment.py" "$FRAG_FILE" --config "$CONFIG_OUT"

if [ "$VARIANT" = "ksun-susfs" ]; then
  grep -qx 'CONFIG_KSU=y' "$CONFIG_OUT" || { echo "ERROR: CONFIG_KSU=y missing from built .config" >&2; exit 1; }
  grep -qx 'CONFIG_KSU_SUSFS=y' "$CONFIG_OUT" || { echo "ERROR: CONFIG_KSU_SUSFS=y missing from built .config" >&2; exit 1; }
  grep -qx 'CONFIG_NOMOUNT=y' "$CONFIG_OUT" || { echo "ERROR: CONFIG_NOMOUNT=y missing from built .config" >&2; exit 1; }
  SUSFS_STRINGS="$(grep -ac susfs "$IMAGE_PATH" || true)"
  echo "[+] Verified SUSFS strings in built Image: $SUSFS_STRINGS"
  [ "${SUSFS_STRINGS:-0}" -gt 0 ] || { echo "ERROR: No susfs symbols/strings found in built Image!" >&2; exit 1; }
  NOMOUNT_STRINGS="$(grep -ac nomount "$IMAGE_PATH" || true)"
  echo "[+] Verified NoMount strings in built Image: $NOMOUNT_STRINGS"
  [ "${NOMOUNT_STRINGS:-0}" -gt 0 ] || { echo "ERROR: No nomount key_type/strings found in built Image!" >&2; exit 1; }
fi

# Strict KMI/ABI verification gate (fails build if any stock CRC drifted)
bash "$REPO_ROOT/scripts/abi_gate.sh" "$KERNEL_WS" "$OUT_DIR/build-reports"

# Extract actual utsrelease from built Image
BUILT_UTS="$(strings "$IMAGE_PATH" | grep -E "^Linux version ${K_VER}\.${K_PATCH}\." | head -n1 || true)"
echo "[+] Built kernel banner: ${BUILT_UTS:-unknown}"

# Stock Identity Verification Gate (guarantees 100% parity with stock NX809J)
if [ "$OS_PATCH_LEVEL" = "2025-06" ] && [ "$STOCK_TAG" = "android16-6.12-2025-06_r8" ] && [ -z "$BRAND_NAME" ]; then
  EXPECTED_REL="Linux version 6.12.23-android16-5-gf1bdb13583da-ab13761046-4k"
  EXPECTED_HOST="(kleaf@build-host)"
  EXPECTED_TS="#1 SMP PREEMPT Wed Jul  9 10:22:53 UTC 2025"
  grep -qF "$EXPECTED_REL" <<< "$BUILT_UTS" || { echo "ERROR: Kernel release mismatch! Got: $BUILT_UTS" >&2; exit 1; }
  grep -qF "$EXPECTED_HOST" <<< "$BUILT_UTS" || { echo "ERROR: Kernel build host/user mismatch! Got: $BUILT_UTS" >&2; exit 1; }
  grep -qF "$EXPECTED_TS" <<< "$BUILT_UTS" || { echo "ERROR: Kernel build timestamp mismatch! Got: $BUILT_UTS" >&2; exit 1; }
  echo "[+] Stock NX809J identity gate PASSED (exact uname -r, kleaf@build-host, and Wed Jul  9 10:22:53 UTC 2025)"
fi

# ---------------------------------------------------------------------------
# 12. Package AnyKernel3 ZIP + Image.gz + optional boot.img + SHA256SUMS
# ---------------------------------------------------------------------------
bash "$REPO_ROOT/scripts/pack_anykernel3.sh" \
  --image "$IMAGE_PATH" \
  --out-dir "$OUT_DIR" \
  --kernel-ver "$KERNEL_FULL_VER" \
  --variant "$VARIANT" \
  --patch-level "$OS_PATCH_LEVEL" \
  --ksu-version "$KSU_VERSION" \
  --ksu-tag "$KSU_TAG" \
  --ksu-uapi-version "$KSU_UAPI_VERSION" \
  --susfs-version "$SUSFS_VERSION" \
  --nomount-version "$NOMOUNT_VERSION" \
  --kernel-ws "$KERNEL_WS" \
  --build-boot-img "$BUILD_BOOT_IMG"

# Save structured build metadata
{
  printf 'KERNEL_FULL_VER=%q\n' "$KERNEL_FULL_VER"
  printf 'OS_PATCH_LEVEL=%q\n' "$OS_PATCH_LEVEL"
  printf 'STOCK_TAG=%q\n' "$STOCK_TAG"
  printf 'KMI_GEN=%q\n' "$KMI_GEN"
  printf 'VARIANT=%q\n' "$VARIANT"
  printf 'KERNEL_SOURCE_COMMIT=%q\n' "$KERNEL_SOURCE_COMMIT"
  printf 'KSU_VERSION=%q\n' "$KSU_VERSION"
  printf 'KSU_TAG=%q\n' "$KSU_TAG"
  printf 'KSU_UAPI_VERSION=%q\n' "$KSU_UAPI_VERSION"
  printf 'KSU_COMMIT=%q\n' "$KSU_RESOLVED_COMMIT"
  printf 'KSU_UPSTREAM_BASE=%q\n' "$KSU_UPSTREAM_BASE"
  printf 'SUSFS_VERSION=%q\n' "$SUSFS_VERSION"
  printf 'SUSFS_COMMIT=%q\n' "$SUSFS_RESOLVED_COMMIT"
  printf 'NOMOUNT_VERSION=%q\n' "$NOMOUNT_VERSION"
  printf 'NOMOUNT_COMMIT=%q\n' "$NOMOUNT_RESOLVED_COMMIT"
  printf 'BUILT_UTS=%q\n' "$BUILT_UTS"
} > "$OUT_DIR/build_metadata.env"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "KERNEL_FULL_VER=${KERNEL_FULL_VER}"
    echo "OS_PATCH_LEVEL=${OS_PATCH_LEVEL}"
    echo "STOCK_TAG=${STOCK_TAG}"
    echo "KMI_GEN=${KMI_GEN}"
    echo "VARIANT=${VARIANT}"
    echo "KERNEL_SOURCE_COMMIT=${KERNEL_SOURCE_COMMIT}"
    echo "KSU_VERSION=${KSU_VERSION}"
    echo "KSU_TAG=${KSU_TAG}"
    echo "KSU_UAPI_VERSION=${KSU_UAPI_VERSION}"
    echo "KSU_COMMIT=${KSU_RESOLVED_COMMIT}"
    echo "KSU_UPSTREAM_BASE=${KSU_UPSTREAM_BASE}"
    echo "SUSFS_VERSION=${SUSFS_VERSION}"
    echo "SUSFS_COMMIT=${SUSFS_RESOLVED_COMMIT}"
    echo "NOMOUNT_VERSION=${NOMOUNT_VERSION}"
    echo "NOMOUNT_COMMIT=${NOMOUNT_RESOLVED_COMMIT}"
    echo "BUILT_UTS=${BUILT_UTS}"
  } >> "$GITHUB_OUTPUT"
fi

echo "=================================================================="
echo "[+] ALL DONE! Artifacts in $OUT_DIR:"
ls -lh "$OUT_DIR"
echo "=================================================================="
