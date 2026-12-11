#!/usr/bin/env python3
"""Generate an AOSP Android Boot Image Header v4 (pure GKI, no ramdisk) for NX809J.

On Nubia RedMagic 11 Pro (NX809J / SM8850), Android 16 GKI 2.0 splits the boot chain:
  - boot_a / boot_b        : Header v4, uncompressed ARM64 Image, ramdisk_size=0, empty cmdline
  - init_boot_a / b        : Generic Android ramdisk
  - vendor_boot_a / b      : DTB + vendor ramdisk + cmdline + bootconfig

Usage: mkbootimg_v4.py <Image> <output_boot.img> [--os-version 16.0.0] [--os-patch-level 2025-06]
"""

import argparse
import re
import struct
import sys
from pathlib import Path

BOOT_MAGIC = b"ANDROID!"
HEADER_VERSION = 4
HEADER_SIZE = 1584
PAGE_SIZE = 4096


def encode_os_version(os_version: str, os_patch_level: str) -> int:
    ver_val = 0
    if os_version:
        parts = [int(p) for p in os_version.split(".")]
        while len(parts) < 3:
            parts.append(0)
        a, b, c = parts[:3]
        ver_val = ((a & 0x7F) << 14) | ((b & 0x7F) << 7) | (c & 0x7F)

    patch_val = 0
    m = re.match(r"^(\d{4})-(\d{2})$", os_patch_level or "")
    if m:
        year = max(2000, int(m.group(1))) - 2000
        month = int(m.group(2))
        patch_val = ((year & 0x7F) << 4) | (month & 0x0F)

    return (ver_val << 11) | patch_val


def align_page(size: int) -> int:
    rem = size % PAGE_SIZE
    return 0 if rem == 0 else PAGE_SIZE - rem


def pack_boot_v4(kernel_path: Path, output_path: Path, os_version: str, os_patch_level: str) -> None:
    kernel = kernel_path.read_bytes()
    if len(kernel) < 64 or kernel[56:60] != b"ARMd":
        raise ValueError(f"{kernel_path} does not have a valid ARM64 Linux Image magic (ARMd)")

    os_ver_word = encode_os_version(os_version, os_patch_level)
    cmdline = b"\x00" * 1536

    header = struct.pack(
        "<8s9I1536sI",
        BOOT_MAGIC,
        len(kernel),     # kernel_size
        0,               # ramdisk_size (ramdisk lives in init_boot on GKI 2.0)
        os_ver_word,     # os_version
        HEADER_SIZE,     # header_size
        0, 0, 0, 0,      # reserved[4]
        HEADER_VERSION,  # header_version = 4
        cmdline,         # cmdline (empty; vendor_boot owns cmdline/bootconfig)
        0,               # signature_size
    )
    header += b"\x00" * (PAGE_SIZE - len(header))

    with output_path.open("wb") as fh:
        fh.write(header)
        fh.write(kernel)
        pad = align_page(len(kernel))
        if pad:
            fh.write(b"\x00" * pad)

    print(f"[+] Packed GKI v4 boot image: {output_path} ({output_path.stat().st_size} bytes, kernel={len(kernel)} bytes)")


def main() -> int:
    parser = argparse.ArgumentParser(description="Pack pure GKI header v4 boot.img for NX809J")
    parser.add_argument("kernel", type=Path, help="Path to uncompressed ARM64 Image")
    parser.add_argument("output", type=Path, help="Output boot.img path")
    parser.add_argument("--os-version", default="16.0.0", help="Android OS version (default: 16.0.0)")
    parser.add_argument("--os-patch-level", default="2025-06", help="OS patch level YYYY-MM (default: 2025-06)")
    args = parser.parse_args()

    pack_boot_v4(args.kernel, args.output, args.os_version, args.os_patch_level)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
