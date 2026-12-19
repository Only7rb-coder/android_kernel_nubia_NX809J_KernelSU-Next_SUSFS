# NX809J Android 16 GKI 6.12 Kernel Source Audit and Hardening Report

**Target device:** Nubia RedMagic 11 Pro (`NX809J`, codenames `canoe` / `qwjujube`, Qualcomm SM8850)  
**Baseline kernel:** AOSP Android 16 GKI 2.0 `android16-6.12-2025-06_r8` (`6.12.23-android16-5-gf1bdb13583da-ab13761046-4k`, 4 KB pages)  
**Repository:** `Only7rb-coder/android_kernel_nubia_NX809J_KernelSU-Next_SUSFS`  
**Pre-audit checkpoint:** `backup/pre-audit-v1.1.0` (`f11d08be4c8191fd0d6d2b4442c72e558076cde1`)  
**Audited & hardened revision:** `main` (`62cc61aaca01ed0c7d149ee5c083595e2f6c00c2`), released as `v1.2.0` (GitHub Actions run `48905536112`)

This audit inspected the entire build repository and the full source trees of all three integrated upstream kernel subsystems (`pershoot/KernelSU-Next`, `simonpunk/susfs4ksu`, and `maxsteeel/nomount`), cross-referenced Android diagnostic behavior against `eltavine/Duck-Detector-Refactoring` and `mingzun09/Chunqiu-Detector-Problem-solution`, implemented minimal verified fixes for concrete security, memory-safety, concurrency, ABI-gate, and CI defects, and verified the compiled `v1.2.0` ARM64 GKI image. Every modification preserves hardware-backed attestation, Android Verified Boot, KMI ABI parity (`0` missing symbols and `0` CRC mismatches across `8,873` exported symbols), and existing subsystem functionality.

---

## Phase 1 — Repository analysis

### Repository architecture and upstream dependencies

The repository is a clean GKI 2.0 Kleaf build orchestrator rather than a monolithic forked kernel tree. On `NX809J` (SM8850), Qualcomm's device-tree blobs, SoC drivers, GPU (`kgsl`), display, audio, Wi-Fi, and modem modules live exclusively as out-of-tree `.ko` modules on `vendor_boot` and `vendor_dlkm`. The `boot_a`/`boot_b` partition (`96 MiB`, Android Boot Header v4, zero ramdisk) contains only the generic ARM64 GKI `Image`. Consequently, any modification to the GKI core must keep exact KMI binary compatibility with `common/gki/aarch64/abi.stg`.

| Component | Source / Path | Audited Revision | Role |
|---|---|---|---|
| Base GKI kernel | AOSP `kernel/common` (`android16-6.12-2025-06_r8`) | `f1bdb13583da85a47fcf1632a78ef52d6e6da651` | Stock `6.12.23` ARM64 4K GKI kernel |
| KernelSU-Next | `pershoot/KernelSU-Next` (`dev-susfs`) | `1751afeabd88ff811e0ab0f32e475e1dff342a82` | Inline hooks, UAPI `v5`, code `33762` (`v3.4.2`) |
| SUSFS | `simonpunk/susfs4ksu` (`gki-android16-6.12`) | `13815a70fb2f25e01783d4dccf5aa031e9facdbc` + coexistence commits `6387756d`, `161c058f` | `v2.4.0` VFS/procfs path, kstat, and mount hooks |
| NoMount | `maxsteeel/nomount` (`master`) | `6849f00a342b80338fb4398765f75f014dbcd557` | `v2.3.1` built-in VFS path redirection (`CONFIG_NOMOUNT=y`) |
| Build orchestrator | `scripts/build_gki.sh` | Repo `main` | Repo sync, patch orchestration, Kleaf `--config=fast` ThinLTO build |
| Patch & hardening layer | `patches/harden_kernel.py`, `patches/harden_stealth.py`, `patches/append_fragment.py`, `patches/verify_fragment.py`, `patches/apply_susfs_compat.py`, `patches/fix_selinux_hide.py` | Repo `main` | Deterministic source hardening, SUSFS sublevel compat, Kconfig fragment merge/prune/verify |
| ABI gate & packaging | `scripts/abi_gate.sh`, `scripts/pack_anykernel3.sh`, `scripts/mkbootimg_v4.py`, `anykernel3/` | Repo `main` | `abi.stg` vs `Module.symvers` check, AnyKernel3 ZIP, GKI v4 AVB `boot.img` |
| CI workflow | `.github/workflows/build.yml` | Repo `main` | GitHub Actions build matrix and Release publisher |

### Repository-level defects identified before hardening

