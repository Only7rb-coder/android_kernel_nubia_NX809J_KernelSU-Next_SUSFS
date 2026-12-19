#!/usr/bin/env python3
"""Stealth hardening for NX809J GKI 6.12 (KernelSU-Next + SUSFS + NoMount).

1. Silences NoMount kernel boot/debug printk macros so dmesg stays stock-clean.
2. Defaults SUSFS kernel log static key to FALSE (still toggleable at runtime
   via `ksu_susfs enable_log 1`).
3. Extends SUSFS's scripts/kallsyms.c symbol hiding pass to also strip all
   NoMount symbols (including ThinLTO .llvm.* / .cfi_jt variants).
"""

import os
import re
import sys


def silence_nomount_logs(common_dir: str) -> None:
    hdr = os.path.join(common_dir, "fs", "nomount", "nomount.h")
    if not os.path.isfile(hdr):
        print(f"[!] {hdr} not found; skipping NoMount log silencing")
        return

    src = open(hdr, "r", encoding="utf-8").read()
    orig = src
    for macro in ("nm_debug", "nm_info", "nm_warn", "nm_err"):
        src = re.sub(
            rf'^#define\s+{macro}\(fmt,\s*\.\.\.\)\s+printk\([^\n]*$',
            f'#define {macro}(fmt, ...) do {{ }} while (0)',
            src,
            flags=re.MULTILINE,
        )
    if src != orig:
        with open(hdr, "w", encoding="utf-8") as f:
            f.write(src)
        print("[+] Silenced NoMount printk macros in fs/nomount/nomount.h")
    else:
        print("[*] NoMount printk macros already silenced or pattern unchanged")


def default_susfs_log_quiet(common_dir: str) -> None:
    susfs_c = os.path.join(common_dir, "fs", "susfs.c")
    if not os.path.isfile(susfs_c):
        return
    src = open(susfs_c, "r", encoding="utf-8").read()
    target = "DEFINE_STATIC_KEY_TRUE(susfs_is_log_enabled);"
    repl = "DEFINE_STATIC_KEY_FALSE(susfs_is_log_enabled);"
    if target in src:
        src = src.replace(target, repl, 1)
        with open(susfs_c, "w", encoding="utf-8") as f:
            f.write(src)
        print("[+] Defaulted susfs_is_log_enabled static key to FALSE (runtime toggle preserved)")


def hide_nomount_kallsyms(common_dir: str) -> None:
    ksym_c = os.path.join(common_dir, "scripts", "kallsyms.c")
    nm_c = os.path.join(common_dir, "fs", "nomount", "nomount.c")
    if not os.path.isfile(ksym_c) or not os.path.isfile(nm_c):
        print("[!] scripts/kallsyms.c or fs/nomount/nomount.c missing; skipping kallsyms stealth")
        return

    src = open(ksym_c, "r", encoding="utf-8").read()
    if "nx809j_nomount_hide" in src:
        print("[*] NoMount kallsyms hiding already present")
        return

    # Extract exact identifier prefixes defined in fs/nomount/nomount.c so we
    # never collide with unrelated stock kernel symbols (even with ThinLTO .llvm.* suffixes).
    nm_src = open(nm_c, "r", encoding="utf-8").read()
    ident_set = set()
    for m in re.finditer(r'\b((?:nomount|nm)_[A-Za-z0-9_]+)\b', nm_src):
        name = m.group(1)
        # Skip ALL_CAPS macros/constants
        if name.isupper():
            continue
        ident_set.add(name)

    # Filter to symbols that actually appear as function or variable definitions
    def_names = set()
    for m in re.finditer(
        r'^(?:static\s+)?(?:__init\s+|__exit\s+|__always_inline\s+|inline\s+|const\s+|struct\s+\w+\s+)*'
        r'[A-Za-z_][A-Za-z0-9_\s\*]*?\b((?:nomount|nm)_[A-Za-z0-9_]+)\s*(?:\(|=|\[|;)',
        nm_src,
        flags=re.MULTILINE,
    ):
        name = m.group(1)
        if not name.isupper():
            def_names.add(name)

    # Always include core entry points and audit-hardening helpers added to fs/susfs.c
    def_names.update({
        "nomount_init",
        "nomount_exit",
        "nm_key_type",
        "nm_key_preparse",
        "nm_reclaim_work",
        "susfs_free_mark",
    })
    sorted_names = sorted(def_names)

    anchor = "\tif (ksu_susfs_symbol_hide)\n\t\tfor (p = ksu_susfs_prefixes; *p; p++)\n\t\t\tif (!strcmp(name, *p))\n\t\t\t\treturn true;"
    if anchor not in src:
        # Fallback looser match
        m = re.search(
            r'if\s*\(\s*ksu_susfs_symbol_hide\s*\)\s*for\s*\(\s*p\s*=\s*ksu_susfs_prefixes\s*;\s*\*p\s*;\s*p\+\+\s*\)\s*if\s*\(\s*!strcmp\(\s*name\s*,\s*\*p\s*\)\s*\)\s*return\s+true\s*;',
            src,
        )
        if not m:
            print("[!] Could not locate ksu_susfs_symbol_hide loop in scripts/kallsyms.c", file=sys.stderr)
            sys.exit(1)
        anchor = m.group(0)

    c_list = ",\n".join(f'\t\t"{n}"' for n in sorted_names)
    injection = f"""{anchor}

\tif (ksu_susfs_symbol_hide) {{
\t\t/* nx809j_nomount_hide: strip NoMount symbols (exact + ThinLTO suffix) */
\t\tstatic const char * const nx809j_nomount_syms[] = {{
{c_list},
\t\t\tNULL
\t\t}};
\t\tconst char * const *np;
\t\tif (!strncmp(name, "nomount", 7))
\t\t\treturn true;
\t\tfor (np = nx809j_nomount_syms; *np; np++) {{
\t\t\tsize_t nlen = strlen(*np);
\t\t\tif (!strncmp(name, *np, nlen) && (name[nlen] == '\\0' || name[nlen] == '.'))
\t\t\t\treturn true;
\t\t}}
\t}}"""

    src = src.replace(anchor, injection, 1)
    with open(ksym_c, "w", encoding="utf-8") as f:
        f.write(src)
    print(f"[+] Added {len(sorted_names)} NoMount symbol prefixes to scripts/kallsyms.c hide pass")


def main() -> None:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <kernel_common_dir>", file=sys.stderr)
        sys.exit(2)
    common_dir = sys.argv[1]
    silence_nomount_logs(common_dir)
    default_susfs_log_quiet(common_dir)
    hide_nomount_kallsyms(common_dir)


if __name__ == "__main__":
    main()
