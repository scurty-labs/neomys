# 07 — Text and fonts

[← 06 PBR models and materials](06-pbr-models-and-materials.md) | [Tutorial index](README.md) | [08 Custom pipelines →](08-custom-pipelines.md)

![Tutorial 07 preview: text panel with three font styles](files/07-text/preview.png)

**What you will build.** A window with a small text panel. It shows three ways to draw text in
Neomys:

1. the built-in **3 × 5 bitmap font** that needs no font file,
2. the bundled **dynamic SDF TrueType HUD face**, and
3. a larger **22 px dynamic SDF TrueType face** with a pulsing colour, wrapped text, and a
   centered line in a box.

Text belongs to the 2D batch. You draw it inside an open view frame, after any 3D geometry. The
complete program is in [`files/07-text/main.v`](files/07-text/main.v).

## Before you start

You need chapter 01 for the window and frame loop and chapter 02 for 2D drawing with `draw_rect`.
Text uses the same 2D batch as rectangles and triangles, and it always draws after 3D geometry.

> **Font dependencies.** The TrueType path uses FreeType. Neomys ships the renderer-free core as
> `neomys.font.core`; `neomys.font` imports it and links `-lfreetype`, so the build host needs the
> FreeType development headers and library. On Debian/Ubuntu that package is `libfreetype-dev`.
> The tutorial uses the bundled DejaVu Sans file in the Neomys module, so no font file downloads
> are needed.

## Step 1: Import the font module

`neomys.font` is a submodule of the renderer. Import it with the short alias `nfont`, which is
the convention in the examples and docs:

```v
module main

import math
import os
import time
import neomys
import neomys.font as nfont
```

The code uses `math` for the pulsing colour and `time` for a smooth animation. `os` and `time`
also handle the frame argument and pacing, like the earlier tutorials.

## Step 2: Create the window, renderer and view

This step uses the same pattern as chapter 01:

```v
	mut window := neomys.create_window('neomys tutorial 07 - text', width, height)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.024, 0.035, 1.0]!
	})!
```

The clear colour is a dark blue-gray. It gives the light text contrast.

## Step 3: Create the built-in bitmap font

The tiny bitmap font is a 3 × 5 pixel font drawn in 4 × 6 cells. It contains `A–Z`, `0–9`, and the
symbols `. , : - / % = _ ( ) * +`. Lowercase input becomes uppercase. Other characters advance the
cursor without ink.

```v
	// Built-in 3x5 bitmap font. It needs no font file: the atlas is generated and uploaded once.
	mut bitmap := nfont.create_bitmap_font(mut renderer)!
	defer {
		// BitmapFont owns its texture directly; destroy it before the renderer.
		renderer.destroy_texture(mut bitmap.texture) or {}
	}
```

`create_bitmap_font` builds a tiny atlas texture and uploads it once. It is a good fallback when no
font asset is available, and a good choice for a small debug overlay.

A `BitmapFont` has two main methods:

| Method | What it does |
| --- | --- |
| `draw_text(mut renderer, x, y, scale, text, color)` | Queues glyph quads with the top-left corner at `(x, y)` |
| `text_width(text, scale)` | Returns the width in pixels (`text.len * 4 * scale`) |

## Step 4: Create the bundled HUD face

The default TrueType design grid is DejaVu Sans at 7 px with a 5 px cap height and a 6 px line
step in bitmap mode. Dynamic mode keeps the same layout and measures about a 5.1 px cap. The small
`TextFont` wrapper keeps the top-edge layout used by the built-in bitmap font. That makes it easy
to replace bitmap HUD text without moving every line.

This tutorial selects **dynamic signed-distance field (SDF) scaling**. The glyph atlas is baked
once from a higher-resolution outline, and the fragment shader rebuilds a sharp edge at any draw
scale. Nothing is rebaked or uploaded when the scale changes.

```v
	// Bundled default face through the small HUD wrapper. Dynamic mode keeps DejaVu Sans at the
	// same 7 px design size and 6 px line step while SDF glyphs stay sharp at any draw scale.
	mut hud := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		hud.destroy(mut renderer) or {}
	}
```