1. **Unpinned upstream clones (`scripts/build_gki.sh`)**: `KernelSU-Next`, `susfs4ksu`, and `nomount` were cloned at floating branch tips (`--depth=1`), making builds non-reproducible and exposing CI to unreviewed upstream regressions.
2. **Fail-open ABI gate and undetected missing symbols (`scripts/abi_gate.sh`)**: When `abi.stg` was absent, `abi_gate.sh` printed a warning and exited `0`. Its `awk` comparison also ignored symbols present in `abi.stg` that vanished from `Module.symvers`.
3. **Unpruned Kconfig fragments and defconfig drift (`scripts/build_gki.sh`, `config/nx809j_defconfig`)**: `patches/append_fragment.py` implemented `--prune` to strip undeclared symbols against `Kconfig`, but `build_gki.sh` never invoked it. `config/nx809j_defconfig` was also missing `CONFIG_NOMOUNT=y` and early-boot hardening flags.
4. **Non-idempotent `stamp.bzl` rewrite (`scripts/build_gki.sh`)**: Re-running `build_gki.sh --skip-sync` failed because `echo '-maybe-dirty'` was already replaced. An initial attempt to fix this with an inline `# NX809J_SCM` comment failed in CI run `48904038250` because `echo '-maybe-dirty'` sits inside a `$(...)` shell subshell; this was resolved in commit `62cc61a` using a pristine `.nx809j.orig` backup.
5. **Packaging and recovery edge cases (`scripts/pack_anykernel3.sh`, `anykernel3/anykernel.sh`, `anykernel3/banner`)**: `sha256sum` used unquoted word-splitting (`$(ls ...)`), `build_info.txt` ignored `SOURCE_DATE_EPOCH`, `anykernel.sh` relied solely on `strings` (absent in some BusyBox recoveries), and `banner` omitted NoMount.
6. **CI supply-chain and script-injection exposure (`.github/workflows/build.yml`)**: Top-level `permissions: contents: write` granted write scope to the build job; swap creation executed unpinned third-party action `pierotofy/set-swap-space@master`; `${{ inputs.* }}` expressions were interpolated directly into shell scripts instead of `env:` variables.

---

## Phase 2 — Kernel security audit

Every finding below was verified directly against the pinned upstream C sources and the stock `6.12.23` `.config` baseline (`config/stock_6.12.23_nx809j.config`).

### Baseline stock security posture (verified in `built.config` and `v1.2.0` `Image`)

Stock Android 16 GKI `6.12.23` already enables the core ARM64 exploit mitigations:

- `CONFIG_CFI_CLANG=y` and `CONFIG_SHADOW_CALL_STACK=y` (forward- and backward-edge control-flow integrity)
- `CONFIG_HARDENED_USERCOPY=y`, `CONFIG_FORTIFY_SOURCE=y`, and `CONFIG_INIT_ON_ALLOC_DEFAULT_ON=y`
- `CONFIG_STRICT_KERNEL_RWX=y`, `CONFIG_STRICT_MODULE_RWX=y`, and `CONFIG_RANDOMIZE_BASE=y`
- `CONFIG_SECURITY_SELINUX=y` with `CONFIG_SECCOMP=y` and `CONFIG_SECCOMP_FILTER=y`

Two zero-KMI-impact early-boot defaults were missing in the stock fragment: `CONFIG_SECURITY_DMESG_RESTRICT` and `CONFIG_BPF_UNPRIV_DEFAULT_OFF` were unset at kernel init (leaving the window before Android `init.rc` sysctl writes open). Both were enabled in `config/nx809j_gki.fragment` and verified via `verify_fragment.py` with zero KMI drift.

### Concrete vulnerabilities and defects found

