#!/usr/bin/env python3
"""Read-only extractor for QNX6 (Power-Safe) filesystem images.

Pure Python, no kernel driver needed. Layout follows the Linux fs/qnx6 driver:
  0x0000  boot block (0x2000)
  0x2000  primary superblock (area 0x1000)
  0x3000  block 0 of the data area
  end     backup superblock; the one with the higher serial is active

Usage:
  qnx6extract.py IMAGE [-o OUTDIR] [--offset N] [--list] [-v]
"""
import argparse
import mmap
import os
import stat
import struct
import sys

QNX6_MAGIC = 0x68191122
BOOTBLOCK_SIZE = 0x2000
SUPERBLOCK_AREA = 0x1000
INODE_SIZE = 128
DIRENT_SIZE = 32
SHORT_NAME_MAX = 27
ROOT_INO = 1
NO_PTR = 0xFFFFFFFF


def _crc32_be_table():
    table = []
    for i in range(256):
        c = i << 24
        for _ in range(8):
            c = ((c << 1) ^ 0x04C11DB7) if c & 0x80000000 else (c << 1)
        table.append(c & 0xFFFFFFFF)
    return table


_CRC_TABLE = _crc32_be_table()


def crc32_be(data, crc=0):
    for b in data:
        crc = ((crc << 8) & 0xFFFFFFFF) ^ _CRC_TABLE[((crc >> 24) ^ b) & 0xFF]
    return crc


class RootNode:
    def __init__(self, buf, off, e):
        self.size, = struct.unpack_from(e + "Q", buf, off)
        self.ptrs = struct.unpack_from(e + "16I", buf, off + 8)
        self.levels = buf[off + 72]


class Superblock:
    def __init__(self, buf, off):
        magic_le, = struct.unpack_from("<I", buf, off)
        if magic_le == QNX6_MAGIC:
            e = "<"
        elif struct.unpack_from(">I", buf, off)[0] == QNX6_MAGIC:
            e = ">"
        else:
            raise ValueError("no QNX6 superblock at 0x%x" % off)
        self.endian = e
        (self.magic, self.checksum, self.serial) = struct.unpack_from(e + "IIQ", buf, off)
        self.crc_ok = crc32_be(buf[off + 8:off + 512]) == self.checksum
        (self.blocksize, self.num_inodes, self.free_inodes,
         self.num_blocks, self.free_blocks) = struct.unpack_from(e + "5I", buf, off + 48)
        self.inode = RootNode(buf, off + 72, e)
        self.bitmap = RootNode(buf, off + 152, e)
        self.longfile = RootNode(buf, off + 232, e)


