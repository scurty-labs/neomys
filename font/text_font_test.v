module font

import math
import neomys
import neomys.font.core
import os

// The wrapper kept for the renderer examples must preserve the old HUD metrics: six pixels per
// line at scale 1 and a five pixel cap.
fn test_default_text_font_metrics() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut f := load_default_text_font(mut renderer)!
	defer {
		f.destroy(mut renderer) or {}
	}
	assert f.line_height(1.0) == 6.0
	assert f.metrics().cap_height == 5.0
	assert f.text_width('M', 1.0) > f.text_width('i', 1.0)
}

// Supersampling must bake larger glyphs while metrics and wrapping stay in design units.
fn test_supersample_keeps_design_scale() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut settings := default_settings()
	settings.face.pixel_size = 7.0
	settings.face.letter_spacing = 0.5
	settings.face.line_height = 12.0
	mut base := load(mut renderer, settings)!
	defer {
		base.destroy(mut renderer) or {}
	}
	mut sharp_settings := settings
	sharp_settings.supersample = 4.0
	mut sharp := load(mut renderer, sharp_settings)!
	defer {
		sharp.destroy(mut renderer) or {}
	}
	// The core face really bakes at 4x while the public metrics stay at 7 px.
	assert math.abs(base.face.metrics().pixel_size - 7.0) < 0.01
	assert math.abs(sharp.face.metrics().pixel_size - 28.0) < 0.01
	bm := base.metrics()
	sm := sharp.metrics()
	assert math.abs(sm.pixel_size - 7.0) < 0.01
	assert math.abs(bm.line_height - sm.line_height) < 1.0
	assert math.abs(bm.ascender - sm.ascender) < 1.0
	assert math.abs(bm.cap_height - sm.cap_height) < 1.0
	assert math.abs(bm.cap_top - sm.cap_top) < 1.0
	assert math.abs(base.line_height(1.0) - 12.0) < 0.01
	assert math.abs(sharp.line_height(1.0) - 12.0) < 0.01
	assert math.abs(base.line_height(1.7) - sharp.line_height(1.7)) < 1.0
	assert math.abs(base.text_height('A\nB', 1.0) - sharp.text_height('A\nB', 1.0)) < 1.0
	base_w := base.text_width('SCORE 1200', 1.0)
	sharp_w := sharp.text_width('SCORE 1200', 1.0)
	assert math.abs(base_w - sharp_w) < base_w * 0.10 + 0.5
	base_wide := base.text_width('SCORE 1200', 1.7)
	sharp_wide := sharp.text_width('SCORE 1200', 1.7)
	assert math.abs(base_wide - sharp_wide) < base_wide * 0.10 + 0.5
	assert base.wrap_text('the deck is frozen', 90.0, 1.0) == sharp.wrap_text('the deck is frozen', 90.0, 1.0)
}

// Dynamic mode selects the signed-distance atlas while keeping design metrics. Bitmap mode and the
// built-in 3x5 BitmapFont stay available and unchanged.
fn test_dynamic_mode_selects_sdf_atlas() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut dynamic_font := load_default_dynamic(mut renderer)!
	defer {
		dynamic_font.destroy(mut renderer) or {}
	}
	assert dynamic_font.mode == .dynamic
	assert dynamic_font.texture.options.format == .r8_unorm
	assert dynamic_font.texture.mip_levels == 1
	assert dynamic_font.sdf_border == int(sdf_spread) + 1
	assert sdf_source_pixel_size >= 64.0
	assert dynamic_font.face.metrics().pixel_size >= f32(sdf_source_pixel_size) - 0.01
	assert math.abs(dynamic_font.metrics().pixel_size - 7.0) < 0.01
	assert math.abs(dynamic_font.line_height(1.0) - 6.0) < 0.01
	assert math.abs(dynamic_font.metrics().cap_height - 5.0) < 0.75
	assert dynamic_font.text_width('M', 1.0) > dynamic_font.text_width('i', 1.0)
	// Selecting dynamic mode on default settings still raises the 512 atlas to the 1024 minimum.
	mut settings := default_settings()
	settings.mode = .dynamic
	settings.face.charset = 'SDF '
	mut selected := load(mut renderer, settings)!
	defer {
		selected.destroy(mut renderer) or {}
	}
	assert selected.mode == .dynamic
	assert selected.texture.width == 1024
	// The original raster coverage path and the built-in bitmap font must keep working.
	mut bitmap_font := load(mut renderer, default_settings())!
	defer {
		bitmap_font.destroy(mut renderer) or {}
	}
	assert bitmap_font.mode == .bitmap
	assert bitmap_font.texture.options.format == .rgba8_unorm
	assert math.abs(bitmap_font.metrics().cap_height - 5.0) < 0.01
	mut bitmap := create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut bitmap.texture) or {}
	}
	assert bitmap.text_width('SCORE', 2.0) == 40.0
}

