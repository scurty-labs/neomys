module neomys

import neomys.vulkan

// ComputePipeline is a compiled compute shader with its descriptor-set layout and push-constant
// contract. Create it through the renderer and release it with destroy_compute_pipeline.
pub struct ComputePipeline {
pub:
	// The push-constant block size and binding kinds this pipeline's layout was built for.
	push_constant_size u32
	bindings           []ComputeBindingKind
mut:
	handle          vulkan.Pipeline
	layout          vulkan.PipelineLayout
	set_layout      vulkan.DescriptorSetLayout
	owns_set_layout bool
}

// A device-local storage buffer that can also be bound as the instance vertex stream. Compute writes
// Instance records into it; the instanced pipeline reads them without a round trip through the CPU.
pub struct ComputeBuffer {
pub:
	count u32
	// Byte offset of this view inside buffer. Graph-backed views start at their arena slice.
	offset u64
mut:
	buffer              Buffer
	descriptor          vulkan.DescriptorSet
	pool                vulkan.DescriptorPool
	resource_id         u64
	resource_generation u64
	owns_buffer         bool = true
	destroyed           bool
}

// Returns the compute buffer's resource token for stale-handle checks.
fn (b &ComputeBuffer) token() ResourceToken {
	return ResourceToken{
		id:         b.resource_id
		generation: b.resource_generation
	}
}

// Reports whether the compute buffer still has a live registry entry. Dispatch and draw calls use it
// before touching GPU memory.
fn (r &Renderer) compute_buffer_current(buffer &ComputeBuffer) bool {
	return r.resources.valid(buffer.token(), .compute_buffer)
}

// Creates the one-binding descriptor layout used by the built-in particle compute pipeline.
fn create_compute_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	binding := vulkan.DescriptorSetLayoutBinding{
		binding:          0
		descriptor_type:  .storage_buffer
		descriptor_count: 1
		stage_flags:      vulkan.shader_stage_compute_bit
	}
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: 1
		p_bindings:    &binding
	}
	return device.create_descriptor_set_layout(ci, 'compute')
}

// Builds the built-in particle seed pipeline from embedded SPIR-V. Use it with create_compute_buffer
// and dispatch_particles.
pub fn (mut r Renderer) create_compute_pipeline() !ComputePipeline {
	file := $embed_file('shaders/desktop/particles.comp.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	return r.create_compute_pipeline_from_spv(words, ComputePipelineOptions{
		push_constant_size: u32(sizeof(ParticlePush))
		bindings:           [.storage]
	})
}

// The update shader reads the instances the seed shader wrote and advances them in place. It is a
// second compute pipeline over the same descriptor layout and push constants.
pub fn (mut r Renderer) create_particles_update_pipeline() !ComputePipeline {
	file := $embed_file('shaders/desktop/particles_update.comp.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	return r.create_compute_pipeline_from_spv(words, ComputePipelineOptions{
		push_constant_size: u32(sizeof(ParticlePush))
		bindings:           [.storage]
	})
}

// Destroys a compute pipeline after waiting for the GPU. The wait makes it safe to release the
// pipeline and its layout.
pub fn (mut r Renderer) destroy_compute_pipeline(mut pipeline ComputePipeline) ! {
	if r.destroyed || pipeline.handle == vulkan.Pipeline(0) {
		return
	}
	r.device.wait_idle()!
	pipeline.destroy(r.device)
}

// Releases the pipeline, layout and owned descriptor set layout. It is the shared internal teardown
// for compute pipelines.
fn (mut p ComputePipeline) destroy(device &GpuDevice) {
	if p.handle != vulkan.Pipeline(0) {
		vulkan.destroy_pipeline(device.handle, p.handle, unsafe { nil })
		p.handle = vulkan.Pipeline(0)
	}
	if p.layout != vulkan.PipelineLayout(0) {
		device.destroy_pipeline_layout(p.layout)
		p.layout = vulkan.PipelineLayout(0)
	}
	if p.owns_set_layout && p.set_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(device.handle, p.set_layout, unsafe { nil })
		p.set_layout = vulkan.DescriptorSetLayout(0)
	}
}

// Allocates a device-local buffer sized for count Instance records. Compute can write it and the
// instanced pipeline can read it as a vertex stream.
pub fn (mut r Renderer) create_compute_buffer(count u32) !ComputeBuffer {
	if r.destroyed {
		return error('create_compute_buffer called after destroy')
	}
	if count == 0 {
		return error('compute buffer count must be at least 1')
	}
	size := u64(count) * u64(sizeof(Instance))
	buffer := r.create_device_buffer(size, vulkan.buffer_usage_storage_buffer_bit |
		vulkan.buffer_usage_vertex_buffer_bit | vulkan.buffer_usage_transfer_dst_bit)!
	return r.create_compute_buffer_view(buffer, count, 0, true) or {
		buffer.destroy(r.device)
		return err
	}
}

