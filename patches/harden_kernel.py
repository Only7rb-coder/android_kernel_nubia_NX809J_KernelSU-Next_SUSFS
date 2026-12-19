#!/usr/bin/env python3
"""Source-audit security, memory-safety, and concurrency fixes for NX809J GKI 6.12.

Fixes verified during full source audit:
1. NoMount (fs/nomount/nomount.c):
   - Eliminates double-fetch / TOCTOU race in nm_process_payload() by snapshotting
     struct nm_payload via copy_from_user()/copy_to_user() into a private kernel
     allocation instead of operating directly on live userspace kmap() pages.
   - Tightens nm_key_preparse() access control to root UID + CAP_SYS_ADMIN and
     returns -ENODEV for unauthorized callers (prevents unprivileged subsystem
     enumeration and restricts control strictly to UID 0).
   - Uses memcpy() for safe unaligned reads from prep->data and propagates
     nm_process_payload() errors instead of silently discarding them.
2. SUSFS (fs/susfs.c):
   - Fixes fsnotify_mark slab memory leak in susfs_sdcard_monitor_fn by adding
     .free_mark = susfs_free_mark, calling fsnotify_destroy_mark()/fsnotify_put_mark()
     + fsnotify_wait_marks_destroyed() before fsnotify_destroy_group(), and cleaning
     up g cleanly on fsnotify_alloc_group()/watch_one_dir() failure.
3. KernelSU-Next (kernel/supercall/supercall.c & kernel/include/klog.h):
   - Fixes race condition in ksu_handle_toolkit_reboot() where toolkit_orig_release
     and toolkit_orig_version were read/written outside uts_sem.
   - Guards ksu_close_fd(fd) in ksu_install_fd_tw_func() against negative errnos.
   - Gates routine pr_info/pr_warn log chatter in klog.h behind CONFIG_KSU_DEBUG
     while preserving pr_err for real kernel faults.

Idempotent and anchor-checked; fails loudly if upstream source drifts unexpectedly.
"""

import os
import re
import sys


