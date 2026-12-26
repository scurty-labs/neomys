module neomys

import neomys.vulkan

// Instance buffers are sized from the requested count at creation; there is no fixed upper
// instance count. Instances stay in a device-local vertex buffer. A compute pass writes one indexed indirect command
// per instance (instanceCount 1 when visible, 0 otherwise), so culling never needs a CPU readback or
// a compaction pass.
pub struct CullSystem {
pub:
	count u32
	// index_count and radius are copied from the mesh the system was created for.
	index_count u32
	radius      f32
pub mut:
	// visible is the GPU-compacted count read back after dispatch_cull; it is diagnostic/test data,
	// not used to issue draws.
	visible u32
mut:
	instances       Buffer
	commands        Buffer
	visible_buf     Buffer
	mesh_id         u64
	mesh_generation u64
	descriptor      vulkan.DescriptorSet
	pool            vulkan.DescriptorPool
	// Ring fence of the most recent dispatch. The ring may recycle its slot for later work before the
	// count is read, so waiting on it is conservative rather than exact: any later submission also
	// implies this dispatch finished. Drawing never waits on it.
	pending_fence       vulkan.Fence
	pending             bool
	resource_id         u64
	resource_generation u64
	destroyed           bool
}

// Returns the resource token used to check that this cull system still belongs to the renderer.
// Stale tokens are rejected before any GPU work starts.
fn (c &CullSystem) token() ResourceToken {
	return ResourceToken{
		id:         c.resource_id
		generation: c.resource_generation
	}
}

// Reports whether the cull system still has a live registry entry. It guards destruction, dispatch
// and draw calls against stale handles.
fn (r &Renderer) cull_system_current(system &CullSystem) bool {
	return r.resources.valid(system.token(), .cull_system)
}

struct CullPush {
	view_projection Mat4
	count           u32
	index_count     u32
	radius          f32
	// pad keeps the push constant block at 80 bytes so it matches the shader's std430 layout.
	pad f32
}

struct CulledDraw {
	vertex_buffer   vulkan.Buffer
	index_buffer    vulkan.Buffer
	index_count     u32
	instance_buffer vulkan.Buffer
	command_buffer  vulkan.Buffer
	count_buffer    vulkan.Buffer
	command_count   u32
	view_projection Mat4
}

// Creates the three-binding descriptor layout for the culling shader: instances, indirect commands
// and visible count. Every cull pipeline in the renderer shares this layout.
fn create_cull_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	bindings := [
		vulkan.DescriptorSetLayoutBinding{
			binding:          0
			descriptor_type:  .storage_buffer
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_compute_bit
		},
		vulkan.DescriptorSetLayoutBinding{
			binding:          1
			descriptor_type:  .storage_buffer
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_compute_bit
		},
		vulkan.DescriptorSetLayoutBinding{
			binding:          2
			descriptor_type:  .storage_buffer
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_compute_bit
		},
	]
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: u32(bindings.len)
		p_bindings:    unsafe { &bindings[0] }
	}
	return device.create_descriptor_set_layout(ci, 'cull')
}

// Builds the built-in compute pipeline that tests instance bounds against the view-projection. Use
// it with create_cull_system and draw_culled for GPU-side culling.
pub fn (mut r Renderer) create_cull_pipeline() !ComputePipeline {
	if r.destroyed {
		return error('create_cull_pipeline called after destroy')
	}
	file := $embed_file('shaders/desktop/cull.comp.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	module := r.device.create_shader_module(words)!
	defer {
		vulkan.destroy_shader_module(r.device.handle, module, unsafe { nil })
	}
	stage := vulkan.PipelineShaderStageCreateInfo{
		s_type:  .pipeline_shader_stage_create_info
		stage:   vulkan.shader_stage_compute_bit
		module_: module
		p_name:  vulkan.cstr('main')
	}
	push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_compute_bit
		offset:      0
		size:        u32(sizeof(CullPush))
	}
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          1
		p_set_layouts:             &r.cull_layout
		push_constant_range_count: 1
		p_push_constant_ranges:    &push_range
	}
	ci := vulkan.ComputePipelineCreateInfo{
		s_type: .compute_pipeline_create_info
		stage:  stage
	}
	pipeline := r.device.create_compute_pipeline(layout_ci, ci, 'cull')!
	return ComputePipeline{
		push_constant_size: u32(sizeof(CullPush))
		bindings:           [ComputeBindingKind.storage, .storage, .storage]
		handle:             pipeline.handle
		layout:             pipeline.layout
		set_layout:         r.cull_layout
	}
}

