module main

import os
import time
import neomys

// Minimal windowed renderer: open a window, clear it to a colour, present. The instance, device,
// swapchain, frames and command buffers all come from neomys.Renderer.
// Build: v -o clear clear.v
// Run:   xvfb-run -a ./clear      (or ./clear on a real display)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// Create the native window, then the renderer that owns the Vulkan device and swapchain.
	mut window := neomys.create_sdl_window('neomys clear', 640, 360)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		// Release GPU objects before the window they present into.
		renderer.destroy()
		window.destroy()
	}
	// A view owns the clear colour and pass scope; the renderer owns the frame loop.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	println('window open: close it to quit, or run ./clear N for N frames')

	// Optional frame count: ./clear 120 exits after 120 frames; otherwise run until closed.
	mut limit := 0
	for arg in os.args[1..] {
		if arg == '--' {
			continue
		}
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	// A deep indigo clear colour. The view copies this value at each begin_view.
	clear := [f32(0.025), 0.038, 0.078, 1.0]!
	mut frame := 0
	// Main loop: poll input, handle resize, record one clear-only frame and present it.
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			// A minimized window has zero size; wait until it is visible again.
			time.sleep(16 * time.millisecond)
			continue
		}
		// This example uses a fixed swapchain, so it stops on resize instead of recreating it.
		if window.take_resize() {
			println('window resized: this demo uses a fixed swapchain; exiting')
			break
		}
		frame_view.clear = [clear[0], clear[1], clear[2], clear[3]]!
		// begin_view can return false when the swapchain is out of date. Skip that frame.
		started := renderer.begin_view(mut frame_view)!
		if !started {
			continue
		}
		// There are no draws; end_view submits the clear and presents the image.
		renderer.end_view(mut frame_view)!
		frame++
		// Pace the example so it does not spin at full speed.
		time.sleep(neomys.example_frame_delay())
	}
	println('cleared and presented ${frame} frames')
}