// Partial FreeType coverage on glyph edge pixels refines the distance field to subpixel
// precision instead of snapping every edge to the binary source mask.
fn test_sdf_glyph_pixels_uses_subpixel_coverage() {
	full := sdf_glyph_pixels([u8(255)], 1, 1, 4, 1)
	edge := sdf_glyph_pixels([u8(170)], 1, 1, 4, 1)
	soft := sdf_glyph_pixels([u8(90)], 1, 1, 4, 1)
	center := 4
	assert full[center] > edge[center]
	assert edge[center] > 127
	assert soft[center] < 127
	assert soft[center] > 112
	// The binary mask alone gives both edge pixels the same value.
	strong := sdf_glyph_pixels([u8(250)], 1, 1, 4, 1)
	assert strong[center] > edge[center]
}

// Dynamic text draws through the SDF pipeline and shares the 2D batch with ordinary rectangles.
fn test_dynamic_text_draws_with_batch() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(96, 48)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	mut face := load_default_text_font_dynamic(mut renderer)!
	defer {
		face.destroy(mut renderer) or {}
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	face.draw_text(mut renderer, 8, 4, 4.0, 'SDF', [f32(1.0), 1.0, 1.0, 1.0]!)!
	// A rectangle after a glyph draw must restore the plain white texture and leave SDF mode.
	renderer.set_white_texture()
	renderer.draw_rect(70, 4, 16, 16, [f32(1.0), 0.0, 0.0, 1.0]!)!
	renderer.end_view(mut view)!
	pixels := view.pixels()
	assert pixels.len == 96 * 48 * 4
	mut lit := 0
	for i in 0 .. 96 * 48 {
		if pixels[i * 4] > 128 && pixels[i * 4 + 1] > 128 && pixels[i * 4 + 2] > 128 {
			lit++
		}
	}
	assert lit > 50
	red := (12 * 96 + 78) * 4
	assert pixels[red] > 200 && pixels[red + 1] < 40 && pixels[red + 2] < 40
}

// Dynamic text must keep one-pixel strokes visible at every subpixel offset and put partial
// coverage on glyph edges, so antialiasing is on by default and a thin stem never falls between
// pixel centers.
fn test_dynamic_text_antialiases_subpixel_strokes() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(160, 128)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	mut face := load_default_text_font_dynamic(mut renderer)!
	defer {
		face.destroy(mut renderer) or {}
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	// 1.7x makes the capital L stem about one screen pixel wide. 0.265 previously placed the stem
	// between two pixel centers and the SDF derivative dropped it.
	face.draw_text(mut renderer, 8.265, 4, 1.7, 'L', [f32(1), 1, 1, 1]!)!
	face.draw_text(mut renderer, 8.515, 20, 1.7, 'L', [f32(1), 1, 1, 1]!)!
	face.draw_text(mut renderer, 8.0, 36, 1.7, 'L', [f32(1), 1, 1, 1]!)!
	// A large glyph at a fractional x shows the normal antialiased edge ramp.
	face.draw_text(mut renderer, 8.4, 60, 6.0, 'L', [f32(1), 1, 1, 1]!)!
	// A tiny quad that samples unused zero-distance atlas texels with a huge UV span catches a
	// ramp floor wider than the field: without the clamp it paints a translucent box on background.
	renderer.draw_sdf_quad(&face.face.texture, 136, 112, 4.0, 4.0, 0.0, [f32(0.25), 0.75, 0.5,
		1.0]!,
		[f32(1), 1, 1, 1]!)!
	renderer.end_view(mut view)!
	pixels := view.pixels()
	for row in 0 .. 3 {
		y0 := 4 + row * 16
		mut stem_max := 0
		mut partial := 0
		for y in y0 .. y0 + 12 {
			for x in 8 .. 30 {
				v := int(pixels[(y * 160 + x) * 4])
				if y < y0 + 7 && v > stem_max {
					stem_max = v
				}
				if v > 20 && v < 235 {
					partial++
				}
			}
		}
		assert stem_max > 100
		assert partial > 0
	}
	mut edge_partial := 0
	mut full := 0
	for y in 60 .. 96 {
		for x in 8 .. 70 {
			v := int(pixels[(y * 160 + x) * 4])
			if v > 20 && v < 235 {
				edge_partial++
			}
			if v > 240 {
				full++
			}
		}
	}
	assert full > 50
	assert edge_partial > 10
	assert pixels[(120 * 160 + 150) * 4] == 0
	for y in 108 .. 116 {
		for x in 132 .. 140 {
			assert pixels[(y * 160 + x) * 4] == 0
		}
	}
}