// Builds a cull system for one mesh. The mesh's index count and bounds radius travel with the system,
// so the GPU writes correct indirect commands for any geometry. Draw with draw_culled(handle, ...)
// using that same mesh handle.
pub fn (mut r Renderer) create_cull_system(handle &MeshHandle, instances []Instance) !CullSystem {
	if r.destroyed {
		return error('create_cull_system called after destroy')
	}
	if handle.destroyed {
		return error('create_cull_system: mesh handle was destroyed')
	}
	if !r.mesh_current(handle) {
		return error('create_cull_system: mesh handle is stale')
	}
	if handle.bounds_radius <= 0 {
		return error('create_cull_system: mesh has zero bounds radius')
	}
	if instances.len == 0 {
		return error('cull system needs at least 1 instance')
	}
	count := u32(instances.len)
	instance_size := u64(count) * u64(sizeof(Instance))
	command_size := u64(count) * u64(sizeof(IndirectCommand))
	mut system := CullSystem{
		count:       count
		index_count: handle.index_count
		radius:      handle.bounds_radius
		instances:   r.create_device_buffer(instance_size,
			vulkan.buffer_usage_storage_buffer_bit | vulkan.buffer_usage_vertex_buffer_bit |
				vulkan.buffer_usage_transfer_dst_bit)!
		commands:    r.create_device_buffer(command_size,
			vulkan.buffer_usage_storage_buffer_bit | vulkan.buffer_usage_indirect_buffer_bit |
				vulkan.buffer_usage_transfer_dst_bit)!
		visible_buf: r.create_host_buffer(4, vulkan.buffer_usage_storage_buffer_bit |
			vulkan.buffer_usage_indirect_buffer_bit | vulkan.buffer_usage_transfer_dst_bit)!
	}
	system.mesh_id = handle.resource_id
	system.mesh_generation = handle.resource_generation
	mut ok := false
	defer {
		if !ok {
			system.destroy(r.device)
		}
	}
	upload_buffer(r.device, r.command_pool, mut r.staging, system.instances, instances.data,
		instance_size)!
	// Zero the indirect command and visible-count buffers so a draw that happens before the first
	// dispatch cannot read uninitialized memory and submit arbitrary GPU work.
	mut zero_commands := []u8{len: int(command_size)}
	upload_buffer(r.device, r.command_pool, mut r.staging, system.commands, zero_commands.data,
		command_size)!
	upload_buffer(r.device, r.command_pool, mut r.staging, system.visible_buf, zero_commands.data, 4)!
	sizes := [
		vulkan.DescriptorPoolSize{
			type_:            .storage_buffer
			descriptor_count: 3
		},
	]
	owned := r.device.create_owned_descriptor_set(sizes, r.cull_layout, 'cull')!
	system.pool = owned.pool
	system.descriptor = owned.set
	instance_info := vulkan.DescriptorBufferInfo{
		buffer: system.instances.handle
		offset: 0
		range:  instance_size
	}
	command_info := vulkan.DescriptorBufferInfo{
		buffer: system.commands.handle
		offset: 0
		range:  command_size
	}
	count_info := vulkan.DescriptorBufferInfo{
		buffer: system.visible_buf.handle
		offset: 0
		range:  4
	}
	writes := [
		vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          system.descriptor
			dst_binding:      0
			descriptor_count: 1
			descriptor_type:  .storage_buffer
			p_buffer_info:    &instance_info
		},
		vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          system.descriptor
			dst_binding:      1
			descriptor_count: 1
			descriptor_type:  .storage_buffer
			p_buffer_info:    &command_info
		},
		vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          system.descriptor
			dst_binding:      2
			descriptor_count: 1
			descriptor_type:  .storage_buffer
			p_buffer_info:    &count_info
		},
	]
	vulkan.update_descriptor_sets(r.device.handle, u32(writes.len), unsafe { &writes[0] }, 0,
		unsafe { nil })
	ok = true
	token := r.resources.register(.cull_system)
	system.resource_id = token.id
	system.resource_generation = token.generation
	return system
}

