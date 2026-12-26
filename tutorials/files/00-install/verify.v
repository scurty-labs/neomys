module main

import neomys

// Tutorial 00: verify that Neomys is installed and can reach a Vulkan device.
// This check is headless. It needs a Vulkan loader and driver, but no display.
// Build: v -o /tmp/neomys-verify shrew/neomys/tutorials/files/00-install/verify.v
// Run:   /tmp/neomys-verify

fn main() {
	run() or {
		eprintln('install check failed: ${err}')
		exit(1)
	}
}

fn run() ! {
	// 1. Create a headless renderer. It creates a Vulkan instance and device, then exits.
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	caps := renderer.caps()
	println('device: ${caps.device_name}')
	println('Vulkan API: ${caps.api_version} · debug utils: ${caps.debug_utils}')

	// 2. Create a small render target and clear it. This proves that a frame can be recorded.
	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.25), 0.5, 0.75, 1.0]!
	})!
	if !renderer.begin_view(mut view)! {
		return error('begin_view returned false for a headless target')
	}
	renderer.end_view(mut view)!

	// 3. Read the cleared pixels back. The view owns the RGBA8 bytes.
	pixels := view.pixels()
	if pixels.len != 32 * 32 * 4 {
		return error('readback size is ${pixels.len}, expected ${32 * 32 * 4}')
	}
	println('clear pixel: R=${pixels[0]} G=${pixels[1]} B=${pixels[2]} A=${pixels[3]}')
	println('install check passed')
}
