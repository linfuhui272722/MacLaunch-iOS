#!/usr/bin/env python3
"""Generate a minimal valid PNG (solid color) with no external deps.
Usage: gen_png.py <width> <height> <#rrggbb> <output.png>
"""
import struct, sys, zlib

def make_png(w, h, hexcolor):
    r = int(hexcolor[1:3], 16)
    g = int(hexcolor[3:5], 16)
    b = int(hexcolor[5:7], 16)

    def chunk(typ, data):
        return (struct.pack(">I", len(data)) + typ + data +
                struct.pack(">I", zlib.crc32(typ + data) & 0xffffffff))

    sig = b"\x89PNG\r\n\x1a\n"
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)  # 8-bit RGB
    raw = bytearray()
    for _ in range(h):
        raw.append(0)  # filter type 0
        raw.extend(bytes([r, g, b]) * w)
    idat = zlib.compress(bytes(raw), 9)
    return sig + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")

if __name__ == "__main__":
    w, h, color, out = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
    with open(out, "wb") as f:
        f.write(make_png(int(w), int(h), color))
    print(f"wrote {out} ({w}x{h})")
