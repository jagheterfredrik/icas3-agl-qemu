#!/usr/bin/env python3
"""Stub out initcalls in the AGL arm64 kernel Image.

usage: patch-kernel.py <in-Image> <out-Image> <patch-list>
       patch-kernel.py --entry <Image> <kallsyms> <symbol> [ret]   (prints a patch-list line)

Patch list lines:  <virtual-address> <expected-insn-hex> <return-value> [comment]
Each function's first instruction is replaced by "mov w0, #ret; ret". The
expected instruction is checked first so a list can't be applied to the wrong
kernel. Addresses come from the kernel's kallsyms (Image loads at TEXT_BASE).
"""
import struct
import sys

TEXT_BASE = 0xFFFFFF8008080000  # Image offset 0 (text_offset 0x80000)
RET = 0xD65F03C0


def mov_w0(val):
    if 0 <= val <= 0xFFFF:
        return 0x52800000 | (val << 5)          # movz w0, #val
    if -0x10000 <= val < 0:
        return 0x12800000 | ((~val) << 5)       # movn w0, #~val
    raise ValueError(val)


if sys.argv[1] == "--entry":
    image, ksyms, name = sys.argv[2:5]
    ret = sys.argv[5] if len(sys.argv) > 5 else "-19"
    data = open(image, "rb").read()
    for l in open(ksyms):
        parts = l.split()
        if len(parts) == 3 and parts[2] == name:
            a = int(parts[0], 16)
            insn = struct.unpack_from("<I", data, a - TEXT_BASE)[0]
            print(f"{a:x} {insn:08x} {ret:>4}  # {name}")
    sys.exit(0)

src, dst, plist = sys.argv[1:4]
img = bytearray(open(src, "rb").read())
n = 0
for line in open(plist):
    line = line.split("#", 1)[0].strip()
    if not line:
        continue
    addr, expect, ret = line.split()[:3]
    off = int(addr, 16) - TEXT_BASE
    cur = struct.unpack_from("<I", img, off)[0]
    if cur != int(expect, 16):
        sys.exit(f"{addr}: expected {expect}, found {cur:08x} - wrong kernel?")
    struct.pack_into("<II", img, off, mov_w0(int(ret)), RET)
    n += 1
open(dst, "wb").write(img)
print(f"  kernel: {n} initcalls stubbed -> {dst}")
