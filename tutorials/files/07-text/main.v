module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Text and fonts tutorial.
// Draws the built-in 3x5 bitmap font, the bundled dynamic SDF HUD face, and a larger dynamic
// TrueType face with wrapped and aligned text. All text goes through the 2D batch after 3D work
// in the same frame.
// Build: v -d x11 -o /tmp/tutorial-07 shrew/neomys/tutorials/files/07-text/main.v
// Run:   /tmp/tutorial-07          (or /tmp/tutorial-07 120 for 120 frames)

const width = 900
const height = 560

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut limit := 0
	for arg in os.args[1..] {
		if arg == '--' {
			continue
		}
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	mut window := neomys.create_window('neomys tutorial 07 - text', width, height)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.024, 0.035, 1.0]!
	})!

	// Built-in 3x5 bitmap font. It needs no font file: the atlas is generated and uploaded once.
	mut bitmap := nfont.create_bitmap_font(mut renderer)!
	defer {
		// BitmapFont owns its texture directly; destroy it before the renderer.
		renderer.destroy_texture(mut bitmap.texture) or {}
	}

	// Bundled default face through the small HUD wrapper. Dynamic mode keeps DejaVu Sans at the
	// same 7 px design size and 6 px line step while SDF glyphs stay sharp at any draw scale.
	mut hud := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		hud.destroy(mut renderer) or {}
	}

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

	// Metrics and widths are useful before placing text. They are in design pixels at scale 1.
	println('HUD line height: ${hud.line_height(1.0):.1f} px')
	println('title line height: ${title.line_height(1.0):.1f} px, width of NEOMYS: ${title.text_width('NEOMYS', 1.0):.1f} px')

	started := time.now()
	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}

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
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} text frames')
}
