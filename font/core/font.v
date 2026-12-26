module core

import os
import time

// TrueType text without a renderer. This module opens a TTF/OTF through FreeType, bakes a
// requested charset into coverage bitmaps, measures text, wraps words and calculates alignment
// positions. It never creates a texture and never draws.
//
// FreeType is linked as a system library on desktop and as the static Android build made by
// scripts/build-android.sh. The C shim keeps FreeType struct layouts out of V and exposes glyph
// bitmaps, advances, kerning and size metrics as plain values. The Android build supplies the
// FreeType include directory with --cflag and links -lfreetype -lz through the patched vab-sdl
// link flags.

#flag linux -I/usr/include/freetype2
#flag linux -lfreetype
#flag android -lfreetype
#flag @DIR/freetype_shim.c
#include "@DIR/freetype_shim.h"

const ft_load_no_hinting = 2
const ft_load_render = 4
const ft_load_target_light = 1 << 16
const ft_load_target_mono = 2 << 16

// The default charset covers printable ASCII plus common Latin and typographic characters.
pub const default_charset = ' !"#$%&\'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~·…—°×ÀÉÎÕÜàéîõüçñß€•→★'

// Hinting maps to FreeType load targets. none keeps the outline unhinted; light snaps only
// vertically; normal uses the font's native hinter; mono uses one-bit coverage.
pub enum Hinting {
	none
	light
	normal
	mono
}

// HAlign places each line inside a box. VAlign places the whole line block inside a box.
pub enum HAlign {
	left
	center
	right
}

pub enum VAlign {
	top
	middle
	bottom
}

// CodepointRange is an inclusive codepoint interval baked in addition to Settings.charset.
// Icon fonts and Nerd Fonts keep their glyphs in private-use ranges such as U+E000..U+F8FF.
pub struct CodepointRange {
pub:
	start int
	end   int
}

// Settings controls one baked face. pixel_size is the rasterization size in pixels. charset is
// baked at load. letter_spacing adds pixels after every glyph, line_spacing scales the face line
// height, and line_height overrides the face line height in pixels. tab_width is in spaces.
// extra_codepoints and codepoint_ranges add glyphs outside charset, for icon and Nerd fonts.
pub struct Settings {
pub mut:
	path             string
	pixel_size       f32     = 18.0
	hinting          Hinting = .normal
	charset          string  = default_charset
	extra_codepoints []int
	codepoint_ranges []CodepointRange
	letter_spacing   f32
	line_spacing     f32 = 1.0
	line_height      f32
	tab_width        f32 = 4.0
}

// Metrics are in pixels at the baked pixel size. cap_top is measured from the top of the line box.
pub struct Metrics {
pub:
	pixel_size  f32
	line_height f32
	ascender    f32
	descender   f32
	cap_height  f32
	cap_top     f32
}

// Glyph is one baked character. pixels holds width * height 8-bit coverage values, row by row.
// left and top place the bitmap from the pen position and the ascender.
pub struct Glyph {
pub:
	codepoint int
	width     int
	height    int
	left      int
	top       int
	advance   f32
	index     u32
	pixels    []u8
}

pub struct Font {
pub:
	path string
mut:
	library        voidptr
	face           voidptr
	memory         []u8
	glyphs         map[int]Glyph
	kernings       map[u64]f32
	order          []int
	space_advance  f32
	letter_spacing f32
	line_spacing   f32
	line_height_px f32
	tab_width      f32
	metrics_cache  Metrics
}

@[typedef]
struct C.NeomysFontGlyph {
	width       int
	rows        int
	pitch       int
	left        int
	top         int
	advance_x   f32
	pixel_mode  int
	glyph_index u32
	pixels      &u8
}

@[typedef]
struct C.NeomysFontMetrics {
	height    f32
	ascender  f32
	descender f32
}

fn C.neomys_font_ft_init(library &voidptr) int
fn C.neomys_font_ft_open(library voidptr, path &char, face &voidptr) int
fn C.neomys_font_ft_open_memory(library voidptr, data &u8, size i32, face &voidptr) int
fn C.neomys_font_ft_set_size(face voidptr, pixel_size f32) int
fn C.neomys_font_ft_load_glyph(face voidptr, codepoint u32, flags int, out &C.NeomysFontGlyph) int
fn C.neomys_font_ft_kerning(face voidptr, left u32, right u32, x &f32) int
fn C.neomys_font_ft_metrics(face voidptr, out &C.NeomysFontMetrics) int
fn C.neomys_font_ft_done_face(face voidptr)
fn C.neomys_font_ft_done(library voidptr)
fn C.neomys_font_ft_error_string(code int) &char