// Wraps an existing buffer slice in a compute descriptor set. The render graph uses this to expose
// one of its transient arena resources to the particle shader and to the instanced draw path.
// The returned view owns only its descriptor pool and set; destroy_compute_buffer does not free the
// slice.
pub fn (mut r Renderer) create_graph_compute_buffer(graph &RenderGraph, name string,
	count u32) !ComputeBuffer {
	if r.destroyed {
		return error('create_graph_compute_buffer called after destroy')
	}
	if count == 0 {
		return error('compute buffer count must be at least 1')
	}
	slice := graph.buffer(name) or {
		return error('create_graph_compute_buffer: no live graph resource ${name}')
	}
	size := u64(count) * u64(sizeof(Instance))
	if slice.size < size {
		return error('create_graph_compute_buffer: ${name} has ${slice.size} bytes, needs ${size}')
	}
	return r.create_compute_buffer_view(Buffer{
		handle: slice.handle
	}, count, slice.offset, false)
}

// Wraps a buffer slice in a compute descriptor set and registers the view. It is the common path for
// owned buffers and graph-backed slices.
fn (mut r Renderer) create_compute_buffer_view(buffer Buffer, count u32, offset u64,
	owns_buffer bool) !ComputeBuffer {
	size := u64(count) * u64(sizeof(Instance))
	sizes := [
		vulkan.DescriptorPoolSize{
			type_:            .storage_buffer
			descriptor_count: 1
		},
	]
	owned := r.device.create_owned_descriptor_set(sizes, r.compute_layout, 'compute')!
	mut view := ComputeBuffer{
		count:       count
		offset:      offset
		buffer:      buffer
		owns_buffer: owns_buffer
		pool:        owned.pool
		descriptor:  owned.set
	}
	info := vulkan.DescriptorBufferInfo{
		buffer: view.buffer.handle
		offset: offset
		range:  size
	}
	write := vulkan.WriteDescriptorSet{
		s_type:           .write_descriptor_set
		dst_set:          view.descriptor
		dst_binding:      0
		descriptor_count: 1
		descriptor_type:  .storage_buffer
		p_buffer_info:    &info
	}
	vulkan.update_descriptor_sets(r.device.handle, 1, &write, 0, unsafe { nil })
	token := r.resources.register(.compute_buffer)
	view.resource_id = token.id
	view.resource_generation = token.generation
	return view
}

// Frees the descriptor set and, when owned, the buffer. It waits for the GPU, so call it outside a
// frame.
pub fn (mut r Renderer) destroy_compute_buffer(mut buffer ComputeBuffer) ! {
	if r.destroyed || buffer.destroyed {
		return
	}
	if !r.compute_buffer_current(buffer) {
		return error('destroy_compute_buffer: buffer handle is stale')
	}
	r.device.wait_idle()!
	if buffer.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(r.device.handle, buffer.pool, unsafe { nil })
		buffer.pool = vulkan.DescriptorPool(0)
		buffer.descriptor = vulkan.DescriptorSet(0)
	}
	if buffer.owns_buffer {
		r.defer_buffer(mut buffer.buffer)
	}
	r.resources.release(buffer.token(), .compute_buffer)
	buffer.destroyed = true
}

// A compute submission whose command buffer is recycled once its fence signals.
struct PendingSubmit {
mut:
	cmd   vulkan.CommandBuffer
	fence vulkan.Fence
	busy  bool
}

const pending_submit_slots = 4

// Fences are created once and reused. A fresh fence per frame costs hundreds of microseconds on some
// drivers while the device already has submissions in flight, which is far more than the dispatch.
fn (mut r Renderer) ensure_pending_slots() ! {
	if r.pending_submits.len > 0 {
		return
	}
	for _ in 0 .. pending_submit_slots {
		fence := r.device.create_fence(true, 'pending submit') or {
			for slot in r.pending_submits {
				r.device.destroy_fence(slot.fence)
			}
			r.pending_submits.clear()
			return err
		}
		r.pending_submits << PendingSubmit{
			fence: fence
		}
	}
}

// Submits one recorded command buffer without waiting and returns the ring fence that signals when it
// finishes. Ownership of cmd moves to the ring; on error the caller still owns it. The fence may be
// recycled for later work, so a waiter must treat it as "everything up to and including this moment",
// which is exactly what a readback of earlier work needs.
fn (mut r Renderer) submit_pending(cmd vulkan.CommandBuffer) !vulkan.Fence {
	r.reap_pending_submits()
	r.ensure_pending_slots()!
	slot_index := r.free_pending_slot()!
	fence := r.pending_submits[slot_index].fence
	r.device.reset_fence(fence)
	r.device.submit(cmd, fence, 'pending submit') or {
		// A submit failure leaves the queue unusable; stop reporting clean frames.
		r.lost = true
		return err
	}
	r.pending_submits[slot_index].cmd = cmd
	r.pending_submits[slot_index].busy = true
	return fence
}

