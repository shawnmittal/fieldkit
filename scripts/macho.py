#!/usr/bin/env python3
"""Checks on the macOS part of the bundle, done on the Linux build machine (nothing is run).

    macho.py closed DIR      every library a program in DIR asks for by @rpath is in DIR
    macho.py arm64 DIR       every program and library under DIR is a Mach-O file for arm64
                             (no Linux binary slipped into the macOS tree)

Prints what is wrong and exits 1, or prints nothing.
"""
import os
import struct
import sys

MAGIC64 = b"\xcf\xfa\xed\xfe"                    # 64-bit, little-endian
FAT = (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf")  # universal file (several architectures)
ARM64 = 0x0100000C
LOADS = (0xC, 0x18, 0x1F)                         # LC_LOAD_DYLIB, weak, re-export


def slices(data):
    """(cpu type, offset) of every architecture in the file."""
    if data[:4] == MAGIC64:
        return [(struct.unpack("<I", data[4:8])[0], 0)]
    if data[:4] in FAT:
        wide = data[:4] == FAT[1]
        out = []
        for i in range(struct.unpack(">I", data[4:8])[0]):
            at = 8 + i * (32 if wide else 20)
            cpu = struct.unpack(">I", data[at:at + 4])[0]
            offset = struct.unpack(">Q" if wide else ">I", data[at + 8:at + (16 if wide else 12)])[0]
            out.append((cpu, offset))
        return out
    return []


def needed(path):
    """Names of the libraries the arm64 part of a Mach-O file loads; None if it is no such file."""
    with open(path, "rb") as f:
        data = f.read()
    for cpu, base in slices(data):
        if cpu != ARM64:
            continue
        ncmds = struct.unpack("<I", data[base + 16:base + 20])[0]
        at, names = base + 32, []
        for _ in range(ncmds):
            cmd, size = struct.unpack("<2I", data[at:at + 8])
            if cmd & 0x7FFFFFFF in LOADS:
                name = struct.unpack("<I", data[at + 8:at + 12])[0]
                names.append(data[at + name:at + size].split(b"\0")[0].decode())
            at += size
        return names
    return None


def binary(path):
    with open(path, "rb") as f:
        head = f.read(4)
    return head == b"\x7fELF" or head == MAGIC64 or head in FAT


def main():
    mode, top = sys.argv[1], sys.argv[2]
    bad = []
    for folder, _, names in os.walk(top):
        for name in sorted(names):
            path = os.path.join(folder, name)
            if os.path.islink(path) or not binary(path):
                continue
            libs = needed(path)
            if libs is None:
                bad.append(f"{path}: not a Mach-O file for arm64")
            elif mode == "closed":
                bad += [f"{path}: needs {lib}, which is not there" for lib in libs
                        if lib.startswith("@rpath/") and not os.path.isfile(os.path.join(top, lib[7:]))]
    print("\n".join(bad), end="\n" if bad else "")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
