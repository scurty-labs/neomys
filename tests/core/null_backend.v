module main

import neomys

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut device := neomys.create_null_device()!
	defer {
		device.destroy() or {}
	}
	first_surface := device.create_null_surface('first', 64, 64)!
	second_surface := device.create_null_surface('second', 32, 32)!
	shared := device.create_shared_texture(2, 2, []u8{}, neomys.TextureOptions{})!

	mut first := device.begin_frame(first_surface, [f32(0.1), 0.2, 0.3, 1.0]!)!
	if !first.begin()! {
		return error('null begin did not start a frame')
	}
	first.draw_texture(shared, 0, 0, 64, 64, [f32(1), 1, 1, 1]!)!
	first.end()!

	mut second := device.begin_frame(second_surface, [f32(0.0), 0.0, 0.0, 1.0]!)!
	if !second.begin()! {
		return error('second null begin did not start a frame')
	}
	second.draw_texture(shared, 0, 0, 32, 32, [f32(1), 1, 1, 1]!)!
	second.end()!

	if device.presented() != 2 {
		return error('expected 2 presented frames, got ${device.presented()}')
	}
	if first.commands() != ['bind_texture:1', 'draw_texture:1', 'present:first'] {
		return error('unexpected first frame commands: ${first.commands()}')
	}
	if second.commands() != ['bind_texture:1', 'draw_texture:1', 'present:second'] {
		return error('unexpected second frame commands: ${second.commands()}')
	}

	// A frame must begin before it draws or ends, and it cannot outlive its device.
	mut invalid := device.begin_frame(second_surface, [f32(0.0), 0.0, 0.0, 1.0]!)!
	mut rejected := false
	invalid.draw_texture(shared, 0, 0, 32, 32, [f32(1), 1, 1, 1]!) or { rejected = true }
	if !rejected {
		return error('null frame accepted a draw before begin')
	}
	rejected = false
	invalid.end() or { rejected = true }
	if !rejected {
		return error('null frame accepted end before begin')
	}

	// A texture created on one null device cannot be drawn on another.
	mut other := neomys.create_null_device()!
	defer {
		other.destroy() or {}
	}
	other.create_null_surface('other', 8, 8)!
	other_texture := other.create_shared_texture(2, 2, []u8{}, neomys.TextureOptions{})!
	mut foreign := device.begin_frame(first_surface, [f32(0.0), 0.0, 0.0, 1.0]!)!
	foreign.begin()!
	rejected = false
	foreign.draw_texture(other_texture, 0, 0, 8, 8, [f32(1), 1, 1, 1]!) or { rejected = true }
	if !rejected {
		return error('null frame accepted a texture from another device')
	}
	foreign.end()!

	// Device.destroy refuses to close an open frame, and a frame cannot begin after destroy.
	mut open := device.begin_frame(second_surface, [f32(0.0), 0.0, 0.0, 1.0]!)!
	open.begin()!
	rejected = false
	device.destroy() or { rejected = true }
	if !rejected {
		return error('Device.destroy accepted an open null frame')
	}
	open.end()!

	mut stale_device := neomys.create_null_device()!
	stale_surface := stale_device.create_null_surface('stale', 8, 8)!
	mut stale_frame := stale_device.begin_frame(stale_surface, [f32(0.0), 0.0, 0.0, 1.0]!)!
	stale_device.destroy()!
	rejected = false
	stale_frame.begin() or { rejected = true }
	if !rejected {
		return error('null frame began after Device.destroy')
	}

	println('ok: null backend uses Device, Surface and Frame for two frames and one texture')
}
