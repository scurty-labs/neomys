module main

import neomys
import os

// A target frame's readback is a second submission into the frame slot's command buffer. It must not
// reset the slot's pass markers: a window frame that reuses the slot re-reads that marker pair before
// recording, and it must still report the target frame's named pass.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys target then window timing', 320, 200) or {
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
		println('skip: device does not expose GPU timestamps')
		return
	}
	mut target := renderer.create_render_target(64, 64)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut tview := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.1), 0.2, 0.3, 1.0]!
	})!
	mut wview := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.03, 0.05, 1.0]!
	})!
	renderer.begin_view(mut tview)!
	renderer.draw_rect(8, 8, 16, 16, [f32(0.8), 0.5, 0.2, 1.0]!)!
	renderer.end_view(mut tview)!
	if !has_scene(renderer.pass_timings()) {
		return error('target frame did not report a scene pass: ${renderer.pass_timings()}')
	}

	if !window.poll() {
		return error('window closed before the first frame')
	}
	if !renderer.begin_view(mut wview)! {
		return error('begin_view did not acquire an image')
	}
	// begin_view re-read the slot's marker pair before starting the new recording. The readback must
	// have left the target frame's markers in place for that read.
	if !has_scene(renderer.pass_timings()) {
		return error('target readback erased the slot pass markers: ${renderer.pass_timings()}')
	}
	renderer.end_view(mut wview)!
	println('ok: target readback preserves the slot pass markers')
}

fn has_scene(timings []neomys.PassTiming) bool {
	for timing in timings {
		if timing.name == 'scene' && timing.gpu_ms >= 0 {
			return true
		}
	}
	return false
}
