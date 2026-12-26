module font

import math
import neomys
import os
import neomys.font.core
import time

// The renderer side of TrueType text: pack the core coverage bitmaps into one RGBA atlas, upload
// it once, and draw cached glyph quads through the 2D batch. The face and its atlas are owned by
// one Font and must stay on one thread.
//
// The font core decides glyph metrics, kerning, wrapping and alignment. This module adds only the
// texture, UVs and quads.

// FontMode selects how glyphs are stored and sampled. bitmap bakes coverage into an RGBA atlas at
// face.pixel_size and scales the bitmap at draw time. dynamic builds a signed-distance field atlas
// once from a larger source size and antialiases every glyph in the shader, so runtime scale
// changes stay sharp without rebaking. BitmapFont and the BMFont atlas remain separate systems.
pub enum FontMode {
	bitmap
	dynamic
}

// Settings controls one loaded face and its atlas. face holds the TrueType settings; the remaining
// fields belong to this renderer. supersample bakes glyphs at a larger size and scales them back,
// so text keeps its design-space size and stays crisp when scaled up. mode selects the bitmap or
// signed-distance dynamic path; dynamic ignores supersample and uses sdf_source_pixel_size.
pub struct Settings {
pub mut:
	face          core.Settings
	atlas_size    int      = 1024
	atlas_padding int      = 2
	supersample   f32      = 1.0
	mode          FontMode = .bitmap
}

// The signed-distance mode bakes glyph outlines at least this large so curves, corners and
// subpixel edge coverage have enough source detail. sdf_spread is the stored distance range on
// each side of the outline, in source pixels; a one-pixel source border keeps bilinear sampling
// away from the atlas edge. batch_sdf.frag mirrors sdf_spread as its shader constant and must
// change with it.
const sdf_source_pixel_size = 64.0
const sdf_spread = 4.0

struct UV {
	u0 f32
	v0 f32
	u1 f32
	v1 f32
}

// Font is a loaded TrueType face and its cached glyph atlas texture. Draw text through its methods
// and release the atlas with Font.destroy before destroying the renderer.
pub struct Font {
pub mut:
	texture neomys.Texture
mut:
	face       core.Font
	uvs        map[int]UV
	bake_scale f32      = 1.0
	mode       FontMode = .bitmap
	sdf_border int
}

// blank_atlas starts with white transparent texels. White RGB keeps linear glyph-edge filtering
// from producing a dark fringe; the alpha channel carries the coverage.
fn blank_atlas(size int) []u8 {
	mut pixels := []u8{len: size * size * 4}
	for i := 0; i < pixels.len; i += 4 {
		pixels[i] = 255
		pixels[i + 1] = 255
		pixels[i + 2] = 255
		pixels[i + 3] = 0
	}
	return pixels
}

// load bakes a face and packs its glyphs into one padded atlas. Bitmap mode uploads RGBA coverage;
// dynamic mode uploads a single-channel signed-distance field. Loading is blocking and meant for
// setup.
pub fn load(mut renderer neomys.Renderer, settings Settings) !Font {
	return load_inner(mut renderer, settings) or {
		debug_log('${settings.face.path} · ${err}')
		return err
	}
}

// distance_transform_1d computes min_j ((i - j)^2 + f[j]) in linear time for one row or column.
// It is the Felzenszwalb-Huttenlocher squared Euclidean distance transform used by the SDF baker.
fn distance_transform_1d(f []f64, n int) []f64 {
	mut d := []f64{len: n}
	mut v := []int{len: n}
	mut z := []f64{len: n + 1}
	mut k := 0
	v[0] = 0
	z[0] = -1e20
	z[1] = 1e20
	for q in 1 .. n {
		mut s := f64(0)
		for {
			p := v[k]
			s = ((f[q] + f64(q * q)) - (f[p] + f64(p * p))) / f64(2 * (q - p))
			if s <= z[k] {
				k--
			} else {
				break
			}
		}
		k++
		v[k] = q
		z[k] = s
		z[k + 1] = 1e20
	}
	k = 0
	for q in 0 .. n {
		for z[k + 1] < f64(q) {
			k++
		}
		p := v[k]
		diff := q - p
		d[q] = f64(diff * diff) + f[p]
	}
	return d
}

