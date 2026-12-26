module neomys

import neomys.vulkan

// Generic compute: your own SPIR-V, your own buffers, your own push constants. The built-in particle
// and culling shaders use the same machinery internally, so there is one dispatch path to learn.
//
//   pipeline := renderer.create_compute_pipeline_from_spv(words, ComputePipelineOptions{
//       push_constant_size: u32(sizeof(MyPush))
//       bindings: [.storage, .readonly]
//   })!
//   job := renderer.create_compute_job(pipeline, [
//       ComputeBinding{ buffer: output },
//       ComputeBinding{ buffer: input },
//   ])!
//   renderer.dispatch_compute(job, push_bytes, [groups, 1, 1])!
//
// Create the job once and dispatch it every frame; only buffer contents change.

// How a shader sees a bound buffer. Storage buffers can be written, read-only and uniform buffers
// cannot; the shader's layout(set = 0, binding = N) must agree with the order passed to the pipeline.
pub enum ComputeBindingKind {
	storage
	readonly
	uniform
}

// The pipeline layout. push_constant_size 0 means the shader takes no push constants; bindings are
// descriptor set 0 in order, starting at binding 0.
pub struct ComputePipelineOptions {
pub mut:
	push_constant_size u32
	bindings           []ComputeBindingKind = [.storage]
}

// One buffer visible to a compute shader. size 0 binds the rest of the buffer from offset, which is
// what most passes want. A binding is a handle, not a copy, so contents can change every frame.
pub struct ComputeBinding {
pub:
	kind   ComputeBindingKind = .storage
	buffer &Buffer
	offset u64
	size   u64
}

// A pipeline plus the buffers it binds. Cheap to dispatch; holds one descriptor set for its lifetime.
pub struct ComputeJob {
pub:
	pipeline ComputePipeline
mut:
	buffers             []ComputeBinding
	descriptor          vulkan.DescriptorSet
	pool                vulkan.DescriptorPool
	resource_id         u64
	resource_generation u64
	destroyed           bool
}

// Returns the compute job's resource token for stale-handle checks.
fn (j &ComputeJob) token() ResourceToken {
	return ResourceToken{
		id:         j.resource_id
		generation: j.resource_generation
	}
}

// Reports whether the job still has a live registry entry. Dispatch uses it to reject destroyed or
// stale jobs.
fn (r &Renderer) compute_job_current(job &ComputeJob) bool {
	return r.resources.valid(job.token(), .compute_job)
}

// Maps a public binding kind to its Vulkan descriptor type. Uniform buffers use uniform_buffer; all
// other kinds use storage_buffer.
fn compute_descriptor_type(kind ComputeBindingKind) vulkan.DescriptorType {
	return match kind {
		.uniform { vulkan.DescriptorType.uniform_buffer }
		else { vulkan.DescriptorType.storage_buffer }
	}
}

// compute_job_pool_sizes sizes a compute job's one-set descriptor pool from its binding kinds.
fn compute_job_pool_sizes(kinds []ComputeBindingKind) []vulkan.DescriptorPoolSize {
	mut storage_count := u32(0)
	mut uniform_count := u32(0)
	for kind in kinds {
		if kind == .uniform {
			uniform_count++
		} else {
			storage_count++
		}
	}
	mut sizes := []vulkan.DescriptorPoolSize{cap: 2}
	if storage_count > 0 {
		sizes << vulkan.DescriptorPoolSize{
			type_:            .storage_buffer
			descriptor_count: storage_count
		}
	}
	if uniform_count > 0 {
		sizes << vulkan.DescriptorPoolSize{
			type_:            .uniform_buffer
			descriptor_count: uniform_count
		}
	}
	return sizes
}

// Builds a descriptor set layout that matches the binding list, so the pipeline layout and the job only
// have to agree on order and kind.
fn create_compute_job_layout(device &GpuDevice, kinds []ComputeBindingKind) !vulkan.DescriptorSetLayout {
	if kinds.len == 0 {
		return error('a compute pipeline needs at least one binding')
	}
	mut bindings := []vulkan.DescriptorSetLayoutBinding{cap: kinds.len}
	for i, kind in kinds {
		bindings << vulkan.DescriptorSetLayoutBinding{
			binding:          u32(i)
			descriptor_type:  compute_descriptor_type(kind)
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_compute_bit
		}
	}
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: u32(bindings.len)
		p_bindings:    unsafe { &bindings[0] }
	}
	return device.create_descriptor_set_layout(ci, 'compute job')
}

