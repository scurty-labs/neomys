module main

import math
import os
import time
import neomys
import neomys.font as nfont

// One batch, many quads: every tile below is a separate draw_rect, but they all land in the same
// vertex/index batch, so the frame is a single draw_indexed. A travelling wave blends a warm/cool
// palette across the grid.
// Build: v -o quad_batch quad_batch.v
// Run:   xvfb-run -a ./quad_batch      (or ./quad_batch on a real display)

const cols = 48
const rows = 30

const wave_palette = [
	[f32(0.05), 0.22, 0.52]!,
	[f32(0.07), 0.58, 0.72]!,
	[f32(0.36), 0.48, 0.94]!,
	[f32(0.70), 0.40, 0.86]!,
	[f32(1.0), 0.52, 0.38]!,
	[f32(1.0), 0.78, 0.48]!,
	[f32(1.0), 0.92, 0.74]!,
]

// wave_color interpolates the warm/cool palette for a value in 0..1.
fn wave_color(u f32) [4]f32 {
	clamped := math.clamp(u, f32(0.0), f32(1.0))
	scaled := clamped * f32(wave_palette.len - 1)
	mut index := int(scaled)
	if index >= wave_palette.len - 1 {
		index = wave_palette.len - 2
	}
	f := scaled - f32(index)
	a := wave_palette[index]
	b := wave_palette[index + 1]
	return [
		a[0] + (b[0] - a[0]) * f,
		a[1] + (b[1] - a[1]) * f,
		a[2] + (b[2] - a[2]) * f,
		1.0,
	]!
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// Standard window, renderer and view setup shared by the windowed examples.
	mut window := neomys.create_sdl_window('neomys quad batch', 960, 600)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	// The view owns the clear colour and the 2D pass for this frame.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.022), 0.032, 0.066, 1.0]!
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	println('window open: close it to quit, or run ./quad_batch N for N frames')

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
	// Each loop iteration records and presents one animated frame.
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// Resize the swapchain and attachments to the new window size.
			renderer.resize(window.width, window.height)!
		}
		frame_view.clear = [f32(0.022), 0.032, 0.066, 1.0]!
		// A false result means no swapchain image was ready; try again next frame.
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// Divide the drawable into equal tiles measured in pixels.
		w := f32(renderer.width)
		h := f32(renderer.height)
		tile_w := w / cols
		tile_h := h / rows
		// The phase moves both waves across the grid over time.
		phase := f32(frame) * 0.09
		for row in 0 .. rows {
			for col in 0 .. cols {
				wave := f32(math.sin(f64(f32(col) * 0.22 + f32(row) * 0.31 - phase)) * 0.5 + 0.5)
				glow := f32(math.sin(f64(f32(col) * 0.11 - f32(row) * 0.19 + phase * 0.6)) * 0.5 + 0.5)
				color := wave_color(wave * 0.72 + glow * 0.28)
				// draw_rect only queues vertices. All 1,440 quads share one batch.
				renderer.draw_rect(f32(col) * tile_w, f32(row) * tile_h, tile_w - 2.0,
					tile_h - 2.0, color)!
			}
		}

		// Readable title panel over the animated grid.
		renderer.draw_rect(36, 32, 480, 106, [f32(0.018), 0.028, 0.06, 0.88]!)!
		renderer.draw_rect(36, 32, 130, 3, [f32(1.0), 0.80, 0.48, 1.0]!)!
		renderer.draw_rect(166, 32, 210, 3, [f32(0.42), 0.80, 1.0, 1.0]!)!
		renderer.draw_rect(376, 32, 140, 3, [f32(1.0), 0.56, 0.44, 1.0]!)!
		font.draw_text(mut renderer, 54, 50, 3.8, 'QUAD BATCH', [f32(1.0), 0.92, 0.78, 1.0]!)!
		font.draw_text(mut renderer, 54, 92, 2.4, '${cols * rows} QUADS · ONE INDEXED DRAW',
			[f32(0.82), 0.88, 0.98, 1.0]!)!
		// end_view uploads the batch and records it as one indexed draw.
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('drew ${cols * rows} quads per frame in one batch')
	println('rendered ${frame} frames')
}