// distance_to_seeds returns the Euclidean pixel distance from every grid cell to the nearest cell
// whose seed flag is true. Grids are row-major, width wide and height tall.
fn distance_to_seeds(seeds []bool, width int, height int) []f32 {
	mut grid := []f64{len: width * height}
	for i in 0 .. grid.len {
		grid[i] = if seeds[i] { 0.0 } else { 1e20 }
	}
	mut col := []f64{len: height}
	for x in 0 .. width {
		for y in 0 .. height {
			col[y] = grid[y * width + x]
		}
		d := distance_transform_1d(col, height)
		for y in 0 .. height {
			grid[y * width + x] = d[y]
		}
	}
	mut row := []f64{len: width}
	mut out := []f32{len: width * height}
	for y in 0 .. height {
		for x in 0 .. width {
			row[x] = grid[y * width + x]
		}
		d := distance_transform_1d(row, width)
		for x in 0 .. width {
			out[y * width + x] = f32(math.sqrt(d[x]))
		}
	}
	return out
}

// sdf_glyph_pixels builds one padded signed-distance field cell from a coverage bitmap. The glyph
// bitmap sits inside a border of zero-distance texels; 0.5 is the outline, higher values are ink
// and lower values are outside. Partial edge coverage from the rasterizer refines the boundary
// to subpixel precision so stem and edge positions do not snap to the source pixel grid.
// Distances are clamped to the spread and packed into one byte.
fn sdf_glyph_pixels(pixels []u8, w int, h int, spread int, border int) []u8 {
	gw := w + border * 2
	gh := h + border * 2
	mut inside := []bool{len: gw * gh}
	for y in 0 .. h {
		for x in 0 .. w {
			if pixels[y * w + x] >= 128 {
				inside[(y + border) * gw + x + border] = true
			}
		}
	}
	mut outside_seeds := []bool{len: gw * gh}
	for i in 0 .. inside.len {
		outside_seeds[i] = !inside[i]
	}
	dist_to_inside := distance_to_seeds(inside, gw, gh)
	dist_to_outside := distance_to_seeds(outside_seeds, gw, gh)
	mut field := []u8{len: gw * gh}
	range_f := f32(spread)
	for y in 0 .. gh {
		for x in 0 .. gw {
			i := y * gw + x
			gx := x - border
			gy := y - border
			mut signed := if inside[i] {
				dist_to_outside[i] - 0.5
			} else {
				0.5 - dist_to_inside[i]
			}
			if gx >= 0 && gx < w && gy >= 0 && gy < h {
				coverage := pixels[gy * w + gx]
				if coverage > 0 && coverage < 255 {
					// One source pixel of coverage spans one source pixel of distance, so the
					// fractional glyph area gives the signed edge offset at the pixel center.
					signed = f32(coverage) / 255.0 - 0.5
				}
			}
			if signed > range_f {
				signed = range_f
			}
			if signed < -range_f {
				signed = -range_f
			}
			value := 0.5 + signed / (2.0 * range_f)
			mut byte_value := u8(int(value * 255.0 + 0.5))
			if value <= 0.0 {
				byte_value = 0
			}
			if value >= 1.0 {
				byte_value = 255
			}
			field[i] = byte_value
		}
	}
	return field
}

