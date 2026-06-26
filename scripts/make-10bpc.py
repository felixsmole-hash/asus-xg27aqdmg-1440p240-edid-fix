#!/usr/bin/env python3
"""
make-10bpc.py — flip a working 8 bpc EDID to 10 bpc (or back), recomputing the base checksum.

On the XG27AQDMG, the only difference between the 8-bit and 10-bit EDIDs is the "color bit
depth" field in the base block's Video Input Definition byte (offset 20) plus the checksum:

    offset 20 high nibble:  0b101 (0xA?) = 8 bpc      0b110 (0xB?) = 10 bpc

i.e. byte 20:  0xA5 (8 bpc)  <->  0xB5 (10 bpc)   (low nibble = digital interface = DisplayPort)

Whether 10 bpc actually works at 1440p@240 depends on your GPU engaging DSC — see the README.

  Usage: ./make-10bpc.py in.bin out.bin [8|10]      (default target = 10)
"""
import sys


def fix_checksum(block: bytearray) -> None:
    block[127] = (256 - (sum(block[:127]) & 0xFF)) & 0xFF


def set_depth(src: str, dst: str, bpc: int) -> None:
    data = bytearray(open(src, "rb").read())
    vid = data[20]
    if not (vid & 0x80):
        sys.exit("base block is not a digital EDID (offset 20 bit7 not set)")
    # bits 6..4 encode color bit depth: 1=6bpc,2=8bpc,3=10bpc,4=12bpc...
    code = {6: 0b001, 8: 0b010, 10: 0b011, 12: 0b100}[bpc]
    data[20] = (vid & 0x8F) | (code << 4)
    fix_checksum(data)  # only base block changed
    open(dst, "wb").write(data)
    print(f"  set {bpc} bpc: offset20 {vid:#04x} -> {data[20]:#04x}, base checksum -> {data[127]:#04x}")
    print(f"  wrote {dst} ({len(data)} bytes)")


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    target = int(sys.argv[3]) if len(sys.argv) == 4 else 10
    set_depth(sys.argv[1], sys.argv[2], target)
