module neomys

// MemoryPolicy puts application-level ceilings on the three paths that allocate transient GPU memory.
// A zero field means unlimited, preserving the original renderer behavior. Limits are checked before
// a Vulkan allocation is made, so a rejected request does not leave a partially created handle.
pub struct MemoryPolicy {
pub:
	// Largest single buffer allocation, including compute storage and frame geometry growth.
	max_buffer_bytes u64
	// Total staging memory ceiling shared by the upload ring's slots. Large textures upload in
	// row-band chunks sized to fit one slot, so they still load under a small budget.
	max_staging_bytes u64
	// Largest render-graph transient arena that allocate_transients may create.
	max_graph_bytes u64
}

// set_memory_policy applies limits to future allocations and immediately shrinks reusable staging
// slots that exceed the new staging budget. It does not retroactively free storage that is already
// live; call trim_memory() to return empty allocator blocks. On a renderer that borrows a Device,
// max_buffer_bytes also limits the Device frame allocator, which holds frame-slot geometry and scene
// buffers and is shared by every renderer on that Device.
pub fn (mut r Renderer) set_memory_policy(policy MemoryPolicy) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('set_memory_policy called after destroy')
	}
	r.memory_policy = policy
	r.staging.max_bytes = policy.max_staging_bytes
	r.staging.enforce_capacity(r.device, r.staging.current_slot_limit())
	if r.allocator != unsafe { nil } {
		mut allocator := unsafe { &BufferAllocator(r.allocator) }
		allocator.max_buffer_bytes = policy.max_buffer_bytes
	}
	frame_allocator := r.frame_allocator()
	if frame_allocator != unsafe { nil } && frame_allocator != r.allocator {
		mut frame_payload := unsafe { &BufferAllocator(frame_allocator) }
		frame_payload.max_buffer_bytes = policy.max_buffer_bytes
	}
}

// memory_policy returns the active allocation ceilings. Use it to report or compare limits without
// reaching into the renderer's private state.
pub fn (r &Renderer) memory_policy() MemoryPolicy {
	return r.memory_policy
}

// release_staging waits for the device and frees the reusable host-visible staging slot buffers
// created by uploads. Large mesh and texture uploads use bounded chunks, so the ring stays small;
// call this after a load burst to return its host memory to the allocator. The next upload grows a
// slot again. Returns the number of staging bytes released. It refuses an open frame and does not
// evict live resources.
pub fn (mut r Renderer) release_staging() !u64 {
	r.check_owner_thread()
	if r.destroyed {
		return error('release_staging called after destroy')
	}
	r.check_not_recording('release_staging')!
	r.device.wait_idle()!
	released := r.staging.release(r.device)
	if released > 0 && r.allocator != unsafe { nil } {
		mut allocator := unsafe { &BufferAllocator(r.allocator) }
		allocator.trim_empty(r.device)
	}
	return released
}

// trim_memory waits for the device, reaps buffers whose handles are already retired, and frees
// allocator blocks that have no live allocation. It covers the renderer allocator and, when the
// renderer borrows a Device, the Device allocator that owns its frame-slot geometry and scene
// buffers. It never frees a block another live buffer still uses; this is reclamation of empty
// capacity, not an eviction of live resources. Use release_staging() to free the live staging
// slots themselves after a load burst.
pub fn (mut r Renderer) trim_memory() !int {
	r.check_owner_thread()
	if r.destroyed {
		return error('trim_memory called after destroy')
	}
	r.check_not_recording('trim_memory')!
	r.device.wait_idle()!
	r.reap_retired_buffers()
	mut trimmed := 0
	if r.allocator != unsafe { nil } {
		mut allocator := unsafe { &BufferAllocator(r.allocator) }
		trimmed = allocator.trim_empty(r.device)
	}
	frame_allocator := r.frame_allocator()
	if frame_allocator != unsafe { nil } && frame_allocator != r.allocator {
		mut frame_payload := unsafe { &BufferAllocator(frame_allocator) }
		trimmed += frame_payload.trim_empty(r.device)
	}
	return trimmed
}
