module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Object-ID picking: clicking renders the cubes into an offscreen target with one flat colour per
// cube, reads the pixel under the cursor, and highlights the matching cube in the normal scene. The
// ID pass never touches the window; only the readback pixel is used.
// Build: v -o picking picking.v
// Run:   xvfb-run -a ./picking      (or ./picking N for N frames)

const cube_count = 4
const id_colors = [
	[u8(255), 0, 0]!,
	[u8(0), 255, 0]!,
	[u8(0), 0, 255]!,
	[u8(255), 255, 0]!,
]
const cube_colors = [
	[f32(1.0), 0.56, 0.44]!,
	[f32(0.42), 0.80, 1.0]!,
	[f32(0.55), 0.92, 0.76]!,
	[f32(0.72), 0.62, 1.0]!,
]

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys picking', 800, 500)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.03), 0.042, 0.085, 1.0]!
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	// The ID target matches the window size, so a click position is also the pixel to read. It is
	// separate from the visible scene and is only rendered when the user clicks.
	mut id_target := renderer.create_render_target(renderer.width, renderer.height)!
	defer {
		renderer.destroy_render_target(mut id_target) or {}
	}
	mut id_view := renderer.create_target_view(id_target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	println('click a cube to select it; close the window to quit, or run ./picking N for N frames')

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	cube := neomys.cube_mesh()
	eye := [f32(0.0), 1.1, 4.4]!
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
	mut selected := -1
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
			renderer.destroy_render_target(mut id_target)!
			id_target = renderer.create_render_target(renderer.width, renderer.height)!
			id_view = renderer.create_target_view(id_target, neomys.ViewDesc{
				clear: [f32(0.0), 0.0, 0.0, 1.0]!
			})!
		}
		t := f32(frame) * 0.02
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, origin, up)

		// On a click, render each cube in a unique flat colour into the ID target. Reading one texel
		// tells us which cube is under the pointer without any CPU ray intersection.
		if click := window.take_click() {
			x := click[0]
			y := click[1]
			if x >= 0 && y >= 0 && x < int(renderer.width) && y < int(renderer.height) {
				id_view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
				renderer.begin_view(mut id_view)!
				for i in 0 .. cube_count {
					model := cube_model(i, t, 0.8)
					colour := id_colors[i]
					ids := cube.with_color([f32(colour[0]) / 255.0, f32(colour[1]) / 255.0,
						f32(colour[2]) / 255.0, 1.0]!)
					renderer.draw_mesh(ids, neomys.mat4_mul(projection, neomys.mat4_mul(view,
						model)))!
				}
				renderer.end_view(mut id_view)!
				// The readback is RGBA8. Index it like an image: row-major, four bytes per pixel.
				ids := id_view.pixels()
				index := (y * int(renderer.width) + x) * 4
				selected = -1
				for i in 0 .. cube_count {
					colour := id_colors[i]
					if close_enough(ids[index], colour[0]) && close_enough(ids[index + 1], colour[1])
						&& close_enough(ids[index + 2], colour[2]) {
						selected = i
						break
					}
				}
				if selected >= 0 {
					println('picked cube ${selected} at (${x}, ${y})')
				} else {
					println('no cube at (${x}, ${y})')
				}
			}
		}

		// The visible frame is separate from the ID pass. Only the selected cube changes colour;
		// the rest keep their normal material.
		frame_view.clear = [f32(0.03), 0.042, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		for i in 0 .. cube_count {
			model := cube_model(i, t, 0.8)
			mut mesh := cube
			if i == selected {
				mesh = cube.with_color([f32(1.0), 0.86, 0.50, 1.0]!)
			} else {
				colour := cube_colors[i]
				mesh = cube.with_color([colour[0], colour[1], colour[2], 1.0]!)
			}
			renderer.draw_mesh(mesh, neomys.mat4_mul(projection, neomys.mat4_mul(view, model)))!
		}
		draw_hud(mut renderer, font, selected)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; selected cube: ${selected}')
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont, selected int) ! {
	renderer.draw_rect(20, 18, 560, 94, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 18, 104, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(130, 18, 430, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 32, 3.8, 'OBJECT-ID PICKING', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.3, 'CLICK A CUBE · READ ONE PIXEL', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
	w := f32(renderer.width)
	h := f32(renderer.height)
	renderer.draw_rect(0, h - 58, w, 58, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(0, h - 58, w, 2, [f32(0.42), 0.80, 1.0, 0.8])!
	selected_text := if selected < 0 { 'NONE' } else { 'CUBE ${selected}' }
	font.draw_text(mut renderer, 24, h - 38, 2.2, 'SELECTED: ${selected_text}   ·   COLOUR MATCH FROM THE ID TARGET', [
		f32(0.82),
		0.88,
		0.98,
		1.0,
	])!
}

// cube_model places cube `index` in a row and makes it bob and spin with time `t`.
fn cube_model(index int, t f32, size f32) neomys.Mat4 {
	x := (f32(index) - 1.5) * 1.1
	bob := f32(math.sin(f64(t * 1.3 + f32(index)))) * 0.15
	return neomys.mat4_mul(neomys.mat4_translate(x, bob, 0), neomys.mat4_mul(neomys.mat4_rotate_y(t * 1.2 + f32(index)), neomys.mat4_scale(size, size, size)))
}

// close_enough tolerates a few colour codes of difference from the GPU readback and sRGB rounding.
fn close_enough(a u8, b u8) bool {
	return (int(a) - int(b)) * (int(a) - int(b)) <= 4
}
