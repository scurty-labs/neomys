module main

import neomys
import os

// The window path records its scene pass in begin_view and ends it in end_view; this proves the
// pass timing pair is published for a presented frame, not only for offscreen targets.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys gpu pass window', 320, 200) or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			return
		}
		return err
	}
	mut renderer := neomys.create_renderer(window)!
	mut view := renderer.create_window_view(neomys.ViewDesc{})!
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
	mut presented := 0
	for _ in 0 .. 4 {
		if !window.poll() {
			break
		}
		view.clear = [f32(0.02), 0.03, 0.05, 1.0]!
		if !renderer.begin_view(mut view)! {
			continue
		}
		renderer.draw_rect(8, 8, 24, 24, [f32(0.9), 0.4, 0.2, 1.0]!)!
		renderer.end_view(mut view)!
		presented++
	}
	if presented < 2 {
		return error('window presented only ${presented} frames')
	}
	mut found := false
	for timing in renderer.pass_timings() {
		if timing.name == 'scene' && timing.gpu_ms >= 0 {
			found = true
		}
	}
	if !found {
		return error('presented frame did not report a scene pass: ${renderer.pass_timings()}')
	}
	println('ok: window scene pass is timed (${renderer.pass_timings()})')
}
