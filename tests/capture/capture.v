module main

import neomys

// The swapchain capture path: one frame is presented, copied back into Renderer.capture()'s buffer
// and checked at a known pixel. Offscreen targets have their own readback (tests/draw/pixels.v); this keeps
// the window/capture code covered.

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys capture', 96, 96) or {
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
	renderer.request_capture() or {
		if err.msg().contains('cannot be captured') {
			println('capture unsupported on this swapchain')
			return
		}
		return err
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	if !renderer.begin_view(mut view)! {
		return error('no frame was started')
	}
	renderer.draw_rect(0, 0, f32(renderer.width), f32(renderer.height), [f32(1.0), 0.0, 0.0, 1.0]!)!
	renderer.end_view(mut view)!
	pixels := renderer.capture()!
	index := (int(renderer.height / 2) * int(renderer.width) + int(renderer.width / 2)) * 4
	if pixels[index] < 247 || pixels[index + 1] > 8 || pixels[index + 2] > 8 {
		return error('captured centre is (${pixels[index]}, ${pixels[index + 1]}, ${pixels[index + 2]}), want red')
	}
	println('ok: swapchain capture pixels')
}
