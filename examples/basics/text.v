module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Text through the bundled default face with dynamic signed-distance scaling. The atlas is baked
// once at a high source size and stays sharp at every draw scale; draw_text turns a string into
// quads in the 2D batch, so the whole specimen is one draw call.
// Build: v -o text text.v
// Run:   xvfb-run -a ./text      (or ./text N for N frames)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// Standard window and renderer setup.
	mut window := neomys.create_sdl_window('neomys text', 1040, 660)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.025), 0.038, 0.078, 1.0]!
	})!
	defer {
		// Release the renderer before the window it presents into.
		renderer.destroy()
		window.destroy()
	}
	// Bake the default face atlas once with SDF scaling. The wrapper keeps the 3x5 cap-top and
	// line-step layout while glyph edges stay sharp at any runtime scale.
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	println('window open: close it to quit, or run ./text N for N frames')

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	swatches := [
		[f32(1.0), 0.80, 0.48, 1.0]!,
		[f32(1.0), 0.56, 0.44, 1.0]!,
		[f32(0.72), 0.62, 1.0, 1.0]!,
		[f32(0.42), 0.80, 1.0, 1.0]!,
		[f32(0.55), 0.92, 0.76, 1.0]!,
		[f32(1.0), 0.92, 0.78, 1.0]!,
	]

	mut frame := 0
	// Draw the same specimen each frame, with a small animation on the title colour.
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// Recreate the swapchain and attachments for the new size.
			renderer.resize(window.width, window.height)!
		}
		frame_view.clear = [f32(0.025), 0.038, 0.078, 1.0]!
		// Skip frames where the swapchain is not ready.
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		w := f32(renderer.width)
		h := f32(renderer.height)

		// A glassy specimen card over the deep indigo background.
		renderer.draw_rect(36, 24, w - 72, h - 48, [f32(0.018), 0.028, 0.06, 0.62]!)!
		renderer.draw_rect(36, 24, 140, 3, [f32(1.0), 0.80, 0.48, 1.0]!)!
		renderer.draw_rect(176, 24, 260, 3, [f32(0.42), 0.80, 1.0, 1.0]!)!
		renderer.draw_rect(436, 24, 140, 3, [f32(1.0), 0.56, 0.44, 1.0]!)!
		renderer.draw_rect(64, 178, w - 128, 2, [f32(0.22), 0.34, 0.56, 0.85]!)!
		renderer.draw_rect(64, 508, w - 128, 2, [f32(0.22), 0.34, 0.56, 0.85]!)!
		// Solid palette swatches are queued before any glyph draw, while the default
		// white texture is still bound for rectangle fills.
		for i, color in swatches {
			x := 628.0 + f32(i) * 64.0
			renderer.draw_rect(x, 238, 54, 54, [f32(0.018), 0.028, 0.06, 0.9]!)!
			renderer.draw_rect(x + 4, 242, 46, 46, color)!
			renderer.draw_rect(x + 4, 242, 46, 3, [f32(1.0), 1.0, 1.0, 0.35]!)!
		}

		// Pulse the title between warm gold and cream so the animation is easy to see.
		pulse := 0.55 + 0.45 * f32(math.sin(f64(f32(frame) * 0.08)) * 0.5 + 0.5)
		title_color := [f32(1.0), 0.70 + 0.22 * pulse, 0.36 + 0.32 * pulse, 1.0]!
		font.draw_text(mut renderer, 64, 54, 10.0, 'NEOMYS', title_color)!
		font.draw_text(mut renderer, 68, 142, 2.8, 'DEJAVU SANS · TYPE & COLOR SPECIMEN',
			[f32(0.68), 0.86, 1.0, 1.0]!)!

		// Headline and uppercase rows: big, readable samples with generous line spacing.
		font.draw_text(mut renderer, 64, 204, 2.2, 'HEADLINE', [f32(0.62), 0.74, 0.92, 1.0]!)!
		font.draw_text(mut renderer, 64, 238, 4.0, 'Aa Bb Cc Dd Ee Ff Gg',
			[f32(1.0), 0.92, 0.78, 1.0]!)!

		font.draw_text(mut renderer, 64, 302, 2.2, 'UPPERCASE', [f32(0.62), 0.74, 0.92, 1.0]!)!
		font.draw_text(mut renderer, 64, 334, 2.8, 'ABCDEFGHIJKLMNOPQRSTUVWXYZ',
			[f32(0.82), 0.88, 0.98, 1.0]!)!

		font.draw_text(mut renderer, 64, 384, 2.2, 'NUMERALS & SYMBOLS', [f32(0.62), 0.74, 0.92,
			1.0]!)!
		font.draw_text(mut renderer, 64, 416, 2.6, '0123456789  . , : - / % = _ ( ) * +',
			[f32(0.82), 0.88, 0.98, 1.0]!)!

		// A compact six-colour palette beside the specimen.
		font.draw_text(mut renderer, 628, 204, 2.2, 'PALETTE', [f32(0.62), 0.74, 0.92, 1.0]!)!

		// A quiet footer states the batching point without crowding the specimen.
		font.draw_text(mut renderer, 64, 530, 2.8, 'TEXT IS ONE DRAW CALL',
			[f32(0.55), 0.92, 0.76, 1.0]!)!
		font.draw_text(mut renderer, 64, 572, 2.2, 'TRUE-TYPE GLYPH ATLAS · 2D BATCH',
			[f32(0.62), 0.74, 0.92, 1.0]!)!

		// Submit the text batch and present the frame.
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames of TrueType text')
}