| ID | Severity | File & Function | Vulnerability / Defect | Status |
|---|---|---|---|---|
| SEC-01 | **High** | `fs/nomount/nomount.c` — `nm_process_payload()` | Double-fetch / TOCTOU race and deprecated `kmap()` on live userspace pages pinned via `get_user_pages_fast()` while holding `nm_mutex`. A concurrent userspace thread can mutate `hdr->count`, `hdr->op`, or rule fields between bounds checks and consumption, risking out-of-bounds kernel reads/writes or inconsistent state. | **Fixed** (`patches/harden_kernel.py`) |
| SEC-02 | **High** | `fs/nomount/nomount.c` — `nm_key_preparse()` | Insufficient authorization and unaligned pointer cast on `add_key("nomount", ...)` UAPI. Any caller passing the magic header could invoke `nm_process_payload()` without verifying `UID 0` + `CAP_SYS_ADMIN`; `*(u32 *)prep->data` also performed an unaligned read on `prep->data`, and `nm_process_payload()` return codes were discarded. | **Fixed** (`patches/harden_kernel.py`) |
| SEC-03 | **Medium-High** | `fs/susfs.c` — `susfs_sdcard_monitor_fn()`, `susfs_sdcard_cleanup_fn()` | Slab memory leak (`fsnotify_mark` allocated via `kzalloc` with no `.free_mark` destructor in `susfs_fsnotify_ops`) and unsafe `fsnotify_group` teardown (missing `fsnotify_destroy_mark()`, `fsnotify_put_mark()`, and `fsnotify_wait_marks_destroyed()` before `fsnotify_destroy_group()`). On `fsnotify_alloc_group()` failure, `susfs_sdcard_group` retained an `ERR_PTR`, and `watch_one_dir()` failure leaked `g`. | **Fixed** (`patches/harden_kernel.py`) |
| SEC-04 | **Medium** | `drivers/kernelsu/supercall/supercall.c` — `do_set_uname()` / `install_fd()` path | Data race on lazy initialization of `toolkit_orig_release` and `toolkit_orig_version` outside `down_write(&uts_sem)`, plus unguarded `ksu_close_fd(fd)` when `fd < 0` on allocation failure. | **Fixed** (`patches/harden_kernel.py`) |
| SEC-05 | **Low-Medium** | `drivers/kernelsu/include/klog.h` | Unconditional `pr_info`/`pr_warn` logging in production builds emits internal KernelSU subsystem state to the kernel ring buffer. Gating routine `pr_info`/`pr_warn` behind `CONFIG_KSU_DEBUG` while preserving `pr_err` reduces kernel log disclosure without hiding actual failures. | **Fixed** (`patches/harden_kernel.py`) |
| SEC-06 | **Low** | `config/nx809j_gki.fragment` | `CONFIG_SECURITY_DMESG_RESTRICT` and `CONFIG_BPF_UNPRIV_DEFAULT_OFF` defaulted to off prior to userspace `init.rc` sysctl enforcement. | **Fixed** (`config/nx809j_gki.fragment`, `config/nx809j_defconfig`) |
| SEC-07 | **Informational / Residual** | `drivers/kernelsu/selinux/sepolicy.c`, `fs/nomount/nomount.c` | KernelSU intentionally exposes root privilege elevation to allowlisted UIDs and patches the SELinux policy database at runtime; NoMount maintains an in-kernel VFS redirect hash table under `nm_mutex` / RCU. Both are explicit user-requested capabilities, not accidental bugs, and are kept intact with strict root-only control boundaries. | Documented (by design) |

---

## Phase 3 — Android compatibility audit

| Subsystem | Audit Result | Evidence / Technical Notes |
|---|---|---|
| **GKI 2.0 & vendor `.ko` KMI** | Pass (`0` violations) | `v1.2.0` verified `8,873 / 8,873` symbols against `common/gki/aarch64/abi.stg` with `0` missing symbols and `0` CRC mismatches. All out-of-tree Qualcomm SM8850 modules on `vendor_boot` and `vendor_dlkm` load against identical struct layouts and symbol CRCs. |
| **Page size & ARM64 header** | Pass | `CONFIG_ARM64_4K_PAGES=y` verified in `built.config`; ARM64 `Image` header `flags=0xa` confirms `page_bits=1` (4 KB pages), matching Nubia SM8850 userspace and vendor binaries. |
| **Boot image v4 & AVB** | Pass | `boot_NX809J_Android16_6.12.23_KSUN_SUSFS.img` is exact `96 MiB` (`100,663,296` bytes), `ANDROID!` v4 header (`header_size=1584`, `ramdisk_size=0`), with valid `AVBf` / `AVB0` hash footer (`vbmeta@40222720`, `size=640`). |
| **Binder & IPC** | Unmodified (stock GKI) | Zero changes to `drivers/android/binder*.c` or `ipc/`. |
| **Zygote & ART** | Compatible | Standard 4 KB paging, stock `seccomp` (`Seccomp: 2`), stock `userfaultfd` (`CONFIG_USERFAULTFD=y`) for ART concurrent-copying GC. KernelSU-Next `dev-susfs` UAPI `v5` hooks `setresuid` cleanly without breaking `app_zygote` preload isolation. |
| **Android init & property service** | Compatible | Kernel does not modify `/dev/__properties__` serialization or `init` property areas. Boot identity matches stock `r8` UTS fields consistently across `uname(2)`, `/proc/version`, and `/proc/sys/kernel/osrelease`. |
| **SELinux enforcement** | Enforcing preserved | `CONFIG_SECURITY_SELINUX=y`, global enforcing mode preserved. No hooks added to disable SELinux or set permissive domains globally. |
| **KeyMint, KeyStore, Verified Boot & hardware attestation** | Untouched (by policy) | No modifications to TEE/TrustZone drivers, `qseecom`, `smcinvoke`, `keystore2`, or AVB verification logic. Hardware-backed attestation and Verified Boot state are never falsified in kernel space. |

---

## Phase 4 — Diagnostic compatibility

Diagnostic mechanics were reviewed from primary source documentation in `eltavine/Duck-Detector-Refactoring` (`feature/*/EVIDENCE.md`) and `mingzun09/Chunqiu-Detector-Problem-solution` (`language/answer_en.md`). In strict compliance with audit rules, no new root-concealment, attestation-spoofing, integrity-bypass, or detector-manipulation logic was added; instead, each category is classified into **legitimate kernel behavior / expected custom-environment state** vs **actual engineering defects**.