// Out-of-range supersample values clamp to 1..8.
fn test_supersample_clamps() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut settings := default_settings()
	settings.face.pixel_size = 7.0
	settings.face.charset = 'H '
	settings.atlas_size = 256
	mut low_settings := settings
	low_settings.supersample = 0.25
	mut low := load(mut renderer, low_settings)!
	defer {
		low.destroy(mut renderer) or {}
	}
	assert math.abs(low.face.metrics().pixel_size - 7.0) < 0.01
	assert math.abs(low.metrics().pixel_size - 7.0) < 0.01
	mut high_settings := settings
	high_settings.supersample = 64.0
	mut high := load(mut renderer, high_settings)!
	defer {
		high.destroy(mut renderer) or {}
	}
	assert math.abs(high.face.metrics().pixel_size - 56.0) < 0.01
	assert math.abs(high.metrics().pixel_size - 7.0) < 0.5
}

fn icon_test_font_path() string {
	return os.join_path(@DIR, '..', 'tests', 'assets', 'fonts', 'shrew_icons_test.ttf')
}

fn icon_test_settings(mode FontMode) Settings {
	return Settings{
		face:       core.Settings{
			path:             icon_test_font_path()
			pixel_size:       32.0
			charset:          ''
			extra_codepoints: [0xE000, 0xE001, 0xF015]
		}
		atlas_size: 512
		mode:       mode
	}
}

// Icon-only faces draw their PUA glyphs in bitmap and SDF modes. A space advances even when the
// face has no space glyph and no '?' fallback, so two icons stay separated on screen.
fn test_icon_font_draws_icons_and_spaces() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(96, 48)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	for mode in [FontMode.bitmap, .dynamic] {
		mut face := load(mut renderer, icon_test_settings(mode))!
		icon_square := rune(0xE000)
		icon_play := rune(0xE001)
		text := '${icon_square} ${icon_play}'
		square := face.face.glyph(0xE000) or { return error('${mode}: square icon missing') }
		play := face.face.glyph(0xE001) or { return error('${mode}: play icon missing') }
		if square.width <= 0 || square.height <= 0 || play.width <= 0 || play.height <= 0 {
			return error('${mode}: icon glyphs have empty coverage')
		}
		one_w := face.text_width('${icon_square}', 1.0)
		two_w := face.text_width(text, 1.0)
		if two_w <= one_w * 2.0 {
			return error('${mode}: missing space did not advance between icons (${one_w} vs ${two_w})')
		}
		view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
		renderer.begin_view(mut view)!
		face.draw_text(mut renderer, 8.0, 4.0, 1.0, text, [f32(1.0), 1.0, 1.0, 1.0]!)!
		renderer.end_view(mut view)!
		pixels := view.pixels()
		mut lit := 0
		mut empty_columns := 0
		mut gap_run := 0
		mut saw_ink := false
		mut had_inner_gap := false
		for x in 0 .. 96 {
			mut column_lit := 0
			for y in 0 .. 48 {
				i := (y * 96 + x) * 4
				if pixels[i] > 128 && pixels[i + 1] > 128 && pixels[i + 2] > 128 {
					column_lit++
				}
			}
			if column_lit > 0 {
				lit += column_lit
				if saw_ink && gap_run >= 3 {
					had_inner_gap = true
				}
				saw_ink = true
				gap_run = 0
			} else {
				empty_columns++
				if saw_ink {
					gap_run++
				}
			}
		}
		if lit < 80 || empty_columns == 0 || !had_inner_gap {
			return error('${mode}: icon text did not draw two separated glyph regions (lit ${lit}, empty columns ${empty_columns}, gap ${had_inner_gap})')
		}
		face.destroy(mut renderer)!
	}
}