fn ft_error(code int) string {
	if code == 0 {
		return 'ok'
	}
	return unsafe { cstring_to_vstring(C.neomys_font_ft_error_string(code)) }
}

fn ft_flags(hinting Hinting) int {
	return match hinting {
		.none { ft_load_render | ft_load_no_hinting }
		.light { ft_load_render | ft_load_target_light }
		.normal { ft_load_render }
		.mono { ft_load_render | ft_load_target_mono }
	}
}

fn ft_key(first u32, second u32) u64 {
	return (u64(first) << 32) | u64(second)
}

fn ft_cleanup(mut f Font) {
	if f.face != voidptr(0) {
		C.neomys_font_ft_done_face(f.face)
		f.face = voidptr(0)
	}
	if f.library != voidptr(0) {
		C.neomys_font_ft_done(f.library)
		f.library = voidptr(0)
	}
	f.memory = []u8{}
}

fn ft_open(settings Settings) !(voidptr, voidptr) {
	if settings.path == '' {
		debug_log('no face path; use Settings.path or the bundled default')
		return error('font path is empty')
	}
	mut library := voidptr(0)
	mut code := C.neomys_font_ft_init(&library)
	if code != 0 {
		return error('font init failed: ${ft_error(code)}')
	}
	mut face := voidptr(0)
	code = C.neomys_font_ft_open(library, settings.path.str, &face)
	if code != 0 {
		C.neomys_font_ft_done(library)
		debug_log('cannot open ${settings.path}: ${ft_error(code)}')
		return error('cannot open font ${settings.path}: ${ft_error(code)}')
	}
	code = C.neomys_font_ft_set_size(face, settings.pixel_size)
	if code != 0 {
		C.neomys_font_ft_done_face(face)
		C.neomys_font_ft_done(library)
		return error('cannot set ${settings.pixel_size}px: ${ft_error(code)}')
	}
	return library, face
}

fn ft_metrics(face voidptr, settings Settings) !Metrics {
	mut raw := C.NeomysFontMetrics{}
	code := C.neomys_font_ft_metrics(face, &raw)
	if code != 0 {
		return error('font has no size metrics: ${ft_error(code)}')
	}
	mut cap_height := f32(0)
	mut cap_top := raw.ascender
	mut glyph := C.NeomysFontGlyph{}
	if C.neomys_font_ft_load_glyph(face, u32(`H`), ft_flags(settings.hinting), &glyph) == 0 {
		cap_height = f32(glyph.rows)
		cap_top = raw.ascender - f32(glyph.top)
	}
	line_height := if raw.height > 0.0 { raw.height } else { settings.pixel_size * 1.2 }
	if cap_height <= 0.0 {
		cap_height = settings.pixel_size * 0.7
	}
	return Metrics{
		pixel_size:  settings.pixel_size
		line_height: line_height
		ascender:    raw.ascender
		descender:   raw.descender
		cap_height:  cap_height
		cap_top:     cap_top
	}
}

fn ft_open_memory(memory []u8, settings Settings) !(voidptr, voidptr) {
	mut library := voidptr(0)
	mut code := C.neomys_font_ft_init(&library)
	if code != 0 {
		return error('font init failed: ${ft_error(code)}')
	}
	mut face := voidptr(0)
	code = C.neomys_font_ft_open_memory(library, memory.data, i32(memory.len), &face)
	if code != 0 {
		C.neomys_font_ft_done(library)
		debug_log('cannot open ${settings.path}: ${ft_error(code)}')
		return error('cannot open font ${settings.path}: ${ft_error(code)}')
	}
	code = C.neomys_font_ft_set_size(face, settings.pixel_size)
	if code != 0 {
		C.neomys_font_ft_done_face(face)
		C.neomys_font_ft_done(library)
		return error('cannot set ${settings.pixel_size}px: ${ft_error(code)}')
	}
	return library, face
}

