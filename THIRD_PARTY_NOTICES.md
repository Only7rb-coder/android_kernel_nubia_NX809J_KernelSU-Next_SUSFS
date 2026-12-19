# Third-Party Notices & Credits

This repository builds and packages an Android 16 GKI 6.12 kernel for the Nubia RedMagic 11 Pro (`NX809J`) by integrating the following open-source projects:

- **Linux Kernel / AOSP Android Common Kernel (`android16-6.12`)** — GNU GPL v2.0 (<https://android.googlesource.com/kernel/common>)
- **KernelSU-Next** — GNU GPL v2.0 / GPL v3.0 (<https://github.com/KernelSU-Next/KernelSU-Next>)
- **pershoot `KernelSU-Next` (`dev-susfs`) & `susfs4ksu` coexistence commits** — Inline SUSFS integration on top of upstream KernelSU-Next `dev` (<https://github.com/pershoot/KernelSU-Next>, <https://gitlab.com/pershoot/susfs4ksu>)
- **SUSFS (`simonpunk/susfs4ksu`)** — GNU GPL v3.0 (<https://gitlab.com/simonpunk/susfs4ksu>, `gki-android16-6.12` branch)
- **NoMount (`maxsteeel/nomount`)** — GNU GPL v2.0 (<https://github.com/maxsteeel/nomount>, built-in `CONFIG_NOMOUNT=y` VFS path redirection)
- **AnyKernel3 (`osm0sis` / `WildKernels/AnyKernel3` `gki-2.0`)** — GNU GPL v3.0 (<https://github.com/osm0sis/AnyKernel3>, <https://github.com/WildKernels/AnyKernel3>)
- **WildKernels (`GKI_KernelSU_SUSFS` / `OnePlus_KernelSU_SUSFS`)** — Kleaf GKI 2.0 build pipeline, zero-drift ABI gate methodology, and SUSFS sublevel compatibility scripts (<https://github.com/WildKernels/GKI_KernelSU_SUSFS>)
- **Coding-BR (`android_kernel_nubia_sm8850_qwjujube`)** — NX809J reverse-engineering, stock kernel config extraction, ZTE GPL compliance documentation, and EDL/ABL/vbmeta research (<https://github.com/Coding-BR/android_kernel_nubia_sm8850_qwjujube>)
- **IronShing (`android_device_nubia_NX809J` / `android_kernel_nubia_NX809J`)** — NX809J LineageOS 23.2 bring-up, boot/vendor_boot/init_boot partition documentation, and prebuilt GKI baseline analysis (<https://github.com/IronShing/android_device_nubia_NX809J>)
- **XDA RedMagic 11 Pro Community** — Bootloader unlock (`ZTE Family Toolbox`), testing, and validation.
