#!/usr/bin/env python3
"""Fix -Wpointer-bool-conversion and static visibility in KernelSU selinux_hide.c on 6.6+/6.12.

Clang 19 under GKI CONFIG_WERROR=y rejects bare `if (fn_ptr)` / extern function
pointer checks in selinux_hide.c and requires non-static linkage for helpers
referenced externally by SUSFS-patched SELinux hooks. Idempotent.

Usage: fix_selinux_hide.py <kernel_workspace_dir>
"""

import os
import sys
from pathlib import Path


def patch_file(path: Path) -> bool:
    src = path.read_text(encoding="utf-8")
    orig = src

    if "extern void security_dump_masked_av_fn" in src:
        src = src.replace("if (security_dump_masked_av_fn)", "if (&security_dump_masked_av_fn != NULL)")
        src = src.replace("if (security_dump_masked_av_fn != NULL)", "if (&security_dump_masked_av_fn != NULL)")
        src = src.replace("if (context_struct_compute_av_fn)", "if (&context_struct_compute_av_fn != NULL)")
        src = src.replace("if (context_struct_compute_av_fn != NULL)", "if (&context_struct_compute_av_fn != NULL)")
    else:
        src = src.replace("if (security_dump_masked_av_fn)", "if (security_dump_masked_av_fn != NULL)")
        src = src.replace("if (context_struct_compute_av_fn)", "if (context_struct_compute_av_fn != NULL)")

    replacements = [
        ("\nstatic int security_context_to_sid_with_policy", "\nint security_context_to_sid_with_policy"),
        ("\nstatic int security_sid_to_context_with_policy", "\nint security_sid_to_context_with_policy"),
        ("\nstatic void security_compute_av_user_with_policy", "\nvoid security_compute_av_user_with_policy"),
        ("\nstatic void __nocfi security_compute_av_user_with_policy", "\nvoid __nocfi security_compute_av_user_with_policy"),
    ]
    for old, new in replacements:
        src = src.replace(old, new)

    if src != orig:
        path.write_text(src, encoding="utf-8")
        print(f"[+] Patched {path}")
        return True
    print(f"[*] {path} already clean")
    return False


def main() -> int:
    if len(sys.argv) != 2:
        sys.exit("usage: fix_selinux_hide.py <kernel_workspace_dir>")
    root = Path(sys.argv[1])
    found = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in {".git", "bazel-bin", "bazel-out", "out"}]
        if "selinux_hide.c" in filenames:
            found.append(Path(dirpath) / "selinux_hide.c")
    if not found:
        print(f"[-] No selinux_hide.c found under {root}")
        return 0
    for f in found:
        patch_file(f)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
