#!/usr/bin/env python3
"""
scrub-edid.py — remove personally-identifying data from an EDID before sharing it.

Removes/neutralizes:
  * numeric serial number (base bytes 12..15)        -> 0
  * manufacture week/year   (base bytes 16..17)       -> 0
  * ASCII "Display Product Serial Number" descriptor  -> 'SCRUBBED'
and recomputes the base-block checksum so the result is still a valid EDID.

Extension blocks are left byte-for-byte intact (their checksums are untouched and stay valid).
Timings, color depth, and DisplayID blocks are NOT changed.

  Usage: ./scrub-edid.py in.bin out.bin
"""
import sys


def fix_checksum(block: bytearray) -> None:
    block[127] = (256 - (sum(block[:127]) & 0xFF)) & 0xFF


def scrub(src: str, dst: str) -> None:
    data = bytearray(open(src, "rb").read())
    if len(data) < 128:
        sys.exit("not an EDID (need at least 128 bytes)")
    base = data[0:128]

    # numeric serial + manufacture date
    for i in range(12, 18):
        base[i] = 0x00

    # serial-number descriptor (tag 0xFF) lives in one of the 4 descriptor slots
    for off in (54, 72, 90, 108):
        if base[off:off + 4] == bytes((0, 0, 0, 0xFF)):
            text = b"SCRUBBED"
            field = bytearray(b"\x20" * 13)
            field[:len(text)] = text
            field[len(text)] = 0x0A  # terminator
            base[off + 5:off + 18] = field
            print(f"  scrubbed serial descriptor at offset {off}")

    fix_checksum(base)
    data[0:128] = base
    open(dst, "wb").write(data)
    print(f"  wrote {dst} ({len(data)} bytes)")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    scrub(sys.argv[1], sys.argv[2])
