#!/usr/bin/env python3
"""Render a polished terminal-output card PNG for a headless Neomys example."""

from __future__ import annotations

import argparse
import textwrap
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


def load_font(paths: list[str], size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    for path in paths:
        if Path(path).exists():
            return ImageFont.truetype(path, size=size)
    return ImageFont.load_default()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--title", required=True)
    parser.add_argument("--command", required=True)
    parser.add_argument("--log", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--accent", default="#5ec8ff")
    parser.add_argument("--clean", choices=["none", "enumerate", "bench"], default="none")
    args = parser.parse_args()

    width, height = 1280, 720
    image = Image.new("RGB", (width, height), "#0b1020")
    draw = ImageDraw.Draw(image)

    # Deep twilight gradient backdrop.
    for y in range(height):
        mix = y / float(height - 1)
        r = int(9 + (24 - 9) * mix)
        g = int(14 + (32 - 14) * mix)
        b = int(30 + (62 - 30) * mix)
        draw.line([(0, y), (width, y)], fill=(r, g, b))

    # Window frame and title bar.
    draw.rounded_rectangle([28, 24, width - 28, height - 24], radius=18, fill="#0f1628", outline="#2b3a5e", width=2)
    draw.rectangle([30, 26, width - 30, 82], fill="#131d34")
    draw.line([(30, 82), (width - 30, 82)], fill="#2b3a5e", width=1)
    for i, colour in enumerate(["#ff7f6e", "#f7c56b", "#6fe0a8"]):
        cx = 58 + i * 26
        draw.ellipse([cx - 7, 47, cx + 7, 61], fill=colour)
    title_font = load_font(
        [
            "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
            "/usr/share/fonts/liberation/LiberationSans-Bold.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
        ],
        18,
    )
    draw.text((152, 44), args.title, font=title_font, fill="#f7ecd4")
    accent = args.accent
    draw.rounded_rectangle([width - 220, 40, width - 54, 68], radius=11, fill="#1b2946")
    badge_box = draw.textbbox((0, 0), "Neomys example", font=title_font)
    badge_w = badge_box[2] - badge_box[0]
    draw.text((width - 54 - 18 - badge_w, 45), "Neomys example", font=title_font, fill=accent)

    mono_paths = [
        "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
        "/usr/share/fonts/liberation/LiberationMono-Regular.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
        "/usr/share/fonts/noto/NotoSansMono-Regular.ttf",
    ]
    prompt_font = load_font(mono_paths, 21)
    draw.text((56, 104), f"$ {args.command}", font=prompt_font, fill="#f7c56b")

    log_text = Path(args.log).read_text(errors="replace").strip()
    raw_lines = [line.rstrip() for line in log_text.splitlines()] or ["(no output)"]

    if args.clean == "enumerate":
        compact: list[str] = []
        extensions: list[str] = []
        for line in raw_lines:
            if line.startswith("  VK_"):
                extensions.append(line.strip())
                continue
            if extensions:
                shown = ", ".join(extensions[:3])
                compact.append(f"  {shown}, … ({len(extensions)} extensions)")
                extensions = []
            compact.append(line)
        if extensions:
            shown = ", ".join(extensions[:3])
            compact.append(f"  {shown}, … ({len(extensions)} extensions)")
        raw_lines = compact
    elif args.clean == "bench":
        compact = []
        for line in raw_lines:
            if line.startswith("Neomys:"):
                if any(token in line for token in
                       ("selected score", "headless device ready", "headless ·", "headless:", "memory ·")):
                    compact.append(line)
                continue
            if line.strip():
                compact.append(line)
        raw_lines = compact or ["(no output)"]

    # Wrap lines to the terminal width, then choose the largest readable font that fits.
    font_size = 24
    while True:
        output_font = load_font(mono_paths, font_size)
        char_width = draw.textlength("M", font=output_font) or 1
        columns = max(20, int((width - 130) / char_width))
        wrapped: list[str] = []
        for line in raw_lines:
            parts = textwrap.wrap(line, width=columns, replace_whitespace=False, drop_whitespace=False) or [""]
            wrapped.extend(parts)
        line_height = int(font_size * 1.55)
        max_lines = (height - 206) // line_height
        if len(wrapped) <= max_lines or font_size <= 12:
            break
        font_size -= 1

    visible = wrapped[:max_lines]
    hidden = len(wrapped) - len(visible)
    y = 146
    for line in visible:
        colour = "#e8eefc"
        upper = line.upper()
        if any(token in upper for token in ("DEVICE", "LOADER", "RENDERED", "AVERAGE", "OK")):
            colour = accent
        elif line.strip().startswith(("queue", "heap", "instance", "api")):
            colour = "#9fb4d8"
        draw.text((56, y), line, font=output_font, fill=colour)
        y += line_height
    if hidden > 0:
        draw.text((56, y), f"… {hidden} more line(s)", font=output_font, fill="#7f93b8")

    footer_font = load_font(
        [
            "/usr/share/fonts/TTF/DejaVuSans.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
            "/usr/share/fonts/liberation/LiberationSans-Regular.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
        ],
        15,
    )
    draw.text((56, height - 60), "captured from the current tree  ·  Neomys examples",
              font=footer_font, fill="#63779c")
    draw.rectangle([29, height - 30, width - 29, height - 27], fill=accent)
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    image.save(output)
    print(f"wrote {output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