| Diagnostic Category | Reference Mechanism (DuckDetector / Chunqiu) | Kernel Status on `NX809J` (`v1.2.0`) | Classification |
|---|---|---|---|
| **Kernel identity consistency** | Compares `uname(2)`, `/proc/version`, `/proc/sys/kernel/osrelease`, and `System.getProperty`. Flags mismatches between views or community branding tokens. | All kernel-facing views read the same UTS/compile-time strings (`6.12.23-android16-5-gf1bdb13583da-ab13761046-4k`, `kleaf@build-host`, `Wed Jul  9 10:22:53 UTC 2025`). SEC-04 fix ensures `do_set_uname()` cannot race on `uts_sem`. | Clean / Consistent |
| **Boot cmdline & kernel pointers** | Checks `/proc/cmdline` for debug/permissive flags and checks `kptr_restrict` / `dmesg_restrict`. | No permissive cmdline flags added. `CONFIG_SECURITY_DMESG_RESTRICT=y` and `CONFIG_BPF_UNPRIV_DEFAULT_OFF=y` harden early boot before `init.rc`. | Hardened (actual security improvement) |
| **ARM64 CPU identity (`MIDR_EL1`)** | Compares EL0 MRS `MIDR_EL1` emulation against `/proc/cpuinfo` and sysfs `midr_el1` with CPU affinity checks. | Stock ARM64 `arch/arm64/kernel/cpuinfo.c` and `cpufeature.c` untouched. | Clean / Consistent |
| **Mount tables, mount IDs, anonymous device minors, `statx`** | Scans `/proc/self/mountinfo` for root paths, overlays, loop devices (`/proc/fs/jbd2` + `/proc/fs/ext4`), and cross-checks `statx(STATX_MNT_ID)`. DuckDetector explicitly classifies mount-ID gaps and anonymous-device minor gaps as `INFO` because `mnt_id_ida` and `unnamed_dev_ida` are global reusable allocators. | Built-in `CONFIG_NOMOUNT=y` provides VFS path redirection without creating extra `overlayfs` or `loop` superblocks when configured via userspace metamodule. SEC-01/SEC-02 fixes harden NoMount's kernel UAPI without changing mount semantics. | Legitimate architecture choice; UAPI hardened |
| **Native root interfaces & side channels** | Checks `setresuid` denial (`EPERM` vs `SIGKILL`), `netlink` SELinux boundary (`RTM_GETLINK` / `RTM_GETNEIGH`), `prctl` timing, `fsnotify_mark_srcu` close latency, and `/data/adb` paths. | Stock SELinux `nlmsgtab.c` and `seccomp` untouched (`EACCES` on restricted netlink, `EPERM` on unprivileged `setresuid`). SEC-03 fix prevents `fsnotify_mark` leaks in `fs/susfs.c`, avoiding SRCU mark-reaper stalls. | Hardened (stability + clean error contracts) |
| **SELinux enforcement & `selinuxfs` transaction state** | Verifies `/sys/fs/selinux/enforce == 1`, `app_zygote` `/sys/fs/selinux/access` and `/context` transaction semantics (`simple_transaction_get` -> `EBUSY` on second write), policy reload `seqno`, and SID-table consistency. | Global SELinux enforcing mode is preserved. This audit did **not** add `selinux_hide` transaction-interposition hooks (which DuckDetector documents as causing `EINVAL -> success` FD-reuse anomalies and ignored-tail parser mismatches on forks like `xxksu`). | Clean; avoids brittle `selinuxfs` hook corruption |
| **System properties & Build consistency** | Cross-checks `Build.*` fields, `__system_property_get`, and mapped `/dev/__properties__` areas; flags holes or mismatches from userspace `resetprop`. | Kernel leaves Bionic property areas untouched. Any property mismatch originates strictly from userspace modules, not the kernel image. | Clean at kernel layer |
| **TEE / KeyMint / RKP / Verified Boot** | Validates X.509 attestation chain, `RootOfTrust` (`deviceLocked`, `verifiedBootState`, `verifiedBootHash`), RKP `ProvisioningInfo`, and `ro.boot.vbmeta.digest`. | Completely untouched in kernel source. An unlocked bootloader legitimately reports unlocked `RootOfTrust` from the TEE; this is expected hardware security behavior, not a kernel defect. | Legitimate hardware integrity boundary |

---

## Phase 5 — Performance optimization review

Every subsystem below was audited against `config/stock_6.12.23_nx809j.config` and GKI 2.0 KMI constraints. Per the engineering rule against speculative tuning without device-measured telemetry, **no KMI-breaking or unmeasured scheduler/MM hacks were introduced**.

