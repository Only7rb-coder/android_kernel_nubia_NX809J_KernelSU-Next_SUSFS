# ZTE Official Source Gaps & Hybrid Full-Source Rebuild Notes

## Why Pure AOSP GKI 6.12 Is the Production Default

The Nubia RedMagic 11 Pro (`NX809J`, SoC `SM8850` / Snapdragon 8 Elite Gen 5, codenames `canoe` / `qwjujube`) ships Android 16 GKI 2.0:

- **Stock Kernel String:** `6.12.23-android16-5-gf1bdb13583da-ab13761046-4k`
- **Page Size:** 4 KB (`CONFIG_ARM64_4K_PAGES=y`)
- **Toolchain:** AOSP Clang `19.0.1` (`r536225`) + Rust `1.82.0`, built via Google **Kleaf**
- **Boot Chain:**
  - `boot_a` / `boot_b`: Header v4, 96 MB (`100663296` bytes), uncompressed ARM64 `Image` (no ramdisk)
  - `init_boot_a` / `init_boot_b`: Generic Android ramdisk
  - `vendor_boot_a` / `vendor_boot_b`: Merged DTB + vendor ramdisk + early boot `.ko` modules
  - `vendor_dlkm` / `system_dlkm`: Qualcomm & ZTE vendor kernel modules

### Incomplete Official ZTE GPLv2 Release

ZTE's official source tarball at <https://opensource.ztedevices.com/> (`NX809J` Android 16 `6.12.23`) cannot produce a working full-device kernel out of the box. As documented in [Coding-BR's GPL Compliance Report](https://github.com/Coding-BR/android_kernel_nubia_sm8850_qwjujube/blob/main/zte_missing_files_report.md) and [IronShing's LineageOS 23.2 device tree](https://github.com/IronShing/android_device_nubia_NX809J), the dump omits:

- Platform build fragment (`canoe.fragment`) and target defconfig glue
- Qualcomm WLAN drivers (`qcacld-3.0` / `qca-wifi-host-cmn` / `fw-api`)
- Proprietary/vendor ZTE kernel modules: charger policy (`zte_charger_policy.ko`), power supply / battery extensions, fan/RGB LED controllers, display/touch extensions (`zte_tpd.ko`), and camera pin-sharing / sensor glue
- Exact techpack build manifests for display TE, PMIC, and ADSP/SCMI integration

### Current Full-Rebuild Blocker (Coding-BR Tree)

Community reverse-engineering in [`Coding-BR/android_kernel_nubia_sm8850_qwjujube`](https://github.com/Coding-BR/android_kernel_nubia_sm8850_qwjujube) demonstrated compiling the modified tree with a symbol parity shim (`zte_parity.c`), `CONFIG_CFI_PERMISSIVE=y`, and `op_wild_defconfig`. However, as of their Build #8 diagnostic ([`BOOT_HANG_DIAGNOSTIC_EN.md`](https://github.com/Coding-BR/android_kernel_nubia_sm8850_qwjujube/blob/main/BOOT_HANG_DIAGNOSTIC_EN.md)):

1. Rebuilt non-GKI kernels hit an **SCMI timeout on `arm-scmi.1.auto`** when talking to Qualcomm's closed `PDP0`/TZ firmware.
2. That cascades into `cpuss_telemetry_probe` failure -> `qcom_q6v5_pas` / `adsp-loader` failing (`fail to get rproc`) -> `smcinvoke` / `keymint` never starting -> `vold` unable to decrypt `/data` (FBE) -> indefinite hang on the RedMagic boot logo.

### How Pure GKI Solves This Completely

Under Android 16 GKI 2.0, **every device-specific driver** (display 60–144 Hz & TE, touch, Wi-Fi, Bluetooth, camera, PMIC/charging, Goodix UDFPS fingerprint, audio, sensors, SCMI/ADSP/keymint) lives in stock signed/vendor `.ko` modules inside `vendor_boot` / `vendor_dlkm` / `system_dlkm`, bound to `boot`'s GKI `Image` solely through the **KMI (Kernel Module Interface)** symbol table and CRCs.

By compiling Google's exact `android16-6.12` GKI kernel via **Kleaf** and enforcing our **ABI Gate** (`scripts/abi_gate.sh` — 0 missing symbols and 0 CRC mismatches against `common/gki/aarch64/abi.stg`, 0 KMI symbol list violations), all stock vendor `.ko` modules load untouched without CFI hacks, symbol shims, or SCMI regressions.

---

## Applying KernelSU-Next + SUSFS to a Full-Source Tree (If/When ZTE Publishes Complete Sources)

If ZTE resolves the GPLv2 compliance notice or if you are experimenting with a local Coding-BR / CAF full-source tree (`kernel_platform/common`):

1. **Integrate KernelSU-Next (`dev-susfs`):**
   ```bash
   git clone https://github.com/pershoot/KernelSU-Next.git -b dev-susfs KernelSU-Next
   ln -s ../../../KernelSU-Next/kernel kernel_platform/common/drivers/kernelsu
   grep -q 'obj-$(CONFIG_KSU)' kernel_platform/common/drivers/Makefile || \
     echo 'obj-$(CONFIG_KSU) += kernelsu/' >> kernel_platform/common/drivers/Makefile
   grep -q 'drivers/kernelsu/Kconfig' kernel_platform/common/drivers/Kconfig || \
     sed -i '/endmenu/i source "drivers/kernelsu/Kconfig"' kernel_platform/common/drivers/Kconfig
   ```
2. **Integrate SUSFS v2.4.0+ (`gki-android16-6.12`):**
   ```bash
   git clone --depth=10 -b gki-android16-6.12 https://gitlab.com/simonpunk/susfs4ksu.git susfs4ksu
   git -C susfs4ksu fetch --depth=2 https://gitlab.com/pershoot/susfs4ksu.git \
     6387756d64b3ab9ececefc4523627a9ee05a7519 161c058fed5544a6573d87124f346dadd5c4962d
   git -C susfs4ksu cherry-pick 6387756d64b3ab9ececefc4523627a9ee05a7519
   git -C susfs4ksu cherry-pick 161c058fed5544a6573d87124f346dadd5c4962d
   cp susfs4ksu/kernel_patches/fs/* kernel_platform/common/fs/
   cp susfs4ksu/kernel_patches/include/linux/* kernel_platform/common/include/linux/
   python3 patches/susfs_guard_priority_helpers.py kernel_platform/common/fs/susfs.c
   python3 patches/susfs_restore_context.py susfs4ksu/kernel_patches/50_add_susfs_in_gki-android16-6.12.patch kernel_platform/common
   python3 patches/apply_susfs_compat.py kernel_platform/common susfs4ksu/kernel_patches/50_add_susfs_in_gki-android16-6.12.patch
   python3 patches/susfs_fdinfo_fanotify_arity.py kernel_platform/common
   python3 patches/fix_selinux_hide.py kernel_platform
   python3 patches/harden_kernel.py kernel_platform/common KernelSU-Next
   python3 patches/harden_stealth.py kernel_platform/common
   ```
3. **Merge Kconfig:**
   ```bash
   cd kernel_platform/common
   ./scripts/kconfig/merge_config.sh -m .config ../../config/nx809j_gki.fragment ../../config/ksun_susfs.fragment
   ```
4. **Preserve Rust & KMI Parity:** Ensure Clang `r536225` and Rust `1.82.0` (`CONFIG_RUST=y`) are present; dropping Rust shifts struct layouts consumed by stock `.ko` modules.
