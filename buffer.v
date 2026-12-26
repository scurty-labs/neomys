module neomys

import neomys.vulkan

// Buffer is an opaque GPU buffer. Create storage and uniform buffers with create_storage_buffer /
// create_uniform_buffer, fill them with update_storage_buffer, and read results back with read_buffer.
// Handles are only valid with the renderer that created them.
pub struct Buffer {
mut:
	handle        vulkan.Buffer
	memory        vulkan.DeviceMemory
	mapped        voidptr
	allocator     voidptr
	allocation_id u64
	offset        u64
	size          u64
}

// Largest staging slice a large buffer upload copies before it waits. Chunking keeps a mesh upload
// within a bounded host staging slot while the source vertices or indices stay in CPU memory.
const buffer_staging_chunk_bytes = u64(4 * 1024 * 1024)

// record_buffer_upload_copy records one staged chunk copy and the transfer-to-read barrier for the
// destination range. Chunked uploads call it once per slice with the chunk's destination offset.
fn record_buffer_upload_copy(cmd vulkan.CommandBuffer, source vulkan.Buffer, source_offset u64,
	dst &Buffer, dst_offset u64, size u64) {
	copy_region := vulkan.BufferCopy{
		src_offset: source_offset
		dst_offset: dst_offset
		size:       size
	}
	vulkan.cmd_copy_buffer(cmd, source, dst.handle, 1, &copy_region)
	barrier := vulkan.BufferMemoryBarrier{
		s_type:                 .buffer_memory_barrier
		src_access_mask:        vulkan.access_transfer_write_bit
		dst_access_mask:        vulkan.access_vertex_attribute_read_bit |
			vulkan.access_index_read_bit | vulkan.access_shader_read_bit |
			vulkan.access_shader_write_bit
		src_queue_family_index: vulkan.queue_family_ignored
		dst_queue_family_index: vulkan.queue_family_ignored
		buffer:                 dst.handle
		offset:                 dst_offset
		size:                   size
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_vertex_input_bit | vulkan.pipeline_stage_vertex_shader_bit |
			vulkan.pipeline_stage_fragment_shader_bit | vulkan.pipeline_stage_compute_shader_bit,
		vulkan.DependencyFlags(0), 0, unsafe { nil }, 1, &barrier, 0, unsafe { nil })
}

// Copies size bytes through the renderer's reusable staging ring and makes the result readable by
// vertex, index and compute stages. Large buffers stage in bounded chunks sized to the ring's
// policy share, so a large mesh does not grow one host slot to the whole buffer size. Blocking:
// use it for one-time uploads, not per frame.
fn upload_buffer(device &GpuDevice, command_pool vulkan.CommandPool, mut staging StagingRing,
	dst &Buffer, data voidptr, size u64) ! {
	if size == 0 {
		return error('staging ring cannot stage zero bytes')
	}
	chunk_limit := staging.chunk_limit(buffer_staging_chunk_bytes)
	// Buffer copies need 4-byte aligned offsets; keep all but the final chunk a multiple of four.
	mut aligned_chunk := chunk_limit & ~u64(3)
	if aligned_chunk == 0 {
		if size > chunk_limit {
			return error('buffer staging share ${chunk_limit} bytes is below the 4-byte copy alignment; raise max_staging_bytes')
		}
		aligned_chunk = chunk_limit
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (upload) failed')
	}
	defer {
		vulkan.free_command_buffers(device.handle, command_pool, 1, &cmd)
	}
	mut offset := u64(0)
	for offset < size {
		mut chunk := size - offset
		if chunk > aligned_chunk {
			chunk = aligned_chunk
		}
		slice := staging.stage(device, voidptr(u64(data) + offset), chunk) or { return err }
		if vulkan.reset_command_buffer(cmd, 0) != .success {
			staging.finish()
			return error('vkResetCommandBuffer (upload) failed')
		}
		begin := vulkan.CommandBufferBeginInfo{
			s_type: .command_buffer_begin_info
			flags:  vulkan.command_buffer_usage_one_time_submit_bit
		}
		if vulkan.begin_command_buffer(cmd, &begin) != .success {
			staging.finish()
			return error('vkBeginCommandBuffer (upload) failed')
		}
		record_buffer_upload_copy(cmd, slice.buffer, slice.offset, dst, offset, chunk)
		if vulkan.end_command_buffer(cmd) != .success {
			staging.finish()
			return error('vkEndCommandBuffer (upload) failed')
		}
		device.submit_and_wait(cmd, 'upload') or {
			staging.finish()
			return err
		}
		staging.finish()
		offset += chunk
	}
}

// Copies bytes out of a buffer after waiting for the GPU. Blocking, so call it outside a frame and
// only when the CPU genuinely needs the result (a test, a screenshot, a one-off GPU solve). Reads from
// the start of the buffer.
pub fn (mut r Renderer) read_buffer(buffer &Buffer, size u64) ![]u8 {
	if buffer.handle == vulkan.Buffer(0) {
		return error('read_buffer: buffer is not initialized')
	}
	r.check_not_recording('read_buffer')!
	if size == 0 || size > buffer.size {
		return error('read_buffer size ${size} is outside the ${buffer.size}-byte buffer')
	}
	mut staging := r.device.create_readback_buffer(size, vulkan.buffer_usage_transfer_dst_bit)!
	defer {
		staging.destroy(r.device)
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (readback) failed')
	}
	defer {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (readback) failed')
	}
	copy_region := vulkan.BufferCopy{
		size: size
	}
	vulkan.cmd_copy_buffer(cmd, buffer.handle, staging.handle, 1, &copy_region)
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (readback) failed')
	}
	fence := r.device.create_fence(false, 'readback')!
	defer {
		r.device.destroy_fence(fence)
	}
	r.device.submit(cmd, fence, 'readback')!
	r.device.wait_for_fence(fence, 'readback')!
	mut bytes := []u8{len: int(size)}
	unsafe {
		vmemcpy(bytes.data, staging.mapped, int(size))
	}
	return bytes
}

// destroy releases the Vulkan buffer and its memory, or returns the range to its allocator. It is
// called by the renderer's retirement path and by explicit buffer destruction; a zeroed buffer is a
// no-op, so deferred cleanup is safe.
fn (b &Buffer) destroy(device &GpuDevice) {
	if b.allocator == unsafe { nil } && b.mapped != unsafe { nil } {
		vulkan.unmap_memory(device.handle, b.memory)
	}
	if b.handle != vulkan.Buffer(0) {
		vulkan.destroy_buffer(device.handle, b.handle, unsafe { nil })
	}
	if b.allocator != unsafe { nil } {
		allocator := unsafe { &BufferAllocator(b.allocator) }
		allocator.release_buffer(b)
	} else if b.memory != vulkan.DeviceMemory(0) {
		device.free_memory(b.memory)
	}
}
