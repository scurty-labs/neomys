module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Lit instancing: an 8x8x8 grid with per-face normals, a directional light and a scene
// uniform buffer. Geometry is uploaded once; one instanced draw shades all 512 cubes.
// Build: v -o lit_cubes lit_cubes.v
// Run:   xvfb-run -a ./lit_cubes          (or ./lit_cubes N for N frames)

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
	mut window := neomys.create_sdl_window('neomys lit cubes', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	// A lit mesh stores a normal per vertex. Upload it once; every instance shares it.
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut cube) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	// The light belongs to the view, so another view can use a different sun or ambient colour.
	frame_view.set_ambient([f32(0.14), 0.16, 0.22])
	frame_view.set_lights([
		neomys.directional_light([f32(-0.45), -1.0, -0.35]!, [f32(1.0), 0.88, 0.72]!, 1.0),
		neomys.directional_light([f32(0.6), -0.4, -0.5]!, [f32(0.35), 0.55, 1.0]!, 0.45),
	])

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
	last := f32(grid - 1)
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
		// The instance buffer carries only transforms and tints. Normals come from the shared mesh
		// and must be transformed with the model matrix by the shader.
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
		// One lit instanced draw shades all cubes. The lit shader uses the view's light and ambient
		// values, which were set once above.
		renderer.draw_lit_instanced_handle(cube, neomys.mat4_mul(projection, view), instances)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} lit frames, ${grid * grid * grid} instances per frame in one draw call')
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	renderer.draw_rect(20, 18, 500, 94, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 18, 88, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(114, 18, 386, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 32, 3.8, 'LIT CUBES', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.3, '512 INSTANCES · ONE LIT DRAW', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
}
