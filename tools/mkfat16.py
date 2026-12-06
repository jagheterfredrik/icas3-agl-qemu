#!/usr/bin/env python3
"""Create an empty FAT16 filesystem image: mkfat16.py <file> <size-MiB> [label]"""
import struct
import sys

path, size_mb = sys.argv[1], int(sys.argv[2])
label = (sys.argv[3] if len(sys.argv) > 3 else "NO NAME").upper()[:11].ljust(11).encode()

BPS = 512
total = size_mb * 1024 * 1024 // BPS
spc = 4 if size_mb <= 128 else 16
reserved, nfats, root_entries = 1, 2, 512
root_secs = root_entries * 32 // BPS
# Iterate FAT size until stable
fat_secs = 1
while True:
    clusters = (total - reserved - nfats * fat_secs - root_secs) // spc
    need = ((clusters + 2) * 2 + BPS - 1) // BPS
    if need <= fat_secs:
        break
    fat_secs = need
assert 4085 <= clusters < 65525, f"cluster count {clusters} not FAT16"

bs = bytearray(BPS)
bs[0:3] = b"\xEB\x3C\x90"
bs[3:11] = b"MSDOS5.0"
struct.pack_into("<HBHBHHBHHHII", bs, 11, BPS, spc, reserved, nfats, root_entries,
                 total if total < 0x10000 else 0, 0xF8, fat_secs, 63, 255, 0,
                 total if total >= 0x10000 else 0)
struct.pack_into("<BBBI", bs, 36, 0x80, 0, 0x29, 0x12345678)
bs[43:54] = label
bs[54:62] = b"FAT16   "
bs[510:512] = b"\x55\xAA"

fat = bytearray(fat_secs * BPS)
fat[0:4] = b"\xF8\xFF\xFF\xFF"

with open(path, "wb") as f:
    f.truncate(total * BPS)
    f.write(bs)
    for i in range(nfats):
        f.seek((reserved + i * fat_secs) * BPS)
        f.write(fat)