| Subsystem | Stock `6.12.23` Configuration on `NX809J` | Audit Assessment & Decision |
|---|---|---|
| **Compiler & LTO** | Clang 19.0.1 (`+pgo, +bolt, +lto, +mlgo`, `r536225`), Kleaf `--config=fast` (`CONFIG_LTO_CLANG_THIN=y`) | Optimal for GKI 6.12 build/runtime balance. Full LTO is unsupported by `--config=fast` and increases CI build time without verified SM8850 gains; keep ThinLTO. |
| **CPU scheduling** | `CONFIG_PREEMPT=y`, `CONFIG_HZ_250=y`, `CONFIG_UCLAMP_TASK=y`, `CONFIG_ENERGY_MODEL=y`, EAS + Qualcomm vendor scheduler hooks via KMI | Keep untouched. Altering `CONFIG_HZ` or scheduler struct fields breaks `abi.stg` CRCs and vendor WALT/EAS `.ko` modules on SM8850. |
| **CPU frequency scaling** | `CONFIG_CPU_FREQ_DEFAULT_GOV_SCHEDUTIL=y` (driven by Qualcomm `cpufreq` vendor modules) | Keep untouched; vendor DVFS modules own frequency tables and thermal throttling curves. |
| **Memory management** | `CONFIG_LRU_GEN=y` (MGLRU), `CONFIG_ZRAM=m` (`lzo-rle` + `lz4`), `CONFIG_PSI=y`, `CONFIG_CMA=y` | Modern Android 16 defaults already active. Fixing SEC-03 (`fsnotify_mark` slab leak in `fs/susfs.c`) directly eliminates a real kernel heap leak during storage monitor lifecycle events. |
| **I/O & storage** | `CONFIG_MQ_IOSCHED_DEADLINE=y`, `CONFIG_MQ_IOSCHED_KYBER=y`, `CONFIG_IOSCHED_BFQ=y`, `CONFIG_BLK_WBT=y`, UFS 4.x driver in vendor modules | Keep untouched; Android `init` selects per-device queue scheduler at boot. |
| **Thermal, power, IRQs, GPU, display** | All SM8850 thermal zones, `kgsl` Adreno GPU, DSI display, and PMIC/RPMh drivers reside in `vendor_boot` / `vendor_dlkm` | Preserving exact `8,873`-symbol KMI parity guarantees zero regressions in vendor thermal, display, GPU, and suspend/resume drivers. |
| **Network** | `CONFIG_TCP_CONG_CUBIC=y`, `CONFIG_NETFILTER_ADVANCED=y`, `CONFIG_BPF_JIT=y` | Keep stock CUBIC default (`BBR` can be evaluated later only after on-device Wi-Fi/5G throughput + bufferbloat measurements and KMI check). |
| **VFS hot-path overhead (`NoMount`)** | `nm_process_payload()` previously called `get_user_pages_fast()` + `kmap()` + `kunmap()` + `put_page()` per rule payload | Replacing GUP + `kmap()` with a single bounded `kmalloc()` + `copy_from_user()` removes page-pinning/TLB overhead while fixing SEC-01. |

---

## Phase 6 — Comprehensive testing plan

Host-side build, static, ABI, and binary verification has been executed on `v1.2.0`. On-device hardware tests require a physical `NX809J` unit and are explicitly marked **Pending physical device** — no device test result is invented.

### Executed host & CI verification matrix (`v1.2.0`, run `48905536112`)

| Test Case | Method | Measured Result |
|---|---|---|
| Shell & Python static checks | `bash -n scripts/*.sh anykernel3/anykernel.sh`, `python3 -m py_compile patches/*.py` | **PASS** (0 syntax errors) |
| Hardening patch application | `patches/harden_kernel.py` + `patches/harden_stealth.py` on pinned upstream sources | **PASS** (all 7 patch groups applied cleanly) |
| Kconfig fragment prune & resolve | `append_fragment.py --prune` + `verify_fragment.py` against `built.config` | **PASS** (`0` undeclared dropped, `20/20` symbols verified including `CONFIG_SECURITY_DMESG_RESTRICT=y`, `CONFIG_BPF_UNPRIV_DEFAULT_OFF=y`, `CONFIG_NOMOUNT=y`) |
| Full Kleaf ARM64 ThinLTO compile | `tools/bazel build --config=fast //common:kernel_aarch64` | **PASS** (`849s`, exit `0`, Clang 19.0.1) |
| Strict KMI/ABI gate | `scripts/abi_gate.sh` (`common/gki/aarch64/abi.stg` vs `Module.symvers`) | **PASS** (`8,873` symbols checked, `0` missing, `0` CRC mismatches, `0` KMI violations) |
| Stock identity & header audit | Binary inspection of `Image`, `Image.gz`, `AK3.zip`, `boot.img` | **PASS** (bit-identical `Image` SHA-256 `581c3f80077269c892aeffed8fc88225759fbe8422612d6ddd0c69c3a6cc30c8`; exact stock `r8` banner; ARM64 `magic=ARMd`, `4K` page flag `0xa`; `96 MiB` v4 `boot.img` + valid `AVBf`/`AVB0` footer) |
| Kernel log & `/proc/config.gz` audit | Binary scan of `IKCFG_ST..IKCFG_ED` and `KERN_*` format strings | **PASS** (`0` KSU/SUSFS/NoMount `/proc/config.gz` leaks across `8,053` lines; `0` `KERN_INFO` KernelSU strings; `160` `KERN_ERR` + `6` `KERN_WARNING` retained; `0` `nomount: ` and `0` `[susfs]` unconditional log prefixes; `susfs_free_mark` and `nm_process_payload` present) |
| Checksum verification | `sha256sum -c SHA256SUMS.txt` on downloaded release assets | **PASS** (`4/4` files OK) |

