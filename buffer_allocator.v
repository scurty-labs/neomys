module neomys

import neomys.vulkan

const buffer_block_size = u64(256 * 1024)

// A range of a block that is not handed out. Ranges are kept sorted and coalesced.
struct BufferRange {
mut:
	offset u64
	size   u64
}

struct BufferBlock {
mut:
	id          u64
	memory      vulkan.DeviceMemory
	memory_type u32
	size        u64
	host        bool
	mapped      voidptr
	free        []BufferRange
}

struct BufferAllocation {
mut:
	block  int
	offset u64
	size   u64
}

// BufferAllocator suballocates host-visible and device-local buffers from larger VkDeviceMemory
// blocks. It is owned by a Renderer; its blocks live until the renderer is destroyed so returned
// ranges can be reused without waiting for a fresh vkAllocateMemory.
struct BufferAllocator {
mut:
	blocks        []BufferBlock
	live          map[u64]BufferAllocation
	next_id       u64
	next_block_id u64
	allocated     int
	// Zero means unlimited. The renderer sets this from MemoryPolicy.max_buffer_bytes.
	max_buffer_bytes u64
}

// BufferAllocatorStats reports buffer allocator use: block count, allocation count, live
// sub-allocations, total block bytes and used bytes.
pub struct BufferAllocatorStats {
pub:
	blocks      int
	allocations int
	live        int
	block_bytes u64
	used_bytes  u64
}

// A live sub-allocation, exposed for diagnostics and tests that need to verify block remapping
// without touching Vulkan handles. block_id is stable across trim_empty; block is the current index.
pub struct BufferAllocationInfo {
pub:
	id       u64
	block    int
	block_id u64
	offset   u64
	size     u64
}

// align_up rounds a byte offset up to the requested power-of-two alignment. The allocator uses it to
// satisfy Vulkan's buffer alignment without wasting a whole block.
fn align_up(value u64, alignment u64) u64 {
	step := if alignment == 0 { u64(1) } else { alignment }
	return (value + step - 1) & ~(step - 1)
}

// find_range returns the first free offset in this block that fits size at the requested alignment.
// A miss tells create_typed to open a new block instead of splitting an existing one badly.
fn (b &BufferBlock) find_range(size u64, alignment u64) ?u64 {
	for range in b.free {
		start := align_up(range.offset, alignment)
		if start > range.offset + range.size {
			continue
		}
		if size <= range.offset + range.size - start {
			return start
		}
	}
	return none
}

// reserve removes a range from the block's free list, splitting the surrounding free ranges. It is
// called only after bind succeeds, so a failed allocation leaves the block unchanged.
fn (mut b BufferBlock) reserve(offset u64, size u64) {
	mut next := []BufferRange{cap: b.free.len + 1}
	end := offset + size
	for range in b.free {
		range_end := range.offset + range.size
		if offset >= range_end || end <= range.offset {
			next << range
			continue
		}
		if offset > range.offset {
			next << BufferRange{
				offset: range.offset
				size:   offset - range.offset
			}
		}
		if end < range_end {
			next << BufferRange{
				offset: end
				size:   range_end - end
			}
		}
	}
	b.free = next
}

// release returns a range to the block and coalesces adjacent free ranges. Coalescing keeps long
// upload sequences from fragmenting a block into unusable holes.
fn (mut b BufferBlock) release(offset u64, size u64) {
	b.free << BufferRange{
		offset: offset
		size:   size
	}
	b.free.sort_with_compare(fn (a &BufferRange, other &BufferRange) int {
		if a.offset < other.offset {
			return -1
		}
		if a.offset > other.offset {
			return 1
		}
		return 0
	})
	mut merged := []BufferRange{cap: b.free.len}
	for range in b.free {
		if merged.len > 0 {
			last := merged.len - 1
			if merged[last].offset + merged[last].size == range.offset {
				merged[last].size += range.size
				continue
			}
		}
		merged << range
	}
	b.free = merged
}

// create allocates a buffer from the matching host or device-local pool. It is the simple entry point
// used when the caller does not need cached host memory.
fn (mut a BufferAllocator) create(device &GpuDevice, size u64, usage u32, host bool) !Buffer {
	return a.create_typed(device, size, usage, host, false)
}

