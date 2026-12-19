# Kernel Patches & Compatibility Helpers

All kernel-side SUSFS patches are pulled dynamically at build time from [`simonpunk/susfs4ksu`](https://gitlab.com/simonpunk/susfs4ksu) (`gki-android16-6.12` branch) and KernelSU-Next inline-hook integration from [`pershoot/KernelSU-Next`](https://github.com/pershoot/KernelSU-Next) (`dev-susfs`, tracking upstream [`KernelSU-Next/KernelSU-Next`](https://github.com/KernelSU-Next/KernelSU-Next) `dev`).

Because AOSP `android16-6.12` spans sublevels from `6.12.23` (`2025-06`, stock NX809J baseline) through `6.12.97+` / `lts`, upstream `50_add_susfs_in_gki-android16-6.12.patch` drifts against older or newer sublevel context. The scripts in this directory adapt and validate the patch cleanly without maintaining stale monolithic diffs:

| File | Purpose |
| :--- | :--- |
| `apply_susfs_compat.py` | Adapts `50_add_susfs_in_gki-android16-6.12.patch` for both pre-refactor (`6.12.23`–`6.12.81`) and post-refactor (`6.12.92+` / `lts`) `fs/exec.c` and `fs/proc/task_mmu.c` (`show_smaps_rollup` / `vma_pages` vs `vma_data_pages`), then applies with `patch --batch --forward -p1`. |
| `susfs_restore_context.py` | Idempotently restores `#include <trace/hooks/*.h>` hunk-1 context lines dropped by AOSP on specific sublevels (context-only; zero runtime impact). |
| `susfs_guard_priority_helpers.py` | Marks `susfs_switch_to_ksu_domain()` / `susfs_restore_creds()` as `__maybe_unused` so Clang `-Werror` (`-Wunused-function`) never fails if `CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER` is toggled. |
| `susfs_fdinfo_fanotify_arity.py` | Widens `fanotify_fdinfo()` to 3 arguments whenever SUSFS widens `show_fdinfo()`. |
| `fix_selinux_hide.py` | Fixes Clang 19 `-Wpointer-bool-conversion` (`if (fn)` -> `if (fn != NULL)`) and removes incompatible `static` qualifiers in `selinux_hide.c` on 6.12. |
| `harden_kernel.py` | Applies verified source-audit security, memory-safety, and concurrency fixes: eliminates userspace TOCTOU in NoMount `nm_process_payload()` (v2.3.1 & v2.4.0+), hardens `nm_key_preparse()` to root-only `-ENODEV`, fixes SUSFS `fsnotify_mark` slab leak & teardown, closes KernelSU-Next `uts_sem` races & negative-fd close bug, and gates routine KernelSU `pr_info`/`pr_warn` behind `CONFIG_KSU_DEBUG`. |
| `harden_stealth.py` | Silences NoMount boot/debug `printk` macros, defaults SUSFS `susfs_is_log_enabled` to `FALSE` (runtime toggle preserved), and extends `scripts/kallsyms.c` hiding to strip NoMount symbols and `susfs_free_mark` (including ThinLTO `.llvm.*` variants). |
| `append_fragment.py` | Deduplicates and merges Kconfig fragments into `common/nx809j_defconfig.fragment`, verifying that every requested symbol exists in tree Kconfig. |
| `verify_fragment.py` | Post-build check asserting that every non-`nocheck` `CONFIG_*` entry in the fragment actually landed in the resolved Kleaf `.config`. |

All compatibility scripts originate from or follow the proven [WildKernels/GKI_KernelSU_SUSFS](https://github.com/WildKernels/GKI_KernelSU_SUSFS) GKI 2.0 engineering pipeline.
