#!/usr/bin/env python3
"""Generate the extension's PNG icons (stdlib only): a rounded dark key with a
white microphone glyph and a green status dot. Run: python3 tools/make_icons.py"""
import os, struct, zlib

def png(w, h, rows):
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + bytes(r) for r in rows)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))

def cover(n, x, y, inside, ss=4):
    """Fraction of pixel (x, y) covered by shape `inside(u, v)` in unit coords."""
    hit = 0
    for i in range(ss):
        for j in range(ss):
            if inside((x + (i + .5) / ss) / n, (y + (j + .5) / ss) / n):
                hit += 1
    return hit / (ss * ss)

def rrect(u, v, x0, y0, x1, y1, r):
    cx = min(max(u, x0 + r), x1 - r); cy = min(max(v, y0 + r), y1 - r)
    return x0 <= u <= x1 and y0 <= v <= y1 and (u - cx) ** 2 + (v - cy) ** 2 <= r * r

def key(u, v):   return rrect(u, v, .04, .04, .96, .96, .2)
def mic(u, v):
    capsule = rrect(u, v, .38, .18, .62, .58, .12)
    d = ((u - .5) ** 2 + (v - .46) ** 2) ** .5
    cradle = .18 <= d <= .235 and v >= .46
    stem = abs(u - .5) <= .03 and .68 <= v <= .8
    base = abs(u - .5) <= .14 and .77 <= v <= .82
    return capsule or cradle or stem or base
def dot(u, v):   return (u - .8) ** 2 + (v - .2) ** 2 <= .1 ** 2

def render(n):
    rows = []
    for y in range(n):
        row = []
        for x in range(n):
            a = cover(n, x, y, key)
            r, g, b = 0x22, 0x26, 0x2e
            m = cover(n, x, y, mic)
            r, g, b = [int(c * (1 - m) + 255 * m) for c in (r, g, b)]
            d = cover(n, x, y, dot)
            r, g, b = [int(c * (1 - d) + t * d) for c, t in zip((r, g, b), (0x2f, 0xd1, 0x5a))]
            row += [r, g, b, int(255 * max(a, d))]
        rows.append(row)
    return png(n, n, rows)

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "icons")
for n in (16, 32, 48, 128):
    with open(os.path.join(out, "icon%d.png" % n), "wb") as f:
        f.write(render(n))
    print("icons/icon%d.png" % n)
