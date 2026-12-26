module main

import neomys

// Clear/present stress test: 600 frames, an explicit resize, a withheld resize that Vulkan must
// discover on its own, and one injected out-of-date at each recovery point.
//
// Drivers disagree about where a stale swapchain shows up: NVIDIA keeps handing out images from the
// old swapchain and reports VK_ERROR_OUT_OF_DATE_KHR from vkQueuePresentKHR, while lavapipe reports it
// from vkAcquireNextImageKHR. The withheld resize covers whichever one the driver picks; the two
// injections cover the other, so both recovery paths run everywhere.
const frames = 600

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys present_clear', 640, 360) or {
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
	println('renderer on ${renderer.width}x${renderer.height}')

	clear := [f32(0.02), 0.02, 0.05, 1.0]!
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: clear
	})!
	mut presented_frames := 0
	mut explicit_resizes := 0
	mut natural_recoveries := 0
	mut hold_resize := false
	for frame in 0 .. frames {
		if frame == 180 {
			window.resize(800, 480)
		}
		if frame == 360 {
			// Do not pass this size to Renderer.resize: acquire or present must discover it.
			window.resize(512, 288)
			hold_resize = true
		}
		if frame == 420 {
			// Nothing above this line was injected, so every recovery so far came from the withheld
			// resize, however many frames the driver needed to notice it.
			settled_acquire, settled_present := renderer.recoveries()
			natural_recoveries = settled_acquire + settled_present
			// Then cover the recovery point this driver does not reach by itself.
			renderer.simulate_acquire_out_of_date()
		}
		if frame == 480 {
			renderer.simulate_present_out_of_date()
		}
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			continue
		}
		if window.take_resize() {
			if hold_resize {
				hold_resize = false
			} else {
				renderer.resize(window.width, window.height)!
				explicit_resizes++
			}
		}
		started := renderer.begin_view(mut view)!
		if !started {
			continue
		}
		renderer.end_view(mut view)!
		presented_frames++
	}
	acquire_recoveries, present_recoveries := renderer.recoveries()
	println('rendered ${presented_frames} frames, ${explicit_resizes} explicit swapchain recreations, ' +
		'${acquire_recoveries} acquire-side and ${present_recoveries} present-side out-of-date recoveries')
	assert explicit_resizes > 0
	assert natural_recoveries > 0, 'the withheld resize was never recovered'
	assert acquire_recoveries > 0, 'the acquire-side out-of-date path was never exercised'
	assert present_recoveries > 0, 'the present-side out-of-date path was never exercised'
	println('ok')
}
