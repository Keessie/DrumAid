#!/usr/bin/env python3
"""Draws the DrumAid app icon: a bass drum seen from the front with two drumsticks crossed in front of it.

The colours come from DrumAid/Theme.swift. Renders at 2x supersampling and downsamples to 1024x1024 RGB
(no alpha - iOS app icons must not have one) into DrumAid/Assets.xcassets/AppIcon.appiconset/AppIcon.png.

Run:  python3 tools/make_app_icon.py
"""

import math
import os

from PIL import Image, ImageDraw

SS = 2                      # supersampling factor
SIZE = 1024 * SS            # work at 2048, downsample to 1024
C = SIZE / 2                # centre

# Theme.swift palette (0-255)
CHARCOAL = (22, 23, 25)     # background
SURFACE = (35, 36, 40)      # subtle disc behind the drum
CREAM = (241, 235, 220)     # drumhead
CREAM_DARK = (214, 203, 178)
CREAM_SHADOW = (206, 193, 166)
MAPLE = (217, 160, 101)     # stick shafts, kick shell
BRONZE = (209, 139, 64)
COPPER = (184, 101, 59)
CHROME = (176, 181, 190)
CHROME_LIGHT = (210, 214, 222)
OUTLINE = (48, 36, 26)      # dark brown outline around the sticks


def k(px: float) -> float:
    """Theme-space pixel (1024 grid) -> supersampled pixel."""
    return px * SS


def stick_points(angle_deg: float, half_len: float):
    """Endpoints of one stick through the centre, angle measured from horizontal."""
    a = math.radians(angle_deg)
    dx, dy = math.cos(a) * k(half_len), math.sin(a) * k(half_len)
    return (C - dx, C - dy), (C + dx, C + dy)


def draw_stick(draw: ImageDraw.ImageDraw, angle_deg: float, half_len: float,
               shaft_w: float, bead_r: float, shadow_dy: float = 0.0,
               outline_only: bool = False, shadow_color=CREAM_SHADOW):
    (x0, y0), (x1, y1) = stick_points(angle_deg, half_len)
    if shadow_dy:
        x0, y0, x1, y1 = x0, y0 + k(shadow_dy), x1, y1 + k(shadow_dy)
    if outline_only:
        draw.line([x0, y0, x1, y1], fill=OUTLINE, width=int(k(shaft_w + 14)))
        for (px, py) in ((x0, y0), (x1, y1)):
            draw.ellipse([px - k(bead_r + 7), py - k(bead_r + 7),
                          px + k(bead_r + 7), py + k(bead_r + 7)], fill=OUTLINE)
        return
    # shaft
    draw.line([x0, y0, x1, y1], fill=MAPLE, width=int(k(shaft_w)))
    # beads (tip and butt) in copper with a thin dark rim
    for (px, py) in ((x0, y0), (x1, y1)):
        draw.ellipse([px - k(bead_r), py - k(bead_r), px + k(bead_r), py + k(bead_r)], fill=COPPER)
        draw.ellipse([px - k(bead_r), py - k(bead_r), px + k(bead_r), py + k(bead_r)],
                     outline=OUTLINE, width=int(k(4)))


def main() -> None:
    img = Image.new("RGB", (SIZE, SIZE), CHARCOAL)
    draw = ImageDraw.Draw(img)

    # subtle disc behind the drum so the rim reads against the background
    r = k(470)
    draw.ellipse([C - r, C - r, C + r, C + r], fill=SURFACE)

    # bass drum from the front: shell edge (copper), hoop (chrome), head (cream)
    for radius, color in ((352, COPPER), (322, CHROME), (300, CREAM)):
        rr = k(radius)
        draw.ellipse([C - rr, C - rr, C + rr, C + rr], fill=color)

    # lugs on the shell ring: short bright radial bars, evenly spaced
    for i in range(10):
        a = math.radians(i * 36.0 + 18.0)
        r_in, r_out = k(326), k(348)
        x0, y0 = C + math.cos(a) * r_in, C + math.sin(a) * r_in
        x1, y1 = C + math.cos(a) * r_out, C + math.sin(a) * r_out
        draw.line([x0, y0, x1, y1], fill=CHROME_LIGHT, width=int(k(20)))

    # head detail: a thin ring and a small centre patch, like a printed head logo
    rr = k(284)
    draw.ellipse([C - rr, C - rr, C + rr, C + rr], outline=CREAM_DARK, width=int(k(6)))
    rr = k(96)
    draw.ellipse([C - rr, C - rr, C + rr, C + rr], outline=CREAM_DARK, width=int(k(5)))

    # crossed drumsticks in front of the head: shadows first, then outlined sticks
    angle, half_len, shaft_w, bead_r = 26.0, 368.0, 28.0, 25.0
    draw_stick(draw, -angle, half_len, shaft_w, bead_r, shadow_dy=20)
    draw_stick(draw, angle, half_len, shaft_w, bead_r, shadow_dy=20)
    draw_stick(draw, -angle, half_len, shaft_w, bead_r, outline_only=True)
    draw_stick(draw, angle, half_len, shaft_w, bead_r, outline_only=True)
    draw_stick(draw, -angle, half_len, shaft_w, bead_r)
    draw_stick(draw, angle, half_len, shaft_w, bead_r)

    out = img.resize((1024, 1024), Image.LANCZOS).convert("RGB")

    here = os.path.dirname(os.path.abspath(__file__))
    dest = os.path.join(here, "..", "DrumAid", "Assets.xcassets", "AppIcon.appiconset", "AppIcon.png")
    dest = os.path.normpath(dest)
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    out.save(dest, optimize=True)
    print(f"wrote {dest} ({out.size[0]}x{out.size[1]}, mode {out.mode})")


if __name__ == "__main__":
    main()