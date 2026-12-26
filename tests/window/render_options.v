module main

import neomys
import os
import time

// Exercises the renderer creation policy that the examples do not otherwise cover: three frames in
// flight, a requested MSAA swapchain and a requested present mode that may fall back. This is a
// display test because it owns a real surface and swapchain.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys render options', 320, 200)!
	defer {
		window.destroy()
	}
	options := neomys.RendererOptions{
		frames_in_flight: 3
		sample_count:     4
		present_mode:     .mailbox
		target_fps:       60
	}
	mut renderer := neomys.create_renderer_with_options(window, options)!
	defer {
		renderer.destroy()
	}
	caps := renderer.caps()
	if caps.device_name.len == 0 {
		return error('caps has no device name')
	}
	if caps.sample_counts.len == 0 {
		return error('caps has no sample counts')
	}
	if caps.present_modes.len == 0 {
		return error('swapchain reported no present modes')
	}
	// A requested mode the surface lacks falls back to FIFO, and present_mode() must report the mode
	// in effect so a later set_present_mode can return to it.
	if renderer.present_mode() !in caps.present_modes {
		return error('present mode ${renderer.present_mode()} is not offered by the surface')
	}
	limits := renderer.limits()
	if limits.max_vertices <= 0 || limits.max_indices <= 0 {
		return error('limits geometry capacity is not positive: ${limits.max_vertices}v ${limits.max_indices}i')
	}
	if !limits.grows_on_demand {
		return error('limits should report that geometry capacity grows on demand')
	}
	if limits.max_instances <= 0 || limits.max_lights <= 0 || limits.material_descriptors <= 0
		|| limits.texture_descriptors <= 0 {
		return error('limits reports a zero budget')
	}
	if renderer.width != 320 || renderer.height != 200 {
		return error('renderer size ${renderer.width}x${renderer.height}, want 320x200')
	}

	renderer.request_capture()!
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.04), 0.08, 0.16, 1.0]!
	})!
	mut presented := 0
	for _ in 0 .. 3 {
		if !renderer.begin_view(mut view)! {
			continue
		}
		renderer.draw_rect(24, 24, 120, 72, [f32(0.9), 0.3, 0.2, 1.0]!)!
		renderer.end_view(mut view)!
		presented++
	}
	if presented != 3 {
		return error('presented ${presented} frames, want 3')
	}
	pixels := renderer.capture()!
	if pixels.len != 320 * 200 * 4 {
		return error('capture returned ${pixels.len} bytes')
	}
	index := (60 * 320 + 80) * 4
	if pixels[index] < 180 || pixels[index + 1] > 110 {
		return error('captured rectangle is (${pixels[index]}, ${pixels[index + 1]}, ${pixels[index + 2]}), want red')
	}

	// Pacing and present mode are adjustable after creation, not just through the options struct.
	renderer.set_target_fps(120)
	if renderer.target_fps() != 120 {
		return error('target fps is ${renderer.target_fps()}, want 120')
	}
	renderer.set_target_fps(0)
	if renderer.target_fps() != 0 {
		return error('target fps 0 did not disable pacing')
	}
	original := renderer.present_mode()
	mut other := original
	for mode in caps.present_modes {
		if mode != original {
			other = mode
			break
		}
	}
	if other != original {
		renderer.set_present_mode(other)!
		if renderer.present_mode() != other {
			return error('present mode is ${renderer.present_mode()}, want ${other}')
		}
		mut started := false
		for _ in 0 .. 3 {
			if renderer.begin_view(mut view)! {
				started = true
				break
			}
		}
		if !started {
			return error('a frame after the present-mode change did not start')
		}
		renderer.end_view(mut view)!
		renderer.set_present_mode(original)!
	}

	mut bad_frames := false
	neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		frames_in_flight: 0
	}) or { bad_frames = true }
	if !bad_frames {
		return error('frames_in_flight 0 was accepted')
	}

	// Unset, the caller's present-mode policy wins, so the example default is untouched.
	os.unsetenv('NEOMYS_PRESENT_MODE')
	mut control_window := neomys.create_window('neomys present default', 160, 100)!
	mut control := neomys.create_renderer_with_options(control_window, neomys.RendererOptions{
		present_mode: .fifo
	})!
	if control.present_mode() != .fifo {
		return error('unset NEOMYS_PRESENT_MODE changed the default present mode to ${control.present_mode()}')
	}
	control.destroy()
	control_window.destroy()

	// NEOMYS_PRESENT_MODE is the performance-harness opt-in and must land on exactly the mode an
	// explicit request gets, including whatever fallback the driver applies to that request.
	if os.setenv('NEOMYS_PRESENT_MODE', 'immediate', true) != 0 {
		return error('could not set NEOMYS_PRESENT_MODE')
	}
	mut harness_window := neomys.create_window('neomys present override', 160, 100)!
	mut harness := neomys.create_renderer_with_options(harness_window, neomys.RendererOptions{
		present_mode: .fifo
	})!
	given := harness.present_mode()
	harness.destroy()
	harness_window.destroy()
	if os.unsetenv('NEOMYS_PRESENT_MODE') != 0 {
		return error('could not unset NEOMYS_PRESENT_MODE')
	}
	mut explicit_window := neomys.create_window('neomys present explicit', 160, 100)!
	mut explicit := neomys.create_renderer_with_options(explicit_window, neomys.RendererOptions{
		present_mode: .immediate
	})!
	want := explicit.present_mode()
	explicit.destroy()
	explicit_window.destroy()
	if given != want {
		return error('NEOMYS_PRESENT_MODE=immediate gave ${given}, an explicit request gave ${want}')
	}

	// The examples' own frame pause is opt-out for benchmarks: unset it stays at 16 ms.
	os.unsetenv('NEOMYS_FRAME_DELAY_MS')
	if neomys.example_frame_delay() != 16 * time.millisecond {
		return error('unset NEOMYS_FRAME_DELAY_MS gave ${neomys.example_frame_delay()}, want 16ms')
	}
	os.setenv('NEOMYS_FRAME_DELAY_MS', '0', true)
	if neomys.example_frame_delay() != 0 {
		return error('NEOMYS_FRAME_DELAY_MS=0 gave ${neomys.example_frame_delay()}, want none')
	}
	os.unsetenv('NEOMYS_FRAME_DELAY_MS')
	println('ok: ${caps.device_name}; ${presented} frames, ${caps.sample_counts} sample counts, present override ${want}')
}
