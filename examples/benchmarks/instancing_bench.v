module main

import math
import os
import time
import neomys

// A/B benchmark: the same 512 cubes, once as 512 cached draw_mesh_handle calls and once as a single
// draw_mesh_instanced_handle call. Both use one GPU-resident cube mesh, so the comparison isolates CPU
// submission cost, not uploads. Each phase has a warm-up and reports median/p95 CPU time plus median
// GPU timestamp time when the device supports timestamps.
// Build: v -o instancing_bench instancing_bench.v
// Run:   xvfb-run -a ./instancing_bench [frames-per-phase]

const grid = 8
const spacing = 0.36
const cube_scale = 0.26

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// percentile reads a value from a slice that is already sorted. Indexing is cheaper than keeping the
// samples sorted while they are recorded.
fn percentile(sorted []f64, fraction f64) f64 {
	if sorted.len == 0 {
		return -1.0
	}
	mut index := int(f64(sorted.len) * fraction)
	if index >= sorted.len {
		index = sorted.len - 1
	}
	return sorted[index]
}

fn run() ! {
	// One window and one renderer own every GPU resource. The deferred block releases them together.
	mut window := neomys.create_sdl_window('neomys instancing bench', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	// A window view records the same scene every frame. The cube is uploaded once and stays resident,
	// so the comparison measures draw submission rather than mesh uploads.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}

	// The optional argument is measured frames per phase. Warm-up frames fill driver and GPU caches,
	// so they run before timing starts and their samples are discarded.
	mut per_phase := 30
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			per_phase = n
		}
	}
	warmup := if per_phase >= 10 { per_phase / 5 } else { 2 }

	eye := [f32(2.6), 2.4, 4.6]!
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
	// Build both representations from the same grid: one Mat4 per cube for individual draws, and one
	// Instance per cube for the instanced draw. The transforms are identical, so the output matches.
	half := f32(grid - 1) * 0.5
	mut models := []neomys.Mat4{cap: grid * grid * grid}
	mut instances := []neomys.Instance{cap: grid * grid * grid}
	for z in 0 .. grid {
		for y in 0 .. grid {
			for x in 0 .. grid {
				px := (f32(x) - half) * spacing
				py := (f32(y) - half) * spacing
				pz := (f32(z) - half) * spacing
				spin := f32(x + y * grid + z * grid * grid) * 0.03
				model := neomys.mat4_mul(neomys.mat4_translate(px, py, pz), neomys.mat4_mul(neomys.mat4_rotate_y(spin), neomys.mat4_mul(neomys.mat4_rotate_x(spin * 0.7), neomys.mat4_scale(cube_scale, cube_scale, cube_scale))))
				models << model
				instances << neomys.Instance{
					transform: model
					tint:      [f32(1.0), 1.0, 1.0, 1.0]!
				}
			}
		}
	}

	println('window open: close it to quit; ${per_phase} measured frames + ${warmup} warm-up per phase')
	println('phase       frames  draws/frame  cpu median  cpu p95  gpu median  uploaded/frame')

	// Phase 1: record 512 separate draws. Only the CPU recording time is measured here; end_view
	// submits the finished command buffer after the timer stops.
	mut individual_cpu := []f64{cap: per_phase}
	mut individual_gpu := []f64{cap: per_phase}
	for phase_frame in 0 .. warmup + per_phase {
		if !window.poll() {
			return
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, origin, up)
		vp := neomys.mat4_mul(projection, view)
		frame_view.clear = [f32(0.03), 0.045, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		start := time.now()
		for model in models {
			renderer.draw_mesh_handle(cube, neomys.mat4_mul(vp, model))!
		}
		elapsed := f64(time.since(start).microseconds()) / 1000.0
		renderer.end_view(mut frame_view)!
		if phase_frame >= warmup {
			individual_cpu << elapsed
			if renderer.gpu_time_ms() >= 0 {
				individual_gpu << f64(renderer.gpu_time_ms())
			}
		}
	}
	individual_cpu.sort()
	individual_gpu.sort()
	stats := renderer.stats()
	println('individual  ${per_phase:6}  ${stats.draw_calls:11}  ${percentile(individual_cpu, 0.5):10.3f}  ${percentile(individual_cpu, 0.95):7.3f}  ${percentile(individual_gpu, 0.5):10.3f}  ${stats.uploaded_bytes:14}')

	// Phase 2: the same geometry through one instanced call. This isolates the cost of replacing
	// many draw calls with one larger draw.
	mut instanced_cpu := []f64{cap: per_phase}
	mut instanced_gpu := []f64{cap: per_phase}
	for phase_frame in 0 .. warmup + per_phase {
		if !window.poll() {
			return
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, origin, up)
		frame_view.clear = [f32(0.03), 0.045, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		start := time.now()
		renderer.draw_mesh_instanced_handle(cube, neomys.mat4_mul(projection, view),
			instances)!
		elapsed := f64(time.since(start).microseconds()) / 1000.0
		renderer.end_view(mut frame_view)!
		if phase_frame >= warmup {
			instanced_cpu << elapsed
			if renderer.gpu_time_ms() >= 0 {
				instanced_gpu << f64(renderer.gpu_time_ms())
			}
		}
	}
	instanced_cpu.sort()
	instanced_gpu.sort()
	stats2 := renderer.stats()
	println('instanced   ${per_phase:6}  ${stats2.draw_calls:11}  ${percentile(instanced_cpu, 0.5):10.3f}  ${percentile(instanced_cpu, 0.95):7.3f}  ${percentile(instanced_gpu, 0.5):10.3f}  ${stats2.uploaded_bytes:14}')
	println('instances/frame ${grid * grid * grid}; timestamps ${if renderer.gpu_time_ms() >= 0 {
		'available'
	} else {
		'unavailable'
	}}')
}