`TextFont` methods are:

| Method | What it does |
| --- | --- |
| `draw_text(mut renderer, x, y, scale, text, color)` | Draws with `y` at the top of the capital letters |
| `text_width(text, scale)` | Returns the width in design pixels |
| `line_height(scale)` | Returns the line step in design pixels |
| `metrics()` | Returns the face metrics value |
| `destroy(mut renderer)` | Releases the atlas and the TrueType face |

`load_default_text_font_dynamic` reads the bundled DejaVu Sans file from the installed Neomys
module at `neomys/assets/fonts/DejaVuSans.ttf`. A copied or linked Neomys module finds it
automatically. If you copy individual source files without `assets/fonts`, use `nfont.load` with
your own font path.

The original fixed-bake path is still available: `nfont.load_default_text_font` and
`nfont.default_settings()` use `mode = .bitmap`. The built-in 3 × 5 `BitmapFont` and BMFont `.fnt`
atlases are separate systems and stay available too.

## Step 5: Create a larger face with custom settings

`nfont.default_settings()` returns the settings that `load_default_text_font` uses. You can change
the face size, line height and atlas size before calling `nfont.load`. This gives a separate larger
face without touching the HUD face.

```v
	// A larger TrueType face with the full nfont.Settings API. default_settings() points at the
	// bundled DejaVu Sans file; change pixel_size and line_height for display text and select
	// dynamic mode for sharp runtime scaling.
	mut settings := nfont.default_settings()
	settings.face.pixel_size = 22.0
	settings.face.line_height = 28.0
	settings.atlas_size = 1024
	settings.mode = .dynamic
	mut title := nfont.load(mut renderer, settings)!
	defer {
		title.destroy(mut renderer) or {}
	}
```

The important settings fields are:

| Field | Meaning |
| --- | --- |
| `face.path` | Path to a `.ttf` or `.otf` file. `default_settings()` fills the bundled path |
| `face.pixel_size` | Glyph design size in pixels |
| `face.line_height` | Line step in pixels; `0` uses the font's own metrics |
| `face.charset` | Characters to bake. The default covers printable ASCII and common Latin symbols |
| `face.hinting` | `.none`, `.light`, `.normal` or `.mono` |
| `mode` | `.bitmap` for fixed RGBA coverage, or `.dynamic` for signed-distance runtime scaling |
| `atlas_size` | Square atlas edge in pixels, clamped to 256–4096; dynamic mode uses R8 and at least 1024 |
| `atlas_padding` | Transparent border around each glyph, clamped to 0–16; bitmap scales it by `supersample`, dynamic uses source-atlas pixels with a minimum of 1 |
| `supersample` | Bitmap-mode bake scale, 1–8; ignored in dynamic mode |

A face bakes its `charset` at load time. If you need a character outside the default set, add it
to `settings.face.charset` at setup and load a new face. You pay for every baked glyph, so a large
charset at a large size needs a larger atlas. In dynamic mode the face bakes at a 64 px source size
(or `face.pixel_size` when larger) and stores distance values in one R8 atlas, so runtime scale
changes need no reload or extra atlas memory.

## Step 6: Measure text before drawing

Both `TextFont` and `nfont.Font` return measurements in design pixels at a given scale. Use them
to align panels or center labels:

```v
	// Metrics and widths are useful before placing text. They are in design pixels at scale 1.
	println('HUD line height: ${hud.line_height(1.0):.1f} px')
	println('title line height: ${title.line_height(1.0):.1f} px, width of NEOMYS: ${title.text_width('NEOMYS', 1.0):.1f} px')
```

Neomys also prints startup diagnostics. The measurement lines are:

```text
HUD line height: 6.0 px
title line height: 28.0 px, width of NEOMYS: 93.5 px
```

`text_width` includes kerning and returns the width of the widest line. `text_height` measures
explicit lines (text with `\n`). `wrapped_text_height` measures text after wrapping to a column
width.