// Compiles user SPIR-V into a compute pipeline. words is the .spv file read as 32-bit words, the same
// form the built-in shaders use. Destroy it with destroy_compute_pipeline.
pub fn (mut r Renderer) create_compute_pipeline_from_spv(words []u32,
	options ComputePipelineOptions) !ComputePipeline {
	if r.destroyed {
		return error('create_compute_pipeline_from_spv called after destroy')
	}
	if words.len == 0 {
		return error('create_compute_pipeline_from_spv needs SPIR-V words')
	}
	if options.bindings.len == 0 {
		return error('create_compute_pipeline_from_spv needs at least one binding')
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
	set_layout := create_compute_job_layout(r.device, options.bindings)!
	mut ok := false
	defer {
		if !ok {
			vulkan.destroy_descriptor_set_layout(r.device.handle, set_layout, unsafe { nil })
		}
	}
	mut push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_compute_bit
		offset:      0
		size:        options.push_constant_size
	}
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          1
		p_set_layouts:             &set_layout
		push_constant_range_count: if options.push_constant_size > 0 { u32(1) } else { u32(0) }
		p_push_constant_ranges:    if options.push_constant_size > 0 {
			unsafe { &push_range }
		} else {
			unsafe { nil }
		}
	}
	ci := vulkan.ComputePipelineCreateInfo{
		s_type: .compute_pipeline_create_info
		stage:  stage
	}
	pipeline := r.device.create_compute_pipeline(layout_ci, ci, 'compute job')!
	ok = true
	return ComputePipeline{
		push_constant_size: options.push_constant_size
		bindings:           options.bindings
		handle:             pipeline.handle
		layout:             pipeline.layout
		set_layout:         set_layout
		owns_set_layout:    true
	}
}

// Binds buffers to a pipeline once. Buffers keep their identity: write new contents with
// update_storage_buffer and dispatch the same job again.
pub fn (mut r Renderer) create_compute_job(pipeline &ComputePipeline,
	bindings []ComputeBinding) !ComputeJob {
	if r.destroyed {
		return error('create_compute_job called after destroy')
	}
	if pipeline.handle == vulkan.Pipeline(0) {
		return error('create_compute_job: pipeline was destroyed')
	}
	if bindings.len != pipeline.bindings.len {
		return error('create_compute_job needs ${pipeline.bindings.len} bindings, got ${bindings.len}')
	}
	mut resolved := []ComputeBinding{cap: bindings.len}
	for i, binding in bindings {
		if binding.buffer == unsafe { nil } || binding.buffer.handle == vulkan.Buffer(0) {
			return error('create_compute_job: binding ${i} has no buffer')
		}
		if binding.kind != pipeline.bindings[i] {
			return error('create_compute_job: binding ${i} is ${binding.kind}, pipeline expects ${pipeline.bindings[i]}')
		}
		size := if binding.size == 0 { binding.buffer.size - binding.offset } else { binding.size }
		if binding.offset >= binding.buffer.size || binding.offset + size > binding.buffer.size {
			return error('create_compute_job: binding ${i} is outside its buffer')
		}
		resolved << ComputeBinding{
			kind:   binding.kind
			buffer: binding.buffer
			offset: binding.offset
			size:   size
		}
	}
	owned := r.device.create_owned_descriptor_set(compute_job_pool_sizes(pipeline.bindings),
		pipeline.set_layout, 'compute job')!
	mut job := ComputeJob{
		pipeline:   pipeline
		buffers:    resolved
		pool:       owned.pool
		descriptor: owned.set
	}
	mut writes := []vulkan.WriteDescriptorSet{cap: resolved.len}
	for i, binding in resolved {
		info := vulkan.DescriptorBufferInfo{
			buffer: binding.buffer.handle
			offset: binding.offset
			range:  binding.size
		}
		writes << vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          job.descriptor
			dst_binding:      u32(i)
			descriptor_count: 1
			descriptor_type:  compute_descriptor_type(binding.kind)
			p_buffer_info:    &info
		}
	}
	vulkan.update_descriptor_sets(r.device.handle, u32(writes.len), unsafe { &writes[0] }, 0,
		unsafe { nil })
	token := r.resources.register(.compute_job)
	job.resource_id = token.id
	job.resource_generation = token.generation
	return job
}