// A host block the GPU writes and the CPU reads back; see GpuDevice.create_readback_buffer.
fn (mut a BufferAllocator) create_cached(device &GpuDevice, size u64, usage u32) !Buffer {
	return a.create_typed(device, size, usage, true, true)
}

// create_typed performs the actual sub-allocation: it picks a memory type, finds or grows a block,
// reserves the range and binds the new VkBuffer. Callers use create or create_cached instead of
// choosing the memory flags themselves.
fn (mut a BufferAllocator) create_typed(device &GpuDevice, size u64, usage u32, host bool,
	cached bool) !Buffer {
	if size == 0 {
		return error('buffer allocation cannot be zero bytes')
	}
	if a.max_buffer_bytes > 0 && size > a.max_buffer_bytes {
		return error('buffer request ${size} bytes exceeds memory policy max_buffer_bytes ${a.max_buffer_bytes}')
	}
	ci := vulkan.BufferCreateInfo{
		s_type:       .buffer_create_info
		size:         size
		usage:        usage
		sharing_mode: .exclusive
	}
	mut handle := vulkan.Buffer(0)
	if vulkan.create_buffer(device.handle, &ci, unsafe { nil }, &handle) != .success {
		return error('vkCreateBuffer failed')
	}
	mut requirements := vulkan.MemoryRequirements{}
	vulkan.get_buffer_memory_requirements(device.handle, handle, &requirements)
	memory_type := if host {
		device.find_host_memory_type(requirements.memory_type_bits, cached) or {
			vulkan.destroy_buffer(device.handle, handle, unsafe { nil })
			return err
		}
	} else {
		device.find_memory_type(requirements.memory_type_bits,
			vulkan.memory_property_device_local_bit) or {
			vulkan.destroy_buffer(device.handle, handle, unsafe { nil })
			return err
		}
	}
	debug_log('request size=${size} requirements=${requirements.size} host=${host} memory_type=${memory_type}')
	alignment := if requirements.alignment == 0 { u64(1) } else { requirements.alignment }
	mut block_index := -1
	mut offset := u64(0)
	for i in 0 .. a.blocks.len {
		if a.blocks[i].memory_type != memory_type || a.blocks[i].host != host {
			continue
		}
		if found := a.blocks[i].find_range(requirements.size, alignment) {
			block_index = i
			offset = found
			break
		}
	}
	if block_index < 0 {
		capacity := align_up(if requirements.size + alignment > buffer_block_size {
			requirements.size + alignment
		} else {
			buffer_block_size
		}, buffer_block_size)
		mut memory := device.allocate_memory(capacity, memory_type) or {
			vulkan.destroy_buffer(device.handle, handle, unsafe { nil })
			return error('vkAllocateMemory (buffer block) failed')
		}
		mut mapped := voidptr(unsafe { nil })
		if host {
			if vulkan.map_memory(device.handle, memory, 0, capacity, 0, unsafe {
				voidptr(&mapped)
			}) != .success {
				device.free_memory(memory)
				vulkan.destroy_buffer(device.handle, handle, unsafe { nil })
				return error('vkMapMemory (buffer block) failed')
			}
		}
		debug_log('new block capacity=${capacity} memory_type=${memory_type} host=${host}')
		a.next_block_id++
		a.blocks << BufferBlock{
			id:          a.next_block_id
			memory:      memory
			memory_type: memory_type
			size:        capacity
			host:        host
			mapped:      mapped
			free:        [BufferRange{
				offset: 0
				size:   capacity
			}]
		}
		block_index = a.blocks.len - 1
		offset = 0
	}
	a.blocks[block_index].reserve(offset, requirements.size)
	if vulkan.bind_buffer_memory(device.handle, handle, a.blocks[block_index].memory, offset) !=
		.success {
		a.blocks[block_index].release(offset, requirements.size)
		vulkan.destroy_buffer(device.handle, handle, unsafe { nil })
		return error('vkBindBufferMemory failed')
	}
	if a.next_id == 0 {
		a.next_id = 1
	}
	id := a.next_id
	a.next_id++
	a.live[id] = BufferAllocation{
		block:  block_index
		offset: offset
		size:   requirements.size
	}
	a.allocated++
	debug_log('allocated id=${id} block=${block_index} offset=${offset} size=${requirements.size} live=${a.live.len}')
	return Buffer{
		handle:        handle
		memory:        a.blocks[block_index].memory
		mapped:        if host {
			voidptr(u64(a.blocks[block_index].mapped) + offset)
		} else {
			unsafe { nil }
		}
		offset:        offset
		// The VkBuffer was created with the requested size, so the handle must report that size:
		// descriptor ranges and barriers may not exceed it. requirements.size includes the
		// alignment padding, which is tracked per allocation instead.
		size:          size
		allocation_id: id
	}
}

