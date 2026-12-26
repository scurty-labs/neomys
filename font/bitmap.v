module font

import neomys
import time

// A built-in 3x5 pixel font for uppercase text, rendered as textured quads through the 2D batch.
//
// The atlas holds 48 glyphs (A-Z, 0-9, then the symbols in font_punctuation) in 4x6 cells, 16 per row;
// the glyph itself is the top-left 3x5 pixels of its cell. Lowercase input is folded to uppercase, and
// anything else renders as a blank advance. Glyph alpha is 0 or 255, so the font blends cleanly over
// any background. HUD strings use punctuation for units, ratios and decimals, so dropping it would
// silently turn 'DAY-NIGHT 34%' into 'DAY NIGHT 34'.

const font_columns = 16
const font_cell_w = 4
const font_cell_h = 6
const font_atlas_w = font_columns * font_cell_w
const font_atlas_h = 3 * font_cell_h

// Fifteen characters per glyph: five rows of three, '1' for ink.
const font_glyphs = [
	'010101111101101', // A
	'110101110101110', // B
	'011100100100011', // C
	'110101101101110', // D
	'111100110100111', // E
	'111100110100100', // F
	'011100101101011', // G
	'101101111101101', // H
	'111010010010111', // I
	'001001001101010', // J
	'101101110101101', // K
	'100100100100111', // L
	'101111111101101', // M
	'101111111111101', // N
	'010101101101010', // O
	'110101110100100', // P
	'010101101110011', // Q
	'110101110101101', // R
	'011100010001110', // S
	'111010010010010', // T
	'101101101101111', // U
	'101101101101010', // V
	'101101111111101', // W
	'101101010101101', // X
	'101101010010010', // Y
	'111001010100111', // Z
	'111101101101111', // 0
	'010110010010111', // 1
	'111001111100111', // 2
	'111001011001111', // 3
	'101101111001001', // 4
	'111100111001111', // 5
	'111100111101111', // 6
	'111001001001001', // 7
	'111101111101111', // 8
	'111101111001111', // 9
	'000000000000010', // .
	'000000000010100', // ,
	'000010000010000', // :
	'000000111000000', // -
	'001001010100100', // /
	'101001010100101', // %
	'000111000111000', // =
	'000000000000111', // _
	'001010010010001', // (
	'100010010010100', // )
	'000101010101000', // *
	'000010111010000', // +
]

// The symbols after A-Z and 0-9, in atlas order. Anything outside this set still advances the cursor
// without ink.
const font_punctuation = [`.`, `,`, `:`, `-`, `/`, `%`, `=`, `_`, `(`, `)`, `*`, `+`]

// BitmapFont is the built-in 3x5 uppercase font: its atlas texture and the draw helpers for it.
pub struct BitmapFont {
pub mut:
	texture neomys.Texture
}

// Builds the built-in 3x5 font atlas and uploads it as a nearest-filtered texture. The returned font
// draws uppercase text through the 2D batch.
pub fn create_bitmap_font(mut renderer neomys.Renderer) !BitmapFont {
	started := time.now()
	mut rgba := []u8{len: font_atlas_w * font_atlas_h * 4}
	for index, pattern in font_glyphs {
		col := index % font_columns
		row := index / font_columns
		for gy in 0 .. 5 {
			for gx in 0 .. 3 {
				if pattern[gy * 3 + gx] != `1` {
					continue
				}
				px := col * font_cell_w + gx
				py := row * font_cell_h + gy
				i := (py * font_atlas_w + px) * 4
				rgba[i] = 255
				rgba[i + 1] = 255
				rgba[i + 2] = 255
				rgba[i + 3] = 255
			}
		}
	}
	texture := renderer.create_texture_with_options(font_atlas_w, font_atlas_h, rgba,
		neomys.TextureOptions{
			filter: .nearest
			wrap:   .clamp
		})!
	debug_log('built-in bitmap fallback · 3x5 · ${font_glyphs.len} glyphs · ${font_atlas_w}x${font_atlas_h} px · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return BitmapFont{
		texture: texture
	}
}

// Width of a string in pixels at the given scale; every glyph advances one 4-pixel cell.
pub fn (f &BitmapFont) text_width(text string, scale f32) f32 {
	_ = f
	return f32(text.len) * f32(font_cell_w) * scale
}

// Draws text with the top-left corner at (x, y). The font binds its own atlas as the 2D texture, so a
// later rect needs set_texture again: bind a texture to sample it, or a white texture for a solid
// rect/draw_rect.
pub fn (f &BitmapFont) draw_text(mut r neomys.Renderer, x f32, y f32, scale f32, text string,
	color [4]f32) ! {
	if text.len == 0 || scale <= 0.0 {
		return
	}
	mut cursor := x
	for ch in text {
		mut index := 255
		if ch >= `A` && ch <= `Z` {
			index = int(ch - `A`)
		} else if ch >= `a` && ch <= `z` {
			index = int(ch - `a`)
		} else if ch >= `0` && ch <= `9` {
			index = 26 + int(ch - `0`)
		} else {
			for i, punctuation in font_punctuation {
				if ch == punctuation {
					index = 36 + i
					break
				}
			}
		}
		if index < font_glyphs.len {
			col := index % font_columns
			row := index / font_columns
			u0 := f32(col * font_cell_w) / f32(font_atlas_w)
			v0 := f32(row * font_cell_h) / f32(font_atlas_h)
			u1 := f32(col * font_cell_w + 3) / f32(font_atlas_w)
			v1 := f32(row * font_cell_h + 5) / f32(font_atlas_h)
			w := 3.0 * scale
			h := 5.0 * scale
			r.draw_textured_quad(&f.texture, cursor + w * 0.5, y + h * 0.5, w * 0.5,
				h * 0.5, 0.0, [u0, v0, u1, v1]!, color, .alpha)!
		}
		cursor += f32(font_cell_w) * scale
	}
}
