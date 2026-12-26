module main

import neomys

// Phase 2 window path: precompile_pipelines=false builds the legacy set on the first view, and
// depth=false skips the window depth image for a 2D-only frame.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys feature flags', 160, 120)!
	defer {
		window.destroy()
	}
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		precompile_pipelines: false
		depth:                false
	})!
	defer {
		renderer.destroy()
	}
	window.resize(200, 140)
	renderer.resize(200, 140)!
	renderer.request_capture()!
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.02, 0.03, 1.0]!
	})!
	if !renderer.begin_view(mut view)! {
		return error('first lazy frame did not start')
	}
	renderer.draw_rect(20, 20, 80, 60, [f32(0.9), 0.2, 0.1, 1.0]!)!
	renderer.end_view(mut view)!
	pixels := renderer.capture()!
	if pixels.len != 200 * 140 * 4 {
		return error('capture returned ${pixels.len} bytes')
	}
	index := (50 * 200 + 60) * 4
	if pixels[index] < 180 || pixels[index + 1] > 110 {
		return error('captured rectangle is (${pixels[index]}, ${pixels[index + 1]}, ${pixels[index + 2]}), want red')
	}

	// A target with depth still works when the window itself has no depth image.
	mut depth_target := renderer.create_render_target(8, 8)!
	mut depth_view := renderer.create_target_view(depth_target, neomys.ViewDesc{})!
	renderer.begin_view(mut depth_view)!
	renderer.draw_rect(0, 0, 8, 8, [f32(0.0), 0.0, 1.0, 1.0]!)!
	renderer.end_view(mut depth_view)!
	if depth_view.pixels().len != 8 * 8 * 4 {
		return error('depth target on a depth-less window returned ${depth_view.pixels().len} bytes')
	}
	renderer.destroy_render_target(mut depth_target)!

	// HDR without PBR uses the same scene target and tonemap with the legacy world pipelines.
	renderer.destroy()
	mut hdr_renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		hdr: true
	})!
	defer {
		hdr_renderer.destroy()
	}
	hdr_renderer.request_capture()!
	mut hdr_view := hdr_renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.02, 0.03, 1.0]!
	})!
	if !hdr_renderer.begin_view(mut hdr_view)! {
		return error('HDR-only frame did not start')
	}
	hdr_renderer.draw_rect(20, 20, 80, 60, [f32(0.9), 0.2, 0.1, 1.0]!)!
	hdr_renderer.end_view(mut hdr_view)!
	hdr_pixels := hdr_renderer.capture()!
	if hdr_pixels.len != 200 * 140 * 4 {
		return error('HDR capture returned ${hdr_pixels.len} bytes')
	}
	if hdr_pixels[index] < 180 || hdr_pixels[index + 1] > 110 {
		return error('HDR rectangle is (${hdr_pixels[index]}, ${hdr_pixels[index + 1]}, ${hdr_pixels[index + 2]}), want red')
	}
	println('ok: lazy pipelines, a depth-less window and HDR-only rendering work')
}
