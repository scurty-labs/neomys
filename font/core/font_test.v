module core

import os

fn layout_test_font() Font {
	return Font{
		glyphs:         map[int]Glyph{
			65: Glyph{
				codepoint: 65
				width:     6
				height:    8
				left:      2
				advance:   10.0
				index:     1
			}
			66: Glyph{
				codepoint: 66
				width:     8
				height:    8
				left:      1
				advance:   12.0
				index:     2
			}
			32: Glyph{
				codepoint: 32
				advance:   4.0
				index:     32
			}
			63: Glyph{
				codepoint: 63
				advance:   8.0
				index:     63
			}
		}
		kernings:       map[u64]f32{
			ft_key(1, 2): f32(2.0)
		}
		space_advance:  4.0
		letter_spacing: 1.0
		tab_width:      4.0
		metrics_cache:  Metrics{
			line_height: 20.0
		}
		line_spacing:   1.5
	}
}

fn test_word_wrap() {
	f := layout_test_font()
	assert f.wrap_text('AA A', 23.0, 1.0) == ['AA', 'A']
	assert f.wrap_text('A\nB', 100.0, 1.0) == ['A', 'B']
	assert f.wrap_text('A\n\nB', 100.0, 1.0) == ['A', '', 'B']
	assert f.wrap_text('AA\tAA', 23.0, 1.0) == ['AA', 'AA']
	assert f.wrap_text('', 100.0, 1.0) == ['']
	assert f.wrap_text('AA A', 0.0, 1.0) == ['AA A']
	assert f.wrap_text('AA A', -1.0, 1.0) == ['AA A']
	long := f.wrap_text('AAAAA', 23.0, 1.0)
	assert long.len == 3
	assert long[0] == 'AA' && long[1] == 'AA' && long[2] == 'A'
	merged := f.wrap_text('AAAAA B', 30.0, 1.0)
	assert merged.len == 3
	assert merged[0] == 'AA' && merged[1] == 'AA' && merged[2] == 'A B'
	assert f.wrapped_text_height('AA A', 23.0, 1.0) == 60.0
	assert f.text_height('A\nB', 1.0) == 60.0
}

fn test_measurement_and_tracking() {
	f := layout_test_font()
	assert f.text_width('AB', 1.0) == 26.0 // 10 + 1 + 2 kerning + 12 + 1 tracking
	assert f.text_width_tracking('AB', 1.0, 0.0) == 24.0
	assert f.text_width('AB\nA', 1.0) == 26.0
	assert f.text_width('Z', 1.0) == 9.0 // missing glyph uses '?' plus tracking
	assert f.text_width('A A', 1.0) == 27.0
	assert f.line_height(1.0) == 30.0
}

fn test_ink_bounds_ignore_side_bearings() {
	f := layout_test_font()
	left, right := f.text_ink_bounds('AB', 1.0)
	assert left == 2.0 && right == 22.0
	empty_left, empty_right := f.text_ink_bounds('', 1.0)
	assert empty_left == 0.0 && empty_right == 0.0
	top, bottom := f.text_ink_vertical_bounds('AB', 1.0)
	assert top == 0.0 && bottom == 8.0
}

fn test_alignment_positions() {
	assert HAlign.left.line_x(10.0, 100.0, 20.0) == 10.0
	assert HAlign.center.line_x(10.0, 100.0, 20.0) == 50.0
	assert HAlign.right.line_x(10.0, 100.0, 20.0) == 90.0
	assert VAlign.top.block_y(10.0, 100.0, 40.0) == 10.0
	assert VAlign.middle.block_y(10.0, 100.0, 40.0) == 40.0
	assert VAlign.bottom.block_y(10.0, 100.0, 40.0) == 70.0
}