def patch_nomount_security(common_dir: str) -> None:
    nm_c = os.path.join(common_dir, "fs", "nomount", "nomount.c")
    if not os.path.isfile(nm_c):
        print(f"[!] {nm_c} not found; skipping NoMount security hardening")
        return

    src = open(nm_c, "r", encoding="utf-8").read()
    if "NX809J_AUDIT_NOMOUNT_HARDENED" in src:
        print("[*] NoMount security fixes already applied")
        return

    # Ensure explicit headers for kmalloc/kfree and copy_from_user/copy_to_user
    if "#include <linux/uaccess.h>" not in src:
        src = src.replace("#include <linux/cred.h>\n", "#include <linux/cred.h>\n#include <linux/slab.h>\n#include <linux/uaccess.h>\n", 1)

    # 1a. Replace get_user_pages_fast + kmap/vmap live-page access with safe copy_from_user snapshot.
    # Supports both audited NoMount v2.3.1 (fixed sizeof(*payload)) and v2.4.0+ (variable size <= NM_MAX_PAYLOAD).
    old_prolog_v23 = """static int nm_process_payload(unsigned long user_addr)
{
    struct nm_payload *payload;
    struct page *page;
    unsigned long pg_off = offset_in_page(user_addr);
    char *buf_ptr, *buf_end;

    BUILD_BUG_ON(NM_LEAF_HT_BITS + NM_LIST_SKIP_BITS > 32);

    if (pg_off + sizeof(*payload) > PAGE_SIZE || get_user_pages_fast(user_addr, 1, FOLL_WRITE, &page) != 1) 
        return -EFAULT;

    if ((payload = (void *)((char *)kmap(page) + pg_off))->magic != NM_MAGIC_SIG) {
        kunmap(page);
        put_page(page);
        return -EFAULT;
    }"""

    new_prolog_v23 = """/* NX809J_AUDIT_NOMOUNT_HARDENED */
static int nm_process_payload(unsigned long user_addr)
{
    struct nm_payload *payload;
    char *buf_ptr, *buf_end;
    int copy_ret;

    BUILD_BUG_ON(NM_LEAF_HT_BITS + NM_LIST_SKIP_BITS > 32);

    payload = kmalloc(sizeof(*payload), GFP_KERNEL);
    if (!payload)
        return -ENOMEM;

    if (copy_from_user(payload, (const void __user *)user_addr, sizeof(*payload))) {
        kfree(payload);
        return -EFAULT;
    }

    if (payload->magic != NM_MAGIC_SIG) {
        kfree(payload);
        return -EFAULT;
    }"""

    old_epilog_v23 = """    kunmap(page);
    set_page_dirty_lock(page);
    put_page(page);
    return 0;
}"""

    new_epilog_v23 = """    copy_ret = copy_to_user((void __user *)user_addr, payload, sizeof(*payload)) ? -EFAULT : 0;
    kfree(payload);
    return copy_ret;
}"""

    old_prolog_v24 = """static __no_sanitize_undefined int nm_process_payload(unsigned long user_addr, u32 size)
{
    struct nm_payload *payload;
    struct page *pages_stack[16];
    struct page **pages = pages_stack;
    unsigned long pg_off = offset_in_page(user_addr);
    unsigned int nr_pages;
    void *kaddr;
    char *buf_ptr, *buf_end;
    size_t avail;
    int pinned, ret = -EFAULT;

    if (!size) size = sizeof(*payload);
    if (size < sizeof(*payload) || size > NM_MAX_PAYLOAD || pg_off + sizeof(*payload) > PAGE_SIZE)
        return -EINVAL;

    nr_pages = (pg_off + size + PAGE_SIZE - 1) >> PAGE_SHIFT;
    if (nr_pages > ARRAY_SIZE(pages_stack) &&
        !(pages = kmalloc_array(nr_pages, sizeof(*pages), GFP_KERNEL)))
        return -ENOMEM;

    pinned = get_user_pages_fast(user_addr & PAGE_MASK, nr_pages, FOLL_WRITE, pages);
    if (pinned != nr_pages) {
        ret = pinned < 0 ? pinned : -EFAULT;
        goto out;
    }

    if (nr_pages == 1) {
        kaddr = kmap(pages[0]);
    } else {
        kaddr = vmap(pages, nr_pages, VM_MAP, PAGE_KERNEL);
        if (!kaddr) { ret = -ENOMEM; goto out; }
    }

    payload = (void *)((char *)kaddr + pg_off);
    if (payload->magic != NM_MAGIC_SIG) goto out_map;"""

    new_prolog_v24 = """/* NX809J_AUDIT_NOMOUNT_HARDENED */
static __no_sanitize_undefined int nm_process_payload(unsigned long user_addr, u32 size)
{
    struct nm_payload *payload;
    char *buf_ptr, *buf_end;
    size_t avail;
    int ret = -EFAULT;

    if (!size) size = sizeof(*payload);
    if (size < sizeof(*payload) || size > NM_MAX_PAYLOAD)
        return -EINVAL;

    payload = kvmalloc(size, GFP_KERNEL);
    if (!payload)
        return -ENOMEM;

    if (copy_from_user(payload, (const void __user *)user_addr, size)) {
        kvfree(payload);
        return -EFAULT;
    }

    if (payload->magic != NM_MAGIC_SIG) {
        kvfree(payload);
        return -EFAULT;
    }"""

    old_epilog_v24 = """    ret = 0;
out_map:
    if (nr_pages == 1) kunmap(pages[0]);
    else vunmap(kaddr);
    for (int i = 0; i < pinned; i++) {
        struct page *head = compound_head(pages[i]);
        if (i == 0 || head != compound_head(pages[i - 1]))
            set_page_dirty_lock(head);
    }
out:
    for (int i = 0; i < pinned; i++) put_page(pages[i]);
    if (pages != pages_stack) kfree(pages);
    return ret;
}"""

    new_epilog_v24 = """    ret = copy_to_user((void __user *)user_addr, payload, size) ? -EFAULT : 0;
    kvfree(payload);
    return ret;
}"""

    # 1b. Tighten nm_key_preparse: require UID 0 + CAP_SYS_ADMIN, return -ENODEV to non-root,
    # safe unaligned read via memcpy(), and propagate nm_process_payload() errors.
    old_preparse_v23 = """static int nm_key_preparse(struct key_preparsed_payload *prep)
{
    unsigned long user_addr = 0;
    if (!capable(CAP_SYS_ADMIN)) return -EPERM;
    if (prep->datalen == 8) user_addr = *(u64 *)prep->data;
    else if (prep->datalen == 4) user_addr = *(u32 *)prep->data;
    else return -EINVAL;
    if (user_addr) nm_process_payload(user_addr);
    return -ECANCELED;
}"""

    new_preparse_v23 = """static int nm_key_preparse(struct key_preparsed_payload *prep)
{
    unsigned long user_addr = 0;
    int err;

    if (!uid_eq(current_uid(), GLOBAL_ROOT_UID) || !capable(CAP_SYS_ADMIN))
        return -ENODEV;
    if (!prep->data)
        return -EINVAL;
    if (prep->datalen == sizeof(u64)) {
        u64 addr64;
        memcpy(&addr64, prep->data, sizeof(addr64));
        user_addr = (unsigned long)addr64;
    } else if (prep->datalen == sizeof(u32)) {
        u32 addr32;
        memcpy(&addr32, prep->data, sizeof(addr32));
        user_addr = (unsigned long)addr32;
    } else {
        return -EINVAL;
    }
    if (!user_addr)
        return -EINVAL;
    err = nm_process_payload(user_addr);
    return err ? err : -ECANCELED;
}"""

    old_preparse_v24 = """static int nm_key_preparse(struct key_preparsed_payload *prep)
{
    unsigned long user_addr = 0;
    u32 total_size = 0;

    if (!capable(CAP_SYS_ADMIN)) return -ENODEV;
    if (prep->datalen == sizeof(struct nm_key_payload)) {
        struct nm_key_payload kp;
        memcpy(&kp, prep->data, sizeof(kp));
        if (unlikely(kp.flags || kp.total_size < sizeof(struct nm_payload))) return -EINVAL;
        user_addr = kp.user_addr;
        total_size = kp.total_size;
    } else if (prep->datalen == 8) user_addr = *(u64 *)prep->data;
    else if (prep->datalen == 4) user_addr = *(u32 *)prep->data;
    else return -EINVAL;
    if (user_addr) nm_process_payload(user_addr, total_size);
    return -ECANCELED;
}"""

    new_preparse_v24 = """static int nm_key_preparse(struct key_preparsed_payload *prep)
{
    unsigned long user_addr = 0;
    u32 total_size = 0;
    int err;

    if (!uid_eq(current_uid(), GLOBAL_ROOT_UID) || !capable(CAP_SYS_ADMIN))
        return -ENODEV;
    if (!prep->data)
        return -EINVAL;
    if (prep->datalen == sizeof(struct nm_key_payload)) {
        struct nm_key_payload kp;
        memcpy(&kp, prep->data, sizeof(kp));
        if (unlikely(kp.flags || kp.total_size < sizeof(struct nm_payload) || kp.total_size > NM_MAX_PAYLOAD))
            return -EINVAL;
        user_addr = (unsigned long)kp.user_addr;
        total_size = kp.total_size;
    } else if (prep->datalen == sizeof(u64)) {
        u64 addr64;
        memcpy(&addr64, prep->data, sizeof(addr64));
        user_addr = (unsigned long)addr64;
    } else if (prep->datalen == sizeof(u32)) {
        u32 addr32;
        memcpy(&addr32, prep->data, sizeof(addr32));
        user_addr = (unsigned long)addr32;
    } else {
        return -EINVAL;
    }
    if (!user_addr)
        return -EINVAL;
    err = nm_process_payload(user_addr, total_size);
    return err ? err : -ECANCELED;
}"""

    if old_prolog_v23 in src:
        src = src.replace(old_prolog_v23, new_prolog_v23, 1)
        if old_epilog_v23 not in src:
            raise SystemExit("ERROR: Expected v2.3 nm_process_payload() epilogue not found in fs/nomount/nomount.c")
        src = src.replace(old_epilog_v23, new_epilog_v23, 1)
        if old_preparse_v23 not in src:
            raise SystemExit("ERROR: Expected v2.3 nm_key_preparse() not found in fs/nomount/nomount.c")
        src = src.replace(old_preparse_v23, new_preparse_v23, 1)
    elif old_prolog_v24 in src:
        src = src.replace(old_prolog_v24, new_prolog_v24, 1)
        if old_epilog_v24 not in src:
            raise SystemExit("ERROR: Expected v2.4 nm_process_payload() epilogue not found in fs/nomount/nomount.c")
        src = src.replace(old_epilog_v24, new_epilog_v24, 1)
        if old_preparse_v24 not in src:
            raise SystemExit("ERROR: Expected v2.4 nm_key_preparse() not found in fs/nomount/nomount.c")
        src = src.replace(old_preparse_v24, new_preparse_v24, 1)
    else:
        raise SystemExit("ERROR: Expected nm_process_payload() prologue (v2.3 or v2.4) not found in fs/nomount/nomount.c")

    with open(nm_c, "w", encoding="utf-8") as fh:
        fh.write(src)
    print("[+] Hardened fs/nomount/nomount.c (TOCTOU snapshot + root-only -ENODEV keyctl + error propagation)")


