module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Compute-driven instancing: a compute shader writes 1024 cube transforms into a storage buffer, and
// the instanced pipeline reads that same buffer as its instance stream. No per-instance data is built
// on the CPU or uploaded per frame.
// Build: v -o compute_particles compute_particles.v
// Run:   xvfb-run -a ./compute_particles          (or ./compute_particles N for N frames)

const particle_count = 1024

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys compute particles', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	// The cube is the only mesh the CPU uploads. Every particle transform is produced on the GPU.
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
	// This built-in pipeline writes an Instance record for each particle into the storage buffer.
	mut pipeline := renderer.create_compute_pipeline()!
	defer {
		renderer.destroy_compute_pipeline(mut pipeline) or {}
	}
	// The same buffer is a compute storage output and an instanced draw input. Keeping it on the
	// device avoids a CPU round trip every frame.
	mut particles := renderer.create_compute_buffer(particle_count)!
	defer {
		renderer.destroy_compute_buffer(mut particles) or {}
	}

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}
	eye := [f32(0.0), 3.2, 5.2]!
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
		// Dispatch before begin_view. The compute write is submitted first, and the draw later
		// reads the completed buffer from the same queue.
		renderer.dispatch_particles(pipeline, particles, t)!
		frame_view.clear = [f32(0.032), 0.046, 0.095, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, origin, up)
		// The instanced draw reads the particle buffer directly. No instance data is uploaded from
		// the CPU, and the particle count is the only draw argument that changes with the scene.
		renderer.draw_mesh_instanced_gpu(cube, neomys.mat4_mul(projection, view), particles,
			particle_count)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} compute frames, ${particle_count} GPU instances per frame')
}

// A compact glassy header over the GPU particle field.
fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	w := f32(renderer.width)
	panel_w := f32(math.min(660.0, f64(w - 44.0)))
	renderer.draw_rect(22, 20, panel_w, 124, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(22, 20, 130, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(156, 20, panel_w - 140, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 38, 34, 3.8, 'COMPUTE PARTICLES', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 38, 74, 2.3, '1024 CUBES · GPU TRANSFORMS · ZERO CPU UPLOADS', [
		f32(0.80),
		0.88,
		0.98,
		1.0,
	]!)!
	font.draw_text(mut renderer, 38, 100, 2.2, 'ONE DISPATCH · ONE INSTANCED DRAW', [
		f32(0.58),
		0.72,
		0.90,
		1.0,
	])!
}