fn load_inner(mut renderer neomys.Renderer, settings Settings) !Font {
	started := time.now()
	use_sdf := settings.mode == .dynamic
	supersample := if use_sdf {
		f32(1.0)
	} else if settings.supersample < 1.0 {
		f32(1.0)
	} else if settings.supersample > 8.0 {
		f32(8.0)
	} else {
		settings.supersample
	}
	mut face_settings := settings.face
	mut bake_scale := 1.0 / supersample
	mut border := 0
	if use_sdf && settings.face.pixel_size > 0.0 {
		// Bake the outline at a high source size, then scale metrics and quads back to the
		// requested design size so layout stays in design pixels at every runtime scale.
		design_size := settings.face.pixel_size
		source_size := if design_size > sdf_source_pixel_size {
			design_size
		} else {
			f32(sdf_source_pixel_size)
		}
		ratio := source_size / design_size
		face_settings.pixel_size = source_size
		face_settings.letter_spacing = settings.face.letter_spacing * ratio
		if settings.face.line_height > 0.0 {
			face_settings.line_height = settings.face.line_height * ratio
		}
		bake_scale = 1.0 / ratio
		border = int(sdf_spread) + 1
	} else if supersample > 1.0 {
		face_settings.pixel_size *= supersample
		face_settings.letter_spacing *= supersample
		if face_settings.line_height > 0.0 {
			face_settings.line_height *= supersample
		}
	}
	face := core.load(face_settings)!
	mut f := Font{
		face:       face
		bake_scale: bake_scale
		mode:       settings.mode
		sdf_border: border
	}
	mut ok := false
	defer {
		if !ok {
			f.cleanup(mut renderer)
		}
	}
	requested_atlas := if settings.atlas_size < 256 || settings.atlas_size > 4096 {
		1024
	} else {
		settings.atlas_size
	}
	// A distance field carries spread around every glyph, so its atlas needs at least 1024².
	atlas_size := if use_sdf && requested_atlas < 1024 { 1024 } else { requested_atlas }
	padding_setting := if settings.atlas_padding < 0 {
		0
	} else if settings.atlas_padding > 16 {
		16
	} else {
		settings.atlas_padding
	}
	padding := if use_sdf {
		if padding_setting < 1 { 1 } else { padding_setting }
	} else {
		int(math.ceil(f32(padding_setting) * supersample))
	}
	mut pixels := if use_sdf {
		[]u8{len: atlas_size * atlas_size}
	} else {
		blank_atlas(atlas_size)
	}
	mut pen_x := padding
	mut pen_y := padding
	mut row_height := 0
	mut packed_glyphs := 0
	mut packed_area := 0
	mut used_rows := padding
	for glyph in face.glyphs_in_order() {
		raw_w := glyph.width
		raw_h := glyph.height
		if raw_w > 0 && raw_h > 0 {
			cell_w := if use_sdf { raw_w + border * 2 } else { raw_w }
			cell_h := if use_sdf { raw_h + border * 2 } else { raw_h }
			if cell_w + padding * 2 > atlas_size || cell_h + padding * 2 > atlas_size {
				debug_log('glyph U+${glyph.codepoint:04X} ${cell_w}x${cell_h} px is too large for a ${atlas_size}² atlas')
				return error('glyph U+${glyph.codepoint:04X} is too large for the atlas')
			}
			if pen_x + cell_w + padding > atlas_size {
				pen_x = padding
				pen_y += row_height + padding
				row_height = 0
			}
			if pen_y + cell_h + padding > atlas_size {
				debug_log('atlas ${atlas_size}² is full at ${packed_glyphs} glyphs; increase atlas_size or reduce pixel_size')
				return error('font atlas is full; increase atlas_size, reduce pixel_size or bake fewer glyphs')
			}
			if use_sdf {
				field := sdf_glyph_pixels(glyph.pixels, raw_w, raw_h, int(sdf_spread), border)
				for y in 0 .. cell_h {
					for x in 0 .. cell_w {
						pixels[(pen_y + y) * atlas_size + pen_x + x] = field[y * cell_w + x]
					}
				}
			} else {
				for y in 0 .. raw_h {
					for x in 0 .. raw_w {
						alpha := glyph.pixels[y * raw_w + x]
						if alpha > 0 {
							i := ((pen_y + y) * atlas_size + pen_x + x) * 4
							pixels[i] = 255
							pixels[i + 1] = 255
							pixels[i + 2] = 255
							pixels[i + 3] = alpha
						}
					}
				}
			}
			f.uvs[glyph.codepoint] = UV{
				u0: f32(pen_x) / f32(atlas_size)
				v0: f32(pen_y) / f32(atlas_size)
				u1: f32(pen_x + cell_w) / f32(atlas_size)
				v1: f32(pen_y + cell_h) / f32(atlas_size)
			}
			packed_glyphs++
			packed_area += cell_w * cell_h
			if pen_y + cell_h > used_rows {
				used_rows = pen_y + cell_h
			}
			pen_x += cell_w + padding
			if cell_h > row_height {
				row_height = cell_h
			}
		}
	}
	upload_started := time.now()
	options := if use_sdf {
		neomys.TextureOptions{
			filter:  .linear
			mipmaps: false
			wrap:    .clamp
			format:  .r8_unorm
		}
	} else {
		neomys.TextureOptions{
			filter:  .linear
			mipmaps: supersample > 1.0
			wrap:    .clamp
		}
	}
	f.texture = renderer.create_texture_with_options(u32(atlas_size), u32(atlas_size), pixels,
		options)!
	upload_ms := f32(time.since(upload_started).microseconds()) / 1000.0
	elapsed := f32(time.since(started).microseconds()) / 1000.0
	mode_label := if use_sdf { 'SDF' } else { 'bitmap' }
	debug_log('atlas ${os.file_name(face.path)} · ${mode_label} · ${atlas_size}² · ${packed_glyphs} packed · ${used_rows}/${atlas_size} rows · ${padding} px pad · ${f.uvs.len} UVs · ${elapsed:.2f} ms')
	debug_log('atlas path ${os.abs_path(face.path)} · ${packed_area} cell px² · rows ${used_rows}/${atlas_size} · upload ${upload_ms:.2f} ms · ${elapsed:.2f} ms')
	ok = true
	return f
}

