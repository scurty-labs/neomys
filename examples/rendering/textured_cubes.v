module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Textured cubes: a generated 64x64 atlas holds four different quadrants, and each cube face maps its
// UVs to one quadrant. That exercises per-face UVs, sampler filtering and texture binding across draws.
// Build: v -o textured_cubes textured_cubes.v
// Run:   xvfb-run -a ./textured_cubes      (or ./textured_cubes N for N frames)

const atlas_size = 64
const cube_count = 3

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys textured cubes', 860, 520)!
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
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	// The atlas is a normal sampled texture. The cube's UVs choose one quadrant per face, so a
	// single texture supplies four different looks without extra draw calls.
	mut atlas := renderer.create_texture(atlas_size, atlas_size, make_atlas())!
	defer {
		renderer.destroy_texture(mut atlas) or {}
	}
	println('window open: close it to quit, or run ./textured_cubes N for N frames')

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	cube := atlas_cube()
	eye := [f32(0.0), 1.6, 4.8]!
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
		t := f32(frame) * 0.02
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(58)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, origin, up)
		frame_view.clear = [f32(0.03), 0.042, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// set_texture changes the texture used by the next 2D and textured-mesh draws. The mesh
		// carries its own UVs, so the same atlas gives each face a different quadrant.
		renderer.set_texture(atlas)!
		for i in 0 .. cube_count {
			angle := t + f32(i) * (2.0 * f32(math.pi) / f32(cube_count))
			model := neomys.mat4_mul(neomys.mat4_translate(f32(math.cos(f64(angle))) * 1.5, 0,
				f32(math.sin(f64(angle))) * 1.1), neomys.mat4_mul(neomys.mat4_rotate_y(t *
				1.4 + f32(i) * 0.8), neomys.mat4_mul(neomys.mat4_rotate_x(t * 0.8 + f32(i)),
				neomys.mat4_scale(0.9, 0.9, 0.9))))
			renderer.draw_mesh_textured(cube, neomys.mat4_mul(projection, neomys.mat4_mul(view,
				model)), atlas)!
		}
		renderer.set_texture(white)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; ${cube_count} textured cubes from one atlas')
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	renderer.draw_rect(20, 18, 520, 94, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 18, 98, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(124, 18, 392, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 32, 3.8, 'TEXTURED CUBES', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.3, '64 PX ATLAS · FOUR PATTERNS', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
}

// make_atlas generates the 64x64 RGBA image: four simple patterns in four quadrants.
fn make_atlas() []u8 {
	mut rgba := []u8{len: atlas_size * atlas_size * 4}
	half := atlas_size / 2
	for y in 0 .. atlas_size {
		for x in 0 .. atlas_size {
			mut r := u8(0)
			mut g := u8(0)
			mut b := u8(0)
			quadrant := if x < half {
				if y < half { 0 } else { 2 }
			} else {
				if y < half { 1 } else { 3 }
			}
			match quadrant {
				0 { // coral with warm gold pinstripes
					r = 245
					g = 112
					b = 90
					if (y % 8) < 2 {
						r = 255
						g = 196
						b = 104
					}
				}
				1 { // teal checker
					r = 74
					g = 210
					b = 198
					if ((x / 8) + (y / 8)) % 2 == 0 {
						r = 38
						g = 138
						b = 150
					}
				}
				2 { // violet with a gold diagonal weave
					r = 152
					g = 98
					b = 236
					if (x + y) % 16 < 3 {
						r = 255
						g = 204
						b = 110
					}
				}
				else { // cream and amber checker
					if ((x / 8) + (y / 8)) % 2 == 0 {
						r = 250
						g = 224
						b = 168
					} else {
						r = 186
						g = 138
						b = 82
					}
				}
			}
			i := (y * atlas_size + x) * 4
			rgba[i] = r
			rgba[i + 1] = g
			rgba[i + 2] = b
			rgba[i + 3] = 255
		}
	}
	return rgba
}

// Cube with each face mapped to one quadrant of the atlas.
fn atlas_cube() neomys.Mesh {
	corners := [
		[f32(-0.5), -0.5, -0.5]!,
		[f32(0.5), -0.5, -0.5]!,
		[f32(0.5), 0.5, -0.5]!,
		[f32(-0.5), 0.5, -0.5]!,
		[f32(-0.5), -0.5, 0.5]!,
		[f32(0.5), -0.5, 0.5]!,
		[f32(0.5), 0.5, 0.5]!,
		[f32(-0.5), 0.5, 0.5]!,
	]
	faces := [
		[0, 3, 2, 1]!, // back
		[4, 5, 6, 7]!, // front
		[4, 7, 3, 0]!, // left
		[1, 2, 6, 5]!, // right
		[4, 0, 1, 5]!, // bottom
		[3, 7, 6, 2]!, // top
	]
	// uv rectangle per face: back red, front green, left blue, right checker, bottom red, top green.
	face_uv := [
		[0.0, 0.0, 0.5, 0.5]!,
		[0.5, 0.0, 1.0, 0.5]!,
		[0.0, 0.5, 0.5, 1.0]!,
		[0.5, 0.5, 1.0, 1.0]!,
		[0.0, 0.0, 0.5, 0.5]!,
		[0.5, 0.0, 1.0, 0.5]!,
	]
	mut vertices := []neomys.Vertex{cap: 24}
	mut indices := []u32{cap: 36}
	for face, face_corners in faces {
		base := u32(face * 4)
		uv := face_uv[face]
		for corner_index, vertex_index in face_corners {
			uv_x := if corner_index == 1 || corner_index == 2 { uv[2] } else { uv[0] }
			uv_y := if corner_index >= 2 { uv[3] } else { uv[1] }
			vertices << neomys.Vertex{
				pos:   corners[vertex_index]
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [uv_x, uv_y]!
			}
		}
		indices << base
		indices << base + 1
		indices << base + 2
		indices << base
		indices << base + 2
		indices << base + 3
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  indices
	}
}
