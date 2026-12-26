#!/usr/bin/env python3
"""Build a polished labeled contact sheet PNG from a directory of screenshots."""

from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


def load_font(paths: list[str], size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    for path in paths:
        if Path(path).exists():
            return ImageFont.truetype(path, size=size)
    return ImageFont.load_default()


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: render_contact_sheet.py IMAGE_DIR OUTPUT_PNG", file=sys.stderr)
        return 2
    directory, output = Path(sys.argv[1]), Path(sys.argv[2])
    images = sorted(directory.glob("*.png"))
    if not images:
        return 0

    cols = 4
    thumb_w, thumb_h = 360, 203
    gap_x, gap_y = 18, 22
    pad_x, pad_y = 26, 26
    label_h = 30
    rows = (len(images) + cols - 1) // cols
    width = pad_x * 2 + cols * thumb_w + (cols - 1) * gap_x
    height = pad_y * 2 + rows * (thumb_h + label_h) + (rows - 1) * gap_y

    sheet = Image.new("RGB", (width, height), "#0b1020")
    draw = ImageDraw.Draw(sheet)
    for y in range(height):
        mix = y / float(max(1, height - 1))
        r = int(8 + (22 - 8) * mix)
        g = int(13 + (30 - 13) * mix)
        b = int(28 + (58 - 28) * mix)
        draw.line([(0, y), (width, y)], fill=(r, g, b))

    label_font = load_font(
        [
            "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
            "/usr/share/fonts/liberation/LiberationSans-Bold.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
        ],
        18,
    )
    for index, path in enumerate(images):
        col = index % cols
        row = index // cols
        x = pad_x + col * (thumb_w + gap_x)
        y = pad_y + row * (thumb_h + label_h + gap_y)
        draw.rounded_rectangle(
            [x - 3, y - 3, x + thumb_w + 3, y + thumb_h + label_h + 1],
            radius=12,
            fill="#101a30",
            outline="#26385f",
            width=1,
        )
        try:
            with Image.open(path) as source:
                source = source.convert("RGB")
                source.thumbnail((thumb_w, thumb_h), Image.Resampling.LANCZOS)
                ox = x + (thumb_w - source.width) // 2
                oy = y + (thumb_h - source.height) // 2
                sheet.paste(source, (ox, oy))
        except Exception as err:  # keep the contact sheet usable if one image is bad
            draw.text((x + 10, y + 10), f"image error: {err}", font=label_font, fill="#ff8b7a")
        name = path.stem
        bbox = draw.textbbox((0, 0), name, font=label_font)
        tw = bbox[2] - bbox[0]
        draw.text((x + (thumb_w - tw) // 2, y + thumb_h + 7), name, font=label_font, fill="#f4e8cf")

    output.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(output)
    print(f"wrote {output} ({len(images)} images)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
