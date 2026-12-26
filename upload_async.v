module neomys

import neomys.vulkan

struct AsyncUploadState {
mut:
	handle      MeshHandle
	staging     Buffer
	fence       vulkan.Fence
	cmd         vulkan.CommandBuffer
	vertex_size u64
	index_size  u64
	done        bool
}

// A mesh upload submitted without waiting for the GPU. The renderer owns the state until destroy, so
// dropping a pending upload cannot leak its staging/device buffers or command buffer.
pub struct AsyncMeshUpload {
mut:
	state &AsyncUploadState
}

// Starts a mesh upload and returns before the GPU finishes copying it. Poll pending or call
// finish_async_mesh_upload when the handle is needed.
pub fn (mut r Renderer) begin_async_mesh_upload(mesh Mesh) !AsyncMeshUpload {
	if r.destroyed {
		return error('begin_async_mesh_upload called after destroy')
	}
	if r.lost {
		return error('begin_async_mesh_upload called after device loss')
	}
	validate_mesh(mesh)!
	vertex_size := u64(mesh.vertices.len) * u64(sizeof(Vertex))
	index_size := u64(mesh.indices.len) * u64(sizeof(u32))
	staging_bytes := vertex_size + index_size
	if r.memory_policy.max_staging_bytes > 0 && staging_bytes > r.memory_policy.max_staging_bytes {
		return error('async upload staging request ${staging_bytes} bytes exceeds memory policy max_staging_bytes ${r.memory_policy.max_staging_bytes}')
	}
	debug_log('begin async mesh vertices=${mesh.vertices.len} indices=${mesh.indices.len} bytes=${staging_bytes}')
	mut state := &AsyncUploadState{
		vertex_size: vertex_size
		index_size:  index_size
	}
	mut registered := false
	mut ok := false
	defer {
		if !ok {
			state.cleanup(r)
			if !registered {
				unsafe { free(state) }
			}
		}
	}
	state.staging = r.create_host_buffer(vertex_size + index_size,
		vulkan.buffer_usage_transfer_src_bit)!
	unsafe {
		vmemcpy(state.staging.mapped, mesh.vertices.data, int(vertex_size))
		vmemcpy(voidptr(u64(state.staging.mapped) + vertex_size), mesh.indices.data,
			int(index_size))
	}
	state.handle = MeshHandle{
		index_count:   u32(mesh.indices.len)
		vertex_count:  u32(mesh.vertices.len)
		vertex_buffer: r.create_device_buffer(vertex_size,
			vulkan.buffer_usage_vertex_buffer_bit | vulkan.buffer_usage_transfer_dst_bit)!
		index_buffer:  r.create_device_buffer(index_size,
			vulkan.buffer_usage_index_buffer_bit | vulkan.buffer_usage_transfer_dst_bit)!
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &state.cmd) != .success {
		return error('vkAllocateCommandBuffers (async upload) failed')
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(state.cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (async upload) failed')
	}
	vertex_copy := vulkan.BufferCopy{
		src_offset: 0
		size:       vertex_size
	}
	vulkan.cmd_copy_buffer(state.cmd, state.staging.handle, state.handle.vertex_buffer.handle,
		1, &vertex_copy)
	index_copy := vulkan.BufferCopy{
		src_offset: vertex_size
		size:       index_size
	}
	vulkan.cmd_copy_buffer(state.cmd, state.staging.handle, state.handle.index_buffer.handle,
		1, &index_copy)
	barriers := [
		vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_transfer_write_bit
			dst_access_mask:        vulkan.access_vertex_attribute_read_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 state.handle.vertex_buffer.handle
			size:                   vertex_size
		},
		vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_transfer_write_bit
			dst_access_mask:        vulkan.access_index_read_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 state.handle.index_buffer.handle
			size:                   index_size
		},
	]
	vulkan.cmd_pipeline_barrier(state.cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_vertex_input_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
		u32(barriers.len), unsafe { &barriers[0] }, 0, unsafe { nil })
	if vulkan.end_command_buffer(state.cmd) != .success {
		return error('vkEndCommandBuffer (async upload) failed')
	}
	state.fence = r.device.create_fence(false, 'async upload')!
	r.device.submit(state.cmd, state.fence, 'async upload')!
	r.async_uploads << state
	registered = true
	ok = true
	debug_log('submitted async mesh fence=${state.fence} pending=${r.async_uploads.len}')
	return AsyncMeshUpload{
		state: state
	}
}

// The handle is available only after finish_async_mesh_upload waits for the copy fence.
pub fn (upload &AsyncMeshUpload) completed_handle() ?MeshHandle {
	if !upload.state.done {
		return none
	}
	return upload.state.handle
}

// Reports whether the upload's copy fence has not been waited on yet. It is a cheap check for a
// loading loop.
pub fn (upload &AsyncMeshUpload) pending() bool {
	return !upload.state.done
}

// Waits for the upload fence, registers the mesh handle and releases transient upload resources. Call
// it once before drawing the mesh.
pub fn (mut r Renderer) finish_async_mesh_upload(mut upload AsyncMeshUpload) !MeshHandle {
	if r.destroyed {
		return error('finish_async_mesh_upload called after destroy')
	}
	if r.lost {
		return error('finish_async_mesh_upload called after device loss')
	}
	mut state := upload.state
	if state.done {
		return state.handle
	}
	debug_log('waiting for async mesh fence=${state.fence}')
	r.device.wait_for_fence(state.fence, 'async upload')!
	token := r.resources.register(.mesh)
	state.handle.resource_id = token.id
	state.handle.resource_generation = token.generation
	state.release_transient(r)
	state.done = true
	debug_log('finished async mesh id=${state.handle.resource_id} generation=${state.handle.resource_generation}')
	return state.handle
}

// Waits for an upload that will not be used and releases its staging/device buffers. It is safe to
// call after finish (a completed upload is a no-op).
pub fn (mut r Renderer) cancel_async_mesh_upload(mut upload AsyncMeshUpload) ! {
	if upload.state.done {
		return
	}
	if r.destroyed {
		return error('cancel_async_mesh_upload called after destroy')
	}
	mut state := upload.state
	r.device.wait_for_fence(state.fence, 'async upload cancel')!
	debug_log('cancelling async mesh fence=${state.fence}')
	state.cleanup(r)
	state.done = true
}

// Called by Renderer.destroy after the queue is idle. It reclaims every upload the caller never
// finished, including uploads whose values were dropped.
fn (mut r Renderer) close_async_uploads() {
	debug_log('renderer destroy reclaiming ${r.async_uploads.len} async upload(s)')
	for mut state in r.async_uploads {
		if !state.done {
			state.cleanup(r)
			state.done = true
		}
		unsafe { free(state) }
	}
	r.async_uploads.clear()
}

// Frees the fence, command buffer and staging buffer used by an upload. It keeps the device vertex and
// index buffers for the finished handle.
fn (mut state AsyncUploadState) release_transient(r &Renderer) {
	if state.fence != vulkan.Fence(0) {
		r.device.destroy_fence(state.fence)
		state.fence = vulkan.Fence(0)
	}
	if state.cmd != vulkan.CommandBuffer(0) {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &state.cmd)
		state.cmd = vulkan.CommandBuffer(0)
	}
	state.staging.destroy(r.device)
}

// Releases transient upload resources and destroys the device buffers. It is used when an upload is
// cancelled or the renderer is destroyed.
fn (mut state AsyncUploadState) cleanup(r &Renderer) {
	state.release_transient(r)
	state.handle.vertex_buffer.destroy(r.device)
	state.handle.index_buffer.destroy(r.device)
}
