# neomys.font

Font text for Neomys renderers. The renderer-free TrueType core lives in
[`neomys.font.core`](core/README.md); it opens a face through FreeType, bakes coverage bitmaps and
handles metrics, kerning, wrapping and alignment. This package uploads one padded atlas per face and
draws cached glyph quads through the 2D batch. It also owns the built-in 3×5 `BitmapFont` and the
BMFont `FontAtlas`; both stay available unchanged. All renderer font state lives here.

Two atlas modes are available:

- **Bitmap** (default, `mode = .bitmap`) packs RGBA coverage bitmaps at `face.pixel_size`. It is
  small and cheap for fixed-size HUD text. `supersample` can bake larger and scale back.
- **Dynamic** (`mode = .dynamic`) builds one single-channel R8 signed-distance field atlas from a
  larger source size. A fragment shader reconstructs the glyph edge with screen-space derivatives,
  so runtime scale changes stay sharp without rebaking or blurring.

```v
import neomys
import neomys.font as nfont
import neomys.font.core as font

mut face := nfont.load(mut renderer, nfont.Settings{
	face: font.Settings{
		path:       'assets/fonts/DejaVuSans.ttf'
		pixel_size: 22.0
		hinting:    .light
	}
	atlas_size: 1024
	mode:       .dynamic
})!
face.draw_text(mut renderer, 32, 32, 1.0, 'TrueType text', [f32(1), 1, 1, 1]!)!
```

### Icon and Nerd fonts

`nfont.Settings.face` accepts `extra_codepoints []int` and `codepoint_ranges []neomys.font.core.CodepointRange`
in addition to `charset`. Use them to bake private-use glyphs from icon fonts or Nerd Fonts:

```v
mut icons := nfont.load(mut renderer, nfont.Settings{
	face: font.Settings{
		path:             'assets/fonts/icons.ttf'
		pixel_size:       32.0
		charset:          '' // keep the default charset for a patched Nerd Font
		extra_codepoints: [0xE000, 0xF015]
	}
})!
```

Every requested glyph shares the face atlas, so bake the icons the UI needs or raise
`atlas_size` (up to 4096). In bitmap and dynamic modes an icon-only face advances spaces through
the fallback space advance, skips missing icons when no `?` glyph is baked, and draws inked
glyphs from their own atlas cell.

## Dynamic scaling

Dynamic mode is the recommended path when text is drawn at runtime scales (HUD scaling, zoom,
animated titles). Run `./scripts/run_example.sh font_quality` to inspect antialiased sizes from
small HUD text to large display type, with a live scale swatch, a bitmap comparison and a measured
draw-cost comparison (CPU record and frame submit/wait time for the same text block in both modes).
The bundled HUD face can use it directly:

```v
mut hud := nfont.load_default_text_font_dynamic(mut renderer)!
hud.draw_text(mut renderer, 32, 32, 3.0, 'SHARP HUD', [f32(0.9), 0.95, 1.0, 1.0]!)!
```

Or select it with settings:

```v
mut settings := nfont.default_settings()
settings.mode = .dynamic
mut face := nfont.load(mut renderer, settings)!
```

How it works and why it is efficient:

- The face is rasterized once at a 64 px source size (or `face.pixel_size` when larger). Design
  metrics and quads scale back to the requested size, so layout stays in design units.
- One R8 atlas holds every glyph's signed distance. 0.5 is the outline and the stored range spans
  0..1 over `sdf_spread = 4` source pixels on each side. Partial edge coverage from the rasterizer
  refines the distance to subpixel precision, so stems and curves keep smooth edge positions
  instead of snapping to the source pixel grid. Linear filtering with clamp wrapping is enough; no
  mipmaps or runtime repacking are needed.
- Each glyph is one quad in the same 2D batch as rectangles and other textured quads. One extra
  `PipelineKind.sdf_text` pipeline samples the field; `Renderer.draw_sdf_quad` selects it. The
  fragment shader uses `fwidth` and a UV-derived slope floor to keep a linear antialias ramp about
  one pixel wide at normal scales, so thin stems stay crisp and visible even between pixel centers.
  At extreme minification the ramp clamps to the field range so background texels stay transparent.