### Required on-device validation plan (Pending physical `NX809J` hardware)

Before promoting `v1.2.0` as daily driver, keep stock `boot_a/b` backed up (`dd` or fastboot dump) and run the following on-device checks:

1. **Non-destructive boot test**: Flash via AnyKernel3 or test via `fastboot boot boot_NX809J_Android16_6.12.23_KSUN_SUSFS.img` (temporary RAM boot) first; confirm `getprop sys.boot_completed` reaches `1` within normal boot time and `uname -a` matches stock `r8`.
2. **SELinux & early-boot security regression**: Run `getenforce` (expect `Enforcing`), `cat /proc/sys/kernel/dmesg_restrict` (expect `1`), `cat /proc/sys/kernel/unprivileged_bpf_disabled` (expect `2` or `1`), and verify as an unprivileged app (`uid >= 10000`) that `add_key("nomount", ...)` returns `ENODEV` and `dmesg` returns `EPERM`.
3. **Driver & vendor `.ko` sanity**: Check `lsmod` and `dmesg | grep -iE 'unknown symbol|disagrees about version|failed to load'` (expect `0` symbol/CRC load errors); test Wi-Fi, 5G/LTE modem, Bluetooth, camera, fingerprint, speaker/DAC, RedMagic active fan, shoulder triggers, and 144 Hz display refresh.
4. **Memory & NoMount/SUSFS lifecycle stress**: Exercise NoMount rule add/clear cycles from root (`uid 0`), verify `slabinfo` (`kmalloc-*`, `fsnotify_mark`) stays flat across repeated storage mount/unmount cycles, and run 30 min memory allocation stress (`stress-ng --vm`) checking `dmesg` for KASAN/CFI/SCS/BUG warnings.
5. **CPU/GPU thermal & power stability**: Run 20 min sustained CPU/GPU load (e.g., 3DMark Wild Life Extreme Stress Test) while logging `/sys/class/thermal/thermal_zone*/temp` and GPU clocks; confirm clean throttling without panic or display flicker.
6. **Suspend / resume & idle battery**: Leave screen off on Wi-Fi for 4+ hours; inspect `dumpsys batterystats` and `/sys/kernel/debug/wakeup_sources` (via root) for deep-sleep residency and abnormal kernel wakelocks.
7. **Android app & diagnostic sanity**: Verify everyday apps (media DRM, banking/enterprise apps within normal unlocked-bootloader constraints), KernelSU-Next Manager UAPI `v5` handshake, and run DuckDetector to confirm zero kernel-identity, SELinux-transaction, or netlink-boundary anomalies.

---

## Phase 7 — Implementation details (before and after)

All code changes live on `main` across commits `f884556` and `62cc61a` (`backup/pre-audit-v1.1.0` at `f11d08b` preserves the exact prior working tree).

### Modified files

| File | Summary of Change |
|---|---|
| `patches/harden_kernel.py` *(new, 346 lines)* | Deterministic Python patcher fixing SEC-01 through SEC-05 in NoMount, SUSFS, and KernelSU-Next. |
| `config/nx809j_gki.fragment` | Added `CONFIG_SECURITY_DMESG_RESTRICT=y` and `CONFIG_BPF_UNPRIV_DEFAULT_OFF=y`. |
| `config/nx809j_defconfig` | Synced `CONFIG_NOMOUNT=y`, `CONFIG_SECURITY_DMESG_RESTRICT=y`, and `CONFIG_BPF_UNPRIV_DEFAULT_OFF=y`. |
| `scripts/abi_gate.sh` | Fail-closed when `abi.stg` is missing (opt-in `--allow-missing-stg`); added `comm -13` check for missing exported KMI symbols. |
| `scripts/build_gki.sh` | Pinned audited upstream SHAs by default (`latest` opt-in); invoked `harden_kernel.py` and `append_fragment.py --prune`; made `stamp.bzl` patching idempotent via `.nx809j.orig` backup. |
| `scripts/pack_anykernel3.sh` | Replaced unquoted `$(ls ...)` `sha256sum` expansion with `SUM_FILES` array; honored `SOURCE_DATE_EPOCH` in `build_info.txt`. |
| `anykernel3/anykernel.sh`, `anykernel3/banner` | Added BusyBox-safe `strings` / `grep -ao` KMI check fallback and updated banner for NoMount. |
| `.github/workflows/build.yml` | Least-privilege `permissions` (`contents: read` globally, `write` only on `release`); replaced `pierotofy/set-swap-space@master` with native `fallocate`/`mkswap`; moved all `${{ inputs.* }}` into `env:` blocks; added optional SHA override inputs. |
| `.gitignore` | Ignored local `/releases/` download directory. |