## Step 7: Draw the panel

Draw solid rectangles **before** any text. A font draw call binds its own atlas texture through the
2D batch. If you call `draw_rect` after a font draw, the rectangle can sample the font atlas instead
of a solid colour. Keep all untextured shapes first, then all text.

```v
		t := f32(time.since(started).seconds())
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		w := f32(renderer.width)
		// Draw solid panels before glyphs. Font draw calls bind their own atlas texture, so
		// keep untextured 2D rectangles first in the frame.
		renderer.draw_rect(20, 16, w - 40, 48, [f32(0.055), 0.085, 0.14, 0.92]!)!
		renderer.draw_rect(20, 76, 360, 190, [f32(0.035), 0.045, 0.065, 0.9]!)!
		renderer.draw_rect(20, 276, 360, 2, [f32(0.22), 0.38, 0.55, 1.0]!)!

		// Built-in bitmap font: uppercase only, 4x6 cells, scale 2 makes each glyph 8x12 px.
		bitmap.draw_text(mut renderer, 32, 32, 2.0, 'BITMAP 3X5 SCORE 1200', [
			f32(1.0),
			0.86,
			0.5,
			1.0,
		])!
		// HUD face: TextFont.draw_text keeps the bitmap font's top-edge layout.
		hud.draw_text(mut renderer, 32, 62, 2.0, 'HUD DEJAVU 7 PX - SCORE 1200', [
			f32(0.75),
			0.88,
			1.0,
			1.0,
		])!

		// Larger face with a pulsing tint, wrapped text, and a centered line in a box.
		pulse := 0.7 + 0.3 * f32(math.sin(f64(t * 2.0)))
		title.draw_text(mut renderer, 32, 86, 1.0, 'NEOMYS TEXT', [f32(1.0), pulse, 0.35, 1.0])!
		title.draw_text_wrapped(mut renderer, 32, 128, 300, 1.0,
			'Words wrap to the column width. Each line uses the scaled line height.',
			[f32(0.86), 0.9, 0.96, 1.0])!
		title.draw_text_wrapped_aligned(mut renderer, 32, 224, 300, 34, 1.0,
			'Centered in the box', [f32(0.65), 0.95, 0.75, 1.0], .center, .middle)!

		renderer.end_view(mut frame_view)!
```

The next paragraphs explain each draw call.

### The three draw styles

**Bitmap text.**
`bitmap.draw_text(mut renderer, 32, 32, 2.0, 'BITMAP 3X5 SCORE 1200', color)` draws uppercase
pixels from the generated atlas. Scale `2.0` makes every glyph 8 × 12 pixels. The text starts at
`x = 32`, `y = 32`.

**HUD face.**
`hud.draw_text(...)` draws the 7 px DejaVu Sans face with the `TextFont` wrapper and dynamic SDF
scaling. The wrapper shifts the baseline so `y` is the top edge of the capital letters, matching
the bitmap font. Scale `2.0` draws at 14 px nominal size with a 12 px line step, and the shader
keeps the glyph edges sharp.

**Display face and wrapping.**
`title` is an `nfont.Font` in dynamic mode. Its `draw_text` uses the top of the line box as `y`, so
the first character cell starts at `y = 86`. The calls then show the layout helpers:

| Call | Layout |
| --- | --- |
| `draw_text` | Draws explicit lines from `(x, y)`. Newlines move down by the line height |
| `draw_text_wrapped(mut r, x, y, max_width, scale, text, color)` | Wraps words to `max_width` and draws from the top-left |
| `draw_text_wrapped_aligned(mut r, x, y, width, height, scale, text, color, h_align, v_align)` | Wraps and aligns each line inside the box |
| `draw_text_aligned(mut r, x, y, width, height, scale, text, color, h_align, v_align)` | Aligns explicit lines inside the box |

The horizontal alignment values are `.left`, `.center` and `.right`. The vertical alignment values
are `.top`, `.middle` and `.bottom`. V infers the enum types from the method parameters, so you do
not need to import the alignment types by name.