// Frees command buffers whose GPU work has finished. Submissions are tracked by fence instead of
// waited on, so a per-frame dispatch never stalls the queue behind earlier frames.
fn (mut r Renderer) reap_pending_submits() {
	for mut slot in r.pending_submits {
		if !slot.busy {
			continue
		}
		status := r.device.fence_status(slot.fence)
		if status == .not_ready {
			continue
		}
		if status != .success {
			r.lost = true
		}
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &slot.cmd)
		slot.cmd = vulkan.CommandBuffer(0)
		slot.busy = false
	}
}

// Picks a slot whose submission finished. It only waits when the whole ring is still in flight.
fn (mut r Renderer) free_pending_slot() !int {
	for i, slot in r.pending_submits {
		if !slot.busy {
			return i
		}
	}
	r.device.wait_for_fence(r.pending_submits[0].fence, 'pending submit')!
	vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &r.pending_submits[0].cmd)
	r.pending_submits[0].cmd = vulkan.CommandBuffer(0)
	r.pending_submits[0].busy = false
	return 0
}

// Releases the ring. Only valid after a device wait.
fn (mut r Renderer) release_pending_submits() {
	for mut slot in r.pending_submits {
		if slot.cmd != vulkan.CommandBuffer(0) {
			vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &slot.cmd)
			slot.cmd = vulkan.CommandBuffer(0)
		}
		if slot.fence != vulkan.Fence(0) {
			r.device.destroy_fence(slot.fence)
			slot.fence = vulkan.Fence(0)
		}
		slot.busy = false
	}
	r.pending_submits = []
}

// Runs the particle compute shader, then makes its writes visible to vertex fetch. The submission is
// not waited on: the draw that reads the buffer is submitted later on the same queue.
pub fn (mut r Renderer) dispatch_particles(pipeline &ComputePipeline, buffer &ComputeBuffer,
	time f32) ! {
	if buffer.destroyed {
		return error('dispatch_particles: buffer was destroyed')
	}
	if !r.compute_buffer_current(buffer) {
		return error('dispatch_particles: buffer handle is stale')
	}
	if pipeline.handle == vulkan.Pipeline(0) {
		return error('dispatch_particles: pipeline was destroyed')
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (compute) failed')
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
		return error('vkBeginCommandBuffer (compute) failed')
	}
	vulkan.cmd_bind_pipeline(cmd, .compute, pipeline.handle)
	set := buffer.descriptor
	vulkan.cmd_bind_descriptor_sets(cmd, .compute, pipeline.layout, 0, 1, &set, 0, unsafe {
		nil
	})
	params := ParticlePush{
		time:  time
		count: buffer.count
	}
	vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_compute_bit, 0,
		u32(sizeof(ParticlePush)), unsafe { voidptr(&params) })
	groups := (buffer.count + 63) / 64
	vulkan.cmd_dispatch(cmd, groups, 1, 1)
	barrier := vulkan.BufferMemoryBarrier{
		s_type:                 .buffer_memory_barrier
		src_access_mask:        vulkan.access_shader_write_bit
		dst_access_mask:        vulkan.access_vertex_attribute_read_bit
		src_queue_family_index: vulkan.queue_family_ignored
		dst_queue_family_index: vulkan.queue_family_ignored
		buffer:                 buffer.buffer.handle
		offset:                 buffer.offset
		size:                   u64(buffer.count) * u64(sizeof(Instance))
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_compute_shader_bit,
		vulkan.pipeline_stage_vertex_input_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 1,
		&barrier, 0, unsafe { nil })
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (compute) failed')
	}
	// The draw that reads this buffer is submitted later on the same queue, so queue order makes the
	// dispatch finish first. The command buffer is recycled once its fence signals.
	r.submit_pending(cmd)!
	submitted = true
}

// Draws cached geometry with instances produced by compute. No instance data crosses the CPU.
pub fn (mut r Renderer) draw_mesh_instanced_gpu(handle &MeshHandle, view_projection Mat4,
	buffer &ComputeBuffer, count u32) ! {
	if !r.frame_active {
		return error('draw_mesh_instanced_gpu called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('draw_mesh_instanced_gpu: mesh handle was destroyed')
	}
	if !r.mesh_current(handle) {
		return error('draw_mesh_instanced_gpu: mesh handle is stale')
	}
	if buffer.destroyed {
		return error('draw_mesh_instanced_gpu: compute buffer was destroyed')
	}
	if !r.compute_buffer_current(buffer) {
		return error('draw_mesh_instanced_gpu: compute buffer handle is stale')
	}
	if count == 0 || count > buffer.count {
		return error('draw_mesh_instanced_gpu: count ${count} exceeds buffer ${buffer.count}')
	}
	r.gpu_instanced_draws << GpuInstancedDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		index_count:     handle.index_count
		instance_buffer: buffer.buffer.handle
		instance_offset: buffer.offset
		instance_count:  count
		view_projection: view_projection
	}
}

struct ParticlePush {
	time  f32
	count u32
}

struct GpuInstancedDraw {
	vertex_buffer   vulkan.Buffer
	index_buffer    vulkan.Buffer
	index_count     u32
	instance_buffer vulkan.Buffer
	instance_offset u64
	instance_count  u32
	view_projection Mat4
}
