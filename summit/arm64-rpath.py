#!/usr/bin/env python3
"""Set an RPATH without adding a 64 KiB hole to a Haiku arm64 ELF (summit#563)."""

import struct
import subprocess
import sys


PAGE = 4096
PT_LOAD = 1
ELF_HEADER = struct.Struct("<16sHHIQQQIHHHHHH")
PROGRAM_HEADER = struct.Struct("<IIQQQQQQ")


def loads(file):
    file.seek(0)
    ident, _, machine, _, _, offset, _, _, _, size, count, *_ = ELF_HEADER.unpack(
        file.read(ELF_HEADER.size))
    if ident[:6] != b"\x7fELF\x02\x01" or machine != 183 or size != PROGRAM_HEADER.size:
        raise ValueError(f"{file.name}: expected a little-endian AArch64 ELF64 file")
    for index in range(count):
        pos = offset + index * size
        file.seek(pos)
        kind, _, start, address, _, _, _, alignment = PROGRAM_HEADER.unpack(file.read(size))
        if kind == PT_LOAD:
            yield (start, address), pos + size - 8, alignment


def set_rpath(patchelf, path, rpath):
    # patchelf 0.18 takes the maximum of --page-size and every PT_LOAD
    # alignment. The linker's RELRO padding may already use almost all
    # the space Haiku allows between mappings. Let patchelf put its new
    # segment on the next VM page, then restore the original alignments.
    # It may reorder the headers, so identify segments by offset and VA.
    original = {}
    with open(path, "r+b") as file:
        for key, pos, alignment in loads(file):
            if alignment > PAGE:
                original[key] = alignment
                file.seek(pos)
                file.write(struct.pack("<Q", PAGE))

    subprocess.run([patchelf, "--page-size", str(PAGE), "--force-rpath", "--set-rpath",
                    rpath, path], check=True)
    with open(path, "r+b") as file:
        for key, pos, _ in loads(file):
            if key in original:
                file.seek(pos)
                file.write(struct.pack("<Q", original.pop(key)))
    if original:
        raise ValueError(f"{path}: patchelf moved an original load segment")


if __name__ == "__main__":
    set_rpath(*sys.argv[1:])