fn test_true_type_face_metrics_and_wrap() ! {
	path := os.join_path(@DIR, '..', '..', 'assets', 'fonts', 'DejaVuSans.ttf')
	settings := Settings{
		path:        path
		pixel_size:  16.0
		line_height: 18.0
	}
	m := measure(settings)!
	assert m.line_height > 0.0 && m.ascender > 0.0 && m.cap_height > 0.0
	assert m.descender < 0.0
	mut f := load(settings)!
	defer {
		f.destroy()
	}
	assert f.line_height(1.0) == 18.0
	assert f.text_width('M', 1.0) > f.text_width('i', 1.0)
	lines := f.wrap_text('one two three four', 70.0, 1.0)
	assert lines.len > 1
	for line in lines {
		assert f.text_width(line, 1.0) <= 70.0
	}
}

fn icon_test_font_path() string {
	return os.join_path(@DIR, '..', '..', 'tests', 'assets', 'fonts', 'shrew_icons_test.ttf')
}

// Icon and Nerd fonts keep glyphs in private-use codepoints. Explicit codepoints and ranges add
// them to the baked charset, and an icon-only face still advances spaces without a '?' glyph.
fn test_icon_font_codepoints_and_ranges() ! {
	path := icon_test_font_path()
	mut icons := load(Settings{
		path:             path
		pixel_size:       32.0
		charset:          ''
		extra_codepoints: [0xE000, 0xF015]
	})!
	defer {
		icons.destroy()
	}
	assert icons.has_glyph(0xE000) && icons.has_glyph(0xF015)
	assert !icons.has_glyph(0xE001) && !icons.has_glyph(63)
	square := icons.glyph(0xE000) or { return error('U+E000 icon glyph missing') }
	assert square.width > 0 && square.height > 0 && square.advance > 0.0
	home := icons.glyph(0xF015) or { return error('U+F015 icon glyph missing') }
	assert home.width > 0 && home.height > 0
	if _ := icons.glyph(0xE001) {
		return error('unbaked icon should not fall back without a ? glyph')
	}
	icon := '${rune(0xE000)}'
	one := icons.text_width(icon, 1.0)
	two := icons.text_width('${icon} ${icon}', 1.0)
	assert one > 0.0
	assert math_abs(two - (one * 2.0 + icons.space_advance_px())) < 0.01

	// Codepoint ranges bake every icon in the interval and skip the rest.
	mut ranged := load(Settings{
		path:             path
		pixel_size:       24.0
		charset:          ''
		codepoint_ranges: [CodepointRange{
			start: 0xE000
			end:   0xE001
		}]
	})!
	defer {
		ranged.destroy()
	}
	assert ranged.has_glyph(0xE000) && ranged.has_glyph(0xE001)
	assert !ranged.has_glyph(0xF015)

	// A Nerd-font style face keeps its text charset and adds icons selected from the PUA range.
	mut mixed := load(Settings{
		path:             path
		pixel_size:       24.0
		charset:          'A '
		extra_codepoints: [0xE001]
	})!
	defer {
		mixed.destroy()
	}
	assert mixed.has_glyph(`A`) && mixed.has_glyph(32) && mixed.has_glyph(0xE001)
	assert mixed.text_width('A${rune(0xE001)}', 1.0) > mixed.text_width('A', 1.0)

	mut invalid_cp := false
	_ := load(Settings{
		path:             path
		charset:          ''
		extra_codepoints: [0x200000]
	}) or {
		invalid_cp = true
		Font{}
	}
	assert invalid_cp
	mut invalid_range := false
	_ := load(Settings{
		path:             path
		charset:          ''
		codepoint_ranges: [CodepointRange{
			start: 0xE001
			end:   0xE000
		}]
	}) or {
		invalid_range = true
		Font{}
	}
	assert invalid_range
	mut huge_range := false
	_ := load(Settings{
		path:             path
		charset:          ''
		codepoint_ranges: [CodepointRange{
			start: 0
			end:   0x10FFFF
		}]
	}) or {
		huge_range = true
		Font{}
	}
	assert huge_range
}

fn math_abs(value f32) f32 {
	return if value < 0.0 { -value } else { value }
}
