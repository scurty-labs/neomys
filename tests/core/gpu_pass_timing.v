module main

import neomys
import os

// Per-pass GPU timestamps: a target scene pass and a target post pass must be attributed separately.
// Software Vulkan may expose no timestamp bits; the test then skips unless the GPU gate sets
// NEOMYS_REQUIRE_GPU_TIMESTAMPS=1, where a missing timestamp is a failure.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn has_pass(timings []neomys.PassTiming, name string) bool {
	for timing in timings {
		if timing.name == name && timing.gpu_ms >= 0 {
			return true
		}
	}
	return false
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	if !renderer.caps().timestamp_supported {
		if os.getenv('NEOMYS_REQUIRE_GPU_TIMESTAMPS') == '1' {
			return error('the GPU gate requires timestamp support, but this device has none')
		}
		println('skip: device does not expose GPU timestamps')
		return
	}
	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.02), 0.03, 0.05, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_rect(2, 2, 8, 8, [f32(0.9), 0.4, 0.2, 1.0]!)!
	renderer.end_view(mut view_target)!
	scene_timings := renderer.pass_timings()
	if !has_pass(scene_timings, 'scene') {
		return error('target frame did not report a scene pass: ${scene_timings}')
	}

	mut view_target_post := renderer.create_target_post_view(target)!
	renderer.begin_view(mut view_target_post)!
	renderer.end_view(mut view_target_post)!
	post_timings := renderer.pass_timings()
	if !has_pass(post_timings, 'post') {
		return error('target post frame did not report a post pass: ${post_timings}')
	}
	println('ok: scene and post GPU passes are timed separately (${scene_timings}, ${post_timings})')
}
