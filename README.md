# Nubia RedMagic 11 Pro (NX809J) — Android 16 GKI 6.12 Kernel (KernelSU-Next + SUSFS)

Production-ready **Android 16 GKI 2.0 (`6.12.x`)** custom kernel builder and automated CI release pipeline for the **Nubia RedMagic 11 Pro** (`NX809J`, codenames `canoe` / `qwjujube`, Qualcomm Snapdragon 8 Elite Gen 5 / `SM8850`).

Integrates **KernelSU-Next** (Built-in GKI2 / Inline Hooks / Magic Mount, UAPI `v5` parity with official Manager `v3.4.2`, SELinux context `u:r:ksu:s0`), **SUSFS v2.4.0+** (`simonpunk/susfs4ksu` `gki-android16-6.12`, including the `ksu_handle_execveat_init()` cred leak fix and updated symbol-hiding table), and **NoMount** (built-in `CONFIG_NOMOUNT=y` VFS path redirection) while enforcing a **strict zero-drift KMI/ABI gate** so every stock Qualcomm/ZTE vendor `.ko` module loads cleanly with zero hardware regressions.

---

## Device & Kernel Specification

| Property | Value |
| :--- | :--- |
| **Device** | Nubia RedMagic 11 Pro |
| **Model / Codenames** | `NX809J` / `canoe` (platform) / `qwjujube` (board) |
| **SoC** | Qualcomm Snapdragon 8 Elite Gen 5 (`SM8850`) |
| **Stock Kernel Baseline** | `6.12.23-android16-5-gf1bdb13583da-ab13761046-4k` (`2025-06`) |
| **Supported GKI Targets** | `6.12.23` (`2025-06` baseline) through `6.12.97` (`2026-12`) & `lts` |
| **Architecture / Page Size** | ARM64 (`aarch64`), **4 KB pages** (`CONFIG_ARM64_4K_PAGES=y`) |
| **Build System / Toolchain** | Google **Kleaf** (`--config=fast` / **ThinLTO**), AOSP Clang 19 (`r536225`) + Rust 1.82 |
| **Root Implementation** | **KernelSU-Next** (`dev-susfs` tracking upstream `KernelSU-Next/KernelSU-Next` `dev`) |
| **Root Hiding** | **SUSFS v2.4.0+** (`gki-android16-6.12`, Inline Hooks + Magic Mount) |
| **VFS Redirection** | **NoMount** (`maxsteeel/nomount`, built-in `CONFIG_NOMOUNT=y`, silent dmesg + hidden kallsyms) |
| **Early-Boot Hardening** | `CONFIG_SECURITY_DMESG_RESTRICT=y`, `CONFIG_BPF_UNPRIV_DEFAULT_OFF=y` (zero KMI impact) |
| **Config Spoofing** | `/proc/config.gz` spoofed with clean stock NX809J/GKI config |
| **Compatible ROMs** | Stock **RedMagicOS 11 (Android 16)**, **LineageOS 23.2**, **Evolution X**, and other Android 16 ROMs sharing GKI 6.12 |

### Boot Partition Layout (`NX809J`)

```text
boot_a / boot_b           -> Android Boot Header v4 (96 MB), uncompressed ARM64 GKI Image (no ramdisk)
init_boot_a / init_boot_b -> Generic Android ramdisk (untouched by AnyKernel3)
vendor_boot_a / b         -> Merged DTB + vendor ramdisk + early boot .ko modules (untouched)
vendor_dlkm / system_dlkm -> Signed Qualcomm + ZTE vendor kernel modules (untouched, bound via KMI)
```

---

## Why Pure GKI 6.12 (and ZTE GPLv2 Compliance Status)

Official ZTE kernel sources published at **<https://opensource.ztedevices.com/>** (the `NX809J` Android 16 `6.12.23` tarball) are **incomplete and unbuildable** as a full device tree — missing `canoe.fragment`, Qualcomm WLAN drivers, and proprietary ZTE kernel modules (charger policy, power supply extensions, RGB/fan LED, touch/camera glue). Full non-GKI rebuilds (documented in [`Coding-BR/android_kernel_nubia_sm8850_qwjujube`](https://github.com/Coding-BR/android_kernel_nubia_sm8850_qwjujube)) currently hit an **SCMI timeout (`arm-scmi.1.auto`)** that prevents ADSP/keymint/vold from decrypting `/data` (FBE).

Because Android 16 enforces GKI 2.0 separation, compiling Google's exact `android16-6.12` GKI kernel via Kleaf and verifying **0 missing symbols and 0 symbol CRC mismatches** against `common/gki/aarch64/abi.stg` (`scripts/abi_gate.sh`) allows **100% of stock vendor modules** to load unmodified — preserving:

