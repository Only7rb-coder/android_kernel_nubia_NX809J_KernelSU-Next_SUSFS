### AnyKernel3 Ramdisk Mod Script
## osm0sis @ xda-developers
## Adapted for Nubia RedMagic 11 Pro (NX809J / canoe / qwjujube) — Android 16 GKI 6.12

### AnyKernel setup
# global properties
properties() { '
kernel.string=NX809J Android 16 GKI 6.12 (KernelSU-Next + SUSFS + NoMount)
do.devicecheck=0
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=0
do.check_boot_version=0
device.name1=NX809J
device.name2=canoe
device.name3=qwjujube
device.name4=REDMAGIC 11 Pro
device.name5=nx809j
# Leave supported.versions empty: update-binary reads /system/build.prop which is
# often unmounted in TWRP/OrangeFox on Android 16 dynamic-partition devices.
# Compatibility is enforced below via /proc/version (GKI 6.12.x).
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
keycheck.timeout=10
'; } # end properties

### AnyKernel install
## Android 16 GKI 2.0 boot partition layout on NX809J:
##   boot_a/b        -> Header v4, 96MB, uncompressed ARM64 Image (no ramdisk)
##   init_boot_a/b   -> Generic Android ramdisk (untouched)
##   vendor_boot_a/b -> DTB + vendor ramdisk & early modules (untouched)
block=boot
is_slot_device=auto
ramdisk_compression=auto
patch_vbmeta_flag=auto
no_magisk_check=1

# import functions/variables and setup patching - see for reference (DO NOT REMOVE)
. tools/ak3-core.sh

# Inspect running kernel & device identity
running_kver="$(cat /proc/version | awk '{print $3}')"
kver_short="$(printf '%s' "$running_kver" | awk -F'-' '{print $1}')"
dev_model="$(getprop ro.product.model 2>/dev/null || true)"
dev_name="$(getprop ro.product.device 2>/dev/null || true)"
dev_platform="$(getprop ro.board.platform 2>/dev/null || true)"

ui_print " "
ui_print "  Device   : ${dev_model:-unknown} (${dev_name:-unknown} / ${dev_platform:-unknown})"
ui_print "  Running  : ${running_kver:-unknown}"

if [ -f "$AKHOME/build_info.txt" ]; then
  while IFS= read -r line; do
    ui_print "  $line"
  done < "$AKHOME/build_info.txt"
fi

# Enforce GKI 6.12 compatibility (prevents accidental flash on non-6.12 devices)
case "$kver_short" in
  6.12.*)
    ui_print "  GKI 6.12 : OK ($kver_short)"
    ;;
  *)
    abort "  ERROR: Running kernel ($kver_short) is not GKI 6.12.x! Aborting to prevent bootloop."
    ;;
esac

# Check KMI generation parity (e.g. android16-5 vs android16-7)
running_kmi="$(printf '%s' "$running_kver" | sed -n 's/.*-\(android16-[0-9][0-9]*\).*/\1/p')"
target_kmi="$(strings "$AKHOME/Image" 2>/dev/null | sed -n 's/^Linux version 6\.12\.[0-9]*-\(android16-[0-9][0-9]*\).*/\1/p' | head -n1 || true)"
if [ -z "$target_kmi" ]; then
  target_kmi="$(grep -ao 'Linux version 6\.12\.[0-9]*-android16-[0-9]*' "$AKHOME/Image" 2>/dev/null | head -n1 | sed -n 's/.*-\(android16-[0-9][0-9]*\).*/\1/p' || true)"
fi
if [ -n "$running_kmi" ] && [ -n "$target_kmi" ] && [ "$running_kmi" != "$target_kmi" ]; then
  ui_print "  WARNING  : Running KMI ($running_kmi) != Image KMI ($target_kmi)!"
  ui_print "             Stock vendor .ko modules require matching KMI generation."
fi

# Warn (non-fatal) if flashed outside NX809J / SM8850 (canoe / qwjujube)
case "${dev_name}:${dev_platform}:${dev_model}" in
  *NX809J*|*nx809j*|*canoe*|*qwjujube*|*11\ Pro*)
    ui_print "  Target   : RedMagic 11 Pro (NX809J / SM8850) verified"
    ;;
  *)
    ui_print "  NOTE     : Non-NX809J prop detected; proceeding as pure Android 16 GKI 6.12."
    ;;
esac

# Boot image install (preserve ramdisk if a custom ROM packs one; pure GKI v4 uses flash_boot)
split_boot

if [ -f "$SPLITIMG/ramdisk.cpio" ]; then
  ui_print "  Mode     : Boot image with ramdisk -> unpack_ramdisk + write_boot"
  unpack_ramdisk
  write_boot
else
  ui_print "  Mode     : Pure GKI v4 boot (ramdisk in init_boot) -> flash_boot"
  flash_boot
fi

ui_print " "
ui_print "  Done! Reboot system and open KernelSU-Next Manager."
ui_print "  Repo: https://github.com/Only7rb-coder/android_kernel_nubia_NX809J_KernelSU-Next_SUSFS"
ui_print " "
