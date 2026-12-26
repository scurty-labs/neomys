module main

import neomys
import os

// The gallery capture seam keeps the first non-black readback from a frame that recorded draws. A
// non-black clear without draws must not claim the file; the first drawn frame must create it.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	path := os.join_path(os.temp_dir(), 'neomys_capture_gate_${os.getpid()}.ppm')
	os.rm(path) or {}
	previous := os.getenv('NEOMYS_CAPTURE_PPM')
	os.setenv('NEOMYS_CAPTURE_PPM', path, true)
	defer {
		os.rm(path) or {}
		os.setenv('NEOMYS_CAPTURE_PPM', previous, true)
	}

	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(64, 64)!
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	clear := [f32(0.1), 0.2, 0.3, 1.0]!

	view_target.clear = clear
	renderer.begin_view(mut view_target)!
	renderer.end_view(mut view_target)!
	_ := view_target.pixels()
	if os.exists(path) {
		return error('clear-only frame wrote a gallery capture')
	}

	view_target.clear = clear
	renderer.begin_view(mut view_target)!
	renderer.draw_rect(0, 0, 64, 64, [f32(1.0), 0.0, 0.0, 1.0]!)!
	renderer.end_view(mut view_target)!
	pixels := view_target.pixels()
	if !os.exists(path) {
		return error('drawn frame did not write a gallery capture')
	}
	center := (32 * 64 + 32) * 4
	if pixels[center] < 240 || pixels[center + 1] > 16 || pixels[center + 2] > 16 {
		return error('captured frame does not contain the drawn red rect: (${pixels[center]}, ${pixels[center + 1]}, ${pixels[center + 2]})')
	}
	first_capture := os.read_file(path)!
	if !first_capture.starts_with('P6\n64 64\n255\n') {
		return error('gallery capture has an unexpected PPM header')
	}
	view_target.clear = clear
	renderer.begin_view(mut view_target)!
	renderer.draw_rect(0, 0, 64, 64, [f32(0.2), 0.2, 0.9, 1.0]!)!
	renderer.end_view(mut view_target)!
	_ := view_target.pixels()
	if os.read_file(path)! != first_capture {
		return error('a later drawn frame overwrote the first capture')
	}
	println('ok: draw-gated gallery capture')
}
