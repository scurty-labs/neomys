module main

import os
import time
import neomys

// Tutorial 01: open a window, clear it to a colour, and present frames.
// Build: v -d x11 -o /tmp/neomys-tutorial-01 shrew/neomys/tutorials/files/01-window/main.v
// Run:   /tmp/neomys-tutorial-01            (close the window to quit)
//        /tmp/neomys-tutorial-01 120        (quit after 120 frames)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// 1. Create the window. Neomys borrows a Vulkan surface from this window.
	mut window := neomys.create_window('Neomys tutorial 01', 800, 450)!
	// 2. Create the renderer. It owns the Vulkan device, swapchain and frame state.
	mut renderer := neomys.create_renderer(window)!
	defer {
		// 8. Destroy the renderer before the window. The surface belongs to the window.
		renderer.destroy()
		window.destroy()
	}
	// 3. Create one window view. The view holds the clear colour for each frame.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.04), 0.08, 0.16, 1.0]!
	})!
	println('Neomys tutorial 01: close the window to quit, or pass a frame count')

	// 4. Read an optional frame count from the command line.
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

	mut frame := 0
	// 5. Run one loop iteration for each presented frame.
	for limit == 0 || frame < limit {
		// 6. Poll the window. false means the user closed it.
		if !window.poll() {
			break
		}
		// A minimized window has no drawable size. Wait and try again.
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		// 7. Resize the swapchain when the drawable size changes.
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		// begin_view can return false when no swapchain image is ready. Skip that frame.
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// There are no draws in this chapter. end_view submits the clear and presents the image.
		renderer.end_view(mut frame_view)!
		frame++
		// Pace the loop near 60 frames per second. NEOMYS_FRAME_DELAY_MS=0 removes this pause.
		time.sleep(neomys.example_frame_delay())
	}
	println('presented ${frame} frames')
}
