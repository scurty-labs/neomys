module main

import neomys

// Two window renderers borrow one public Device. A single SharedTexture is drawn into both windows,
// and each window's capture must show the same red/green columns. This proves the device boundary and
// the device-owned descriptor set, not only that both windows opened.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut first_window := neomys.create_window('neomys shared device first', 96, 96)!
	defer {
		first_window.destroy()
	}
	mut second_window := neomys.create_window('neomys shared device second', 96, 96)!
	defer {
		second_window.destroy()
	}

	mut device := neomys.create_device(first_window, neomys.DeviceOptions{})!
	defer {
		device.destroy() or {}
	}
	first_surface := device.primary_surface()
	second_surface := device.create_surface(second_window)!

	mut first := neomys.create_renderer_on_device(device, first_surface, neomys.RendererOptions{})!
	defer {
		first.destroy()
	}
	mut second := neomys.create_renderer_on_device(device, second_surface, neomys.RendererOptions{
		frames_in_flight: 3
	})!
	defer {
		second.destroy()
	}

	// Left column red, right column green, in both rows. Vertical orientation cannot change the
	// result, so the assertion tests the shared texture instead of the upload row order.
	pixels := [
		u8(255),
		0,
		0,
		255,
		0,
		255,
		0,
		255,
		255,
		0,
		0,
		255,
		0,
		255,
		0,
		255,
	]
	shared := device.create_shared_texture(2, 2, pixels, neomys.TextureOptions{
		filter: .nearest
	})!

	first_pixels := draw_and_capture(mut first, shared)!
	check_columns(first_pixels, first.width, first.height, 'first')!

	// Destroying one renderer releases only its Device-owned frame group. The second renderer must
	// still record and present through the same Device frame command pool.
	first.destroy()
	second_pixels := draw_and_capture(mut second, shared)!
	check_columns(second_pixels, second.width, second.height, 'second')!

	// A new renderer on the first surface reuses the released Device frame group and still draws.
	mut replacement := neomys.create_renderer_on_device(device, first_surface, neomys.RendererOptions{})!
	defer {
		replacement.destroy()
	}
	replacement_pixels := draw_and_capture(mut replacement, shared)!
	check_columns(replacement_pixels, replacement.width, replacement.height, 'replacement')!
	println('ok: two windows share one device and one texture')
}

fn draw_and_capture(mut renderer neomys.Renderer, shared &neomys.SharedTexture) ![]u8 {
	mut frame := renderer.create_frame(neomys.ViewDesc{
		clear: [f32(0.02), 0.02, 0.03, 1.0]!
	})!
	renderer.request_capture()!
	if !frame.begin()! {
		return error('begin_frame did not start a frame')
	}
	renderer.draw_shared_texture(shared, 0, 0, f32(renderer.width), f32(renderer.height), [
		f32(1),
		1,
		1,
		1,
	]!)!
	frame.end()!
	return renderer.capture()!
}

fn check_columns(pixels []u8, width u32, height u32, label string) ! {
	if pixels.len != int(width) * int(height) * 4 {
		return error('${label} capture is ${pixels.len} bytes')
	}
	y := int(height) / 4
	left := (y * int(width) + int(width) / 4) * 4
	right := (y * int(width) + int(width) * 3 / 4) * 4
	if pixels[left] < 180 || pixels[left + 1] > 80 || pixels[left + 2] > 80 {
		return error('${label} left sample is (${pixels[left]}, ${pixels[left + 1]}, ${pixels[left + 2]}), want red')
	}
	if pixels[right + 1] < 180 || pixels[right] > 80 || pixels[right + 2] > 80 {
		return error('${label} right sample is (${pixels[right]}, ${pixels[right + 1]}, ${pixels[right + 2]}), want green')
	}
}
