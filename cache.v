module neomys

import time
import neomys.vulkan

// A mesh uploaded once into device-local vertex and index buffers. Drawing it does not copy geometry
// into the frame buffer, so static meshes cost no per-frame upload at all.
pub struct MeshHandle {
pub:
	index_count  u32
	vertex_count u32
	// bounds_radius is the largest vertex distance from the model origin. GPU culling scales it by
	// each instance's axis scale, so a culled mesh is tested against its real bounds.
	bounds_radius f32
mut:
	vertex_buffer       Buffer
	index_buffer        Buffer
	resource_id         u64
	resource_generation u64
	destroyed           bool
}

// token builds the registry token for this mesh. Draw and destroy paths compare it with the
// renderer's live records so a copied or destroyed handle cannot touch freed buffers.
fn (h &MeshHandle) token() ResourceToken {
	return ResourceToken{
		id:         h.resource_id
		generation: h.resource_generation
	}
}

// mesh_current reports whether the handle still names a live mesh in this renderer. It is the shared
// guard used by cached draw calls and destroy_mesh.
fn (r &Renderer) mesh_current(handle &MeshHandle) bool {
	return r.resources.valid(handle.token(), .mesh)
}

struct StagedMeshUpload {
	handle       MeshHandle
	vertex_slice StagingSlice
	index_slice  StagingSlice
}

struct CachedDraw {
	vertex_buffer vulkan.Buffer
	index_buffer  vulkan.Buffer
	index_count   u32
	mvp           Mat4
	descriptor    vulkan.DescriptorSet
}

// Matches VkDrawIndexedIndirectCommand exactly (20 bytes).
pub struct IndirectCommand {
pub:
	index_count    u32
	instance_count u32
	first_index    u32
	vertex_offset  i32
	first_instance u32
}

struct IndirectDraw {
	vertex_buffer   vulkan.Buffer
	index_buffer    vulkan.Buffer
	view_projection Mat4
	command_offset  u32
	command_count   u32
}

struct CachedInstancedDraw {
	vertex_buffer   vulkan.Buffer
	index_buffer    vulkan.Buffer
	index_count     u32
	first_instance  u32
	instance_count  u32
	view_projection Mat4
}

// Uploads one mesh through the shared staging path. The handle stays valid until destroy_mesh;
// renderer destroy frees anything left. Blocking, so call it at setup, not per frame.
pub fn (mut r Renderer) upload_mesh(mesh Mesh) !MeshHandle {
	mut handles := r.upload_meshes([mesh])!
	return handles[0]
}