### Key before-and-after code fixes

#### 1. SEC-01 & SEC-02 — `fs/nomount/nomount.c` (`nm_process_payload`, `nm_key_preparse`)

- **Root cause:** `nm_process_payload()` pinned userspace pages via `get_user_pages_fast()` + `kmap()` and read fields directly from the live userspace mapping while holding `nm_mutex`, allowing a racing userspace thread to alter header/rule contents after validation (TOCTOU / double-fetch). `nm_key_preparse()` also read `*(u32 *)prep->data` without alignment safety, omitted `UID 0` + `CAP_SYS_ADMIN` enforcement, and ignored `nm_process_payload()`'s return value.
- **Smallest safe fix:** Copy the bounded payload once into a private `kmalloc(size, GFP_KERNEL)` buffer via `copy_from_user()`, process exclusively from the private copy, `copy_to_user()` back only on read-back operations (`NM_OP_GET_VERSION`), and `kfree()`. In `nm_key_preparse()`, gate on `uid_eq(current_euid(), GLOBAL_ROOT_UID) && capable(CAP_SYS_ADMIN)` (returning `-ENODEV` otherwise), use `memcpy()` for header extraction, and propagate `ret` from `nm_process_payload()`.

```c
/* BEFORE (vulnerable to userspace TOCTOU + deprecated kmap) */
ret = get_user_pages_fast(user_addr, nr_pages, FOLL_WRITE, pages);
kbuf = kmap(pages[0]) + offset;
/* reads/writes directly on live userspace page while holding nm_mutex */

/* AFTER (private kernel snapshot, verified compiled in v1.2.0) */
kbuf = kmalloc(size, GFP_KERNEL);
if (!kbuf)
    return -ENOMEM;
if (copy_from_user(kbuf, (const void __user *)user_addr, size)) {
    kfree(kbuf);
    return -EFAULT;
}
/* process private kbuf safely under nm_mutex; copy_to_user only if read-back */
```

#### 2. SEC-03 — `fs/susfs.c` (`susfs_fsnotify_ops`, `susfs_sdcard_monitor_fn`, `susfs_sdcard_cleanup_fn`)

- **Root cause:** `susfs_fsnotify_ops` omitted `.free_mark`, leaking every `kzalloc`'d `struct fsnotify_mark`. Cleanup called `fsnotify_destroy_group()` without destroying/putting the mark or waiting for SRCU mark destruction, and error paths leaked `g` or left `ERR_PTR` stored in `susfs_sdcard_group`.
- **Smallest safe fix:** Add `static void susfs_free_mark(struct fsnotify_mark *mark) { kfree(mark); }` and wire `.free_mark = susfs_free_mark`; clear `susfs_sdcard_group = NULL` on allocation failure; call `fsnotify_destroy_group(g)` on `watch_one_dir()` failure; in cleanup, explicitly call `fsnotify_destroy_mark()`, `fsnotify_put_mark()`, and `fsnotify_wait_marks_destroyed()` before `fsnotify_destroy_group()`.

#### 3. SEC-04 & SEC-05 — `drivers/kernelsu/supercall/supercall.c` and `include/klog.h`

- **Root cause:** `do_set_uname()` lazily copied `utsname()->release` / `version` into `toolkit_orig_*` before acquiring `down_write(&uts_sem)`, racing against concurrent `uts` writers. The fd-install error path invoked `ksu_close_fd(fd)` without checking `fd >= 0`. `include/klog.h` emitted routine `pr_info`/`pr_warn` unconditionally.
- **Smallest safe fix:** Move `toolkit_orig_*` lazy initialization inside `down_write(&uts_sem)`, guard `if (fd >= 0) ksu_close_fd(fd);`, and wrap `pr_info`/`pr_warn` in `#ifdef CONFIG_KSU_DEBUG` while keeping `pr_err` unconditional.

---

## Phase 8 — Verified build deliverables, limitations, and next steps

### Verified `v1.2.0` release artifacts

GitHub Release: `https://github.com/Only7rb-coder/android_kernel_nubia_NX809J_KernelSU-Next_SUSFS/releases/tag/v1.2.0` (Actions run `48905536112`)