- Boot & FBE `/data` decryption (`keymint` / `vold` / SCMI / ADSP)
- Display `60–144 Hz`, HDR, and TE sync
- Touchscreen, shoulder triggers, haptics
- Wi-Fi, Bluetooth, NFC, RIL/5G, GPS
- Camera HAL & sensors
- Charging / PMIC (`zte_charger_policy.ko`), thermal/fan control
- Under-display Goodix fingerprint (AOD + screen-on) and audio

For details on the ZTE GPLv2 missing-files analysis and how to apply our KernelSU-Next + SUSFS patches to a full-source/hybrid tree if ZTE releases complete sources, see [`docs/HYBRID_SOURCE_REBUILD.md`](docs/HYBRID_SOURCE_REBUILD.md).

---

## Enabled KernelSU-Next, SUSFS & NoMount Features

- **KernelSU-Next Built-in GKI2:** `CONFIG_KSU=y`, official KernelSU-Next Manager signature pre-authorized, deterministic `KSU_VERSION` matching upstream `dev`, default UAPI `v5` parity for official released Manager `v3.4.2` (configurable via `--ksu-uapi-version`), root SELinux domain `u:r:ksu:s0`.
- **Magic Mount & OverlayFS:** `CONFIG_OVERLAY_FS=y`, `CONFIG_TMPFS_XATTR=y`, `CONFIG_TMPFS_POSIX_ACL=y`, `CONFIG_KALLSYMS_ALL=y`.
- **Built-in NoMount (`CONFIG_NOMOUNT=y`):** In-kernel VFS path redirection without `/proc/mounts` overlay/loop pollution, hardened in `patches/harden_kernel.py` (private kernel payload snapshot eliminating userspace TOCTOU + root-only `-ENODEV` keyctl boundary) and silenced/hidden from dmesg and `/proc/kallsyms` via `patches/harden_stealth.py`.
- **SUSFS v2.4.0+ Inline Hooks:**
  - `CONFIG_KSU_SUSFS_SUS_PATH` (including `sus_path_uid_filter`)
  - `CONFIG_KSU_SUSFS_SUS_MOUNT` (auto fake `mnt_id` / `mnt_group_id`)
  - `CONFIG_KSU_SUSFS_SUS_KSTAT`
  - `CONFIG_KSU_SUSFS_SPOOF_UNAME`
  - `CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG`
  - `CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS` (latest symbol table + legit-symbol fix)
  - `CONFIG_KSU_SUSFS_OPEN_REDIRECT`
  - `CONFIG_KSU_SUSFS_SUS_MAP`
  - `CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER`
  - `CONFIG_KSU_SUSFS_ENABLE_LOG`
  - Includes upstream `KernelSU: sucompat: Fix cred leak in ksu_handle_execveat_init()`, `fsnotify_mark` lifetime hardening (`patches/harden_kernel.py`), and `/proc/config.gz` stock spoofing.
- **Zero-Drift ABI Guard:** Intentionally excludes KMI-breaking options (`CONFIG_FANOTIFY`, `CONFIG_NTSYNC` struct-layout shifts) and fails CI immediately if any stock KMI symbol is missing or any CRC in `Module.symvers` differs from `common/gki/aarch64/abi.stg`.
- **Security & Audit Documentation:** See [`docs/KERNEL_AUDIT_REPORT.md`](docs/KERNEL_AUDIT_REPORT.md) for the full source security audit, KMI verification results, and on-device validation checklist.

---

## Flashing Guide