`draw_text_wrapped_aligned` measures the wrapped lines before placing them. The box starts at
`(32, 224)` and is `300` wide and `34` tall. `.center` centers each line horizontally; `.middle`
centers the line block vertically inside the box.

## Step 8: Build and run

From the repository root:

```sh
v -d x11 -o /tmp/tutorial-07 shrew/neomys/tutorials/files/07-text/main.v
/tmp/tutorial-07          # close the window to quit
/tmp/tutorial-07 120      # render 120 frames then exit
```

This chapter opens an X11 window. Compile with `-d x11` on a desktop with X11 development files.

Expected console output:

```text
HUD line height: 6.0 px
title line height: 28.0 px, width of NEOMYS: 93.0 px
rendered 120 text frames
```

Expected window: two dark panels. The top bar shows the gold bitmap HUD text. The panel below shows
the pale blue HUD line, the larger "NEOMYS TEXT" with a warm pulsing tint, a wrapped paragraph,
and the green centered line inside its box. The pulsing tint uses elapsed seconds so it changes at
the same speed on any frame rate.

## Try it

1. Change `settings.face.pixel_size` to `14.0` and `line_height` to `18.0`. The wrapped paragraph
   fits more words per line. Print `title.metrics()` to see the new cap height and line metrics.
2. Change the alignment call to `.right, .bottom` and make the box wider. The text moves to the
   lower-right corner.
3. Add a newline to a `draw_text` string: `'LINE ONE\nLINE TWO'`. The second line advances by the
   scaled `line_height`.
4. Draw a debug label with only `bitmap`. It needs no FreeType font file and is fast to create.
5. Compare `settings.mode = .dynamic` with `settings.mode = .bitmap`: draw the same face at
   scale `4.0`. Dynamic mode keeps the glyph edge sharp with one R8 SDF atlas and no rebake.
   In bitmap mode, `settings.supersample = 2.0` is still available as a fixed bake boost.
6. Add a dark rectangle behind a label before drawing text if you need a solid backdrop. Keep it
   before the font call.

## Rules and gotchas

- **Draw text inside an open frame.** Every `draw_text` call goes through the 2D batch between
  `begin_view` and `end_view`. It draws after 3D geometry.
- **Draw solid rectangles before fonts.** Font calls bind their atlas texture. A later untextured
  rectangle can sample the wrong texture unless you bind a white texture again.
- **Destroy each font before the renderer.** `BitmapFont` owns `font.texture`, so call
  `renderer.destroy_texture(mut bitmap.texture)`. `TextFont` and `nfont.Font` use `destroy`.
- **Fonts are single-threaded.** A face owns FreeType state and an atlas. Keep it on one thread.
- **A face bakes its charset once.** Characters outside `charset` do not appear. Reload the face
  with a larger charset to add them.
- **Atlas size has limits.** Each face packs all glyphs into one square `atlas_size` from 256 to
  4096. Dynamic mode raises the minimum to 1024 and uses a single R8 distance field. A full atlas
  returns an error that names the cause; increase `atlas_size` or reduce `pixel_size`/charset.
- **Scale is a multiplier.** `Font.draw_text` puts the top of the first line box at `y`.
  `TextFont.draw_text` puts the top of capital letters at `y`, matching the bitmap font.
- **FreeType is required at build time.** The package `neomys.font` links the system FreeType
  library and needs its development headers.
- **Keep the bundled font with the Neomys module.** `default_settings()` resolves
  `neomys/assets/fonts/DejaVuSans.ttf` from the installed module. If you copy individual files,
  copy `assets/fonts` too or load your own face with `nfont.load`.

The full program with comments is [`files/07-text/main.v`](files/07-text/main.v). Read
[14 — Assets and fonts](../doc/14-assets-and-fonts.md) for the complete font API, including BMFont
`.fnt` atlases, tracking, and the `shrew.gfx` facade wrappers.

[← 06 PBR models and materials](06-pbr-models-and-materials.md) | [Tutorial index](README.md) | [08 Custom pipelines →](08-custom-pipelines.md)