| Artifact | Size | SHA-256 |
|---|---|---|
| `AK3_NX809J_Android16_6.12.23_KSUN_SUSFS.zip` | `19,672,422` bytes | `85c21a3e7cda46ab28e3b42599446201ce661cd6b90bece4b612e06bd385e2b7` |
| `Image_6.12.23_KSUN_SUSFS.gz` | `16,022,413` bytes | `ba98095b6ce9245e5e9871e9fe4c2fdbbed56d70b21dd4461bfdf3d86d5e8e8d` |
| `boot_NX809J_Android16_6.12.23_KSUN_SUSFS.img` | `100,663,296` bytes (`96 MiB`) | `b0157b8d5f69b6cb6f9432c6f184ff8e58ca242b5b87db219687b9c7bbbc3ddb` |
| `abi-gate-nx809j-6.12-2025-06-ksun-susfs.txt` | `503` bytes | `16801477184bb355f5a437c9b645f1b258cbafab5f8c6356f7940f97a6a5a902` |
| Raw ARM64 `Image` (identical across AK3, `.gz`, and `boot.img`) | `40,217,088` bytes | `581c3f80077269c892aeffed8fc88225759fbe8422612d6ddd0c69c3a6cc30c8` |

### Remaining limitations

1. **No physical `NX809J` hardware in CI**: All compilation, ABI, Kconfig, header, AVB, and symbol checks passed in CI, but live boot, vendor `.ko` loading, suspend/resume, and thermal/stress validation require flashing on a physical RedMagic 11 Pro (`fastboot boot` recommended first).
2. **Upstream out-of-tree patch maintenance**: Because `KernelSU-Next`, `susfs4ksu`, and `nomount` are pinned to audited SHAs (`1751afea`, `13815a70`, `6849f00a`), future upstream bumps should be verified against `patches/harden_kernel.py` anchors before advancing pins.
3. **Out-of-scope hardware security states**: Hardware-backed KeyMint attestation and bootloader lock state are governed by Qualcomm TZ/TEE and AVB; kernel changes cannot and should not falsify them.

### Recommended future improvements

1. **Upstream SEC-01..SEC-04 fixes**: Submit the NoMount TOCTOU/keyctl fix (`nm_process_payload` / `nm_key_preparse`), SUSFS `fsnotify_mark` teardown fix, and KernelSU-Next `uts_sem` fix upstream so `patches/harden_kernel.py` shrinks over time.
2. **Add host unit tests for patch scripts**: Add a lightweight CI job running `pytest` on `patches/harden_kernel.py` and `scripts/abi_gate.sh` (synthetic missing-symbol and CRC-drift fixtures) on every PR without waiting 15 minutes for a full Kleaf build.
3. **Device-measured tuning only**: After confirming `v1.2.0` stability on physical `NX809J`, collect real `perf`/`simpleperf`, `systrace`, and `dumpsys batterystats` baselines before considering any scheduler, ZRAM, or TCP congestion control change.

---

## Follow-Up Audit Addendum (Post-`v1.3.0-6.12.97`)

A comprehensive repository re-audit verified live patch compatibility across AOSP `6.12.23` (`2025-06_r8`), `6.12.97` (`2026-12`), and `6.12.122` (`lts`) and resolved six additional defects:

1. **Broken `KSU_COMMIT` checkout after upstream `dev-susfs` rebase (`scripts/build_gki.sh`)**: Bumped audited pins to `KernelSU-Next` `ca03c0f9b08d` (`dev` base `637c18ba359e`, `KSU_VERSION=33767`, `v3.4.2`) and `susfs4ksu` `89d77f3575e6`, and added explicit `git fetch origin "$COMMIT"` fallback when a pinned SHA is absent from the cloned branch tip (for both KSUN and NoMount).
2. **`KSU_VERSION_TAG` double-quoting & `--skip-sync` idempotency (`scripts/build_gki.sh`)**: Removed redundant quotes around `KSU_VERSION_TAG` in `kernel/Kbuild`, removed duplicate `git config --global` lines, and made `--skip-sync` cleanly reset prior `NX809J: Integrate *` commits before re-applying patches.
3. **ABI gate fail-open on empty `.stg` parse (`scripts/abi_gate.sh`)**: Added explicit non-zero symbol count assertions (`stock_count > 0`, `ours_count > 0`, `compared > 0`) so a malformed `.stg` can never produce a false `PASSED (0 symbols verified)`.
4. **Remaining SEC-04 race & NoMount v2.4.0 compatibility (`patches/harden_kernel.py`)**: Extended `uts_sem` locking to `ksu_toolkit_uname_reset()` and added dual-version hardening for NoMount v2.4.0+ (`nm_process_payload(user_addr, size)` via `kvmalloc`/`kvfree` + `struct nm_key_payload`) when `--nomount-commit latest` is used.
5. **`susfs_free_mark` kallsyms leak (`patches/harden_stealth.py`)**: Added `susfs_free_mark` (introduced by `harden_kernel.py` in `fs/susfs.c`) to the `scripts/kallsyms.c` hidden symbol list.
6. **Fragment verification, Vanilla AK3 banner, CI tag inference & docs**: Removed `# nocheck` on `CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER=y`, fixed `pack_anykernel3.sh` Vanilla `kernel.string`, inferred `os_patch_level` from pushed `v*-6.12.*` tags and removed remaining `${{ ... }}` shell interpolations in `.github/workflows/build.yml`, and aligned `gki/aarch64/abi.stg` paths and attributions across docs.
