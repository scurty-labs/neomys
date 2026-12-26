module main

import neomys
import time

// Streaming into an ordinary buffer: the copy rides the async stream ring, the caller learns through
// pop_streamed_buffer when the bytes are safe to dispatch on, and nothing blocks a frame.

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut buffer := renderer.create_storage_buffer(64)!
	defer {
		renderer.destroy_buffer(mut buffer) or {}
	}
	mut payload := []u8{len: 64}
	for i in 0 .. payload.len {
		payload[i] = u8(i * 3 + 1)
	}
	id := renderer.stream_buffer(buffer, payload)!
	if id == 0 {
		return error('stream_buffer returned id 0')
	}
	tick := renderer.stream_tick()!
	if tick.submitted != 1 {
		return error('first tick submitted ${tick.submitted} jobs, want 1')
	}
	mut ready := false
	for _ in 0 .. 2000 {
		renderer.stream_tick()!
		if item := renderer.pop_streamed_buffer() {
			if item.id != id {
				return error('streamed buffer id ${item.id}, want ${id}')
			}
			ready = true
			break
		}
		time.sleep(1 * time.millisecond)
	}
	if !ready {
		return error('streamed buffer never reported completion')
	}
	readback := renderer.read_buffer(buffer, u64(payload.len))!
	if readback != payload {
		return error('streamed bytes differ from the payload')
	}
	if !renderer.stream_idle() {
		return error('streamer is not idle after completing one buffer')
	}

	mut failed := false
	renderer.stream_buffer(buffer, []u8{len: 65}) or {
		failed = true
	}
	if !failed {
		return error('stream_buffer accepted more bytes than the destination holds')
	}
	failed = false
	renderer.stream_buffer(buffer, []u8{}) or {
		failed = true
	}
	if !failed {
		return error('stream_buffer accepted an empty payload')
	}
	println('ok: streamed ${payload.len} bytes into a storage buffer and read them back')
}
