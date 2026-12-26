module main

import neomys

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys device frame', 64, 64)!
	defer {
		window.destroy()
	}
	mut device := neomys.create_device(window, neomys.DeviceOptions{
		app_name: 'neomys device frame test'
	})!
	defer {
		device.destroy() or {}
	}
	surface := device.primary_surface()
	mut renderer := neomys.create_renderer_on_device(device, surface, neomys.RendererOptions{})!
	defer {
		renderer.destroy()
	}
	texture := device.create_shared_texture(1, 1, [u8(255), 255, 255, 255], neomys.TextureOptions{})!
	for _ in 0 .. 2 {
		mut frame := device.begin_frame(surface, [f32(0.1), 0.2, 0.3, 1.0]!)!
		if !frame.begin()! {
			return error('Device.begin_frame did not open a Vulkan frame')
		}
		width, height := frame.size()
		if width != 64 || height != 64 {
			return error('device frame size is ${width}x${height}, want 64x64')
		}
		frame.draw_texture(texture, 0, 0, 32, 32, [f32(1), 1, 1, 1]!)!
		frame.end()!
		if !frame.is_submitted() {
			return error('device frame did not report submit')
		}
	}

	// Destroying the renderer closes the frame safely: Frame.end must fail without touching freed
	// Device frame slots.
	mut open := device.begin_frame(surface, [f32(0.0), 0.0, 0.0, 1.0]!)!
	if !open.begin()! {
		return error('Device.begin_frame did not open the destroy check frame')
	}
	renderer.destroy()
	mut rejected := false
	open.end() or { rejected = true }
	if !rejected {
		return error('Frame.end accepted a frame after Renderer.destroy')
	}
	println('ok: Device.begin_frame records renderer draws and presents two Vulkan frames')
}
