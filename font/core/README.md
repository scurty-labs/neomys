# neomys.font.core

Renderer-free TrueType text. This submodule opens a TTF/OTF through FreeType, bakes a charset into
coverage bitmaps, and handles metrics, kerning, wrapping and alignment. It creates no texture and
does not draw.

```v
import neomys.font.core as font

mut face := font.load(font.Settings{
	path:        'assets/fonts/DejaVuSans.ttf'
	pixel_size:  16.0
	hinting:     .light
	line_height: 19.0
})!
defer {
	face.destroy()
}
assert face.text_width('Hello', 1.0) > 0.0
lines := face.wrap_text('A short paragraph', 180.0, 1.0)
```

`neomys.font` adds the renderer side: it packs the coverage into an atlas and draws glyph quads.
`shrew.font` is a thin compatibility wrapper that re-exports this module for existing Shrew code.

## Settings

| Field | Meaning |
| --- | --- |
| `path` | TTF/OTF file; with `load_memory` it only labels the face in diagnostics |
| `pixel_size` | Rasterization size in pixels |
| `hinting` | `.none`, `.light`, `.normal` or `.mono` |
| `charset` | Characters baked at load; defaults to printable ASCII plus common Latin and marks |
| `extra_codepoints` | Extra codepoints baked with `charset`, such as Nerd Font icons (`[0xE000, 0xF015]`) |
| `codepoint_ranges` | Inclusive `CodepointRange{start, end}` intervals baked with `charset`, for icon fonts and symbol ranges |
| `letter_spacing` | Extra pixels after each glyph |
| `line_spacing` | Multiplier on the line height |
| `line_height` | Line height in pixels; zero uses the face value |
| `tab_width` | Tab advance in space widths |

## API

| Call | Purpose |
| --- | --- |
| `load(settings) !Font` | open a face and bake the charset |
| `load_memory(settings, data) !Font` | open a face from TTF/OTF bytes and bake the charset; safe on worker threads |
| `face.byte_size() u64` | estimated source, glyph and kerning memory |
| `measure(settings) !Metrics` | metrics without baking glyphs |
| `face.glyph(cp) ?Glyph` | one glyph, with 8-bit coverage; falls back to `?` when baked, or none |
| `face.has_glyph(cp) bool` | whether a codepoint is baked into the face |
| `face.space_advance_px() f32` | unscaled space advance, including the fallback for faces without a space glyph |
| `face.glyphs_in_order() []Glyph` | baked glyphs in charset order |
| `face.text_width(text, scale) f32` | widest line, with kerning |
| `face.text_width_tracking(text, scale, spacing) f32` | width with one-off tracking |
| `face.wrap_text(text, width, scale) []string` | greedy word wrap; long words split |
| `face.text_height(text, scale) f32` | explicit-line block height |
| `face.wrapped_text_height(text, width, scale) f32` | wrapped block height |
| `face.line_height(scale) f32` | scaled line step |
| `face.metrics() Metrics` | pixel size, line height, ascender, descender, cap |
| `face.destroy()` | release the FreeType face |

`HAlign` (`.left`, `.center`, `.right`) and `VAlign` (`.top`, `.middle`, `.bottom`) place lines and
blocks. `line_x` and `block_y` are pure position helpers.

### Icon and Nerd fonts

Icon fonts and Nerd Fonts store glyphs in private-use codepoints (`U+E000..U+F8FF` and above).
The default charset does not include those codepoints, so add the icons the UI uses with
`extra_codepoints` or `codepoint_ranges`. An icon-only face can start with an empty `charset`:

```v
mut icons := font.load(font.Settings{
	path:             'assets/fonts/icons.ttf'
	pixel_size:       32.0
	charset:          ''
	extra_codepoints: [0xE000, 0xF015]
	// Or bake a range: codepoint_ranges: [font.CodepointRange{start: 0xE000, end: 0xE0FF}]
})!
defer {
	icons.destroy()
}
assert icons.has_glyph(0xE000)
```

A patched Nerd Font keeps its Latin text in the default charset. Start from `charset: ' '` or the
default charset and add only the icons the UI uses. Every requested glyph is packed into one
atlas: bake a small icon set, or raise `atlas_size` (up to 4096), when loading many icons. Faces
without a space glyph or `?` glyph still advance spaces and skip missing icons without drawing a
replacement box.

FreeType is a system dependency. The C shim in this folder keeps its struct layouts out of V.