// release_buffer returns a buffer's range to its block. The buffer handle is already destroyed by the
// caller; this only updates allocator bookkeeping.
fn (mut a BufferAllocator) release_buffer(buffer &Buffer) {
	if buffer.allocation_id == 0 {
		return
	}
	allocation := a.live[buffer.allocation_id] or { return }
	a.live.delete(buffer.allocation_id)
	debug_log('release id=${buffer.allocation_id} block=${allocation.block} offset=${allocation.offset} size=${allocation.size} live=${a.live.len}')
	if allocation.block >= 0 && allocation.block < a.blocks.len {
		a.blocks[allocation.block].release(allocation.offset, allocation.size)
	}
}

// destroy unmaps and frees one block. It is called only after every allocation in the block is gone,
// so no live buffer can point at the released memory.
fn (mut block BufferBlock) destroy(device &GpuDevice) {
	if block.mapped != unsafe { nil } {
		vulkan.unmap_memory(device.handle, block.memory)
		block.mapped = unsafe { nil }
	}
	if block.memory != vulkan.DeviceMemory(0) {
		device.free_memory(block.memory)
		block.memory = vulkan.DeviceMemory(0)
	}
	block.free.clear()
	block.size = 0
}

// destroy frees every block and clears the live map. Renderer teardown calls it after the GPU is idle
// and all deferred buffers have been reaped.
fn (mut a BufferAllocator) destroy(device &GpuDevice) {
	debug_log('destroy blocks=${a.blocks.len} live=${a.live.len} allocated=${a.allocated}')
	for mut block in a.blocks {
		block.destroy(device)
	}
	a.blocks.clear()
	a.live.clear()
}

// Frees blocks with no live allocation and remaps the block index stored in the remaining
// allocations. Callers must ensure the GPU is idle first; Renderer.trim_memory does that.
fn (mut a BufferAllocator) trim_empty(device &GpuDevice) int {
	if a.blocks.len == 0 {
		return 0
	}
	mut used := map[int]bool{}
	for _, allocation in a.live {
		used[allocation.block] = true
	}
	mut keep := []BufferBlock{}
	mut remap := []int{len: a.blocks.len, init: -1}
	mut freed := 0
	for i in 0 .. a.blocks.len {
		if used[i] {
			remap[i] = keep.len
			keep << a.blocks[i]
		} else {
			mut block := a.blocks[i]
			block.destroy(device)
			freed++
		}
	}
	a.blocks = keep
	for id in a.live.keys() {
		mut allocation := a.live[id]
		if allocation.block >= 0 && allocation.block < remap.len {
			allocation.block = remap[allocation.block]
		}
		a.live[id] = allocation
	}
	debug_log('trim freed_blocks=${freed} blocks=${a.blocks.len} live=${a.live.len}')
	return freed
}

// create_host_buffer allocates a CPU-writable buffer through the renderer's allocator. Uploads and
// staging paths use it when data must be written directly from the CPU.
fn (mut r Renderer) create_host_buffer(size u64, usage u32) !Buffer {
	return r.device.create_host_buffer_with_allocator(r.allocator, size, usage)
}

// create_readback_buffer allocates cached host memory for GPU writes and CPU reads. Tests and capture
// paths use it to copy rendered results back without a separate staging buffer.
fn (mut r Renderer) create_readback_buffer(size u64, usage u32) !Buffer {
	return r.device.create_readback_buffer_with_allocator(r.allocator, size, usage)
}

