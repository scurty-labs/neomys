module main

import neomys

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut device := neomys.create_headless_device(neomys.DeviceOptions{
		app_name: 'neomys headless device test'
	})!
	defer {
		device.destroy() or {}
	}
	if !device.is_headless() {
		return error('create_headless_device did not mark the device headless')
	}
	shared := device.create_shared_texture(1, 1, [u8(255), 255, 255, 255],
		neomys.TextureOptions{})!
	owner := shared.owner_device() or { return error('shared texture has no owner') }
	if owner != device {
		return error('shared texture owner is not the creating device')
	}

	mut first := neomys.create_headless_renderer_on_device(device, neomys.RendererOptions{})!
	defer {
		first.destroy()
	}
	mut second := neomys.create_headless_renderer_on_device(device, neomys.RendererOptions{})!
	defer {
		second.destroy()
	}
	if first.startup_stats().device_name.len == 0 || second.startup_stats().device_name.len == 0 {
		return error('headless renderers did not report their device name')
	}
	println('ok: two headless renderers share one public Device')
}