// Records and submits one dispatch without waiting. Push constants must be exactly the pipeline's
// push_constant_size bytes (or empty when it takes none). A barrier is recorded after the dispatch so
// the next dispatch or draw on the same queue sees the writes without the caller managing barriers.
pub fn (mut r Renderer) dispatch_compute(job &ComputeJob, push_constants []u8, groups [3]u32) ! {
	r.check_owner_thread()
	if r.lost {
		return error('dispatch_compute called after device loss')
	}
	if job.destroyed {
		return error('dispatch_compute: job was destroyed')
	}
	if !r.compute_job_current(job) {
		return error('dispatch_compute: job handle is stale')
	}
	if job.pipeline.handle == vulkan.Pipeline(0) {
		return error('dispatch_compute: pipeline was destroyed before the job')
	}
	if job.pipeline.push_constant_size != u32(push_constants.len) {
		return error('dispatch_compute needs ${job.pipeline.push_constant_size} push-constant bytes, got ${push_constants.len}')
	}
	if groups[0] == 0 || groups[1] == 0 || groups[2] == 0 {
		return error('dispatch_compute needs at least one workgroup per axis')
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (compute job) failed')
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
		return error('vkBeginCommandBuffer (compute job) failed')
	}
	vulkan.cmd_bind_pipeline(cmd, .compute, job.pipeline.handle)
	set := job.descriptor
	vulkan.cmd_bind_descriptor_sets(cmd, .compute, job.pipeline.layout, 0, 1, &set, 0, unsafe {
		nil
	})
	if push_constants.len > 0 {
		vulkan.cmd_push_constants(cmd, job.pipeline.layout, vulkan.shader_stage_compute_bit, 0,
			u32(push_constants.len), unsafe { push_constants.data })
	}
	vulkan.cmd_dispatch(cmd, groups[0], groups[1], groups[2])
	mut barriers := []vulkan.BufferMemoryBarrier{cap: job.buffers.len}
	for binding in job.buffers {
		barriers << vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_shader_write_bit
			dst_access_mask:        vulkan.access_shader_read_bit |
				vulkan.access_shader_write_bit | vulkan.access_vertex_attribute_read_bit |
				vulkan.access_indirect_command_read_bit | vulkan.access_transfer_read_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 binding.buffer.handle
			offset:                 binding.offset
			size:                   binding.size
		}
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_compute_shader_bit,
		vulkan.pipeline_stage_compute_shader_bit | vulkan.pipeline_stage_vertex_input_bit |
			vulkan.pipeline_stage_draw_indirect_bit | vulkan.pipeline_stage_transfer_bit,
		vulkan.DependencyFlags(0), 0, unsafe { nil }, u32(barriers.len), unsafe { &barriers[0] },
		0, unsafe { nil })
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (compute job) failed')
	}
	r.submit_pending(cmd)!
	submitted = true
}

// Frees a compute job's descriptor pool and set. The buffers stay alive and stay yours.
pub fn (mut r Renderer) destroy_compute_job(mut job ComputeJob) ! {
	if job.destroyed {
		return error('destroy_compute_job: job was destroyed')
	}
	if r.destroyed {
		return
	}
	if !r.compute_job_current(job) {
		return error('destroy_compute_job: job handle is stale')
	}
	r.device.wait_idle()!
	if job.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(r.device.handle, job.pool, unsafe { nil })
		job.pool = vulkan.DescriptorPool(0)
		job.descriptor = vulkan.DescriptorSet(0)
	}
	r.resources.release(job.token(), .compute_job)
	job.destroyed = true
}

