module main

import math
import os
import time
import neomys

// Tutorial 02: draw coloured shapes in 2D, animate them, and read basic input.
// Build: v -d x11 -o /tmp/neomys-tutorial-02 shrew/neomys/tutorials/files/02-2d/main.v
// Run:   /tmp/neomys-tutorial-02            (close the window or press Escape to quit)
//        /tmp/neomys-tutorial-02 240        (quit after 240 frames)

const palettes = [
	[f32(0.95), 0.45, 0.18, 1.0]!,
	[f32(0.20), 0.65, 0.95, 1.0]!,
	[f32(0.55), 0.85, 0.35, 1.0]!,
]

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('Neomys tutorial 02', 900, 560)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.03), 0.04, 0.07, 1.0]!
	})!
	println('Neomys tutorial 02: Escape quits, Space pauses, click changes the palette')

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

	mut palette := 0
	mut paused := false
	mut space_was_down := false
	mut elapsed := f32(0.0)
	mut last := time.now()
	mut frame := 0

	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.key_pressed(.escape) {
			break
		}
		// key_pressed reports held state. Compare with the previous frame for a one-shot toggle.
		space := window.key_pressed(.space)
		if space && !space_was_down {
			paused = !paused
		}
		space_was_down = space
		// take_click consumes the latest click. It returns none when there is no new click.
		if click := window.take_click() {
			palette = (palette + 1) % palettes.len
			println('click at ${click[0]}, ${click[1]} -> palette ${palette}')
		}

		now := time.now()
		dt := f32(time.since(last).microseconds()) / 1_000_000.0
		last = now
		if !paused {
			elapsed += dt
		}

		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		if !renderer.begin_view(mut frame_view)! {
			continue
		}

		// Coordinates are pixels. The origin is the top-left corner and y points down.
		w := f32(renderer.width)
		h := f32(renderer.height)
		accent := palettes[palette]

		// Later 2D calls draw on top of earlier ones. First, draw a translucent panel.
		renderer.draw_rect(w * 0.5 - 260.0, h * 0.5 - 150.0, 520.0, 300.0,
			[f32(0.10), 0.13, 0.20, 0.85]!)!
		// Draw a thin bar that moves left and right with a sine wave.
		bar_x := w * 0.5 + f32(math.sin(f64(elapsed * 1.4))) * (w * 0.22) - 90.0
		renderer.draw_rect(bar_x, h * 0.5 - 110.0, 180.0, 18.0, accent)!
		// Draw a translucent square over the bar. Its alpha blends with what is below it.
		renderer.draw_rect(w * 0.5 - 90.0, h * 0.5 - 95.0, 180.0, 180.0,
			[accent[0], accent[1], accent[2], 0.28]!)!
		// Draw a triangle that floats up and down. This triangle is drawn after the square,
		// so it appears on top of it.
		bob := f32(math.sin(f64(elapsed * 2.2))) * 28.0
		tri_y := h * 0.5 + 20.0 + bob
		renderer.draw_triangle(w * 0.5, tri_y - 70.0, w * 0.5 + 85.0, tri_y + 55.0,
			w * 0.5 - 85.0, tri_y + 55.0, [f32(1.0), 0.92, 0.72, 1.0]!)!
		// Draw a second translucent rectangle on top of the triangle corners.
		renderer.draw_rect(w * 0.5 - 55.0, h * 0.5 + 115.0, 110.0, 22.0,
			[f32(0.95), 0.45, 0.18, 0.65]!)!

		// end_view uploads the 2D batch, draws the shapes and presents the frame.
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames')
}
