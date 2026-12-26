module main

import math
import os
import time
import neomys

// Headless benchmark: no window, no swapchain, no X11. Frames are rendered into a 640x360 target and
// read back one at a time, so the number includes the full GPU submit + wait + readback path.
// Build: v -o offscreen_bench offscreen_bench.v
// Run:   ./offscreen_bench          (60 frames)
//        ./offscreen_bench 300      (300 frames)

const bench_w = 640
const bench_h = 360
const default_frames = 60

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	frames := if os.args.len > 1 && os.args[1].int() > 0 {
		os.args[1].int()
	} else {
		default_frames
	}
	// A headless renderer needs no window, surface or swapchain. It still uses the same view and
	// draw API, so the timing covers the renderer path that a game uses offscreen.
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(bench_w, bench_h)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	// The target view renders into the colour target. end_view submits and waits for the GPU, then
	// copies the result back, so each loop iteration includes the full readback cost.
	mut target_view := renderer.create_target_view(target, neomys.ViewDesc{})!
	cube := neomys.cube_mesh()
	origin := [f32(0.0), 0.0, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!
	projection := neomys.mat4_perspective(f32(math.radians(60)), f32(bench_w) / f32(bench_h),
		0.1, 100.0)
	view := neomys.mat4_look_at([f32(0.0), 2.0, 5.0]!, origin, up)
	started := time.now()
	for frame in 0 .. frames {
		t := f32(frame) * 0.02
		target_view.clear = [f32(0.03), 0.045, 0.085, 1.0]!
		renderer.begin_view(mut target_view)!
		// Eight cubes orbit in 3D. Their depth test comes from the target's depth image.
		for i in 0 .. 8 {
			angle := t + f32(i) * math.pi / 4.0
			model := neomys.mat4_mul(neomys.mat4_translate(f32(math.cos(f64(angle))) * 1.8,
				0, f32(math.sin(f64(angle))) * 1.2), neomys.mat4_rotate_y(t * 1.5 + f32(i)))
			renderer.draw_mesh(cube, neomys.mat4_mul(projection, neomys.mat4_mul(view, model)))!
		}
		// A strip of 2D rectangles exercises the overlay path after the 3D draws. It uses the
		// same batch and submit as a HUD element.
		for i in 0 .. 24 {
			renderer.draw_rect(f32(i) * 26.0, f32(bench_h) - 18, 22, 8,
				[f32(0.30) + 0.55 * f32(i) / 24.0, 0.45 + 0.30 * f32(24 - i) / 24.0,
					0.75 + 0.20 * f32(i % 7) / 6.0, 1.0]!)!
		}
		renderer.end_view(mut target_view)!
	}
	elapsed := time.since(started)
	millis := elapsed.milliseconds()
	average := if frames > 0 { f64(millis) / f64(frames) } else { f64(0) }
	println('rendered ${frames} offscreen frames at ${bench_w}x${bench_h} in ${millis} ms')
	println('average ${average:.2f} ms per frame (submit + wait + readback)')
	println('ok')
}
