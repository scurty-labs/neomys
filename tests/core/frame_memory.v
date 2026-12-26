module main

import neomys

// Frame-slot geometry and scene buffers live in the Device allocator. A renderer's allocator stats
// must include that payload, and trim_memory must return an empty frame block after another renderer
// on the same Device is destroyed.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut device := neomys.create_headless_device(neomys.DeviceOptions{
		app_name: 'neomys frame memory test'
	})!
	defer {
		device.destroy() or {}
	}
	mut first := neomys.create_headless_renderer_on_device(device, neomys.RendererOptions{})!
	defer {
		first.destroy()
	}
	// Two frame slots hold five geometry buffers and one scene uniform each.
	base := first.buffer_allocator_stats()
	if base.live < 12 {
		return error('frame payload is missing from allocator stats: ${base.live} live, want at least 12')
	}
	// No frame buffer is empty yet, so this trim only establishes a baseline without free blocks.
	first.trim_memory()!
	baseline := first.buffer_allocator_stats()

	// The second renderer's frame payload belongs to the same Device allocator, so the first
	// renderer's stats must see it grow by 3 * 6 allocations.
	mut second := neomys.create_headless_renderer_on_device(device, neomys.RendererOptions{
		frames_in_flight: 3
	})!
	grown := first.buffer_allocator_stats()
	if grown.live < baseline.live + 18 {
		return error('second renderer frame payload is missing from stats: ${baseline.live} -> ${grown.live} live, want at least +18')
	}
	if grown.used_bytes <= baseline.used_bytes || grown.block_bytes <= baseline.block_bytes {
		return error('frame payload did not add allocator bytes: used ${baseline.used_bytes} -> ${grown.used_bytes}, blocks ${baseline.block_bytes} -> ${grown.block_bytes}')
	}

	second.destroy()
	released := first.buffer_allocator_stats()
	if released.live != baseline.live {
		return error('destroyed renderer left frame payload live: ${released.live}, want ${baseline.live}')
	}
	if released.block_bytes <= baseline.block_bytes {
		return error('test did not retain an empty frame block: ${baseline.block_bytes} -> ${released.block_bytes}')
	}
	freed := first.trim_memory()!
	after := first.buffer_allocator_stats()
	if freed < 1 || after.block_bytes >= released.block_bytes {
		return error('trim did not release the empty frame block: ${released.block_bytes} -> ${after.block_bytes}, freed ${freed}')
	}
	if after.live != baseline.live {
		return error('trim changed live frame allocations: ${released.live} -> ${after.live}')
	}
	println('ok: frame-slot allocator stats include Device payload and trim releases empty frame blocks')
}