// metrics returns the design-space size, line box and cap measurements.
pub fn (f &Font) metrics() core.Metrics {
	m := f.face.metrics()
	bs := f.bake_scale
	return core.Metrics{
		pixel_size:  m.pixel_size * bs
		line_height: m.line_height * bs
		ascender:    m.ascender * bs
		descender:   m.descender * bs
		cap_height:  m.cap_height * bs
		cap_top:     m.cap_top * bs
	}
}

// core_scale converts a design-space scale to the baked core face scale.
fn (f &Font) core_scale(scale f32) f32 {
	return scale * f.bake_scale
}

// design_spacing converts a baked-pixel spacing to design pixels.
fn (f &Font) design_spacing(spacing f32) f32 {
	return spacing * f.bake_scale
}

// core_spacing converts a design-pixel spacing to baked pixels.
fn (f &Font) core_spacing(spacing f32) f32 {
	return spacing / f.bake_scale
}

// line_height returns the scaled line advance.
pub fn (f &Font) line_height(scale f32) f32 {
	return f.face.line_height(f.core_scale(scale))
}

// text_width returns the widest line at a scale.
pub fn (f &Font) text_width(text string, scale f32) f32 {
	return f.face.text_width(text, f.core_scale(scale))
}

// text_ink_bounds returns the visible ink edges of the first line at a scale, relative to the
// pen start. Use it to center display type by its ink instead of its advance width.
pub fn (f &Font) text_ink_bounds(text string, scale f32) (f32, f32) {
	return f.face.text_ink_bounds(text, f.core_scale(scale))
}

// text_ink_vertical_bounds returns the visible ink top and bottom of the first line at a scale,
// relative to the cap-top y used by text_scaled.
pub fn (f &Font) text_ink_vertical_bounds(text string, scale f32) (f32, f32) {
	return f.face.text_ink_vertical_bounds(text, f.core_scale(scale))
}

// text_height returns the explicit-line block height.
pub fn (f &Font) text_height(text string, scale f32) f32 {
	return f.face.text_height(text, f.core_scale(scale))
}

// wrapped_text_height returns the wrapped block height in a column.
pub fn (f &Font) wrapped_text_height(text string, max_width f32, scale f32) f32 {
	return f.face.wrapped_text_height(text, max_width, f.core_scale(scale))
}

// wrap_text breaks text to a column width.
pub fn (f &Font) wrap_text(text string, max_width f32, scale f32) []string {
	return f.face.wrap_text(text, max_width, f.core_scale(scale))
}

// draw_text places the top-left of the first line box at (x, y). Newlines advance by the scaled
// line height; tabs use the face tab width.
pub fn (f &Font) draw_text(mut r neomys.Renderer, x f32, y f32, scale f32, text string,
	color [4]f32) ! {
	spacing := f.design_spacing(f.face.default_letter_spacing())
	return f.draw_text_tracking(mut r, x, y, scale, text, color, spacing)
}