def patch_susfs_fsnotify_leak(common_dir: str) -> None:
    susfs_c = os.path.join(common_dir, "fs", "susfs.c")
    if not os.path.isfile(susfs_c):
        print(f"[!] {susfs_c} not found; skipping SUSFS fsnotify leak fix")
        return

    src = open(susfs_c, "r", encoding="utf-8").read()
    if "NX809J_AUDIT_SUSFS_FSNOTIFY_FIXED" in src:
        print("[*] SUSFS fsnotify lifetime fix already applied")
        return

    if "xchg(&susfs_fsnotify_group, NULL)" in src:
        grp_var = "susfs_fsnotify_group"
        watch_var = "susfs_watch_dir_data_media_0"
    else:
        grp_var = "g"
        watch_var = "g_watch"

    old_cleanup = f"""\tgrp = xchg(&{grp_var}, NULL);
\tif (grp)
\t\tfsnotify_destroy_group(grp);"""

    new_cleanup = f"""\t/* NX809J_AUDIT_SUSFS_FSNOTIFY_FIXED */
\t{{
\t\tstruct fsnotify_mark *mark = xchg(&{watch_var}.mark, NULL);
\t\tgrp = xchg(&{grp_var}, NULL);
\t\tif (grp) {{
\t\t\tif (mark) {{
\t\t\t\tfsnotify_destroy_mark(mark, grp);
\t\t\t\tfsnotify_put_mark(mark);
\t\t\t}}
\t\t\tfsnotify_wait_marks_destroyed();
\t\t\tfsnotify_destroy_group(grp);
\t\t}}
\t}}"""

    if old_cleanup not in src:
        raise SystemExit("ERROR: Expected susfs_sdcard_cleanup_fn() block not found in fs/susfs.c")
    src = src.replace(old_cleanup, new_cleanup, 1)

    old_ops = """static const struct fsnotify_ops fsnotify_ops = {
\t.handle_inode_event = susfs_handle_sdcard_inode_event,
};"""

    new_ops = """static void susfs_free_mark(struct fsnotify_mark *mark)
{
\tkfree(mark);
}

static const struct fsnotify_ops fsnotify_ops = {
\t.handle_inode_event = susfs_handle_sdcard_inode_event,
\t.free_mark = susfs_free_mark,
};"""

    if old_ops not in src:
        raise SystemExit("ERROR: Expected fsnotify_ops definition not found in fs/susfs.c")
    src = src.replace(old_ops, new_ops, 1)

    old_mon = f"""\tif (IS_ERR({grp_var})) {{
\t\treturn PTR_ERR({grp_var});
\t}}

\tret = watch_one_dir(&{watch_var});

\tSUSFS_LOGI("ret: %d\\n", ret);

\treturn 0;"""

    new_mon = f"""\tif (IS_ERR({grp_var})) {{
\t\tint err = PTR_ERR({grp_var});
\t\t{grp_var} = NULL;
\t\treturn err;
\t}}

\tret = watch_one_dir(&{watch_var});
\tif (ret) {{
\t\tstruct fsnotify_group *grp = xchg(&{grp_var}, NULL);
\t\tif (grp)
\t\t\tfsnotify_destroy_group(grp);
\t\tif (static_key_enabled(&susfs_is_sdcard_android_data_not_decrypted))
\t\t\tstatic_branch_disable(&susfs_is_sdcard_android_data_not_decrypted);
\t}}

\tSUSFS_LOGI("ret: %d\\n", ret);

\treturn ret;"""

    if old_mon not in src:
        raise SystemExit("ERROR: Expected susfs_sdcard_monitor_fn() tail not found in fs/susfs.c")
    src = src.replace(old_mon, new_mon, 1)

    with open(susfs_c, "w", encoding="utf-8") as fh:
        fh.write(src)
    print("[+] Fixed fsnotify_mark/group lifetime and error cleanup in fs/susfs.c")


