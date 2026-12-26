module font

import neomys
import os
import time

// BMFont text atlases: real advances, kerning, line metrics and one or more PNG pages.
//
// The built-in 3x5 `BitmapFont` stays as the zero-asset fallback. This loader is for authored
// faces baked by `tools/bake_font.py` in the game repository: the `.fnt` text file describes
// integer glyph rectangles and advances, and the PNG pages hold glyph coverage so a draw call can
// tint them.
//
// The loader supports glyph ids by Unicode codepoint, multiple pages, per-glyph page ids, and
// channel-encoded glyphs: `chnl` 1=blue, 2=green, 4=red, 8=alpha and 15=all channels. Packed
// atlases store glyphs in separate channels of one page. The loader extracts the selected channel
// into a white page with coverage in alpha for each page/channel pair a glyph uses.

// FontChannel names the RGBA channel that holds a glyph's coverage in its page image.
pub enum FontChannel {
	red
	green
	blue
	alpha
}

// One glyph rectangle in the atlas page. Offsets are from the pen position (xoffset) and from
// the top of the line (yoffset) in unscaled atlas pixels. Zero-size glyphs (space) carry only an
// advance. channel is the resolved page channel that holds the glyph coverage.
pub struct FontGlyph {
pub:
	id       int
	x        int
	y        int
	width    int
	height   int
	xoffset  int
	yoffset  int
	xadvance int
	page     int
	channel  FontChannel
}

// Parsed `.fnt` contents. Kept separate from the textures so the atlas can be parsed and measured
// without a neomys.Renderer (tests, tooling, pre-asset layout). page_files is indexed by page id.
pub struct FontAtlasData {
pub mut:
	face        string
	size        f32
	line_height f32
	base        f32
	scale_w     int
	scale_h     int
	page_files  []string
	glyphs      map[int]FontGlyph
	kernings    map[u64]int
}

// The vertical metrics a UI needs to align a line box and a capital letter. All values are in
// unscaled atlas pixels: multiply by the draw scale.
pub struct FontMetrics {
pub:
	line_height f32
	base        f32
	// Top of a capital letter, measured from the top of the line.
	cap_top f32
	// Height of a capital letter (the ink, not the line box).
	cap_height f32
}

// FontAtlasTexture pairs one BMFont page and coverage channel with its uploaded texture. The
// texture has white RGB and coverage in alpha so draw_text can tint glyphs. An atlas has one entry
// per page/channel pair its glyphs use.
pub struct FontAtlasTexture {
pub mut:
	page    int
	channel FontChannel
	texture neomys.Texture
}

// FontAtlas pairs parsed BMFont data with its uploaded page textures. Draw text with draw_text and
// release it with FontAtlas.destroy.
pub struct FontAtlas {
pub mut:
	textures []FontAtlasTexture
	data     FontAtlasData
}