// Uploads several meshes through one staging allocation and one command submission. Use this instead
// of calling upload_mesh in a loop for asset batches; each mesh still gets its own device-local vertex
// and index buffers. Blocking, like upload_mesh.
pub fn (mut r Renderer) upload_meshes(meshes []Mesh) ![]MeshHandle {
	started := time.now()
	r.check_owner_thread()
	if r.destroyed {
		return error('upload_meshes called after destroy')
	}
	if r.lost {
		return error('upload_meshes called after device loss')
	}
	if meshes.len == 0 {
		return []MeshHandle{}
	}
	mut vertex_total := u64(0)
	mut index_total := u64(0)
	for mesh in meshes {
		validate_mesh(mesh)!
		vertex_total += staging_align(u64(mesh.vertices.len) * u64(sizeof(Vertex)))
		index_total += staging_align(u64(mesh.indices.len) * u64(sizeof(u32)))
	}
	r.staging.begin(r.device, vertex_total + index_total)!
	defer {
		r.staging.finish()
	}
	mut uploads := []StagedMeshUpload{cap: meshes.len}
	mut submitted := false
	defer {
		if !submitted {
			for mut upload in uploads {
				upload.handle.vertex_buffer.destroy(r.device)
				upload.handle.index_buffer.destroy(r.device)
			}
		}
	}
	for mesh in meshes {
		vertex_size := u64(mesh.vertices.len) * u64(sizeof(Vertex))
		index_size := u64(mesh.indices.len) * u64(sizeof(u32))
		vertex_slice := r.staging.alloc(vertex_size)!
		index_slice := r.staging.alloc(index_size)!
		unsafe {
			vmemcpy(vertex_slice.mapped, mesh.vertices.data, int(vertex_size))
			vmemcpy(index_slice.mapped, mesh.indices.data, int(index_size))
		}
		vertex_buffer := r.create_device_buffer(vertex_size,
			vulkan.buffer_usage_vertex_buffer_bit | vulkan.buffer_usage_transfer_dst_bit)!
		index_buffer := r.create_device_buffer(index_size,
			vulkan.buffer_usage_index_buffer_bit | vulkan.buffer_usage_transfer_dst_bit) or {
			vertex_buffer.destroy(r.device)
			return err
		}
		uploads << StagedMeshUpload{
			handle:       MeshHandle{
				index_count:   u32(mesh.indices.len)
				vertex_count:  u32(mesh.vertices.len)
				bounds_radius: mesh_bounds_radius(mesh.vertices)
				vertex_buffer: vertex_buffer
				index_buffer:  index_buffer
			}
			vertex_slice: vertex_slice
			index_slice:  index_slice
		}
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (upload_meshes) failed')
	}
	defer {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (upload_meshes) failed')
	}
	mut barriers := []vulkan.BufferMemoryBarrier{cap: uploads.len * 2}
	for upload in uploads {
		vertex_size := u64(upload.handle.vertex_count) * u64(sizeof(Vertex))
		index_size := u64(upload.handle.index_count) * u64(sizeof(u32))
		vertex_copy := vulkan.BufferCopy{
			src_offset: upload.vertex_slice.offset
			size:       vertex_size
		}
		vulkan.cmd_copy_buffer(cmd, upload.vertex_slice.buffer, upload.handle.vertex_buffer.handle,
			1, &vertex_copy)
		index_copy := vulkan.BufferCopy{
			src_offset: upload.index_slice.offset
			size:       index_size
		}
		vulkan.cmd_copy_buffer(cmd, upload.index_slice.buffer, upload.handle.index_buffer.handle,
			1, &index_copy)
		barriers << vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_transfer_write_bit
			dst_access_mask:        vulkan.access_vertex_attribute_read_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 upload.handle.vertex_buffer.handle
			size:                   vertex_size
		}
		barriers << vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_transfer_write_bit
			dst_access_mask:        vulkan.access_index_read_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 upload.handle.index_buffer.handle
			size:                   index_size
		}
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_vertex_input_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
		u32(barriers.len), unsafe { &barriers[0] }, 0, unsafe { nil })
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (upload_meshes) failed')
	}
	r.device.submit(cmd, vulkan.Fence(0), 'upload_meshes')!
	submitted = true
	r.device.wait_queue_idle('upload_meshes') or {
		// The copy may still be in flight. Retire its buffers until Renderer.destroy, rather than
		// freeing memory the GPU may still be reading after a lost device.
		for upload in uploads {
			r.device.retired_buffers << upload.handle.vertex_buffer
			r.device.retired_buffers << upload.handle.index_buffer
		}
		r.lost = true
		return err
	}
	mut handles := []MeshHandle{cap: uploads.len}
	for upload in uploads {
		mut handle := upload.handle
		token := r.resources.register(.mesh)
		handle.resource_id = token.id
		handle.resource_generation = token.generation
		handles << handle
	}
	debug_log('mesh upload ${meshes.len} · ${vertex_total + index_total} bytes · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return handles
}

// destroy_mesh retires a cached mesh after its last submitted use. The vertex and index buffers go
// through the deferred-buffer queue, so a frame still reading them is not disturbed.
pub fn (mut r Renderer) destroy_mesh(mut handle MeshHandle) ! {
	r.check_owner_thread()
	if r.destroyed || handle.destroyed {
		return
	}
	r.check_not_recording('destroy_mesh')!
	if !r.mesh_current(handle) {
		return error('destroy_mesh: mesh handle is stale')
	}
	r.defer_buffer(mut handle.vertex_buffer)
	r.defer_buffer(mut handle.index_buffer)
	r.resources.release(handle.token(), .mesh)
	handle.destroyed = true
}

// One draw of a cached mesh. mvp is model-view-projection, exactly like draw_mesh.
pub fn (mut r Renderer) draw_mesh_handle(handle &MeshHandle, mvp Mat4) ! {
	r.add_cached_mesh(handle, mvp, r.white.descriptor)!
}