// Releases the cull system's buffers and descriptor set. It is the internal teardown used by both
// the public destroy method and failed creation.
fn (mut c CullSystem) destroy(device &GpuDevice) {
	if c.destroyed {
		return
	}
	if c.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(device.handle, c.pool, unsafe { nil })
		c.pool = vulkan.DescriptorPool(0)
		c.descriptor = vulkan.DescriptorSet(0)
	}
	c.instances.destroy(device)
	c.commands.destroy(device)
	c.visible_buf.destroy(device)
	c.destroyed = true
}

// Destroys a cull system and returns its descriptor set and buffers to the renderer. The call waits
// for the GPU, so do it outside a frame.
pub fn (mut r Renderer) destroy_cull_system(mut system CullSystem) ! {
	if r.destroyed || system.destroyed {
		return
	}
	r.check_not_recording('destroy_cull_system')!
	if !r.cull_system_current(system) {
		return error('destroy_cull_system: system handle is stale')
	}
	r.device.wait_idle()!
	system.pending = false
	if system.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(r.device.handle, system.pool, unsafe { nil })
		system.pool = vulkan.DescriptorPool(0)
		system.descriptor = vulkan.DescriptorSet(0)
	}
	r.defer_buffer(mut system.instances)
	r.defer_buffer(mut system.commands)
	r.defer_buffer(mut system.visible_buf)
	system.destroyed = true
	r.resources.release(system.token(), .cull_system)
}

// Culls every instance against the view-projection and writes the indirect commands. The submission is
// not waited on: draw_culled submits later on the same queue, so queue order guarantees the commands
// are ready. This is the per-frame form.
pub fn (mut r Renderer) dispatch_cull_async(pipeline &ComputePipeline, mut system CullSystem,
	view_projection Mat4) ! {
	if system.destroyed {
		return error('dispatch_cull_async: system was destroyed')
	}
	if !r.cull_system_current(system) {
		return error('dispatch_cull_async: system handle is stale')
	}
	if pipeline.handle == vulkan.Pipeline(0) {
		return error('dispatch_cull_async: pipeline was destroyed')
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (cull) failed')
	}
	mut submitted := false
	defer {
		if !submitted {
			vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		}
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (cull) failed')
	}
	vulkan.cmd_bind_pipeline(cmd, .compute, pipeline.handle)
	set := system.descriptor
	vulkan.cmd_bind_descriptor_sets(cmd, .compute, pipeline.layout, 0, 1, &set, 0, unsafe {
		nil
	})
	// Old commands and the previous visible count must not survive into this dispatch.
	vulkan.cmd_fill_buffer(cmd, system.commands.handle, 0, u64(system.count) * u64(sizeof(IndirectCommand)), 0)
	vulkan.cmd_fill_buffer(cmd, system.visible_buf.handle, 0, 4, 0)
	fill_barrier := [
		vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_transfer_write_bit
			dst_access_mask:        vulkan.access_shader_write_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 system.commands.handle
			offset:                 0
			size:                   u64(system.count) * u64(sizeof(IndirectCommand))
		},
		vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_transfer_write_bit
			dst_access_mask:        vulkan.access_shader_write_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 system.visible_buf.handle
			offset:                 0
			size:                   4
		},
	]
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_compute_shader_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
		u32(fill_barrier.len), unsafe { &fill_barrier[0] }, 0, unsafe { nil })
	push := CullPush{
		view_projection: view_projection
		count:           system.count
		index_count:     system.index_count
		radius:          system.radius
	}
	vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_compute_bit, 0,
		u32(sizeof(CullPush)), unsafe { voidptr(&push) })
	vulkan.cmd_dispatch(cmd, (system.count + 63) / 64, 1, 1)
	barriers := [
		vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_shader_write_bit
			dst_access_mask:        vulkan.access_indirect_command_read_bit |
				vulkan.access_vertex_attribute_read_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 system.commands.handle
			offset:                 0
			size:                   u64(system.count) * u64(sizeof(IndirectCommand))
		},
		vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_shader_write_bit
			dst_access_mask:        vulkan.access_indirect_command_read_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 system.visible_buf.handle
			offset:                 0
			size:                   4
		},
	]
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_compute_shader_bit,
		vulkan.pipeline_stage_draw_indirect_bit | vulkan.pipeline_stage_vertex_input_bit,
		vulkan.DependencyFlags(0), 0, unsafe { nil }, u32(barriers.len), unsafe { &barriers[0] }, 0,
		unsafe { nil })
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (cull) failed')
	}
	// draw_culled submits later on the same queue, so queue order makes the dispatch finish first.
	fence := r.submit_pending(cmd)!
	submitted = true
	system.pending_fence = fence
	system.pending = true
}

