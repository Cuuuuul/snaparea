#!/usr/bin/env python3
"""生成 SnapArea 应用图标（1024px + icns 全套）。"""
import os
import subprocess
import sys

from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "assets")
S = 1024


def rounded_rect_mask(size, radius):
    mask = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(mask)
    d.rounded_rectangle([0, 0, size - 1, size - 1], radius=radius, fill=255)
    return mask


def vertical_gradient(size, top, bottom):
    img = Image.new("RGB", (1, size))
    for y in range(size):
        t = y / max(1, size - 1)
        img.putpixel((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return img.resize((size, size))


def main():
    os.makedirs(ASSETS, exist_ok=True)

    bg = vertical_gradient(S, (46, 52, 66), (14, 16, 22)).convert("RGBA")
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    radius = int(S * 0.225)
    canvas.paste(bg, (0, 0), rounded_rect_mask(S, radius))

    d = ImageDraw.Draw(canvas)

    # 四角选择框
    margin = int(S * 0.245)
    arm = int(S * 0.135)
    width = int(S * 0.052)
    accent = (96, 208, 255, 255)
    for (x0, y0, x1, y1) in (
        (margin, margin, margin, margin),                       # 左上
        (S - margin, margin, S - margin, margin),               # 右上
        (margin, S - margin, margin, S - margin),               # 左下
        (S - margin, S - margin, S - margin, S - margin),       # 右下
    ):
        sx = 1 if x0 < S / 2 else -1
        sy = 1 if y0 < S / 2 else -1
        d.line([(x0, y0), (x0 + sx * arm, y0)], fill=accent, width=width)
        d.line([(x0, y0), (x0, y0 + sy * arm)], fill=accent, width=width)
        r = width // 2
        d.ellipse([x0 - r, y0 - r, x0 + r, y0 + r], fill=accent)

    # 中央圆点
    c = S // 2
    d.ellipse([c - 46, c - 46, c + 46, c + 46], fill=(255, 255, 255, 235))

    icon1024 = os.path.join(ASSETS, "icon_1024.png")
    canvas.save(icon1024)

    iconset = os.path.join(ASSETS, "AppIcon.iconset")
    os.makedirs(iconset, exist_ok=True)
    for size in (16, 32, 64, 128, 256, 512):
        canvas.resize((size, size), Image.LANCZOS).save(
            os.path.join(iconset, f"icon_{size}x{size}.png"))
        canvas.resize((size * 2, size * 2), Image.LANCZOS).save(
            os.path.join(iconset, f"icon_{size}x{size}@2x.png"))

    icns = os.path.join(ASSETS, "AppIcon.icns")
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", icns], check=True)
    print("icon ->", icns)


if __name__ == "__main__":
    sys.exit(main())
