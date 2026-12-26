module neomys

import neomys.vulkan

const staging_initial_capacity = u64(64 * 1024)

// staging_align rounds a byte count up to the four-byte alignment required by texel copies. It keeps
// every staged slice aligned without each caller repeating the mask.
fn staging_align(size u64) u64 {
	return (size + 3) & ~u64(3)
}

// Statistics are deliberately small and stable so tests can prove that repeated uploads reuse
// staging memory rather than allocating a new host buffer every time.
pub struct StagingStats {
pub:
	allocations    int
	grows          int
	reuses         int
	buffers        int
	capacity_bytes u64
}

struct StagingSlice {
	buffer vulkan.Buffer
	offset u64
	mapped voidptr
}

struct StagingSlot {
mut:
	buffer   Buffer
	capacity u64
	used     u64
}

// StagingRing owns a small set of host-visible transfer-source buffers. Uploads are blocking, so a
// slot can be rewound as soon as its submit has completed; rotating slots keeps the API ready for
// asynchronous uploads without changing the ownership rules.
struct StagingRing {
mut:
	slots       []StagingSlot
	current     int
	allocations int
	grows       int
	reuses      int
	allocator   voidptr
	// Zero means unlimited. The renderer sets this from MemoryPolicy.max_staging_bytes.
	max_bytes u64
}

// create_staging_ring prepares a ring of reusable host-visible upload slots. A renderer uses it to
// stage one-time uploads without allocating a new buffer for every transfer.
fn create_staging_ring(slots int, allocator voidptr) !StagingRing {
	if slots < 1 {
		return error('staging ring needs at least one slot')
	}
	mut ring := StagingRing{
		allocator: allocator
	}
	for _ in 0 .. slots {
		ring.slots << StagingSlot{
			buffer: Buffer{
				mapped: unsafe { nil }
			}
		}
	}
	return ring
}

// current_slot_limit returns the maximum capacity of one slot under the current memory policy. It
// divides the total staging budget across slots so a ring cannot exceed the application's ceiling.
fn (s &StagingRing) current_slot_limit() u64 {
	if s.max_bytes == 0 {
		return ~u64(0)
	}
	// Divide one total budget across the rotating slots so their combined capacity cannot exceed
	// max_staging_bytes. Keep a non-zero share for very small policies so one byte can still pass.
	limit := s.max_bytes / u64(s.slots.len)
	if limit == 0 {
		return 1
	}
	return limit
}

// chunk_limit caps one staged upload slice at the caller's preferred chunk size and the current
// per-slot policy share. Large textures use it to size row bands without exceeding the policy.
fn (s &StagingRing) chunk_limit(default_limit u64) u64 {
	limit := s.current_slot_limit()
	if limit < default_limit {
		return limit
	}
	return default_limit
}

// enforce_capacity shrinks slots that are larger than the current per-slot limit. This lets a lower
// memory policy take effect without waiting for the ring to be destroyed and recreated.
fn (mut s StagingRing) enforce_capacity(device &GpuDevice, limit u64) {
	if s.max_bytes == 0 {
		return
	}
	for mut slot in s.slots {
		if slot.capacity > limit {
			old := slot.buffer
			slot.buffer = Buffer{
				mapped: unsafe { nil }
			}
			slot.capacity = 0
			slot.used = 0
			old.destroy(device)
		}
	}
}