class QNX6:
    def __init__(self, path, offset=None):
        self._f = open(path, "rb")
        self.m = mmap.mmap(self._f.fileno(), 0, access=mmap.ACCESS_READ)
        self.base = self._find_fs(offset)
        primary = Superblock(self.m, self.base + BOOTBLOCK_SIZE)
        bs = primary.blocksize
        self.bs = bs
        self.blks_off = (BOOTBLOCK_SIZE + SUPERBLOCK_AREA) // bs
        self.sb = primary
        backup_off = self.base + (self.blks_off + primary.num_blocks) * bs
        try:
            backup = Superblock(self.m, backup_off)
            if backup.crc_ok and (not primary.crc_ok or backup.serial > primary.serial):
                self.sb = backup
        except (ValueError, struct.error):
            backup = None
        if not self.sb.crc_ok:
            print("warning: superblock checksum mismatch", file=sys.stderr)
        self.e = self.sb.endian
        self.ptrs_per_blk = bs // 4
        self.inode_bytes = self.read_tree(self.sb.inode)
        self.sb_info = (primary, backup)

    def _find_fs(self, offset):
        if offset is not None:
            return offset
        if self._magic_at(BOOTBLOCK_SIZE):
            return 0
        # MBR partition table
        if self.m[0x1FE:0x200] == b"\x55\xaa":
            for i in range(4):
                lba, = struct.unpack_from("<I", self.m, 0x1BE + 16 * i + 8)
                if lba and self._magic_at(lba * 512 + BOOTBLOCK_SIZE):
                    return lba * 512
        raise SystemExit("no QNX6 filesystem found (try --offset)")

    def _magic_at(self, off):
        if off + 4 > len(self.m):
            return False
        return self.m[off:off + 4] in (struct.pack("<I", QNX6_MAGIC), struct.pack(">I", QNX6_MAGIC))

    def block_off(self, blk):
        return self.base + (blk + self.blks_off) * self.bs

    def iter_blocks(self, ptrs, levels, count):
        """Yield data block numbers (None for holes) for the first `count` blocks."""
        remaining = [count]

        def walk(ptr_list, level):
            for p in ptr_list:
                if remaining[0] <= 0:
                    return
                if level == 0:
                    remaining[0] -= 1
                    yield None if p == NO_PTR else p
                elif p == NO_PTR:
                    n = min(remaining[0], self.ptrs_per_blk ** level)
                    remaining[0] -= n
                    for _ in range(n):
                        yield None
                else:
                    sub = struct.unpack_from("%s%dI" % (self.e, self.ptrs_per_blk), self.m, self.block_off(p))
                    yield from walk(sub, level - 1)

        yield from walk(ptrs, levels)

    def nth_block(self, ptrs, levels, n):
        """Map logical block n to a data block number (as Linux qnx6_block_map)."""
        bits = self.ptrs_per_blk.bit_length() - 1
        blk = ptrs[n >> (bits * levels)]
        for depth in range(levels - 1, -1, -1):
            idx = (n >> (bits * depth)) & (self.ptrs_per_blk - 1)
            blk, = struct.unpack_from(self.e + "I", self.m, self.block_off(blk) + 4 * idx)
        return blk

    def extents(self, ptrs, levels, size):
        """Yield (byte_offset_in_image or None, length) runs covering `size` bytes."""
        nblocks = (size + self.bs - 1) // self.bs
        run_start = run_len = None
        left = size
        for blk in self.iter_blocks(ptrs, levels, nblocks):
            ln = min(self.bs, left)
            left -= ln
            off = None if blk is None else self.block_off(blk)
            if run_start is not None and off is not None and off == run_start + run_len:
                run_len += ln
                continue
            if run_len:
                yield run_start, run_len
            run_start, run_len = off, ln
        if run_len:
            yield run_start, run_len

    def read_tree(self, node, size=None, ptrs=None, levels=None):
        size = node.size if size is None else size
        out = bytearray()
        for off, ln in self.extents(node.ptrs if ptrs is None else ptrs,
                                    node.levels if levels is None else levels, size):
            out += b"\0" * ln if off is None else self.m[off:off + ln]
        return bytes(out)

    def inode(self, ino):
        off = (ino - 1) * INODE_SIZE
        e = self.e
        size, uid, gid, ftime, mtime, atime, ctime, mode = struct.unpack_from(e + "QIIIIIIH", self.inode_bytes, off)
        ptrs = struct.unpack_from(e + "16I", self.inode_bytes, off + 36)
        levels = self.inode_bytes[off + 100]
        status = self.inode_bytes[off + 101]
        return dict(ino=ino, size=size, uid=uid, gid=gid, mtime=mtime, atime=atime,
                    mode=mode, ptrs=ptrs, levels=levels, status=status)

    def read_inode(self, ino_d):
        return self.read_tree(None, ino_d["size"], ino_d["ptrs"], ino_d["levels"])

    def longname(self, idx):
        # each long name occupies one block of the longfile tree
        off = self.block_off(self.nth_block(self.sb.longfile.ptrs, self.sb.longfile.levels, idx))
        ln, = struct.unpack_from(self.e + "H", self.m, off)
        return bytes(self.m[off + 2:off + 2 + ln])

    def listdir(self, ino_d):
        data = self.read_inode(ino_d)
        for off in range(0, len(data) - DIRENT_SIZE + 1, DIRENT_SIZE):
            ino, nlen = struct.unpack_from(self.e + "IB", data, off)
            if ino == 0:
                continue
            if nlen <= SHORT_NAME_MAX:
                name = data[off + 5:off + 5 + nlen]
            else:
                long_ino, = struct.unpack_from(self.e + "I", data, off + 8)
                name = self.longname(long_ino)
            if name in (b".", b".."):
                continue
            yield name.decode("utf-8", "surrogateescape"), ino

    def walk(self, ino=ROOT_INO, prefix=""):
        """Yield (path, inode_dict) depth-first, directories before their contents."""
        stack = [(prefix, ino)]
        seen_dirs = set()
        while stack:
            path, ino = stack.pop()
            d = self.inode(ino)
            yield path, d
            if stat.S_ISDIR(d["mode"]) and ino not in seen_dirs:
                seen_dirs.add(ino)
                children = sorted(self.listdir(d), reverse=True)
                for name, cino in children:
                    stack.append((f"{path}/{name}" if path else name, cino))