// measure returns size metrics without baking glyphs or creating a texture.
pub fn measure(settings Settings) !Metrics {
	started := time.now()
	library, face := ft_open(settings)!
	defer {
		C.neomys_font_ft_done_face(face)
		C.neomys_font_ft_done(library)
	}
	m := ft_metrics(face, settings)!
	debug_log('measure ${os.abs_path(settings.path)} · ${settings.pixel_size:.0f} px · ${settings.hinting} · line ${m.line_height:.1f} px · cap ${m.cap_height:.1f} px · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return m
}

// load opens a face and bakes the charset into coverage bitmaps. It does not touch the GPU.
pub fn load(settings Settings) !Font {
	return load_face(settings, []u8{}, false)
}

// load_memory opens a face from a font file already in memory and bakes its charset. It does not
// touch the GPU or the filesystem, so a worker thread or a pack-file loader can use it.
pub fn load_memory(settings Settings, data []u8) !Font {
	if data.len == 0 {
		return error('font ${settings.path} is empty')
	}
	bytes := data.clone()
	return load_face(settings, bytes, true)
}

// requested_codepoints expands charset, explicit codepoints and ranges into one list.
fn requested_codepoints(settings Settings) ![]int {
	mut requested := []int{}
	for ch in settings.charset.runes() {
		requested << int(ch)
	}
	for cp in settings.extra_codepoints {
		if cp < 0 || cp > 0x10FFFF {
			return error('codepoint ${cp} is outside 0..0x10FFFF')
		}
		requested << cp
	}
	for r in settings.codepoint_ranges {
		if r.start < 0 || r.end > 0x10FFFF || r.end < r.start {
			return error('codepoint range ${r.start}..${r.end} is invalid')
		}
		if r.end - r.start + 1 > 65536 {
			return error('codepoint range ${r.start}..${r.end} is larger than 65536 codepoints')
		}
		for cp in r.start .. r.end + 1 {
			requested << cp
		}
	}
	if requested.len > 131072 {
		return error('requested charset has ${requested.len} codepoints; the limit is 131072')
	}
	return requested
}

fn load_face(settings Settings, memory []u8, from_memory bool) !Font {
	started := time.now()
	requested := requested_codepoints(settings)!
	resolved := if from_memory { settings.path } else { os.abs_path(settings.path) }
	library, face := if from_memory {
		ft_open_memory(memory, settings)!
	} else {
		ft_open(settings)!
	}
	mut f := Font{
		path:           settings.path
		library:        library
		face:           face
		memory:         memory
		letter_spacing: settings.letter_spacing
		line_spacing:   if settings.line_spacing > 0.0 { settings.line_spacing } else { 1.0 }
		line_height_px: if settings.line_height > 0.0 { settings.line_height } else { 0.0 }
		tab_width:      if settings.tab_width > 0.0 { settings.tab_width } else { 4.0 }
	}
	mut ok := false
	defer {
		if !ok {
			ft_cleanup(mut f)
		}
	}
	f.metrics_cache = ft_metrics(face, settings)!
	mut seen := map[int]bool{}
	mut skipped := []int{}
	mut blank_glyphs := 0
	for cp in requested {
		if cp < 32 || cp > 0x10FFFF || seen[cp] {
			continue
		}
		seen[cp] = true
		mut raw := C.NeomysFontGlyph{}
		code := C.neomys_font_ft_load_glyph(face, u32(cp), ft_flags(settings.hinting), &raw)
		if code == 1 {
			skipped << cp
			continue
		}
		if code != 0 {
			return error('glyph U+${cp:04X} failed: ${ft_error(code)}')
		}
		w := int(raw.width)
		h := int(raw.rows)
		if cp == 32 {
			f.space_advance = raw.advance_x
		}
		if raw.width == 0 || raw.rows == 0 {
			blank_glyphs++
		}
		mut coverage := []u8{}
		if w > 0 && h > 0 {
			coverage = []u8{len: w * h}
			pitch := if raw.pitch < 0 { -raw.pitch } else { raw.pitch }
			for y in 0 .. h {
				row_offset := if raw.pitch < 0 { (h - 1 - y) * pitch } else { y * pitch }
				for x in 0 .. w {
					mut alpha := u8(0)
					if raw.pixel_mode == 2 { // 8-bit gray
						alpha = unsafe { raw.pixels[row_offset + x] }
					} else if raw.pixel_mode == 1 { // 1-bit mono
						byte := unsafe { raw.pixels[row_offset + x / 8] }
						if byte & (u8(0x80) >> u8(x % 8)) != 0 {
							alpha = 255
						}
					} else {
						return error('unsupported glyph pixel mode ${raw.pixel_mode}')
					}
					coverage[y * w + x] = alpha
				}
			}
		}
		f.glyphs[cp] = Glyph{
			codepoint: cp
			width:     w
			height:    h
			left:      raw.left
			top:       raw.top
			advance:   raw.advance_x
			index:     raw.glyph_index
			pixels:    coverage
		}
		f.order << cp
	}
	if skipped.len > 0 {
		debug_log('missing ${skipped.len} glyph(s): ${missing_glyphs(skipped)}')
	}
	if f.glyphs.len == 0 {
		debug_log('no drawable glyphs in the requested charset')
		return error('font has no drawable glyphs in its charset')
	}
	if f.space_advance <= 0.0 {
		f.space_advance = settings.pixel_size * 0.25
	}
	// Cache kerning for the baked pairs. Drawing then uses a map lookup, not a FreeType call.
	mut ids := []u32{cap: f.glyphs.len}
	mut seen_ids := map[u32]bool{}
	for _, glyph in f.glyphs {
		if !seen_ids[glyph.index] {
			seen_ids[glyph.index] = true
			ids << glyph.index
		}
	}
	for first in ids {
		for second in ids {
			mut x := f32(0)
			C.neomys_font_ft_kerning(face, first, second, &x)
			if x != 0.0 {
				f.kernings[ft_key(first, second)] = x
			}
		}
	}
	if 63 !in f.glyphs {
		debug_log('no ? fallback glyph; missing characters will not draw')
	}
	elapsed := f32(time.since(started).microseconds()) / 1000.0
	debug_log('load ${resolved} · ${settings.pixel_size:.0f} px · ${settings.hinting} · ${f.glyphs.len} glyphs · ${f.kernings.len} kern pairs · ${f.line_height(1.0):.1f} px line · ${elapsed:.2f} ms')
	debug_log('path ${resolved} · requested ${seen.len} · baked ${f.glyphs.len} · blank ${blank_glyphs} · skipped ${skipped.len} · cap ${f.metrics_cache.cap_height:.1f} px · ${elapsed:.2f} ms')
	ok = true
	return f
}

// missing_glyphs formats a short codepoint list for a warning.
fn missing_glyphs(codepoints []int) string {
	mut labels := []string{cap: if codepoints.len > 8 { 8 } else { codepoints.len }}
	for cp in codepoints[..labels.cap] {
		labels << 'U+${cp:04X}'
	}
	if codepoints.len > labels.len {
		labels << '+${codepoints.len - labels.len} more'
	}
	return labels.join(' ')
}

// byte_size estimates the source memory, baked glyphs and kerning storage the font holds. The
// atlas manager and asset pipeline use it for memory budgets.
pub fn (f &Font) byte_size() u64 {
	mut bytes := u64(512 + f.memory.len)
	for _, glyph in f.glyphs {
		bytes += u64(96 + glyph.pixels.len)
	}
	bytes += u64(f.kernings.len * 16)
	return bytes
}

// metrics returns the baked size, line box and cap measurements.
pub fn (f &Font) metrics() Metrics {
	return f.metrics_cache
}

// line_height returns the scaled line advance. A positive line_height setting overrides the
// face's line height; line_spacing then multiplies that value.
pub fn (f &Font) line_height(scale f32) f32 {
	base := if f.line_height_px > 0.0 { f.line_height_px } else { f.metrics_cache.line_height }
	return base * f.line_spacing * scale
}

fn (f &Font) glyph_for(cp int) ?Glyph {
	if glyph := f.glyphs[cp] {
		return glyph
	}
	if cp == 32 {
		return none
	}
	if fallback := f.glyphs[63] { // '?'
		return fallback
	}
	return none
}

// has_glyph reports whether a codepoint was baked into this face.
pub fn (f &Font) has_glyph(cp int) bool {
	return cp in f.glyphs
}

// space_advance_px returns the unscaled advance of one space. Faces without a space glyph use the
// fallback advance so icon-only fonts still separate glyphs with spaces.
pub fn (f &Font) space_advance_px() f32 {
	return f.space_advance
}

// glyph returns the baked glyph for a codepoint. Missing codepoints fall back to '?'.
pub fn (f &Font) glyph(cp int) ?Glyph {
	return f.glyph_for(cp)
}

// glyphs_in_order returns every baked glyph in charset order. The atlas uses this order so a
// packed texture is stable between loads.
pub fn (f &Font) glyphs_in_order() []Glyph {
	mut result := []Glyph{cap: f.order.len}
	for cp in f.order {
		if glyph := f.glyphs[cp] {
			result << glyph
		}
	}
	return result
}

// kerning returns the cached advance adjustment for two glyph indices.
pub fn (f &Font) kerning(first u32, second u32) f32 {
	return f.kernings[ft_key(first, second)] or { 0.0 }
}

// tab_advance returns the advance of one tab in unscaled pixels.
pub fn (f &Font) tab_advance() f32 {
	return f.space_advance * f.tab_width
}

// default_letter_spacing returns the face letter spacing in unscaled pixels.
pub fn (f &Font) default_letter_spacing() f32 {
	return f.letter_spacing
}

// text_width returns the widest line at a scale, using advances, kerning and the tab setting.
pub fn (f &Font) text_width(text string, scale f32) f32 {
	return f.text_width_tracking(text, scale, f.letter_spacing)
}

// text_width_tracking is text_width with an explicit letter spacing in pixels.
pub fn (f &Font) text_width_tracking(text string, scale f32, spacing f32) f32 {
	mut widest := f32(0)
	mut line := f32(0)
	mut previous := u32(0)
	mut have_previous := false
	for ch in text.runes() {
		cp := int(ch)
		if cp == 10 { // newline
			if line > widest {
				widest = line
			}
			line = 0
			have_previous = false
			continue
		}
		if cp == 9 { // tab
			line += (f.space_advance * f.tab_width + spacing) * scale
			have_previous = false
			continue
		}
		if cp == 13 || cp < 32 {
			continue
		}
		if cp == 32 && 32 !in f.glyphs {
			line += (f.space_advance + spacing) * scale
			have_previous = false
			continue
		}
		glyph := f.glyph_for(cp) or { continue }
		if have_previous {
			line += f.kerning(previous, glyph.index) * scale
		}
		line += (glyph.advance + spacing) * scale
		previous = glyph.index
		have_previous = true
	}
	if line > widest {
		widest = line
	}
	return widest
}

// text_ink_bounds returns the left and right edges of the visible ink on the first line at a
// scale, relative to the pen start. Side bearings and trailing letter spacing are excluded, so
// display type can be centered by its ink instead of its advance width.
pub fn (f &Font) text_ink_bounds(text string, scale f32) (f32, f32) {
	mut pen := f32(0)
	mut left := f32(0)
	mut right := f32(0)
	mut have_ink := false
	mut previous := u32(0)
	mut have_previous := false
	for ch in text.runes() {
		cp := int(ch)
		if cp == 10 { // first line only
			break
		}
		if cp == 9 {
			pen += (f.space_advance * f.tab_width + f.letter_spacing) * scale
			have_previous = false
			continue
		}
		if cp == 13 || cp < 32 {
			continue
		}
		if cp == 32 && 32 !in f.glyphs {
			pen += (f.space_advance + f.letter_spacing) * scale
			have_previous = false
			continue
		}
		glyph := f.glyph_for(cp) or { continue }
		if have_previous {
			pen += f.kerning(previous, glyph.index) * scale
		}
		if glyph.width > 0 && glyph.height > 0 {
			glyph_left := pen + f32(glyph.left) * scale
			glyph_right := glyph_left + f32(glyph.width) * scale
			if !have_ink {
				left = glyph_left
				right = glyph_right
				have_ink = true
			} else {
				if glyph_left < left {
					left = glyph_left
				}
				if glyph_right > right {
					right = glyph_right
				}
			}
		}
		pen += (glyph.advance + f.letter_spacing) * scale
		previous = glyph.index
		have_previous = true
	}
	return left, right
}

// text_ink_vertical_bounds returns the visible ink top and bottom of the first line at a scale,
// relative to the cap-top y used by text_scaled. It centers display type by its ink, not by the
// font's full cap box.
pub fn (f &Font) text_ink_vertical_bounds(text string, scale f32) (f32, f32) {
	metrics := f.metrics()
	mut top := f32(0)
	mut bottom := f32(0)
	mut have_ink := false
	for ch in text.runes() {
		cp := int(ch)
		if cp == 10 { // first line only
			break
		}
		if cp == 9 || cp == 13 || cp < 32 {
			continue
		}
		glyph := f.glyph_for(cp) or { continue }
		if glyph.width > 0 && glyph.height > 0 {
			glyph_top := (metrics.ascender - f32(glyph.top) - metrics.cap_top) * scale
			glyph_bottom := glyph_top + f32(glyph.height) * scale
			if !have_ink {
				top = glyph_top
				bottom = glyph_bottom
				have_ink = true
			} else {
				if glyph_top < top {
					top = glyph_top
				}
				if glyph_bottom > bottom {
					bottom = glyph_bottom
				}
			}
		}
	}
	if !have_ink {
		return 0.0, metrics.cap_height * scale
	}
	return top, bottom
}

// text_height returns the line block height of explicit newlines, not wrapped lines.
pub fn (f &Font) text_height(text string, scale f32) f32 {
	return f32(text.split('\n').len) * f.line_height(scale)
}

// wrapped_text_height returns the block height after wrapping to max_width.
pub fn (f &Font) wrapped_text_height(text string, max_width f32, scale f32) f32 {
	return f32(f.wrap_text(text, max_width, scale).len) * f.line_height(scale)
}

// wrap_text breaks on spaces and tabs, keeps explicit newlines, and splits a word only when that
// single word is wider than max_width. Runs of spaces and tabs become one separator; blank lines
// from explicit newlines stay. It returns at least one line, including for empty text.
pub fn (f &Font) wrap_text(text string, max_width f32, scale f32) []string {
	if max_width <= 0.0 || scale <= 0.0 {
		return text.split('\n')
	}
	mut lines := []string{}
	for paragraph in text.split('\n') {
		if paragraph == '' {
			lines << ''
			continue
		}
		mut line := ''
		for word in paragraph.replace('\t', ' ').split(' ') {
			if word == '' {
				continue
			}
			if f.text_width(word, scale) > max_width {
				if line != '' {
					lines << line
					line = ''
				}
				chunks := f.long_word_chunks(word, max_width, scale)
				for i in 0 .. chunks.len - 1 {
					lines << chunks[i]
				}
				if chunks.len > 0 {
					line = chunks[chunks.len - 1]
				}
				continue
			}
			candidate := if line == '' { word } else { '${line} ${word}' }
			if line != '' && f.text_width(candidate, scale) > max_width {
				lines << line
				line = word
			} else {
				line = candidate
			}
		}
		if line != '' {
			lines << line
		}
	}
	if lines.len == 0 {
		lines << ''
	}
	return lines
}

fn (f &Font) long_word_chunks(word string, max_width f32, scale f32) []string {
	mut chunks := []string{}
	mut chunk := ''
	for ch in word.runes() {
		candidate := '${chunk}${ch}'
		if chunk != '' && f.text_width(candidate, scale) > max_width {
			chunks << chunk
			chunk = '${ch}'
		} else {
			chunk = candidate
		}
	}
	if chunk != '' {
		chunks << chunk
	}
	return chunks
}

// line_x returns the left edge of one line inside an aligned box.
pub fn (h HAlign) line_x(x f32, width f32, line_width f32) f32 {
	return match h {
		.center { x + (width - line_width) * 0.5 }
		.right { x + width - line_width }
		.left { x }
	}
}

// block_y returns the top edge of a line block inside an aligned box.
pub fn (v VAlign) block_y(y f32, height f32, block_height f32) f32 {
	return match v {
		.middle { y + (height - block_height) * 0.5 }
		.bottom { y + height - block_height }
		.top { y }
	}
}

// destroy releases the FreeType face. Call it after every texture that uses the glyphs is gone.
pub fn (mut f Font) destroy() {
	ft_cleanup(mut f)
}