// begin reserves the current slot for an upload of needed bytes. It reuses the slot when it is large
// enough and grows it otherwise, while rejecting requests that exceed the memory policy.
fn (mut s StagingRing) begin(device &GpuDevice, needed u64) ! {
	if needed == 0 {
		return error('staging ring cannot stage zero bytes')
	}
	if s.max_bytes > 0 && needed > s.max_bytes {
		return error('staging request ${needed} bytes exceeds memory policy max_staging_bytes ${s.max_bytes}')
	}
	limit := s.current_slot_limit()
	if needed > limit {
		return error('staging request ${needed} bytes leaves no room under max_staging_bytes ${s.max_bytes}')
	}
	// A previous, larger policy may have left any slot oversized; bring every slot under the
	// per-slot share before reusing or growing the current one.
	s.enforce_capacity(device, limit)
	mut slot := &s.slots[s.current]
	if slot.capacity >= needed {
		s.reuses++
		slot.used = 0
		return
	}
	mut capacity := staging_initial_capacity
	if capacity > limit {
		capacity = limit
	}
	for capacity < needed {
		capacity *= 2
	}
	if capacity > limit {
		capacity = limit
	}
	// With a policy smaller than the slot count the per-slot share can be one byte. Keep the total
	// capacity exact by releasing other reusable slots when growing this one would cross the budget.
	if s.max_bytes > 0 {
		mut other_capacity := u64(0)
		for i, other in s.slots {
			if i != s.current {
				other_capacity += other.capacity
			}
		}
		if other_capacity + capacity > s.max_bytes {
			for i, mut other in s.slots {
				if i == s.current {
					continue
				}
				if other.buffer.handle != vulkan.Buffer(0) {
					old_other := other.buffer
					other.buffer = Buffer{
						mapped: unsafe { nil }
					}
					other.capacity = 0
					other.used = 0
					old_other.destroy(device)
				} else {
					other.capacity = 0
					other.used = 0
				}
			}
		}
	}
	old_buffer := slot.buffer
	slot.buffer = Buffer{
		mapped: unsafe { nil }
	}
	slot.capacity = 0
	slot.used = 0
	old_buffer.destroy(device)
	slot.buffer = device.create_host_buffer_with_allocator(s.allocator, capacity,
		vulkan.buffer_usage_transfer_src_bit)!
	slot.capacity = capacity
	slot.used = 0
	s.grows++
}

// Every allocation starts on a 4-byte boundary: texel copies require it, and vertex/index strides are
// already multiples of four. The caller reserves the total size with begin; this check keeps a
// mistaken allocation from running past the mapped slot.
fn (mut s StagingRing) alloc(size u64) !StagingSlice {
	if size == 0 {
		return error('staging allocation cannot be zero bytes')
	}
	mut slot := &s.slots[s.current]
	offset := staging_align(slot.used)
	if offset > slot.capacity || size > slot.capacity - offset {
		return error('staging allocation exceeds its ${slot.capacity}-byte slot')
	}
	slice := StagingSlice{
		buffer: slot.buffer.handle
		offset: offset
		mapped: voidptr(u64(slot.buffer.mapped) + offset)
	}
	slot.used = offset + size
	s.allocations++
	return slice
}

// stage copies host data into the current slot and returns the transfer-source slice. It is the
// blocking convenience path used by one-time buffer, mesh and texture uploads.
fn (mut s StagingRing) stage(device &GpuDevice, data voidptr, size u64) !StagingSlice {
	s.begin(device, size)!
	slice := s.alloc(size)!
	unsafe {
		vmemcpy(slice.mapped, data, int(size))
	}
	return slice
}

// finish rewinds the current slot and advances to the next one after a submitted copy. Rotation keeps
// the next upload from overwriting bytes the GPU may still be reading.
fn (mut s StagingRing) finish() {
	s.slots[s.current].used = 0
	s.current = (s.current + 1) % s.slots.len
}

// release frees every slot buffer and resets slot capacity while keeping the ring usable for later
// uploads. The caller must make sure no staged transfer is still in flight; Renderer release paths
// wait for the device first. It returns the total capacity released in bytes.
fn (mut s StagingRing) release(device &GpuDevice) u64 {
	mut released := u64(0)
	for mut slot in s.slots {
		released += slot.capacity
		old := slot.buffer
		slot.buffer = Buffer{
			mapped: unsafe { nil }
		}
		slot.capacity = 0
		slot.used = 0
		old.destroy(device)
	}
	s.current = 0
	return released
}

// destroy releases every slot buffer and clears the ring. The renderer calls it during teardown after
// the GPU is idle, so no staged transfer can still reference the buffers.
fn (mut s StagingRing) destroy(device &GpuDevice) {
	for mut slot in s.slots {
		slot.buffer.destroy(device)
		slot.capacity = 0
		slot.used = 0
	}
	s.slots.clear()
}

// stats reports allocations, growth, reuse and current capacity. Use it to confirm that repeated
// uploads recycle staging memory instead of growing without bound.
fn (s &StagingRing) stats() StagingStats {
	mut capacity := u64(0)
	mut buffers := 0
	for slot in s.slots {
		capacity += slot.capacity
		if slot.buffer.handle != vulkan.Buffer(0) {
			buffers++
		}
	}
	return StagingStats{
		allocations:    s.allocations
		grows:          s.grows
		reuses:         s.reuses
		buffers:        buffers
		capacity_bytes: capacity
	}
}
