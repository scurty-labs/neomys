module main

import neomys
import os

// A window frame must report GPU time for the scene phase, not just for the whole frame. Software
// Vulkan may expose no timestamp bits; the test then skips unless NEOMYS_REQUIRE_GPU_TIMESTAMPS=1.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn has_scene(timings []neomys.PassTiming) bool {
	for timing in timings {
		if timing.name == 'scene' && timing.gpu_ms >= 0 {
			return true
		}
	}
	return false
}

fn run() ! {
	mut window := neomys.create_window('neomys gpu scene timing', 320, 200) or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			return
		}
		return err
	}
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	if !renderer.caps().timestamp_supported {
		if os.getenv('NEOMYS_REQUIRE_GPU_TIMESTAMPS') == '1' {
			return error('the GPU gate requires timestamp support, but this device has none')
		}
		if renderer.gpu_scene_ms() != -1 {
			return error('unsupported device reported a scene time: ${renderer.gpu_scene_ms()}')
		}
		println('skip: device does not expose GPU timestamps (gpu_scene_ms is -1)')
		return
	}
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.03, 0.05, 1.0]!
	})!
	for _ in 0 .. 6 {
		if !window.poll() {
			return error('window closed before the timing sample')
		}
		if !renderer.begin_view(mut view)! {
			continue
		}
		renderer.draw_rect(16, 16, 64, 64, [f32(0.9), 0.4, 0.2, 1.0]!)!
		renderer.end_view(mut view)!
	}
	frame_ms := renderer.gpu_time_ms()
	scene_ms := renderer.gpu_scene_ms()
	if !has_scene(renderer.pass_timings()) {
		return error('window frame did not report a scene pass: ${renderer.pass_timings()}')
	}
	if frame_ms < 0 {
		return error('window frame reported no GPU time: ${frame_ms}')
	}
	if scene_ms < 0 {
		return error('window frame reported no scene GPU time: ${scene_ms}')
	}
	if scene_ms > frame_ms * 1.5 + 1.0 {
		return error('scene time ${scene_ms} ms is larger than the frame time ${frame_ms} ms')
	}
	println('ok: window frame ${frame_ms:.3f} ms, scene phase ${scene_ms:.3f} ms')
}
