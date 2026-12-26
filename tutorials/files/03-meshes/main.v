module main

import math
import os
import time
import neomys

// Tutorial 03: a rotating 3D cube.
// The mesh lives on the CPU once. upload_mesh copies it to the GPU once, and each frame
// draw_mesh_handle draws it with a new model-view-projection matrix.
//
// Build from the repository root:
//   v -d x11 -o /tmp/neomys-tutorial-03 shrew/neomys/tutorials/files/03-meshes/main.v
// Run with a desktop display:
//   /tmp/neomys-tutorial-03
// Run for 120 frames:
//   /tmp/neomys-tutorial-03 120

const cube_size = 1.0

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// Create the window first. The renderer borrows its Vulkan surface.
	mut window := neomys.create_window('neomys tutorial 03 - meshes', 800, 500)!
	mut renderer := neomys.create_renderer(window)!
	// Create the window view once. A view holds the clear colour and the frame pass.
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.03, 0.06, 1.0]!
	})!
	defer {
		// Destroy the renderer before the window. The surface belongs to the window.
		renderer.destroy()
		window.destroy()
	}

	// Build the CPU mesh and upload it once. The handle owns GPU vertex and index buffers.
	// draw_mesh_handle reuses those buffers every frame instead of copying the mesh again.
	mut cube := renderer.upload_mesh(cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}

	// An optional number of frames lets the tutorial stop on its own.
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

	// Camera position, look-at target and up vector. The camera looks down -Z in view space.
	eye := [f32(2.6), 2.0, 3.8]!
	target := [f32(0.0), 0.0, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!

	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			// A minimized window has zero size. Wait until it is visible again.
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// The projection uses the window aspect ratio, so update the swapchain on resize.
			renderer.resize(window.width, window.height)!
		}

		// begin_view can return false when the swapchain is out of date. Skip that frame.
		if !renderer.begin_view(mut view)! {
			continue
		}

		t := f32(frame) * 0.02
		// The projection depends on the current window size. Rebuild it every frame.
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		camera_view := neomys.mat4_look_at(eye, target, up)

		// mat4_mul(a, b) applies b first, then a. Scale first, then spin, then move.
		model := neomys.mat4_mul(neomys.mat4_translate(0, 0, 0), neomys.mat4_mul(neomys.mat4_rotate_y(t),
			neomys.mat4_mul(neomys.mat4_rotate_x(t * 0.7), neomys.mat4_scale(cube_size, cube_size,
				cube_size))))
		// The model-view-projection matrix turns local cube positions into clip-space positions.
		mvp := neomys.mat4_mul(projection, neomys.mat4_mul(camera_view, model))
		// The built-in 3D pipeline tests and writes depth. Near faces cover far faces.
		renderer.draw_mesh_handle(cube, mvp)!

		renderer.end_view(mut view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames')
}

// cube_mesh builds a unit cube on the CPU. Each face has four vertices so each face can have its own
// colour and its own UV coordinates. Two triangles per face give 36 indices.
fn cube_mesh() neomys.Mesh {
	// The eight corners of a cube from -0.5 to +0.5 on each axis.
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
	// Each face lists its corners in counter-clockwise order seen from outside the cube.
	// The 3D pipeline culls back faces. A reversed face disappears instead of covering the cube.
	faces := [
		[0, 3, 2, 1]!, // back (-Z)
		[4, 5, 6, 7]!, // front (+Z)
		[4, 7, 3, 0]!, // left (-X)
		[1, 2, 6, 5]!, // right (+X)
		[4, 0, 1, 5]!, // bottom (-Y)
		[3, 7, 6, 2]!, // top (+Y)
	]
	// One colour per face, in the same order as faces.
	palette := [
		[f32(0.12), 0.15, 0.25, 1.0]!,
		[f32(0.95), 0.55, 0.15, 1.0]!,
		[f32(0.18), 0.35, 0.62, 1.0]!,
		[f32(0.32), 0.55, 0.88, 1.0]!,
		[f32(0.14), 0.18, 0.32, 1.0]!,
		[f32(0.78), 0.84, 0.96, 1.0]!,
	]

	mut vertices := []neomys.Vertex{cap: 24}
	mut indices := []u32{cap: 36}
	for face_index, face_corners in faces {
		// Four new vertices per face start at this index in the vertex array.
		base := u32(face_index * 4)
		for corner_index, corner in face_corners {
			// Map each face corner to the 0..1 UV square. (0, 0) is the top-left of an image.
			uv_x := if corner_index == 1 || corner_index == 2 { f32(1) } else { f32(0) }
			uv_y := if corner_index >= 2 { f32(1) } else { f32(0) }
			vertices << neomys.Vertex{
				pos:   corners[corner]
				color: palette[face_index]
				uv:    [uv_x, uv_y]!
			}
		}
		// Split the quad into two triangles: 0-1-2 and 0-2-3.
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