// draw_text_tracking draws with an explicit letter spacing in design pixels.
pub fn (f &Font) draw_text_tracking(mut r neomys.Renderer, x f32, y f32, scale f32, text string,
	color [4]f32, spacing f32) ! {
	if text.len == 0 || scale <= 0.0 {
		return
	}
	s := f.core_scale(scale)
	spacing_baked := f.core_spacing(spacing)
	line_step := f.face.line_height(s)
	metrics := f.face.metrics()
	mut pen_x := x
	mut pen_y := y
	mut previous := u32(0)
	mut have_previous := false
	for ch in text.runes() {
		cp := int(ch)
		if cp == 10 {
			pen_x = x
			pen_y += line_step
			have_previous = false
			continue
		}
		if cp == 9 {
			pen_x += (f.face.tab_advance() + spacing_baked) * s
			have_previous = false
			continue
		}
		if cp == 13 || cp < 32 {
			continue
		}
		if cp == 32 && !f.face.has_glyph(32) {
			pen_x += (f.face.space_advance_px() + spacing_baked) * s
			have_previous = false
			continue
		}
		glyph := f.face.glyph(cp) or { continue }
		if have_previous {
			pen_x += f.face.kerning(previous, glyph.index) * s
		}
		if glyph.width > 0 && glyph.height > 0 {
			// Blank glyphs such as space have no atlas cell, so only look up UVs for inked glyphs.
			if uv := f.uvs[glyph.codepoint] {
				if f.mode == .dynamic {
					// The SDF cell extends beyond the glyph box by the stored border. Draw the whole
					// padded cell so the shader can antialias the outer edge at any runtime scale.
					border_px := f32(f.sdf_border)
					quad_x := pen_x + (f32(glyph.left) - border_px) * s
					quad_y := pen_y + (metrics.ascender - (f32(glyph.top) + border_px)) * s
					w := (f32(glyph.width) + border_px * 2.0) * s
					h := (f32(glyph.height) + border_px * 2.0) * s
					r.draw_sdf_quad(&f.texture, quad_x + w * 0.5, quad_y + h * 0.5, w * 0.5,
						h * 0.5, 0.0, [uv.u0, uv.v0, uv.u1, uv.v1]!, color)!
				} else {
					quad_x := pen_x + f32(glyph.left) * s
					quad_y := pen_y + (metrics.ascender - f32(glyph.top)) * s
					w := f32(glyph.width) * s
					h := f32(glyph.height) * s
					r.draw_textured_quad(&f.texture, quad_x + w * 0.5, quad_y + h * 0.5,
						w * 0.5, h * 0.5, 0.0, [uv.u0, uv.v0, uv.u1, uv.v1]!, color, .alpha)!
				}
			}
		}
		pen_x += (glyph.advance + spacing_baked) * s
		previous = glyph.index
		have_previous = true
	}
}

// draw_text_aligned draws explicit lines inside a box.
pub fn (f &Font) draw_text_aligned(mut r neomys.Renderer, x f32, y f32, width f32, height f32,
	scale f32, text string, color [4]f32, h_align core.HAlign, v_align core.VAlign) ! {
	return f.draw_lines_aligned(mut r, x, y, width, height, scale, text.split('\n'), color,
		h_align, v_align)
}

// draw_text_wrapped wraps to max_width and draws from the top-left of the block.
pub fn (f &Font) draw_text_wrapped(mut r neomys.Renderer, x f32, y f32, max_width f32,
	scale f32, text string, color [4]f32) ! {
	height := f.wrapped_text_height(text, max_width, scale)
	return f.draw_text_wrapped_aligned(mut r, x, y, max_width, height, scale, text, color,
		.left, .top)
}

// draw_text_wrapped_aligned wraps to a box, aligns each line, and aligns the line block.
pub fn (f &Font) draw_text_wrapped_aligned(mut r neomys.Renderer, x f32, y f32, width f32,
	height f32, scale f32, text string, color [4]f32, h_align core.HAlign, v_align core.VAlign) ! {
	lines := f.wrap_text(text, width, scale)
	return f.draw_lines_aligned(mut r, x, y, width, height, scale, lines, color, h_align,
		v_align)
}

fn (f &Font) draw_lines_aligned(mut r neomys.Renderer, x f32, y f32, width f32, height f32,
	scale f32, lines []string, color [4]f32, h_align core.HAlign, v_align core.VAlign) ! {
	line_step := f.line_height(scale)
	block_height := f32(lines.len) * line_step
	mut line_y := v_align.block_y(y, height, block_height)
	for line in lines {
		if line != '' {
			line_x := h_align.line_x(x, width, f.text_width(line, scale))
			f.draw_text(mut r, line_x, line_y, scale, line, color)!
		}
		line_y += line_step
	}
}

fn (mut f Font) cleanup(mut r neomys.Renderer) {
	if f.texture.width > 0 {
		r.destroy_texture(mut f.texture) or {}
	}
	f.face.destroy()
}

// destroy releases the atlas and the TrueType face. Call it before renderer.destroy.
pub fn (mut f Font) destroy(mut r neomys.Renderer) ! {
	f.cleanup(mut r)
}
