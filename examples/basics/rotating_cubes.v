module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Proper 3D: five lit-looking cubes with shaded faces orbit and spin through Renderer.draw_mesh
// with a model-view-projection matrix, and the renderer's depth buffer resolves occlusion. No
// CPU-side sorting.
// Build: v -o rotating_cubes rotating_cubes.v
// Run:   xvfb-run -a ./rotating_cubes     (or ./rotating_cubes on a real display)

const cube_count = 5
const cube_size = 0.78
const ring_radius = 1.75

const cube_colors = [
	[f32(0.36), 0.76, 0.96, 1.0]!,
	[f32(0.52), 0.90, 0.74, 1.0]!,
	[f32(1.0), 0.82, 0.50, 1.0]!,
	[f32(1.0), 0.56, 0.44, 1.0]!,
	[f32(0.72), 0.62, 1.0, 1.0]!,
]

// shaded_cube builds a cube with a single base colour and six face shades, so simple unlit cubes
// still read as solid objects with a clear top, front and side.
fn shaded_cube(base [4]f32) neomys.Mesh {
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
		[0, 3, 2, 1]!,
		[4, 5, 6, 7]!,
		[4, 7, 3, 0]!,
		[1, 2, 6, 5]!,
		[4, 0, 1, 5]!,
		[3, 7, 6, 2]!,
	]
	shades := [f32(0.60), 0.76, 0.88, 0.98, 0.50, 1.0]!
	mut vertices := []neomys.Vertex{cap: 24}
	mut indices := []u32{cap: 36}
	for face, indices_in_face in faces {
		base_index := u32(face * 4)
		shade := shades[face]
		color := [base[0] * shade, base[1] * shade, base[2] * shade, 1.0]!
		for corner_index, vertex_index in indices_in_face {
			uv_x := if corner_index == 1 || corner_index == 2 { f32(1) } else { f32(0) }
			uv_y := if corner_index >= 2 { f32(1) } else { f32(0) }
			vertices << neomys.Vertex{
				pos:   corners[vertex_index]
				color: color
				uv:    [uv_x, uv_y]!
			}
		}
		indices << base_index
		indices << base_index + 1
		indices << base_index + 2
		indices << base_index
		indices << base_index + 2
		indices << base_index + 3
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  indices
	}
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// Create the window, then the renderer that owns the Vulkan device and swapchain.
	mut window := neomys.create_sdl_window('neomys rotating cubes', 960, 600)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	// The view owns the clear colour and camera state for this example.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.025), 0.038, 0.078, 1.0]!
	})!
	defer {
		// Destroy the renderer first: it releases the swapchain and other GPU objects.
		renderer.destroy()
		window.destroy()
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	println('window open: close it to quit, or run ./rotating_cubes N for N frames')

	// Optional frame count; without it the example runs until the window closes.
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

	// Build the CPU meshes once. Each draw uploads its mesh to GPU memory on first use.
	mut cubes := []neomys.Mesh{cap: cube_count}
	for color in cube_colors {
		cubes << shaded_cube(color)
	}
	// Camera position and look-at target for the ring of cubes.
	eye := [f32(0.0), 1.7, 4.5]!
	target := [f32(0.0), 0.0, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!
	step := f32(2.0 * math.pi / f64(cube_count))
	mut frame := 0
	// Main frame loop: poll, resize, record draws and present.
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// Recreate the swapchain and dependent attachments for the new size.
			renderer.resize(window.width, window.height)!
		}
		frame_view.clear = [f32(0.025), 0.038, 0.078, 1.0]!
		// A false result means the swapchain was out of date; try the next frame.
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		t := f32(frame) * 0.02
		// The projection depends on the current aspect ratio, so compute it per frame.
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(56)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, target, up)
		for cube_index in 0 .. cube_count {
			orbit := t * 0.5 + f32(cube_index) * step
			// Place the cube on a circle, then spin it on its own axes.
			model := neomys.mat4_mul(neomys.mat4_translate(f32(math.cos(f64(orbit))) * ring_radius,
				0, f32(math.sin(f64(orbit))) * ring_radius), neomys.mat4_mul(neomys.mat4_rotate_y(t *
				1.4 + f32(cube_index) * 0.8), neomys.mat4_mul(neomys.mat4_rotate_x(t * 0.9 +
				f32(cube_index) * 0.5), neomys.mat4_scale(cube_size, cube_size, cube_size))))
			// The MVP matrix combines projection, camera view and the cube's model transform.
			mvp := neomys.mat4_mul(projection, neomys.mat4_mul(view, model))
			renderer.draw_mesh(cubes[cube_index], mvp)!
		}
		// Readable title panel with the shared gold/cyan/coral accent bars.
		renderer.draw_rect(40, 36, 460, 106, [f32(0.018), 0.028, 0.06, 0.84]!)!
		renderer.draw_rect(40, 36, 130, 3, [f32(1.0), 0.80, 0.48, 1.0]!)!
		renderer.draw_rect(170, 36, 210, 3, [f32(0.42), 0.80, 1.0, 1.0]!)!
		renderer.draw_rect(380, 36, 120, 3, [f32(1.0), 0.56, 0.44, 1.0]!)!
		font.draw_text(mut renderer, 58, 54, 3.8, 'ROTATING CUBES', [f32(1.0), 0.92, 0.78, 1.0]!)!
		font.draw_text(mut renderer, 58, 94, 2.4, 'FIVE TINTED CUBES · ONE DEPTH-TESTED MESH',
			[f32(0.82), 0.88, 0.98, 1.0]!)!
		// Submit the recorded draws and present the frame.
		renderer.end_view(mut frame_view)!
		frame++
		// Limit the example to a comfortable frame rate.
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames, ${cube_count} cubes')
	println('ok')
}
