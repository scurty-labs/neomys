module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Draws a layered warm triangle and a translucent blue panel. Coordinates are pixels with the
// origin at the top-left, and every shape shares one 2D batch.
// Build: v -o triangle triangle.v
// Run:   xvfb-run -a ./triangle      (or ./triangle on a real display)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// Create the window and the renderer that owns its Vulkan objects.
	mut window := neomys.create_sdl_window('neomys triangle', 960, 600)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		// Release the renderer before the window it presents into.
		renderer.destroy()
		window.destroy()
	}
	// The view owns the clear colour and the 2D pass.
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.025), 0.038, 0.078, 1.0]!
	})!
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	println('window open: close it to quit, or run ./triangle N for N frames')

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

	mut frame := 0
	// One iteration records and presents one frame.
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// Recreate the swapchain when the drawable size changes.
			renderer.resize(window.width, window.height)!
		}
		// A false result means no image was acquired; skip this frame.
		started := renderer.begin_view(mut view)!
		if !started {
			continue
		}
		// Use the current drawable size so the shapes scale with the window.
		w := f32(renderer.width)
		h := f32(renderer.height)

		// Soft bands and a translucent side panel give the 2D scene depth.
		renderer.draw_rect(0, h * 0.72, w, h * 0.28, [f32(0.018), 0.028, 0.06, 0.55]!)!
		renderer.draw_rect(w * 0.70, 0, w * 0.30, h, [f32(0.05), 0.075, 0.15, 0.55]!)!
		renderer.draw_rect(w * 0.06, h * 0.68, w * 0.19, h * 0.13,
			[f32(0.12), 0.42, 0.85, 0.34]!)!
		renderer.draw_rect(w * 0.06, h * 0.68, w * 0.19, 3, [f32(0.42), 0.80, 1.0, 0.9]!)!

		// A nested series of triangles forms a warm coral-to-gold gradient.
		cx := w * 0.62
		cy := h * 0.52
		size := h * 0.33
		renderer.draw_triangle(cx + 14, cy - size + 10, cx + size * 0.95 + 14,
			cy + size * 0.74 + 10, cx - size * 0.95 + 14, cy + size * 0.74 + 10,
			[f32(0.01), 0.018, 0.04, 0.55]!)!
		shades := [
			[f32(1.0), 0.42, 0.34, 1.0]!,
			[f32(1.0), 0.50, 0.34, 1.0]!,
			[f32(1.0), 0.60, 0.36, 1.0]!,
			[f32(1.0), 0.70, 0.40, 1.0]!,
			[f32(1.0), 0.80, 0.46, 1.0]!,
			[f32(1.0), 0.90, 0.58, 1.0]!,
		]
		for i, color in shades {
			k := f32(i) / f32(shades.len - 1)
			top_y := cy - size + k * size * 0.36
			base_y := cy + size * 0.72 - k * size * 0.28
			half := size * (0.92 - k * 0.56)
			renderer.draw_triangle(cx, top_y, cx + half, base_y, cx - half, base_y, color)!
		}

		// Glassy title panel with thin gold, cyan and coral accent bars.
		renderer.draw_rect(40, 36, 450, 108, [f32(0.018), 0.028, 0.06, 0.86]!)!
		renderer.draw_rect(40, 36, 120, 3, [f32(1.0), 0.80, 0.48, 1.0]!)!
		renderer.draw_rect(160, 36, 200, 3, [f32(0.42), 0.80, 1.0, 1.0]!)!
		renderer.draw_rect(360, 36, 130, 3, [f32(1.0), 0.56, 0.44, 1.0]!)!
		// A small pulse on the corner mark keeps the frame alive without moving the shapes.
		pulse := 0.65 + 0.30 * f32(math.sin(f64(f32(frame) * 0.10)))
		renderer.draw_rect(w - 88, 48, 34, 34, [f32(1.0), pulse, 0.45, 1.0]!)!
		renderer.draw_rect(w - 94, 42, 46, 3, [f32(0.42), 0.80, 1.0, 0.9]!)!
		// Text is queued last so its atlas stays bound for the glyphs only.
		font.draw_text(mut renderer, 58, 56, 4.0, 'TRIANGLE', [f32(1.0), 0.92, 0.78, 1.0]!)!
		font.draw_text(mut renderer, 58, 98, 2.4, '2D BATCH · RECTANGLE + TRIANGLE',
			[f32(0.82), 0.88, 0.98, 1.0]!)!

		// Submit the queued shapes in one batch and present.
		renderer.end_view(mut view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames')
	println('ok')
}