// draw_mesh_handle_textured draws a cached mesh with an explicit texture instead of the white
// fallback. Use it for static geometry that needs a different material per draw without re-uploading
// the mesh.
pub fn (mut r Renderer) draw_mesh_handle_textured(handle &MeshHandle, mvp Mat4,
	texture &Texture) ! {
	if texture.destroyed {
		return error('draw_mesh_handle_textured: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_mesh_handle_textured: texture handle is stale')
	}
	r.add_cached_mesh(handle, mvp, texture.descriptor)!
}

// One geometry upload and one draw for any number of instances, with the mesh resident in GPU memory.
pub fn (mut r Renderer) draw_mesh_instanced_handle(handle &MeshHandle, view_projection Mat4,
	instances []Instance) ! {
	if !r.frame_active {
		return error('draw_mesh_instanced_handle called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('draw_mesh_instanced_handle: mesh handle was destroyed')
	}
	if !r.mesh_current(handle) {
		return error('draw_mesh_instanced_handle: mesh handle is stale')
	}
	if instances.len == 0 {
		return error('draw_mesh_instanced_handle needs at least one instance')
	}
	first_instance := u32(r.instances.len)
	for instance in instances {
		r.instances << instance
	}
	r.frame_stats.uploaded_bytes += instances.len * int(sizeof(Instance))
	r.cached_instanced_draws << CachedInstancedDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		index_count:     handle.index_count
		first_instance:  first_instance
		instance_count:  u32(instances.len)
		view_projection: view_projection
	}
}

// Draws cached geometry with an indirect command buffer: one vkCmdDrawIndexedIndirect can cover many
// instance ranges. Commands are relative to this call's instance slice; the base is added here.
pub fn (mut r Renderer) draw_mesh_instanced_indirect(handle &MeshHandle, view_projection Mat4,
	instances []Instance, commands []IndirectCommand) ! {
	if !r.frame_active {
		return error('draw_mesh_instanced_indirect called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('draw_mesh_instanced_indirect: mesh handle was destroyed')
	}
	if !r.mesh_current(handle) {
		return error('draw_mesh_instanced_indirect: mesh handle is stale')
	}
	if instances.len == 0 || commands.len == 0 {
		return error('draw_mesh_instanced_indirect needs instances and commands')
	}
	// Indirect commands share the frame's instance capacity. Growth has already run by the time a draw
	// is recorded, so this only rejects a frame that genuinely has more commands than slots.
	command_base := r.frames[r.frame_index].base_indirect
	if command_base + r.indirect_commands.len + commands.len > r.geometry.instances {
		return error('indirect command overflow: ${command_base + r.indirect_commands.len + commands.len} commands for ${r.geometry.instances} frame slots')
	}
	base := u32(r.instances.len)
	for instance in instances {
		r.instances << instance
	}
	r.frame_stats.uploaded_bytes += instances.len * int(sizeof(Instance)) +
		commands.len * int(sizeof(IndirectCommand))
	command_offset := u32(r.indirect_commands.len)
	for command in commands {
		if command.instance_count == 0 {
			return error('indirect command with zero instances')
		}
		r.indirect_commands << IndirectCommand{
			index_count:    command.index_count
			instance_count: command.instance_count
			first_index:    command.first_index
			vertex_offset:  command.vertex_offset
			first_instance: command.first_instance + base
		}
	}
	r.indirect_draws << IndirectDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		view_projection: view_projection
		command_offset:  command_offset
		command_count:   u32(commands.len)
	}
}

// add_cached_mesh validates a cached mesh draw and queues it with its descriptor. Both cached draw
// entry points share this path, so frame and staleness checks stay in one place.
fn (mut r Renderer) add_cached_mesh(handle &MeshHandle, mvp Mat4,
	descriptor vulkan.DescriptorSet) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('cached mesh draw called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('cached mesh draw: mesh handle was destroyed')
	}
	if !r.mesh_current(handle) {
		return error('cached mesh draw: mesh handle is stale')
	}
	r.cached_draws << CachedDraw{
		vertex_buffer: handle.vertex_buffer.handle
		index_buffer:  handle.index_buffer.handle
		index_count:   handle.index_count
		mvp:           mvp
		descriptor:    descriptor
	}
}
