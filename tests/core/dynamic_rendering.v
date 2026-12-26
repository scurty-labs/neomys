module main

import neomys

// Dynamic-rendering target smoke test: the renderer must report the Vulkan 1.3 feature, and both a
// plain target and an MSAA-resolve target must clear through vkCmdBeginRendering. run.sh executes this
// under the validation layer, so any render-pass-only attachment state or missing layout transition
// fails the suite.
fn close_to(actual u8, expected int) bool {
	return if actual > expected { actual - u8(expected) <= 1 } else { u8(expected) - actual <= 1 }
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	if !renderer.uses_dynamic_rendering() {
		return error('renderer did not enable Vulkan dynamic rendering')
	}

	mut single := renderer.create_render_target(16, 16)!
	defer {
		renderer.destroy_render_target(mut single) or {}
	}
	mut view_single := renderer.create_target_view(single, neomys.ViewDesc{})!
	view_single.clear = [f32(0.25), 0.5, 0.75, 1.0]!
	renderer.begin_view(mut view_single)!
	renderer.end_view(mut view_single)!
	pixels := view_single.pixels()
	if !close_to(pixels[0], 64) || !close_to(pixels[1], 128) || !close_to(pixels[2], 191)
		|| pixels[3] != 255 {
		return error('dynamic single-sample clear was ${pixels[0]},${pixels[1]},${pixels[2]},${pixels[3]}')
	}

	mut msaa := renderer.create_render_target_samples(16, 16, 4)!
	defer {
		renderer.destroy_render_target(mut msaa) or {}
	}
	mut view_msaa := renderer.create_target_view(msaa, neomys.ViewDesc{})!
	view_msaa.clear = [f32(1.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_msaa)!
	renderer.end_view(mut view_msaa)!
	resolved := view_msaa.pixels()
	if resolved[0] != 255 || resolved[1] != 0 || resolved[2] != 0 || resolved[3] != 255 {
		return error('dynamic MSAA resolve clear was ${resolved[0]},${resolved[1]},${resolved[2]},${resolved[3]}')
	}
	println('ok: dynamic rendering cleared single-sample and MSAA-resolve targets')
}