- Change the draw scale at any time with no extra uploads. A 1024² R8 atlas is 1 MiB on the GPU
  regardless of the scales you use.

Dynamic mode ignores `supersample` and raises `atlas_size` to at least 1024 so the distance field
has room. The atlas is single-channel, so its memory cost is about the same as a 512² RGBA bitmap
atlas. `load_default_text_font` and the default `mode = .bitmap` keep the original fixed-bake
behavior for callers that want it.

## Settings

`nfont.Settings.face` is a `neomys.font.core.Settings`. The rest is renderer policy:

| Field | Meaning |
| --- | --- |
| `mode` | `FontMode.bitmap` (default) or `FontMode.dynamic` signed-distance scaling |
| `atlas_size` | Square atlas edge, 256..4096; bitmap uses RGBA, dynamic uses R8 and needs at least 1024 |
| `atlas_padding` | Transparent border around each glyph: 0..16 design pixels scaled by `supersample` in bitmap mode; 1..16 source-atlas pixels in dynamic mode (minimum 1) |
| `supersample` | Bitmap bake scale, 1..8; bakes at `pixel_size * supersample` and scales drawing back. Ignored in dynamic mode |

`supersample` above 1 in bitmap mode bakes larger glyphs and enables mipmaps. Metrics and drawing
stay in design units, but higher-resolution hinting can shift wrap points slightly. Dynamic mode
does not use hinting-dependent mipmaps; its distance field is resolution-independent at draw time.

## API

| Call | Purpose |
| --- | --- |
| `load(mut r, settings) !Font` | bake, pack and upload a bitmap or dynamic SDF face |
| `default_dynamic_settings() Settings` | bundled HUD settings with dynamic mode and a 1024² atlas |
| `load_default_dynamic(mut r) !Font` | bundled HUD face with dynamic SDF scaling |
| `face.draw_text(mut r, x, y, scale, text, color) !` | line-box top at x, y |
| `face.draw_text_tracking(..., spacing) !` | explicit letter spacing |
| `face.draw_text_aligned(...) !` | align explicit lines in a box |
| `face.draw_text_wrapped(...) !` | wrap to a width |
| `face.draw_text_wrapped_aligned(...) !` | wrap and align in a box |
| `face.text_width`, `text_height`, `wrapped_text_height`, `line_height` | metrics |
| `face.metrics() neomys.font.core.Metrics` | design-space face metrics |
| `face.destroy(mut r) !` | release atlas and face |

`TextFont` is a small HUD wrapper. `load_default_text_font` uses the bundled DejaVu Sans at 7 px
with a 5 px cap and a 6 px line step in bitmap mode. `load_default_text_font_dynamic` keeps the same
7 px design grid and 6 px line step with dynamic SDF scaling; its 64 px source bake measures a
cap close to 5 px. The bundled font and its license are in
[`../assets/fonts/`](../assets/fonts/).

`Renderer.draw_sdf_quad(texture, centre_x, centre_y, half_width, half_height, rotation, uv,
color)` draws a quad from any SDF texture through the same 2D batch. `draw_textured_quad` remains
the plain texture path for bitmap and BMFont faces. The face binds its atlas, so re-bind a texture
before a textured rectangle.

`shrew.gfx` re-exports the common path as `Draw.load_font`, `Draw.load_default_font`,
`Draw.load_default_dynamic_font`, `Draw.draw_font_text`, `Draw.draw_font_text_wrapped_aligned` and
related calls. Pass
`nfont.Settings{mode: .dynamic}` to `Draw.load_font` or `Draw.load_active_font` to select dynamic
scaling. Shrew's default face and `Draw.load_default_font` use the bundled face in dynamic mode;
pass `nfont.default_settings()` to `Draw.load_active_font` for the bitmap atlas.

`nfont.create_bitmap_font` builds the no-asset fallback. `nfont.load_font_atlas` and
`nfont.parse_font_atlas` load authored BMFont `.fnt` files, including multi-page atlases and
glyphs stored in a selected page channel (`chnl`). `nfont.load_font_atlas_memory_pages` loads
multiple embedded pages.

For existing Shrew code, `shrew.font` is a thin compatibility wrapper around `neomys.font.core`.
New code can import `neomys.font.core` directly.
