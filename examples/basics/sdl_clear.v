module main

import neomys
import os
import sdl
import time

// Small SDL3 windowed renderer example: create an SDL window, wrap it as a surface provider, clear
// and present. It runs for a fixed number of frames so it is also suitable for the Xvfb/GPU harness.
// Build: v -o sdl_clear sdl_clear.v
// Run:   xvfb-run -a ./sdl_clear 120    (or ./sdl_clear on a real display)
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// SDL3 owns the native window; neomys renders into its Vulkan surface.
	mut window := neomys.create_sdl_window('neomys SDL3 clear', 640, 360,
		sdl.window_resizable | sdl.window_high_pixel_density)!
	defer {
		window.destroy()
	}
	// Any SurfaceProvider works here, so the renderer is the same as the X11 path.
	mut renderer := neomys.create_renderer_from_provider(&window)!
	// The view owns the clear colour and pass scope.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.025), 0.038, 0.078, 1.0]!
	})!
	defer {
		// Destroy the renderer before the SDL window it presents into.
		renderer.destroy()
	}

	clear := [f32(0.025), 0.038, 0.078, 1.0]!
	// Run for 120 frames by default; pass a positive count to change it.
	mut limit := 120
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}
	mut frames := 0
	// Each iteration records one clear-only frame and presents it.
	for frames < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// Recreate the swapchain for the new pixel size.
			renderer.resize(window.width, window.height)!
		}
		frame_view.clear = clear
		// Skip the frame when no swapchain image was ready.
		started := renderer.begin_view(mut frame_view)!
		if !started {
			continue
		}
		// No draws were queued; end_view submits the clear and presents it.
		renderer.end_view(mut frame_view)!
		frames++
		time.sleep(neomys.example_frame_delay())
	}
	println('SDL3 cleared and presented ${frames} frames')
}