def extract(fs, outdir, verbose=False):
    counts = dict(dirs=0, files=0, symlinks=0, other=0, hardlinks=0)
    file_paths = {}
    dir_times = []
    for path, d in fs.walk():
        dst = os.path.join(outdir, path) if path else outdir
        mode = d["mode"]
        if stat.S_ISDIR(mode):
            os.makedirs(dst, exist_ok=True)
            dir_times.append((dst, d))
            counts["dirs"] += 1
        elif stat.S_ISREG(mode):
            if d["ino"] in file_paths:
                if os.path.lexists(dst):
                    os.unlink(dst)
                os.link(file_paths[d["ino"]], dst)
                counts["hardlinks"] += 1
                continue
            with open(dst, "wb") as out:
                for off, ln in fs.extents(d["ptrs"], d["levels"], d["size"]):
                    if off is None:
                        out.seek(ln, 1)
                    else:
                        out.write(fs.m[off:off + ln])
                out.truncate(d["size"])
            os.chmod(dst, (mode & 0o7777) | 0o600)
            os.utime(dst, (d["atime"], d["mtime"]))
            file_paths[d["ino"]] = dst
            counts["files"] += 1
        elif stat.S_ISLNK(mode):
            target = fs.read_inode(d).decode("utf-8", "surrogateescape")
            if os.path.lexists(dst):
                os.unlink(dst)
            os.symlink(target, dst)
            counts["symlinks"] += 1
        else:
            counts["other"] += 1
            if verbose:
                print(f"skipping special file {path} mode={oct(mode)}", file=sys.stderr)
            continue
        if verbose:
            print(path)
    for dst, d in reversed(dir_times):
        os.chmod(dst, (d["mode"] & 0o7777) | 0o700)
        os.utime(dst, (d["atime"], d["mtime"]))
    return counts


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("image")
    ap.add_argument("-o", "--outdir")
    ap.add_argument("--offset", type=lambda s: int(s, 0), help="byte offset of the QNX6 partition")
    ap.add_argument("--list", action="store_true", help="list contents instead of extracting")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()

    fs = QNX6(a.image, a.offset)
    sb = fs.sb
    primary, backup = fs.sb_info
    print(f"QNX6 at 0x{fs.base:x}: blocksize={sb.blocksize} blocks={sb.num_blocks} "
          f"inodes={sb.num_inodes - sb.free_inodes}/{sb.num_inodes} "
          f"serial={sb.serial} ({'backup' if sb is backup else 'primary'} superblock, crc {'ok' if sb.crc_ok else 'BAD'})",
          file=sys.stderr)

    if a.list:
        for path, d in fs.walk():
            kind = "d" if stat.S_ISDIR(d["mode"]) else "l" if stat.S_ISLNK(d["mode"]) else "-"
            extra = " -> " + fs.read_inode(d).decode("utf-8", "replace") if kind == "l" else ""
            print(f"{kind} {d['mode'] & 0o7777:04o} {d['uid']:5} {d['gid']:5} {d['size']:10}  /{path}{extra}")
        return
    if not a.outdir:
        ap.error("-o/--outdir is required unless --list is given")
    counts = extract(fs, a.outdir, a.verbose)
    print(", ".join(f"{k}={v}" for k, v in counts.items()), file=sys.stderr)


if __name__ == "__main__":
    main()