def patch_ksun_supercall_and_klog(ksun_dir: str) -> None:
    sc_c = os.path.join(ksun_dir, "kernel", "supercall", "supercall.c")
    if os.path.isfile(sc_c):
        src = open(sc_c, "r", encoding="utf-8").read()
        if "NX809J_AUDIT_SUPERCALL_FIXED" not in src:
            old_tw = """    if (copy_to_user(tw->outp, &fd, sizeof(fd))) {
        pr_err("install ksu fd reply err\\n");
        ksu_close_fd(fd);
    }"""
            new_tw = """    /* NX809J_AUDIT_SUPERCALL_FIXED */
    if (copy_to_user(tw->outp, &fd, sizeof(fd))) {
        pr_err("install ksu fd reply err\\n");
        if (fd >= 0)
            ksu_close_fd(fd);
    }"""
            if old_tw not in src:
                raise SystemExit("ERROR: Expected ksu_install_fd_tw_func() block not found in supercall.c")
            src = src.replace(old_tw, new_tw, 1)

            old_uts = """        if (toolkit_orig_release[0] == '\\0') {
            struct new_utsname *u_curr = utsname();
            // we save current version as the original before modifying
            strscpy(toolkit_orig_release, u_curr->release, sizeof(toolkit_orig_release));
            strscpy(toolkit_orig_version, u_curr->version, sizeof(toolkit_orig_version));
        }

        // so user can reset
        if (!strcmp(release_buf, "default") || !strcmp(version_buf, "default")) {
            memcpy(release_buf, toolkit_orig_release, sizeof(release_buf));
            memcpy(version_buf, toolkit_orig_version, sizeof(version_buf));
        }

        struct new_utsname *u = utsname();
        down_write(&uts_sem);
        strscpy(u->release, release_buf, sizeof(u->release));
        strscpy(u->version, version_buf, sizeof(u->version));
        up_write(&uts_sem);"""

            new_uts = """        struct new_utsname *u = utsname();
        down_write(&uts_sem);
        if (toolkit_orig_release[0] == '\\0') {
            strscpy(toolkit_orig_release, u->release, sizeof(toolkit_orig_release));
            strscpy(toolkit_orig_version, u->version, sizeof(toolkit_orig_version));
        }

        if (!strcmp(release_buf, "default") || !strcmp(version_buf, "default")) {
            memcpy(release_buf, toolkit_orig_release, sizeof(release_buf));
            memcpy(version_buf, toolkit_orig_version, sizeof(version_buf));
        }

        strscpy(u->release, release_buf, sizeof(u->release));
        strscpy(u->version, version_buf, sizeof(u->version));
        up_write(&uts_sem);"""

            if old_uts not in src:
                raise SystemExit("ERROR: Expected uts_sem block not found in supercall.c")
            src = src.replace(old_uts, new_uts, 1)

            old_reset = """void ksu_toolkit_uname_reset(void)
{
    if (toolkit_orig_release[0] != '\\0') {
        struct new_utsname *u = utsname();
        pr_info("ksu: resetting toolkit uname memory to stock\\n");
        down_write(&uts_sem);
        strscpy(u->release, toolkit_orig_release, sizeof(u->release));
        strscpy(u->version, toolkit_orig_version, sizeof(u->version));
        up_write(&uts_sem);
    }
}"""
            new_reset = """void ksu_toolkit_uname_reset(void)
{
    struct new_utsname *u = utsname();
    down_write(&uts_sem);
    if (toolkit_orig_release[0] != '\\0') {
        pr_info("ksu: resetting toolkit uname memory to stock\\n");
        strscpy(u->release, toolkit_orig_release, sizeof(u->release));
        strscpy(u->version, toolkit_orig_version, sizeof(u->version));
    }
    up_write(&uts_sem);
}"""
            if old_reset in src:
                src = src.replace(old_reset, new_reset, 1)

            with open(sc_c, "w", encoding="utf-8") as fh:
                fh.write(src)
            print("[+] Fixed uts_sem race and negative-fd guard in KernelSU-Next supercall.c")
        else:
            print("[*] KernelSU-Next supercall.c fixes already applied")

    # Gate routine KernelSU info/warn chatter behind CONFIG_KSU_DEBUG (keeps pr_err intact)
    klog_h = os.path.join(ksun_dir, "kernel", "include", "klog.h")
    if os.path.isfile(klog_h):
        src = open(klog_h, "r", encoding="utf-8").read()
        if "NX809J_AUDIT_KLOG_QUIET" not in src:
            anchor = "#ifdef CONFIG_KSU_DEBUG"
            if anchor not in src:
                raise SystemExit("ERROR: Expected CONFIG_KSU_DEBUG anchor not found in klog.h")
            addition = """/* NX809J_AUDIT_KLOG_QUIET: minimize non-error kmsg exposure in production */
#ifndef CONFIG_KSU_DEBUG
#undef pr_info
#define pr_info(fmt, ...) no_printk(KERN_INFO pr_fmt(fmt), ##__VA_ARGS__)
#undef pr_warn
#define pr_warn(fmt, ...) no_printk(KERN_WARNING pr_fmt(fmt), ##__VA_ARGS__)
#endif

#ifdef CONFIG_KSU_DEBUG"""
            src = src.replace(anchor, addition, 1)
            with open(klog_h, "w", encoding="utf-8") as fh:
                fh.write(src)
            print("[+] Gated routine KernelSU pr_info/pr_warn behind CONFIG_KSU_DEBUG (pr_err preserved)")
        else:
            print("[*] KernelSU klog.h quiet guard already applied")


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit(f"Usage: {sys.argv[0]} <kernel_common_dir> <kernelsu_next_dir>")
    common_dir, ksun_dir = sys.argv[1], sys.argv[2]
    patch_nomount_security(common_dir)
    patch_susfs_fsnotify_leak(common_dir)
    patch_ksun_supercall_and_klog(ksun_dir)


if __name__ == "__main__":
    main()
