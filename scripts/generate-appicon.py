#!/usr/bin/env python3
"""Generate the BetterShot Mobile iOS app icon.

A bold minimal shutter mark on deep charcoal: six thick aperture blades
(five bone white, one warm accent) around a solid accent center dot, with
a subtle vertical gradient for depth. Rendered as a 1024x1024 truecolor
RGB PNG with no alpha channel, supersampled for crisp edges.

Stdlib only (zlib + struct), so it runs anywhere.
"""
import struct
import sys
import zlib
from pathlib import Path

SIZE = 1024
SUPERSAMPLE = 3  # 3x3 = 9 samples per pixel

CHARCOAL_TOP = (0x17, 0x18, 0x1C)
CHARCOAL_BOTTOM = (0x21, 0x24, 0x2A)
BONE = (0xF2, 0xF3, 0xF5)
ACCENT = (0xFF, 0x9F, 0x0A)

RING_OUTER = 340.0
RING_INNER = 262.0
BLADE_SPAN = 46.0  # degrees each blade covers
BLADE_COUNT = 6
CENTER_DOT = 62.0


def _bg(y: float) -> tuple:
    """Subtle vertical charcoal gradient."""
    t = y / (SIZE - 1)
    return tuple(round(a + (b - a) * t) for a, b in zip(CHARCOAL_TOP, CHARCOAL_BOTTOM))


def blade_color(angle_deg: float) -> tuple:
    """The blade centered at -90 degrees (top) carries the accent color."""
    for k in range(BLADE_COUNT):
        center = -90.0 + k * (360.0 / BLADE_COUNT)
        delta = (angle_deg - center + 180.0) % 360.0 - 180.0
        if abs(delta) <= BLADE_SPAN / 2:
            return ACCENT if k == 0 else BONE
    return None


def sample(px: float, py: float) -> tuple:
    """One supersample: mark color at (px, py), or the background."""
    dx = px - SIZE / 2
    dy = py - SIZE / 2
    r = (dx * dx + dy * dy) ** 0.5
    if r <= CENTER_DOT:
        return ACCENT
    if RING_INNER <= r <= RING_OUTER:
        import math
        angle = math.degrees(math.atan2(-dy, dx))  # screen angle, 0 = right, CCW
        color = blade_color(angle)
        if color is not None:
            return color
    return _bg(py)


def render() -> bytes:
    rows = bytearray()
    half = SIZE / 2
    step = 1.0 / SUPERSAMPLE
    for y in range(SIZE):
        row = bytearray((0,))
        for x in range(SIZE):
            r = g = b = 0
            for sy in range(SUPERSAMPLE):
                py = y + (sy + 0.5) * step
                for sx in range(SUPERSAMPLE):
                    px = x + (sx + 0.5) * step
                    c = sample(px, py)
                    r += c[0]
                    g += c[1]
                    b += c[2]
            n = SUPERSAMPLE * SUPERSAMPLE
            row += bytes((r // n, g // n, b // n))
        rows += row
    return bytes(rows)


def write_png(path: Path, pixels: bytes) -> None:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return (struct.pack(">I", len(data)) + tag + data
                + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF))

    ihdr = struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0)  # 8-bit truecolor RGB
    png = (b"\x89PNG\r\n\x1a\n"
           + chunk(b"IHDR", ihdr)
           + chunk(b"IDAT", zlib.compress(pixels, 9))
           + chunk(b"IEND", b""))
    path.write_bytes(png)


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else ".")
    out = root / "BetterShotMobile/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
    out.parent.mkdir(parents=True, exist_ok=True)
    write_png(out, render())
    print(f"wrote {out} ({out.stat().st_size} bytes, {SIZE}x{SIZE} RGB, no alpha)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
