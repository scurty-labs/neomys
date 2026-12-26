module main

import neomys

// Two large compute buffers get separate allocator blocks. Releasing one and trimming must free its
// empty block, preserve the other live allocation, and leave its block index usable after remapping.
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
	before := renderer.buffer_allocator_stats()
	// Allocate the buffer that will be freed first, so the survivor starts in block 1 and trim has
	// to remap it into block 0 rather than leaving its index untouched.
	mut drop := renderer.create_compute_buffer(4096)!
	mut keep := renderer.create_compute_buffer(4096)!
	with_two := renderer.buffer_allocator_stats()
	if with_two.blocks < before.blocks + 2 {
		return error('large buffers did not create two blocks: ${before.blocks} -> ${with_two.blocks}')
	}
	allocations := renderer.live_buffer_allocations()
	if allocations.len < 2 {
		return error('large buffers did not appear in live allocation info')
	}
	drop_info := allocations[allocations.len - 2]
	keep_info := allocations[allocations.len - 1]
	if keep_info.block_id == 0 || keep_info.block_id == drop_info.block_id {
		return error('large buffers did not get distinct stable block ids')
	}

	renderer.destroy_compute_buffer(mut drop)!
	trimmed := renderer.trim_memory()!
	after := renderer.buffer_allocator_stats()
	if trimmed < 1 || after.blocks >= with_two.blocks {
		return error('trim did not free the empty block: ${with_two.blocks} -> ${after.blocks}, trimmed ${trimmed}')
	}
	if after.live != with_two.live - 1 {
		return error('trim changed live allocation count: ${with_two.live} -> ${after.live}')
	}
	mut surviving := neomys.BufferAllocationInfo{}
	for info in renderer.live_buffer_allocations() {
		if info.id == keep_info.id {
			surviving = info
		}
	}
	if surviving.id == 0 || surviving.block_id != keep_info.block_id || surviving.block < 0
		|| surviving.block >= after.blocks || surviving.block >= keep_info.block {
		return error('live allocation was not remapped down with its stable id: ${keep_info} -> ${surviving}')
	}

	// The surviving allocation's block index was remapped. Destroying it must still find and release
	// the right range rather than touching a different block.
	renderer.destroy_compute_buffer(mut keep)!
	renderer.trim_memory()!
	final := renderer.buffer_allocator_stats()
	if final.live != before.live || final.blocks > after.blocks {
		return error('live allocation did not survive remapping/teardown: live ${final.live}, blocks ${final.blocks}')
	}
	// Trimming must refuse an open frame; this check comes last so reaping retired target buffers cannot
	// disturb the allocation-count assertions above.
	mut target := renderer.create_render_target(16, 16)!
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1]!
	})!
	renderer.begin_view(mut view)!
	mut trim_rejected := false
	renderer.trim_memory() or { trim_rejected = true }
	if !trim_rejected {
		return error('trim_memory accepted an open target frame')
	}
	renderer.end_view(mut view)!
	renderer.destroy_render_target(mut target)!
	println('ok: multi-block trim freed empty blocks and preserved the live allocation across remapping')
}
