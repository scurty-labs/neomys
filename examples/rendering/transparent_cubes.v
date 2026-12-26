module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Transparency: opaque cubes go through draw_mesh (depth written). Translucent cubes go through
// draw_mesh_transparent with their camera distance; the renderer sorts them back to front, tests them
// against opaque depth, writes no depth and blends them, so layers stack correctly.
// Build: v -o transparent_cubes transparent_cubes.v
// Run:   xvfb-run -a ./transparent_cubes      (or ./transparent_cubes N for N frames)

const alpha_cubes = 6

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys transparent cubes', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.045), 0.035, 0.11, 1.0]!
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	println('window open: close it to quit, or run ./transparent_cubes N for N frames')

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	eye := [f32(0.0), 1.8, 4.5]!
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
	translucent := [
		[f32(1.0), 0.48, 0.38, 0.55]!,
		[f32(0.34), 0.76, 1.0, 0.55]!,
		[f32(0.50), 0.92, 0.66, 0.55]!,
		[f32(1.0), 0.80, 0.36, 0.55]!,
		[f32(0.74), 0.50, 0.98, 0.55]!,
		[f32(0.32), 0.90, 0.88, 0.55]!,
	]
	back_mesh := shaded_cube([f32(0.98), 0.76, 0.42, 1.0]!)
	mut translucent_meshes := []neomys.Mesh{cap: alpha_cubes}
	for color in translucent {
		translucent_meshes << shaded_cube(color)
	}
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
		t := f32(frame) * 0.02
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(50)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, [f32(0.0), 0.05, -0.2]!, up)
		frame_view.clear = [f32(0.045), 0.035, 0.11, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// Opaque layer first: a warm golden cube behind the glassy ones. It writes depth, so the
		// transparent cubes can test against it and stay in front.
		back := neomys.mat4_mul(neomys.mat4_translate(0, -0.1, -1.1), neomys.mat4_scale(1.7,
			1.7, 1.7))
		renderer.draw_mesh(back_mesh, neomys.mat4_mul(projection, neomys.mat4_mul(view, back)))!
		// Each translucent cube passes its distance from the camera. The renderer sorts these draws
		// back to front, writes no depth and blends them over the opaque layer.
		for i in 0 .. alpha_cubes {
			angle := t * 0.8 + f32(i) * (2.0 * f32(math.pi) / f32(alpha_cubes))
			px := f32(math.cos(f64(angle))) * 1.55
			pz := f32(math.sin(f64(angle))) * 1.25
			py := f32(math.sin(f64(t + f32(i)))) * 0.45
			model := neomys.mat4_mul(neomys.mat4_translate(px, py, pz), neomys.mat4_mul(neomys.mat4_rotate_y(t * 1.5 + f32(i)), neomys.mat4_scale(0.95, 0.95, 0.95)))
			distance := math.sqrt(f64((px - eye[0]) * (px - eye[0]) + (py - eye[1]) * (py -
				eye[1]) + (pz - eye[2]) * (pz - eye[2])))
			renderer.draw_mesh_transparent(translucent_meshes[i], neomys.mat4_mul(projection, neomys.mat4_mul(view, model)), f32(distance))!
		}
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; ${alpha_cubes} sorted translucent cubes')
}

// Gives each cube face a different brightness so translucent layers read as solid 3D blocks.
fn shaded_cube(color [4]f32) neomys.Mesh {
	base := neomys.cube_mesh()
	shades := [f32(1.0), 0.84, 0.64, 0.76, 0.90, 0.58]!
	mut vertices := []neomys.Vertex{cap: base.vertices.len}
	for i, vertex in base.vertices {
		shade := shades[(i / 4) % shades.len]
		vertices << neomys.Vertex{
			pos:   vertex.pos
			color: [color[0] * shade, color[1] * shade, color[2] * shade, color[3]]!
			uv:    vertex.uv
		}
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  base.indices.clone()
	}
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	renderer.draw_rect(20, 18, 540, 94, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 18, 102, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(128, 18, 412, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 32, 3.8, 'TRANSPARENT CUBES', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.3, 'SORTED GLASS · DEPTH-SAFE ALPHA', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
}
