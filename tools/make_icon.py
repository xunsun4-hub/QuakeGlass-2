#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成应用图标（QuakeGlass/Assets.xcassets/AppIcon.appiconset）。

需要 Pillow：pip install pillow
用法：python3 tools/make_icon.py
"""

import json
import math
import os

from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "QuakeGlass", "Assets.xcassets")
ICONSET = os.path.join(ASSETS, "AppIcon.appiconset")

SCALE = 2            # 先按 2 倍尺寸绘制再缩小，边缘更平滑
BASE = 1024
SIZE = BASE * SCALE


def s(value):
    return int(round(value * SCALE))


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(3))


def rounded_mask(box, radius):
    mask = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(mask).rounded_rectangle(box, radius=radius, fill=255)
    return mask


def draw_icon():
    # macOS 图标的通用网格：1024 画布里放 824×824 的圆角矩形，四周各留 100。
    box = (s(100), s(100), s(924), s(924))
    radius = s(185)
    mask = rounded_mask(box, radius)

    canvas = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))

    # 投影
    shadow_mask = rounded_mask((box[0], box[1] + s(12), box[2], box[3] + s(12)), radius)
    shadow_mask = shadow_mask.filter(ImageFilter.GaussianBlur(s(18)))
    shadow = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    shadow.putalpha(shadow_mask.point(lambda v: int(v * 0.35)))
    canvas = Image.alpha_composite(canvas, shadow)

    # 背景：自上而下的深蓝到青色渐变
    top, bottom = (16, 46, 92), (10, 122, 140)
    gradient = Image.new("RGB", (1, SIZE))
    for y in range(SIZE):
        t = min(1.0, max(0.0, (y - box[1]) / float(box[3] - box[1])))
        gradient.putpixel((0, y), lerp(top, bottom, t))
    background = gradient.resize((SIZE, SIZE)).convert("RGBA")
    background.putalpha(mask)
    canvas = Image.alpha_composite(canvas, background)

    # 同心圆（震中向外扩散的示意）
    rings = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    ring_draw = ImageDraw.Draw(rings)
    cx, cy = s(512), s(512)
    for ring_radius, alpha, width in ((330, 46, 14), (235, 84, 16), (140, 140, 18)):
        r = s(ring_radius)
        ring_draw.ellipse((cx - r, cy - r, cx + r, cy + r), outline=(255, 255, 255, alpha), width=s(width))
    rings.putalpha(Image.composite(rings.getchannel("A"), Image.new("L", (SIZE, SIZE), 0), mask))
    canvas = Image.alpha_composite(canvas, rings)

    # 地震波形：平静 → 小幅初动 → 大幅主震 → 衰减
    wave = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    wave_draw = ImageDraw.Draw(wave)
    amplitudes = [0, 0, 6, -10, 14, -22, 30, -44, 150, -230, 250, -190, 140, -96, 64, -40, 24, -14, 8, -4, 0, 0]
    left, right = 170.0, 854.0
    step = (right - left) / (len(amplitudes) - 1)
    points = [(s(left + i * step), s(512 - a)) for i, a in enumerate(amplitudes)]
    line_width = s(24)
    wave_draw.line(points, fill=(255, 255, 255, 255), width=line_width, joint="curve")
    half = line_width // 2
    for (x, y) in (points[0], points[-1]):
        wave_draw.ellipse((x - half, y - half, x + half, y + half), fill=(255, 255, 255, 255))
    for (x, y) in points[1:-1]:
        wave_draw.ellipse((x - half, y - half, x + half, y + half), fill=(255, 255, 255, 255))
    canvas = Image.alpha_composite(canvas, wave)

    # 震中圆点
    dot = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    dot_draw = ImageDraw.Draw(dot)
    r_outer, r_inner = s(46), s(30)
    dot_draw.ellipse((cx - r_outer, cy - r_outer, cx + r_outer, cy + r_outer), fill=(255, 255, 255, 255))
    dot_draw.ellipse((cx - r_inner, cy - r_inner, cx + r_inner, cy + r_inner), fill=(255, 90, 54, 255))
    canvas = Image.alpha_composite(canvas, dot)

    # 顶部一层很淡的高光，带一点玻璃质感
    highlight = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    highlight_draw = ImageDraw.Draw(highlight)
    highlight_draw.ellipse((s(-200), s(-520), s(1224), s(430)), fill=(255, 255, 255, 26))
    highlight.putalpha(Image.composite(highlight.getchannel("A"), Image.new("L", (SIZE, SIZE), 0), mask))
    canvas = Image.alpha_composite(canvas, highlight)

    return canvas.resize((BASE, BASE), Image.LANCZOS)


def main():
    os.makedirs(ICONSET, exist_ok=True)
    master = draw_icon()

    entries = []
    for points in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            pixels = points * scale
            name = f"icon_{points}x{points}{'@2x' if scale == 2 else ''}.png"
            master.resize((pixels, pixels), Image.LANCZOS).save(os.path.join(ICONSET, name), optimize=True)
            entries.append({
                "filename": name,
                "idiom": "mac",
                "scale": f"{scale}x",
                "size": f"{points}x{points}",
            })

    with open(os.path.join(ICONSET, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump({"images": entries, "info": {"author": "xcode", "version": 1}}, f, indent=2)
        f.write("\n")
    with open(os.path.join(ASSETS, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump({"info": {"author": "xcode", "version": 1}}, f, indent=2)
        f.write("\n")
    print("图标已生成：", os.path.relpath(ICONSET, ROOT))


if __name__ == "__main__":
    main()