// Waits for the pending dispatch and reads the visible count back. The wait normally returns at once
// because a frame of GPU work has passed since the dispatch was submitted.
pub fn (mut r Renderer) read_cull_visible(mut system CullSystem) !u32 {
	if system.destroyed {
		return error('read_cull_visible: system was destroyed')
	}
	if system.pending {
		r.device.wait_for_fence(system.pending_fence, 'cull readback')!
		system.pending = false
		if system.visible_buf.mapped != unsafe { nil } {
			system.visible = unsafe { *(&u32(system.visible_buf.mapped)) }
		}
	}
	return system.visible
}

// Dispatch and read the visible count in one call. Blocks on the dispatch; prefer
// dispatch_cull_async + draw_culled in a frame loop and read the count only when it is displayed.
pub fn (mut r Renderer) dispatch_cull(pipeline &ComputePipeline, mut system CullSystem,
	view_projection Mat4) ! {
	r.dispatch_cull_async(pipeline, mut system, view_projection)!
	r.read_cull_visible(mut system)!
}

// Replaces every instance transform. The copy is queued behind any in-flight dispatch and waited on, so
// it is safe but blocking: call it when the set changes, not several times per frame.
pub fn (mut r Renderer) update_cull_instances(mut system CullSystem, instances []Instance) ! {
	if system.destroyed {
		return error('update_cull_instances: system was destroyed')
	}
	if !r.cull_system_current(system) {
		return error('update_cull_instances: system handle is stale')
	}
	if instances.len != int(system.count) {
		return error('update_cull_instances needs ${system.count} instances, got ${instances.len}')
	}
	size := u64(system.count) * u64(sizeof(Instance))
	upload_buffer(r.device, r.command_pool, mut r.staging, system.instances, instances.data, size)!
}

// Records a draw that uses the indirect commands produced by dispatch_cull_async. The mesh must be
// the one the cull system was created for.
pub fn (mut r Renderer) draw_culled(handle &MeshHandle, view_projection Mat4,
	system &CullSystem) ! {
	if !r.frame_active {
		return error('draw_culled called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('draw_culled: mesh handle was destroyed')
	}
	if system.destroyed {
		return error('draw_culled: cull system was destroyed')
	}
	if !r.cull_system_current(system) {
		return error('draw_culled: cull system handle is stale')
	}
	if !r.mesh_current(handle) {
		return error('draw_culled: mesh handle is stale')
	}
	if handle.resource_id != system.mesh_id || handle.resource_generation != system.mesh_generation {
		return error('draw_culled: use the mesh the cull system was created for')
	}
	r.culled_draws << CulledDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		index_count:     handle.index_count
		instance_buffer: system.instances.handle
		command_buffer:  system.commands.handle
		count_buffer:    system.visible_buf.handle
		command_count:   system.count
		view_projection: view_projection
	}
}
