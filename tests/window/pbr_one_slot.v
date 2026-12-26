module main

import neomys

// The PBR scene target belongs to the frame slot, not the swapchain image. With one frame slot,
// every presented image reuses the same scene target. Render enough frames to cycle through several
// swapchain images, then resize and render again. The suite runs this under validation, and every
// captured frame checks the sky output and the unexposed overlay.
const width = 96
const height = 64
const resized_width = 128
const resized_height = 80

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn expect(ok bool, what string) ! {
	if !ok {
		return error(what)
	}
}

fn set_sky(mut view neomys.View, w int, h int) {
	view.set_sky_camera([f32(0), 0, -1]!, [f32(0), 1, 0]!, 0.6, f32(w) / f32(h))
	view.set_sky_colors([f32(0.1), 0.35, 0.8]!, [f32(0.7), 0.65, 0.5]!, [f32(0.1), 0.1, 0.1]!)
	view.set_sky_params(0.0, 0.0, 0.0, 0.0)
}

// begin_view returns false when it had to recreate the swapchain or when no image was ready. Retry
// the frame instead of treating that as a test failure.
fn start_frame(mut renderer neomys.Renderer, mut view neomys.View, label string) ! {
	for _ in 0 .. 3 {
		if renderer.begin_view(mut view)! {
			return
		}
	}
	return error('${label} did not start after 3 attempts')
}

fn draw_checked_frame(mut renderer neomys.Renderer, mut view neomys.View, w int, h int,
	label string) ![]u8 {
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.request_capture()!
	start_frame(mut renderer, mut view, label)!
	renderer.draw_sky()!
	renderer.draw_rect(f32(w - 8), f32(h - 8), 8, 8, [f32(0), 1, 0, 1]!)!
	renderer.end_view(mut view)!
	pixels := renderer.capture()!
	expect(pixels.len == w * h * 4, '${label} captured ${pixels.len} bytes, want ${w * h * 4}')!
	center := (h / 2 * w + w / 2) * 4
	expect(int(pixels[center]) + int(pixels[center + 1]) + int(pixels[center + 2]) > 20,
		'${label} sky centre is black')!
	overlay := ((h - 4) * w + (w - 4)) * 4
	expect(int(pixels[overlay + 1]) > 200 && int(pixels[overlay]) < 40
		&& int(pixels[overlay + 2]) < 40, '${label} overlay is not green')!
	return pixels
}

fn run() ! {
	mut window := neomys.create_window('neomys pbr one slot', width, height)!
	defer {
		window.destroy()
	}
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		pbr:              true
		frames_in_flight: 1
	})!
	defer {
		renderer.destroy()
	}
	expect(renderer.window_samples() == 1, 'test uses one window sample')!
	mut view := renderer.create_window_view(neomys.ViewDesc{})!
	renderer.set_exposure(0.0)
	set_sky(mut view, width, height)

	// Twelve frames cycle several swapchain images while every frame writes slot 0.
	for i in 0 .. 12 {
		draw_checked_frame(mut renderer, mut view, width, height, 'frame ${i}')!
	}

	window.resize(resized_width, resized_height)
	renderer.resize(resized_width, resized_height)!
	expect(renderer.width == resized_width && renderer.height == resized_height,
		'renderer size is ${renderer.width}x${renderer.height} after resize')!
	set_sky(mut view, resized_width, resized_height)
	for i in 0 .. 8 {
		draw_checked_frame(mut renderer, mut view, resized_width, resized_height,
			'resized frame ${i}')!
	}
	println('ok: one-slot PBR rendered 12 frames across swapchain images and 8 after resize')
}