> **Prerequisites (NX809J Bootloader & Fastboot Notes)**
> Stock RedMagic 11 Pro firmware disables Fastboot flashing until an unlocked ABL is installed via **EDL Mode** using **ZTE Family Toolbox** (see XDA thread and Coding-BR's unlock guide):
> 1. **Always back up** `abl_a`, `abl_b`, `boot_a`, `boot_b`, `init_boot_a`, `init_boot_b`, `vbmeta_a`, `vbmeta_b` first.
> 2. After writing unlocked `abl` in ZTE Family Toolbox, **immediately run Option 19** (clear boot/temp flags) to avoid Dumper Mode. **Never run Option 18** on NX809J.
> 3. When disabling AVB on `vbmeta_a` / `vbmeta_b`, use **only** `--disable-verity` (do **not** pass `--disable-verification` to `vbmeta_a`/`vbmeta_b`, or the bootloader will refuse to boot and require EDL recovery). Only `vbmeta_system_a`/`b` takes both `--disable-verity --disable-verification`.

### Method 1: AnyKernel3 via Recovery or Kernel Flasher (Recommended)

Works on stock **RedMagicOS 11**, **LineageOS 23.2**, and **Evolution X** without touching `init_boot` or `vendor_boot`:

1. Download `AK3_NX809J_Android16_<version>_KSUN_SUSFS.zip` and verify its SHA-256 against `SHA256SUMS.txt` from the [Releases](../../releases) page.
2. **Option A (Custom Recovery — TWRP / OrangeFox):** Boot recovery -> **Install** -> select `AK3_NX809J_*.zip` -> swipe to flash -> reboot system.
3. **Option B (On-Device, if already rooted):** Open **Kernel Flasher** or **Horizon Kernel Flasher** -> Back up current `boot` -> Flash AK3 Zip -> Reboot.
4. Install the latest **KernelSU-Next Manager** APK from [`KernelSU-Next/KernelSU-Next`](https://github.com/KernelSU-Next/KernelSU-Next/releases).
5. Open KernelSU-Next Manager and verify:
   - Status: **Working** (`GKI2` / `Built-in` / `SUSFS`)
   - Root shell context (`su -c id`): `uid=0(root) gid=0(root) context=u:r:ksu:s0`
6. *(Optional)* Flash the matching `susfs4ksu` userspace module (`ksu_module_susfs`) from [`simonpunk/susfs4ksu`](https://gitlab.com/simonpunk/susfs4ksu/-/tree/gki-android16-6.12) in KernelSU-Next Manager to configure SUSFS rules (`ksu_susfs`).

### Method 2: Temporary RAM Test or Direct `boot.img` Flash (Advanced)

Release builds also include a pure GKI v4 `boot_NX809J_*.img` (96 MB, AVB `ALGORITHM NONE` hash footer, empty cmdline, no ramdisk):

```bash
# Non-destructive RAM boot test (reverts on reboot)
fastboot boot boot_NX809J_Android16_6.12.23_KSUN_SUSFS.img

# Permanent flash (prefer AnyKernel3 ZIP above when possible)
fastboot flash boot_a boot_NX809J_Android16_6.12.23_KSUN_SUSFS.img
fastboot flash boot_b boot_NX809J_Android16_6.12.23_KSUN_SUSFS.img
```

---

## Migrating from Magisk to KernelSU-Next

Do **not** leave a Magisk-patched `init_boot.img` active alongside KernelSU-Next — dual root managers cause mount conflicts and detection leaks:

1. **Back up** your Magisk module list and important data.
2. In **Magisk Manager** -> **Uninstall Magisk** -> **Restore Images** (or re-flash your **stock unmodified `init_boot.img`** to `init_boot_a` and `init_boot_b` via `fastboot flash init_boot_a init_boot.img && fastboot flash init_boot_b init_boot.img`).
3. Reboot once to confirm clean stock `init_boot` (or reboot directly into custom recovery).
4. Flash `AK3_NX809J_Android16_*_KSUN_SUSFS.zip` via recovery (replaces only `boot`'s kernel `Image`).
5. Reboot, uninstall the Magisk app, and install **KernelSU-Next Manager**.
6. Re-install your modules (Zygisk Next / ReZygisk, `ksu_module_susfs`, Play Integrity Fork / Tricky Store, etc.) inside KernelSU-Next Manager.

---

## Building Locally & via GitHub Actions

### Local Build (Ubuntu 22.04 / 24.04 x86_64, >= 16 GB RAM, >= 60 GB free disk)

```bash
# Install host dependencies
sudo apt-get update && sudo apt-get install -y \
  bc bison build-essential ccache curl flex git jq libelf-dev libssl-dev lz4 perl python3 zip

# Clone repository
git clone https://github.com/Only7rb-coder/android_kernel_nubia_NX809J_KernelSU-Next_SUSFS.git
cd android_kernel_nubia_NX809J_KernelSU-Next_SUSFS

# Build stock-baseline 6.12.23 (2025-06) with KernelSU-Next + SUSFS v2.4.0+
./scripts/build_gki.sh --patch-level 2025-06 --variant ksun-susfs

# Optional: build latest quarterly 6.12.x (e.g. 2026-12 -> 6.12.97) or Vanilla (no-root)
./scripts/build_gki.sh --patch-level 2026-12 --variant ksun-susfs
./scripts/build_gki.sh --patch-level 2025-06 --variant vanilla
```

Artifacts are written to `./dist/`:
- `AK3_NX809J_Android16_<ver>_KSUN_SUSFS.zip` (flashable AnyKernel3 package)
- `Image_<ver>_KSUN_SUSFS.gz` (compressed ARM64 kernel image)
- `boot_NX809J_Android16_<ver>_KSUN_SUSFS.img` (GKI header v4 `boot.img`)
- `SHA256SUMS.txt`, `built.config`, `build_metadata.env`, `build-reports/abi-gate.txt`

### Automated CI/CD (GitHub Actions)

The workflow `.github/workflows/build.yml` triggers on:
- **Push to `main`** (builds and verifies baseline `6.12.23` `ksun-susfs`, uploads CI artifacts)
- **Git tags (`v*`)** (builds and automatically publishes a GitHub Release with checksums)
- **Manual `workflow_dispatch`** (rebuild anytime KernelSU-Next or SUSFS updates):
  - `os_patch_level`: `2025-06` (`6.12.23` baseline), `2025-07` .. `2026-12` (`6.12.97`), or `lts`
  - `variant`: `ksun-susfs`, `vanilla`, or `both`
  - `brand_name`: optional custom version suffix (leave empty for pure stock KMI string)
  - `ksu_uapi_version`: KernelSU-Next UAPI version (`5` = official Manager `v3.4.2`; `upstream` = dev HEAD)
  - `ksu_commit`, `susfs_commit`, `nomount_commit`: optional upstream SHA overrides (empty = audited pins; `latest` = upstream HEAD)
  - `build_boot_img`: toggle v4 `boot.img` generation
  - `create_release`: publish directly to GitHub Releases
  - `release_tag`: optional custom GitHub Release tag (pushed `v*-6.12.<sublevel>` / `v*-<YYYY-MM>` / `v*-lts` tags also infer `os_patch_level` automatically)

---

## Troubleshooting & Known Limitations

- **Manager says "Not Installed" or UAPI mismatch:** Verify you installed **KernelSU-Next Manager v3.4.2+** (not original `tiann/KernelSU` Manager or Magisk) matching the build's `KSU_UAPI_VERSION` (default `5`). Note that production builds intentionally silence routine KernelSU/NoMount `pr_info` logs and default `susfs_is_log_enabled` to `false` (enable runtime SUSFS logs via `ksu_susfs enable_log 1` if debugging).
- **SUSFS module shows "SUSFS not supported":** Ensure you flashed the **`KSUN_SUSFS`** zip (not `Vanilla`) and use the `ksu_module_susfs` matching **SUSFS v2.4.0** (`gki-android16-6.12` branch).
- **ROM uses newer `6.12.x` than `6.12.23`:** Check your current `uname -r` first (`adb shell uname -r`). Trigger a `workflow_dispatch` build selecting the matching `os_patch_level` from `config/targets.json`.
- **Dumper Mode / Crash Dump after unlock:** Almost always caused by missing ZTE Family Toolbox **Option 19**, running **Option 18**, or passing `--disable-verification` to `vbmeta_a`/`vbmeta_b` — not the GKI kernel itself.
- **Remaining Limitations:** Because ZTE has not released complete GPLv2 vendor module sources at <https://opensource.ztedevices.com/>, out-of-tree proprietary modules (charger policy, fan/RGB, camera vendor glue, WLAN) remain stock prebuilts loaded from `vendor_boot`/`vendor_dlkm`. Pure GKI preserves full compatibility with all of them, but vendor-module-level modifications (e.g., custom charging curves inside `zte_charger_policy.ko`) cannot be compiled from source until ZTE ships the missing files.

---

## Credits & References

- **[KernelSU-Next](https://github.com/KernelSU-Next/KernelSU-Next)** — Next-generation kernel-based Android root
- **[pershoot](https://github.com/pershoot/KernelSU-Next)** — Maintained `dev-susfs` inline-hook integration and `susfs4ksu` coexistence patches
- **[simonpunk (`susfs4ksu`)](https://gitlab.com/simonpunk/susfs4ksu)** — SUSFS v2.4.0+ kernel root-hiding framework
- **[maxsteeel (`nomount`)](https://github.com/maxsteeel/nomount)** — Built-in VFS path redirection subsystem (`CONFIG_NOMOUNT=y`)
- **[WildKernels (`GKI_KernelSU_SUSFS` / `OnePlus_KernelSU_SUSFS`)](https://github.com/WildKernels/GKI_KernelSU_SUSFS)** — Kleaf GKI 2.0 workflow, ABI verification gate, and SUSFS sublevel compatibility scripts
- **[Coding-BR (`android_kernel_nubia_sm8850_qwjujube`)](https://github.com/Coding-BR/android_kernel_nubia_sm8850_qwjujube)** — NX809J reverse-engineering, stock config extraction, and ZTE GPLv2 compliance tracking
- **[IronShing (`android_device_nubia_NX809J`)](https://github.com/IronShing/android_device_nubia_NX809J)** — NX809J LineageOS 23.2 bring-up and boot partition layout verification
- **[osm0sis (`AnyKernel3`)](https://github.com/osm0sis/AnyKernel3)** — Universal Android kernel flasher
- **XDA Developers RedMagic 11 Pro Community** — Bootloader unlock tooling and device testing

## License

Kernel configuration, patches, and build scripts are licensed under the **GNU General Public License v2.0** (`LICENSE`). See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for upstream component licenses.
