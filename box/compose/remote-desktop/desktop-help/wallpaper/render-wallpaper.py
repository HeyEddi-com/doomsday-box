#!/usr/bin/env python3
"""Render the HeyEddi hub wallpaper (1920x1080) from design.md tokens."""
from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

CANVAS = (244, 246, 243)  # hub-canvas #f4f6f3
CANVAS_SOFT = (232, 236, 230)  # hub-canvas-soft
INK = (26, 34, 28)  # hub-ink
MUTED = (92, 107, 98)  # hub-muted
ACCENT = (61, 122, 98)  # hub-accent
ACCENT_SOFT = (213, 230, 220)  # hub-accent-soft

W, H = 1920, 1080
OUT = Path(__file__).with_name("heyeddi-hub.png")

SERIF = "/usr/share/fonts/noto/NotoSerif-SemiBold.ttf"
SANS = "/usr/share/fonts/noto/NotoSans-Medium.ttf"


def load_font(path: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size=size)


def glow(size: tuple[int, int], center: tuple[int, int], radius: int, color: tuple[int, int, int]) -> Image.Image:
    layer = Image.new("RGB", size, CANVAS)
    draw = ImageDraw.Draw(layer)
    cx, cy = center
    draw.ellipse((cx - radius, cy - radius, cx + radius, cy + radius), fill=color)
    return layer.filter(ImageFilter.GaussianBlur(int(radius * 0.45)))


def draw_letters(draw: ImageDraw.ImageDraw, text: str, xy: tuple[float, float], font: ImageFont.FreeTypeFont, fill, tracking: float) -> None:
    x, y = xy
    for ch in text:
        draw.text((x, y), ch, font=font, fill=fill)
        x += font.getlength(ch) + tracking


def draw_box(overlay: Image.Image) -> None:
    """Faint aluminum appliance: vents on the left, moss status LED on the right."""
    layer = Image.new("RGBA", overlay.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    # Sit in the lower-right quadrant; leave the icon field (top-left) clear.
    x0, y0, x1, y1 = 1080, 430, 1760, 720
    r = 36
    ink_a = (*INK, 38)
    accent_a = (*ACCENT, 170)
    d.rounded_rectangle((x0, y0, x1, y1), radius=r, outline=ink_a, width=3)
    d.rounded_rectangle((x0 + 10, y0 + 10, x1 - 10, y1 - 10), radius=r - 8, outline=(*INK, 18), width=1)
    # Vents
    vx = x0 + 48
    for i in range(7):
        yy = y0 + 70 + i * 28
        d.rounded_rectangle((vx, yy, vx + 210, yy + 8), radius=4, fill=(*INK, 28))
    # Status well + LED
    cx, cy = x1 - 120, (y0 + y1) // 2 - 10
    d.ellipse((cx - 38, cy - 38, cx + 38, cy + 38), outline=accent_a, width=4)
    d.ellipse((cx - 10, cy - 10, cx + 10, cy + 10), fill=accent_a)
    # Port under the LED
    d.rounded_rectangle((cx - 22, cy + 52, cx + 22, cy + 68), radius=3, outline=(*INK, 40), width=2)
    overlay.alpha_composite(layer)


def main() -> None:
    img = Image.new("RGB", (W, H), CANVAS)
    img = Image.blend(img, glow((W, H), (280, -40), 820, ACCENT_SOFT), 0.72)
    img = Image.blend(img, glow((W, H), (1680, 980), 640, CANVAS_SOFT), 0.55)

    rgba = img.convert("RGBA")
    draw_box(rgba)

    draw = ImageDraw.Draw(rgba)
    serif = load_font(SERIF, 86)
    sans = load_font(SANS, 22)
    # Wordmark under the appliance — tracked like the hub shell brand.
    draw_letters(draw, "HeyEddi", (1088, 760), serif, (*INK, 230), tracking=6)
    draw_letters(draw, "DOOMSDAY BOX", (1092, 868), sans, (*ACCENT, 210), tracking=7)

    out = rgba.convert("RGB")
    out.save(OUT, "PNG", optimize=True)
    print(f"wrote {OUT} ({OUT.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