// create_device_buffer allocates device-local memory through the renderer's allocator. Meshes and
// other GPU-resident data use it to avoid host-memory traffic during drawing.
fn (mut r Renderer) create_device_buffer(size u64, usage u32) !Buffer {
	return r.device.create_device_buffer_with_allocator(r.allocator, size, usage)
}

// buffer_allocator exposes the renderer's allocator as a typed reference. Internal helpers use it to
// query stats and return ranges without repeating the void pointer cast.
fn (r &Renderer) buffer_allocator() &BufferAllocator {
	return unsafe { &BufferAllocator(r.allocator) }
}

// The renderer-facing name stays; the destruction queue itself lives on GpuDevice.
fn (mut r Renderer) defer_buffer(mut buffer Buffer) {
	r.device.defer_buffer(mut buffer)
}

// reap_retired_buffers frees buffers whose replacing frame has completed. Begin-view calls it before
// recording, so resource churn does not accumulate behind the renderer.
fn (mut r Renderer) reap_retired_buffers() {
	r.device.reap_retired_buffers()
}

// flush_deferred_buffers waits for the device and releases every queued buffer. It is the blocking
// fallback used before destroy and when a caller explicitly needs all retired memory back.
fn (mut r Renderer) flush_deferred_buffers() ! {
	r.device.flush_deferred_buffers()!
}

// Exposes live allocation ids, offsets and stable block ids without handing out Vulkan handles.
pub fn (r &Renderer) live_buffer_allocations() []BufferAllocationInfo {
	if r.allocator == unsafe { nil } {
		return []BufferAllocationInfo{}
	}
	return r.buffer_allocator().live_info()
}

// Exposes allocator counters without handing out Vulkan handles. A renderer on a public Device also
// reports the Device allocator that owns its frame-slot geometry and scene buffers, so frame payload
// stays visible after that move.
pub fn (r &Renderer) buffer_allocator_stats() BufferAllocatorStats {
	mut stats := BufferAllocatorStats{}
	if r.allocator != unsafe { nil } {
		stats = r.buffer_allocator().stats()
	}
	frame_allocator := r.frame_allocator()
	if frame_allocator == unsafe { nil } || frame_allocator == r.allocator {
		return stats
	}
	frame := unsafe { &BufferAllocator(frame_allocator) }.stats()
	return BufferAllocatorStats{
		blocks:      stats.blocks + frame.blocks
		allocations: stats.allocations + frame.allocations
		live:        stats.live + frame.live
		block_bytes: stats.block_bytes + frame.block_bytes
		used_bytes:  stats.used_bytes + frame.used_bytes
	}
}

// Number of buffers waiting for a safe point before their handles and ranges are released.
pub fn (r &Renderer) deferred_buffer_count() int {
	return r.device.retired_buffers.len
}

// live_info snapshots the live allocations with stable block ids. Diagnostics use it to inspect
// fragmentation and remapping without exposing Vulkan handles.
fn (a &BufferAllocator) live_info() []BufferAllocationInfo {
	mut out := []BufferAllocationInfo{cap: a.live.len}
	for id, allocation in a.live {
		block_id := if allocation.block >= 0 && allocation.block < a.blocks.len {
			a.blocks[allocation.block].id
		} else {
			u64(0)
		}
		out << BufferAllocationInfo{
			id:       id
			block:    allocation.block
			block_id: block_id
			offset:   allocation.offset
			size:     allocation.size
		}
	}
	out.sort_with_compare(fn (x &BufferAllocationInfo, y &BufferAllocationInfo) int {
		if x.id < y.id {
			return -1
		}
		if x.id > y.id {
			return 1
		}
		return 0
	})
	return out
}

// stats sums block capacity and live allocation bytes. It gives callers a cheap memory report
// without walking private allocator state.
fn (a &BufferAllocator) stats() BufferAllocatorStats {
	mut block_bytes := u64(0)
	for block in a.blocks {
		block_bytes += block.size
	}
	mut used := u64(0)
	for _, allocation in a.live {
		used += allocation.size
	}
	return BufferAllocatorStats{
		blocks:      a.blocks.len
		allocations: a.allocated
		live:        a.live.len
		block_bytes: block_bytes
		used_bytes:  used
	}
}