// Allocates a device-local buffer for compute to read and write. Fill it with update_storage_buffer
// and read results with read_buffer.
pub fn (mut r Renderer) create_storage_buffer(size u64) !Buffer {
	if r.destroyed {
		return error('create_storage_buffer called after destroy')
	}
	if size == 0 {
		return error('create_storage_buffer needs a size')
	}
	return r.create_device_buffer(size, vulkan.buffer_usage_storage_buffer_bit |
		vulkan.buffer_usage_transfer_dst_bit | vulkan.buffer_usage_transfer_src_bit)
}

// Allocates a device-local uniform buffer. Fill it with update_storage_buffer; the descriptor type is
// chosen by the pipeline's binding list, not by the buffer.
pub fn (mut r Renderer) create_uniform_buffer(size u64) !Buffer {
	if r.destroyed {
		return error('create_uniform_buffer called after destroy')
	}
	if size == 0 {
		return error('create_uniform_buffer needs a size')
	}
	return r.create_device_buffer(size, vulkan.buffer_usage_uniform_buffer_bit |
		vulkan.buffer_usage_transfer_dst_bit | vulkan.buffer_usage_transfer_src_bit)
}

// Uploads bytes from the start of a buffer. Blocking: it stages, copies and waits, so use it for
// per-frame parameters rather than inside a draw loop.
pub fn (mut r Renderer) update_storage_buffer(buffer &Buffer, bytes []u8) ! {
	if r.destroyed {
		return error('update_storage_buffer called after destroy')
	}
	if buffer.handle == vulkan.Buffer(0) {
		return error('update_storage_buffer: buffer is not initialized')
	}
	if bytes.len == 0 {
		return error('update_storage_buffer needs at least one byte')
	}
	if u64(bytes.len) > buffer.size {
		return error('update_storage_buffer got ${bytes.len} bytes for a ${buffer.size}-byte buffer')
	}
	upload_buffer(r.device, r.command_pool, mut r.staging, buffer, bytes.data, u64(bytes.len))!
}

// Fills a whole buffer with one byte value. Shaders that append visible instances or compact work use
// an atomic counter, so clear that counter before each dispatch. Blocking: it submits and waits.
pub fn (mut r Renderer) clear_buffer(buffer &Buffer, value u8) ! {
	if r.destroyed {
		return error('clear_buffer called after destroy')
	}
	if buffer.handle == vulkan.Buffer(0) {
		return error('clear_buffer: buffer is not initialized')
	}
	if buffer.size == 0 {
		return error('clear_buffer: buffer is empty')
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (clear buffer) failed')
	}
	defer {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (clear buffer) failed')
	}
	vulkan.cmd_fill_buffer(cmd, buffer.handle, 0, buffer.size, value)
	barrier := vulkan.BufferMemoryBarrier{
		s_type:                 .buffer_memory_barrier
		src_access_mask:        vulkan.access_transfer_write_bit
		dst_access_mask:        vulkan.access_shader_read_bit | vulkan.access_shader_write_bit |
			vulkan.access_indirect_command_read_bit | vulkan.access_transfer_read_bit
		src_queue_family_index: vulkan.queue_family_ignored
		dst_queue_family_index: vulkan.queue_family_ignored
		buffer:                 buffer.handle
		offset:                 0
		size:                   buffer.size
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_compute_shader_bit | vulkan.pipeline_stage_draw_indirect_bit |
			vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
		1, &barrier, 0, unsafe { nil })
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (clear buffer) failed')
	}
	r.device.submit_and_wait(cmd, 'clear buffer')!
}

// Frees a buffer created with create_storage_buffer/create_uniform_buffer. Waits for the GPU first, so
// destroy it outside a frame.
pub fn (mut r Renderer) destroy_buffer(mut buffer Buffer) ! {
	if buffer.handle == vulkan.Buffer(0) {
		return error('destroy_buffer: buffer is not initialized')
	}
	r.device.wait_idle()!
	buffer.destroy(r.device)
	buffer.handle = vulkan.Buffer(0)
}
