module main

import math
import os
import time
import neomys

// Tutorial 10: GPU instancing and culling.
// Build: v -d x11 -o /tmp/tutorial_10_culling shrew/neomys/tutorials/files/10-culling/main.v
// Run:   /tmp/tutorial_10_culling 2        (or pass another frame count; close the window to quit)
//
// The small cube group in the middle uses draw_mesh_instanced_handle. Its transforms change every
// frame, so the renderer copies them into the frame buffer. The wide field of cubes uses a
// CullSystem: the transforms stay on the GPU, a compute pass tests them against the camera
// frustum, and draw_culled issues only the visible instances.

const direct_side = 4 // 4 x 4 x 4 = 64 cubes drawn with direct instancing
const field_side = 16 // 16 x 16 ground field, minus the clear centre
const field_spacing = 2.4

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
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

	// Create the window and the renderer that owns the Vulkan device and swapchain.
	mut window := neomys.create_window('neomys instancing and culling tutorial', 1000, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}

	// One view owns the clear colour for every frame.
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.012), 0.018, 0.035, 1.0]!
	})!

	// One cube mesh is shared by both groups. upload_mesh computes its bounds radius, which the
	// cull pass uses to test each instance against the frustum.
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}

	// Build the static culling field once. The centre is left empty so the directly instanced
	// group is easy to see.
	mut field := []neomys.Instance{cap: field_side * field_side}
	field_half := f32(field_side - 1) * 0.5
	for z in 0 .. field_side {
		for x in 0 .. field_side {
			if x >= field_side / 2 - 1 && x <= field_side / 2 && z >= field_side / 2 - 1
				&& z <= field_side / 2 {
				continue
			}
			px := (f32(x) - field_half) * field_spacing
			pz := (f32(z) - field_half) * field_spacing
			shade := f32((x * 7 + z * 13) % 11) / 10.0
			tint := [f32(0.1) + shade * 0.18, 0.3 + shade * 0.24, 0.55 + shade * 0.3, 1.0]!
			field << neomys.Instance{
				transform: neomys.mat4_mul(neomys.mat4_translate(px, 0.2, pz),
					neomys.mat4_scale(0.3, 0.3, 0.3))
				tint:      tint
			}
		}
	}

	// create_cull_system copies the field into device-local buffers and keeps one indirect
	// command per instance. Destroy it before the mesh, the pipelines and the renderer.
	mut cull := renderer.create_cull_system(cube, field)!
	mut cull_pipeline := renderer.create_cull_pipeline()!
	defer {
		renderer.destroy_cull_system(mut cull) or {}
		renderer.destroy_compute_pipeline(mut cull_pipeline) or {}
	}

	println('window open: close it to quit, or run this program with a frame count')
	println('${field.len} field instances are resident in the cull system; ${direct_side * direct_side * direct_side} cubes use direct instancing')

	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if renderer.is_lost() {
			println('device lost: stopping')
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}

		// Orbit the camera around the field. The same view-projection goes to the cull pass and
		// to both draw calls, so the visible test always matches the image.
		t := f32(frame) * 0.012
		eye := [f32(math.cos(f64(t) * 0.45) * 16.5), 8.5, f32(math.sin(f64(t) * 0.45) * 16.5)]!
		target := [f32(0.0), 1.4, 0.0]!
		up := [f32(0.0), 1.0, 0.0]!
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55.0)), aspect, 0.1, 120.0)
		look := neomys.mat4_look_at(eye, target, up)
		vp := neomys.mat4_mul(projection, look)

		// Submit the cull dispatch before the frame opens. dispatch_cull_async returns at once;
		// the later draw reads the commands on the same queue, so no CPU wait is needed.
		renderer.dispatch_cull_async(cull_pipeline, mut cull, vp)!

		if !renderer.begin_view(mut view)! {
			continue // swapchain out of date: try again next iteration
		}

		// Build 64 fresh transforms for the centre group. The transform places and spins each
		// cube; the tint makes the grid axes readable.
		direct_half := f32(direct_side - 1) * 0.5
		direct_last := f32(direct_side - 1)
		mut direct := []neomys.Instance{cap: direct_side * direct_side * direct_side}
		for z in 0 .. direct_side {
			for y in 0 .. direct_side {
				for x in 0 .. direct_side {
					px := (f32(x) - direct_half) * 0.34
					py := (f32(y) - direct_half) * 0.34 + 1.7
					pz := (f32(z) - direct_half) * 0.34
					spin := t * 0.8 + f32(x + y * direct_side + z * direct_side * direct_side) * 0.12
					model := neomys.mat4_mul(neomys.mat4_translate(px, py, pz),
						neomys.mat4_mul(neomys.mat4_rotate_y(spin), neomys.mat4_mul(neomys.mat4_rotate_x(spin *
							0.6), neomys.mat4_scale(0.17, 0.17, 0.17))))
					tint := [f32(0.5) + 0.5 * f32(x) / direct_last, 0.45 + 0.5 * f32(y) / direct_last,
						0.4 + 0.5 * f32(z) / direct_last, 1.0]!
					direct << neomys.Instance{
						transform: model
						tint:      tint
					}
				}
			}
		}

		// One instanced draw call covers all 64 direct instances.
		renderer.draw_mesh_instanced_handle(cube, vp, direct)!
		// One indirect draw call covers the visible part of the 252-instance field.
		renderer.draw_culled(cube, vp, cull)!

		renderer.end_view(mut view)!

		// Reading the GPU counter waits for the dispatch. Print it now and then, not every frame.
		if frame == 0 || frame % 120 == 0 {
			visible := renderer.read_cull_visible(mut cull)!
			stats := renderer.stats()
			println('frame ${frame}: ${direct.len} direct instances; ${visible} of ${cull.count} field instances visible; draw calls ${stats.draw_calls}')
		}
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames')
}
