module main

import math
import os
import time
import neomys
import neomys.font as nfont

// GPU instancing: an 8x8x8 grid of cubes drawn with one draw_mesh_instanced call. The cube geometry is
// uploaded once; the 512 model matrices and colour tints travel in the frame's instance buffer and the
// vertex shader fetches them per instance. The depth buffer resolves the grid.
// Build: v -o instanced_cubes instanced_cubes.v
// Run:   xvfb-run -a ./instanced_cubes      (or ./instanced_cubes N for N frames)

const grid = 8
const spacing = 0.36
const cube_scale = 0.26

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys instanced cubes', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	// Upload the cube once into device-local memory; frames never copy its geometry again.
	// Only the small per-instance transform and tint array changes each frame.
	mut cube_handle := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube_handle) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	println('window open: close it to quit, or run ./instanced_cubes N for N frames')

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	eye := [f32(2.6), 2.4, 4.6]!
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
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
		t := f32(frame) * 0.015
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, origin, up)
		frame_view.clear = [f32(0.03), 0.042, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		half := f32(grid - 1) * 0.5
		last := f32(grid - 1)
		// Build one Instance for each cube. The transform places and spins it; the tint gives each
		// axis a different colour so the grid is easy to read.
		mut instances := []neomys.Instance{cap: grid * grid * grid}
		for z in 0 .. grid {
			for y in 0 .. grid {
				for x in 0 .. grid {
					px := (f32(x) - half) * spacing
					py := (f32(y) - half) * spacing
					pz := (f32(z) - half) * spacing
					spin := t + f32(x + y * grid + z * grid * grid) * 0.03
					model := neomys.mat4_mul(neomys.mat4_translate(px, py, pz), neomys.mat4_mul(neomys.mat4_rotate_y(spin), neomys.mat4_mul(neomys.mat4_rotate_x(spin *
						0.7), neomys.mat4_scale(cube_scale, cube_scale, cube_scale))))
					fx := f32(x) / last
					fy := f32(y) / last
					fz := f32(z) / last
					tint := [f32(0.56) + 0.44 * (0.35 + 0.65 * fy),
						f32(0.64) + 0.36 * (0.35 + 0.65 * fz), f32(0.76) + 0.24 * (0.35 + 0.65 * fx),
						1.0]!
					instances << neomys.Instance{
						transform: model
						tint:      tint
					}
				}
			}
		}
		// One draw call covers all 512 instances. The vertex shader reads each instance's transform
		// and tint from the buffer the renderer filled from `instances`.
		renderer.draw_mesh_instanced_handle(cube_handle, neomys.mat4_mul(projection, view), instances)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		if frame == 0 {
			stats := renderer.stats()
			println('draws=${stats.draw_calls} instances=${stats.instance_count} uploaded=${stats.uploaded_bytes} bytes')
		}
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames, ${grid * grid * grid} instances per frame in one draw call')
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	renderer.draw_rect(20, 18, 520, 94, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 18, 92, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(118, 18, 402, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 32, 3.8, 'INSTANCED CUBES', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.3, '512 CUBES · ONE INSTANCED DRAW', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
}