// Parses a BMFont text file. The page image is not touched; see load_font_atlas for that.
pub fn parse_font_atlas(text string) !FontAtlasData {
	started := time.now()
	mut data := FontAtlasData{}
	mut have_common := false
	mut default_channel := FontChannel.alpha
	mut pages := 1
	mut declared_chars := -1
	mut glyph_count := 0
	for raw_line in text.split_into_lines() {
		line := raw_line.trim_space()
		if line == '' || line.starts_with('#') {
			continue
		}
		if line.starts_with('info ') {
			fields := fnt_fields(line)
			data.face = fields['face'] or { '' }
			data.size = fnt_f32_or(fields, 'size', 0.0)
			continue
		}
		if line.starts_with('common ') {
			fields := fnt_fields(line)
			data.line_height = f32(fnt_int_required(fields, 'lineHeight', 'common')!)
			data.base = f32(fnt_int_required(fields, 'base', 'common')!)
			data.scale_w = fnt_int_required(fields, 'scaleW', 'common')!
			data.scale_h = fnt_int_required(fields, 'scaleH', 'common')!
			pages = fnt_int_or(fields, 'pages', 1)!
			if pages < 1 {
				return error('font atlas: common pages must be positive')
			}
			packed := fnt_int_or(fields, 'packed', 0)!
			if packed != 0 && packed != 1 {
				return error('font atlas: packed must be 0 or 1')
			}
			alpha_chnl := fnt_int_or(fields, 'alphaChnl', 0)!
			red_chnl := fnt_int_or(fields, 'redChnl', 4)!
			green_chnl := fnt_int_or(fields, 'greenChnl', 4)!
			blue_chnl := fnt_int_or(fields, 'blueChnl', 4)!
			if alpha_chnl < 0 || alpha_chnl > 4 {
				return error('font atlas: alphaChnl must be 0..4')
			}
			if red_chnl < 0 || red_chnl > 4 {
				return error('font atlas: redChnl must be 0..4')
			}
			if green_chnl < 0 || green_chnl > 4 {
				return error('font atlas: greenChnl must be 0..4')
			}
			if blue_chnl < 0 || blue_chnl > 4 {
				return error('font atlas: blueChnl must be 0..4')
			}
			default_channel = font_default_channel(alpha_chnl, red_chnl, green_chnl, blue_chnl)
			if data.line_height <= 0.0 {
				return error('font atlas: common lineHeight must be positive')
			}
			if data.scale_w <= 0 || data.scale_h <= 0 {
				return error('font atlas: common scaleW/scaleH must be positive')
			}
			data.page_files = []string{len: pages}
			have_common = true
			continue
		}
		if line.starts_with('page ') {
			if !have_common {
				return error('font atlas: page line before common')
			}
			fields := fnt_fields(line)
			page_id := fnt_int_or(fields, 'id', 0)!
			if page_id < 0 || page_id >= pages {
				return error('font atlas: page ${page_id} is outside 0..${pages - 1}')
			}
			if data.page_files[page_id] != '' {
				return error('font atlas: page ${page_id} is declared twice')
			}
			data.page_files[page_id] = fields['file'] or { '' }
			continue
		}
		if line.starts_with('chars ') {
			fields := fnt_fields(line)
			declared_chars = fnt_int_or(fields, 'count', -1)!
			continue
		}
		if line.starts_with('char ') {
			fields := fnt_fields(line)
			chnl := fnt_int_or(fields, 'chnl', 15)!
			if chnl < 0 || chnl > 15 {
				return error('font atlas: char chnl ${chnl} is outside 0..15')
			}
			glyph := FontGlyph{
				id:       fnt_int_required(fields, 'id', 'char')!
				x:        fnt_int_required(fields, 'x', 'char')!
				y:        fnt_int_required(fields, 'y', 'char')!
				width:    fnt_int_required(fields, 'width', 'char')!
				height:   fnt_int_required(fields, 'height', 'char')!
				xoffset:  fnt_int_required(fields, 'xoffset', 'char')!
				yoffset:  fnt_int_required(fields, 'yoffset', 'char')!
				xadvance: fnt_int_required(fields, 'xadvance', 'char')!
				page:     fnt_int_or(fields, 'page', 0)!
				channel:  font_channel_from_chnl(chnl, default_channel)
			}
			if glyph.id < 0 {
				return error('font atlas: char id ${glyph.id} is invalid')
			}
			if glyph.page < 0 || glyph.page >= pages {
				return error('font atlas: char ${glyph.id} is on page ${glyph.page}, only pages 0..${pages - 1} exist')
			}
			if glyph.width < 0 || glyph.height < 0 {
				return error('font atlas: char ${glyph.id} has a negative size')
			}
			if glyph.width > 0 && glyph.height > 0 {
				if glyph.x < 0 || glyph.y < 0 || glyph.x + glyph.width > data.scale_w
					|| glyph.y + glyph.height > data.scale_h {
					return error('font atlas: char ${glyph.id} lies outside the ${data.scale_w}x${data.scale_h} page')
				}
			}
			if glyph.id in data.glyphs {
				debug_log('BMFont char U+${glyph.id:04X} is declared twice')
				return error('font atlas: char ${glyph.id} is declared twice')
			}
			data.glyphs[glyph.id] = glyph
			glyph_count++
			continue
		}
		if line.starts_with('kernings ') {
			continue
		}
		if line.starts_with('kerning ') {
			fields := fnt_fields(line)
			first := fnt_int_required(fields, 'first', 'kerning')!
			second := fnt_int_required(fields, 'second', 'kerning')!
			amount := fnt_int_required(fields, 'amount', 'kerning')!
			if amount != 0 {
				data.kernings[font_pair_key(first, second)] = amount
			}
			continue
		}
	}
	if !have_common {
		return error('font atlas: no common line (not a BMFont text file)')
	}
	if declared_chars >= 0 && declared_chars != glyph_count {
		debug_log('BMFont chars count says ${declared_chars}, parsed ${glyph_count}')
		return error('font atlas: chars count says ${declared_chars}, parsed ${glyph_count}')
	}
	if data.glyphs.len == 0 {
		debug_log('BMFont has no glyphs')
		return error('font atlas: no glyphs')
	}
	debug_log('BMFont ${if data.face == '' { 'unnamed' } else { data.face }} · ${data.page_files.len} page(s) · ${data.scale_w}x${data.scale_h} · ${data.glyphs.len} glyphs · ${data.kernings.len} kern pairs · line ${data.line_height:.0f} px · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return data
}

// Picks the channel that chnl=15 or a missing chnl refers to, based on the common channel
// descriptions: 0=glyph, 1=outline, 2=glyph+outline, 3=zero, 4=one.
fn font_default_channel(alpha_chnl int, red_chnl int, green_chnl int, blue_chnl int) FontChannel {
	if alpha_chnl == 0 {
		return .alpha
	}
	if red_chnl == 0 {
		return .red
	}
	if green_chnl == 0 {
		return .green
	}
	if blue_chnl == 0 {
		return .blue
	}
	if alpha_chnl == 2 {
		return .alpha
	}
	if red_chnl == 2 {
		return .red
	}
	if green_chnl == 2 {
		return .green
	}
	if blue_chnl == 2 {
		return .blue
	}
	return .alpha
}

// Maps a BMFont chnl mask to one page channel: 1=blue, 2=green, 4=red, 8=alpha, 15=all channels.
// Multi-channel masks prefer alpha, then red, green and blue.
fn font_channel_from_chnl(chnl int, default_channel FontChannel) FontChannel {
	if chnl == 0 || chnl == 15 {
		return default_channel
	}
	if (chnl & 8) != 0 {
		return .alpha
	}
	if (chnl & 4) != 0 {
		return .red
	}
	if (chnl & 2) != 0 {
		return .green
	}
	return .blue
}

// Converts an RGBA component offset (0=red, 1=green, 2=blue, 3=alpha) to FontChannel.
fn font_channel_at(index int) FontChannel {
	return match index {
		0 { FontChannel.red }
		1 { FontChannel.green }
		2 { FontChannel.blue }
		else { FontChannel.alpha }
	}
}

// warn_missing_atlas_glyphs reports the fallbacks a loaded BMFont page needs at draw time.
fn warn_missing_atlas_glyphs(data FontAtlasData) {
	if 32 !in data.glyphs {
		debug_log('BMFont has no space glyph; spaces will not advance')
	}
	if 63 !in data.glyphs {
		debug_log('BMFont has no ? fallback glyph; missing characters will not draw')
	}
}

// Measures the widest line at the given scale, including kerning. Newlines split lines; control
// characters are ignored. A missing glyph falls back to '?' so authored text never collapses.
pub fn (d &FontAtlasData) text_width(text string, scale f32) f32 {
	mut widest := f32(0)
	mut line := f32(0)
	mut prev := -1
	for ch in text.runes() {
		cp := int(ch)
		if cp == 10 { // newline
			if line > widest {
				widest = line
			}
			line = 0
			prev = -1
			continue
		}
		if cp == 13 || cp < 32 {
			continue
		}
		glyph := d.glyph_for(cp) or { continue }
		if prev >= 0 {
			line += f32(d.kerning(prev, glyph.id)) * scale
		}
		line += f32(glyph.xadvance) * scale
		// A missing glyph draws '?', so the next pair is measured from its id.
		prev = glyph.id
	}
	if line > widest {
		widest = line
	}
	return widest
}

// Line advance at the given scale.
pub fn (d &FontAtlasData) line_advance(scale f32) f32 {
	return d.line_height * scale
}

// Returns the atlas cap height, cap top, base and line height, all in unscaled atlas pixels.
pub fn (d &FontAtlasData) metrics() FontMetrics {
	mut cap_height := f32(0)
	mut cap_top := f32(0)
	for id in [72, 65, 48] { // H, A, 0
		if glyph := d.glyphs[id] {
			if glyph.height > 0 {
				cap_height = f32(glyph.height)
				cap_top = f32(glyph.yoffset)
				break
			}
		}
	}
	if cap_height <= 0.0 {
		cap_height = if d.size > 0.0 { d.size * 0.7 } else { f32(16.0) }
	}
	return FontMetrics{
		line_height: d.line_height
		base:        d.base
		cap_top:     cap_top
		cap_height:  cap_height
	}
}

// Returns the glyph for a codepoint, falling back to the question mark.
// Text drawing uses the fallback so unsupported characters still produce a visible mark.
pub fn (d &FontAtlasData) glyph_for(codepoint int) ?FontGlyph {
	if glyph := d.glyphs[codepoint] {
		return glyph
	}
	return d.glyphs[63] // '?'
}

// Returns the kerning adjustment between two glyph ids, or zero when no pair exists.
// Text drawing applies it before advancing the pen.
fn (d &FontAtlasData) kerning(first int, second int) int {
	return d.kernings[font_pair_key(first, second)] or { 0 }
}

// Packs two codepoints into one 64-bit key for the kerning map.
// The key keeps first and second glyphs separate without string allocation.
fn font_pair_key(first int, second int) u64 {
	return (u64(u32(first)) << 32) | u64(u32(second))
}

// Measures the width of a string at a scale, including kerning and line breaks.
// Use it to centre or wrap text before drawing.
pub fn (f &FontAtlas) text_width(text string, scale f32) f32 {
	return f.data.text_width(text, scale)
}

// Returns the scaled line advance of the atlas.
// Multi-line layouts use it to move the pen between rows.
pub fn (f &FontAtlas) line_height(scale f32) f32 {
	return f.data.line_advance(scale)
}

// Returns the atlas cap height, cap top, base and line height.
// These values align bitmap text with the built-in 3x5 font and other UI rows.
pub fn (f &FontAtlas) metrics() FontMetrics {
	return f.data.metrics()
}

// Finds the uploaded texture for a page and channel pair, or none when the atlas has no glyphs
// using it.
fn (f &FontAtlas) texture_index(page int, channel FontChannel) ?int {
	for i, t in f.textures {
		if t.page == page && t.channel == channel {
			return i
		}
	}
	return none
}

// Draws text with (x, y) at the top-left of the first line box. Each line advances by
// `line_height * scale`; glyphs are placed by their baked offsets. The glyph's page texture is
// bound as the active 2D texture, so re-bind your own texture after drawing.
pub fn (f &FontAtlas) draw_text(mut r neomys.Renderer, x f32, y f32, scale f32, text string,
	color [4]f32) ! {
	if f.data.scale_w <= 0 || f.data.scale_h <= 0 {
		return error('font atlas has no page size')
	}
	if text.len == 0 || scale <= 0.0 {
		return
	}
	scale_w := f32(f.data.scale_w)
	scale_h := f32(f.data.scale_h)
	line_step := f.data.line_height * scale
	mut pen_x := x
	mut pen_y := y
	mut prev := -1
	for ch in text.runes() {
		cp := int(ch)
		if cp == 10 { // newline
			pen_x = x
			pen_y += line_step
			prev = -1
			continue
		}
		if cp == 13 || cp < 32 {
			continue
		}
		glyph := f.data.glyph_for(cp) or { continue }
		if prev >= 0 {
			pen_x += f32(f.data.kerning(prev, glyph.id)) * scale
		}
		if glyph.width > 0 && glyph.height > 0 {
			texture_index := f.texture_index(glyph.page, glyph.channel) or {
				return error('font atlas: no texture for page ${glyph.page} channel ${glyph.channel}')
			}
			u0 := f32(glyph.x) / scale_w
			v0 := f32(glyph.y) / scale_h
			u1 := f32(glyph.x + glyph.width) / scale_w
			v1 := f32(glyph.y + glyph.height) / scale_h
			qx := pen_x + f32(glyph.xoffset) * scale
			qy := pen_y + f32(glyph.yoffset) * scale
			w := f32(glyph.width) * scale
			h := f32(glyph.height) * scale
			r.draw_textured_quad(&f.textures[texture_index].texture, qx + w * 0.5,
				qy + h * 0.5, w * 0.5, h * 0.5, 0.0, [u0, v0, u1, v1]!, color, .alpha)!
		}
		pen_x += f32(glyph.xadvance) * scale
		prev = glyph.id
	}
}

// Loads a `.fnt` and the page PNGs beside it. Each page texture is linear-filtered with mipmaps
// so the HUD can draw the same face at small and large scales; the bake tool pads cells to keep
// mips from bleeding between glyphs.
pub fn load_font_atlas(mut r neomys.Renderer, path string) !FontAtlas {
	return load_font_atlas_inner(mut r, path) or {
		debug_log('BMFont ${path} · ${err}')
		return err
	}
}

fn load_font_atlas_inner(mut r neomys.Renderer, path string) !FontAtlas {
	started := time.now()
	text := os.read_file(path)!
	data := parse_font_atlas(text)!
	warn_missing_atlas_glyphs(data)
	mut page_images := [][]u8{cap: data.page_files.len}
	for page_id, page_file in data.page_files {
		if page_file == '' {
			return error('font atlas ${path}: page ${page_id} has no file')
		}
		page_path := os.join_path(os.dir(path), page_file)
		if !os.exists(page_path) {
			return error('font atlas ${path}: page ${page_path} does not exist')
		}
		page_images << os.read_bytes(page_path)!
	}
	atlas := build_font_atlas(mut r, data, page_images, path)!
	debug_log('BMFont ${os.file_name(path)} · ${atlas.data.page_files.len} page(s) · ${atlas.textures.len} texture(s) · ${atlas.data.scale_w}x${atlas.data.scale_h} · ${atlas.data.glyphs.len} glyphs · ${atlas.data.kernings.len} kern pairs · ${atlas.data.line_height:.0f} px line · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return atlas
}

// In-memory variant for embedded single-page atlases and tests. The image bytes are decoded
// through the same stb_image path as load_texture_memory.
pub fn load_font_atlas_memory(mut r neomys.Renderer, fnt_text string, page []u8, label string) !FontAtlas {
	return load_font_atlas_memory_pages(mut r, fnt_text, [page], label)
}

// In-memory variant for embedded multi-page atlases. page_images is ordered by page id: index 0
// holds page 0. The image bytes are decoded through the same stb_image path as
// load_texture_memory.
pub fn load_font_atlas_memory_pages(mut r neomys.Renderer, fnt_text string, page_images [][]u8, label string) !FontAtlas {
	return load_font_atlas_memory_pages_inner(mut r, fnt_text, page_images, label) or {
		debug_log('BMFont ${label} · ${err}')
		return err
	}
}

fn load_font_atlas_memory_pages_inner(mut r neomys.Renderer, fnt_text string, page_images [][]u8, label string) !FontAtlas {
	started := time.now()
	data := parse_font_atlas(fnt_text)!
	warn_missing_atlas_glyphs(data)
	atlas := build_font_atlas(mut r, data, page_images, label)!
	debug_log('BMFont ${label} · ${atlas.data.page_files.len} page(s) · ${atlas.textures.len} texture(s) · ${atlas.data.scale_w}x${atlas.data.scale_h} · ${atlas.data.glyphs.len} glyphs · ${atlas.data.kernings.len} kern pairs · ${atlas.data.line_height:.0f} px line · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return atlas
}

// build_font_atlas decodes each page and uploads one white texture with coverage in alpha for
// every page/channel pair the glyphs use. Channel-encoded pages keep their original layout, so a
// glyph's rectangle and UVs do not change.
fn build_font_atlas(mut r neomys.Renderer, data FontAtlasData, page_images [][]u8, label string) !FontAtlas {
	if data.page_files.len == 0 {
		return error('font atlas ${label}: no pages')
	}
	if page_images.len != data.page_files.len {
		return error('font atlas ${label}: .fnt declares ${data.page_files.len} page(s), got ${page_images.len} image(s)')
	}
	mut textures := []FontAtlasTexture{}
	mut ok := false
	defer {
		if !ok {
			for mut t in textures {
				r.destroy_texture(mut t.texture) or {}
			}
		}
	}
	for page_id in 0 .. data.page_files.len {
		if page_images[page_id].len == 0 {
			return error('font atlas ${label}: page ${page_id} image is empty')
		}
		decoded := neomys.decode_image_rgba(page_images[page_id]) or {
			return error('font atlas ${label}: page ${page_id}: ${err}')
		}
		if decoded.width != data.scale_w || decoded.height != data.scale_h {
			return error('font atlas ${label}: page is ${decoded.width}x${decoded.height} on page ${page_id}, common says ${data.scale_w}x${data.scale_h}')
		}
		mut used := [4]bool{}
		for _, glyph in data.glyphs {
			if glyph.page == page_id && glyph.width > 0 && glyph.height > 0 {
				used[int(glyph.channel)] = true
			}
		}
		for channel_index in 0 .. 4 {
			if !used[channel_index] {
				continue
			}
			mut texels := []u8{len: decoded.rgba.len}
			for i := 0; i + 3 < decoded.rgba.len; i += 4 {
				texels[i] = 255
				texels[i + 1] = 255
				texels[i + 2] = 255
				texels[i + 3] = decoded.rgba[i + channel_index]
			}
			texture := r.create_texture_with_options(u32(decoded.width), u32(decoded.height), texels, neomys.TextureOptions{
				filter:  .linear
				wrap:    .clamp
				mipmaps: true
				srgb:    false
			}) or { return error('font atlas ${label}: page ${page_id} texture: ${err}') }
			textures << FontAtlasTexture{
				page:    page_id
				channel: font_channel_at(channel_index)
				texture: texture
			}
		}
	}
	ok = true
	return FontAtlas{
		textures: textures
		data:     data
	}
}

// Destroys all page textures through their renderer.
// Call it during asset cleanup; the text data itself needs no GPU release.
pub fn (mut f FontAtlas) destroy(mut r neomys.Renderer) ! {
	debug_log('destroy BMFont ${f.data.face} · ${f.data.scale_w}x${f.data.scale_h} · ${f.textures.len} texture(s)')
	for mut t in f.textures {
		r.destroy_texture(mut t.texture)!
	}
	f.textures.clear()
}

// --- BMFont field parsing ---------------------------------------------------

// Splits `key=value` fields, honouring quoted values (face and page file names can contain
// spaces). Keys are unique per line in the BMFont format.
fn fnt_fields(line string) map[string]string {
	mut fields := map[string]string{}
	mut i := 0
	for i < line.len {
		for i < line.len && (line[i] == ` ` || line[i] == `\t`) {
			i++
		}
		start := i
		for i < line.len && line[i] != `=` && line[i] != ` ` && line[i] != `\t` {
			i++
		}
		if i >= line.len {
			break
		}
		if line[i] != `=` {
			// A bare leading token names the line type (`common`, `char`, ...).
			// Skip it and keep reading the key=value fields after it.
			if i == start {
				break
			}
			for i < line.len && (line[i] == ` ` || line[i] == `\t`) {
				i++
			}
			continue
		}
		key := line[start..i]
		i++
		mut value := ''
		if i < line.len && line[i] == `"` {
			i++
			value_start := i
			for i < line.len && line[i] != `"` {
				i++
			}
			value = line[value_start..i]
			if i < line.len {
				i++
			}
		} else {
			value_start := i
			for i < line.len && line[i] != ` ` && line[i] != `\t` {
				i++
			}
			value = line[value_start..i]
		}
		fields[key] = value
	}
	return fields
}

// Reads a required integer field from a BMFont line.
// The context string names the line so a corrupt atlas reports a useful error.
fn fnt_int_required(fields map[string]string, key string, context string) !int {
	value := fields[key] or { return error('font atlas: ${context} line has no ${key}') }
	return fnt_parse_int(value) or {
		return error('font atlas: ${context} ${key} is not a number: ${value}')
	}
}

// Reads an optional integer field and uses a fallback when the key is absent.
// A present but non-numeric value is still an error.
fn fnt_int_or(fields map[string]string, key string, fallback int) !int {
	value := fields[key] or { return fallback }
	return fnt_parse_int(value) or {
		return error('font atlas: ${key} is not a number: ${value}')
	}
}

// Strict base-10 integer parsing: V's string.int() silently returns 0 for garbage, which would turn
// a corrupted atlas into a zero-sized glyph instead of an error.
fn fnt_parse_int(value string) !int {
	if value == '' {
		return error('empty number')
	}
	mut i := 0
	mut negative := false
	if value[0] == `-` {
		negative = true
		i++
	}
	if i >= value.len {
		return error('no digits')
	}
	mut number := 0
	for ; i < value.len; i++ {
		c := value[i]
		if c < `0` || c > `9` {
			return error('not a number')
		}
		number = number * 10 + int(c - `0`)
	}
	return if negative { -number } else { number }
}

// Reads an optional float field and uses a fallback when the key is absent.
// BMFont spacing and size fields are parsed through it.
fn fnt_f32_or(fields map[string]string, key string, fallback f32) f32 {
	value := fields[key] or { return fallback }
	return value.f32()
}
