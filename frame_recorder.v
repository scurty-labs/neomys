module neomys

import neomys.vulkan

// FrameRecorder records one frame slot's command stream: the frame's pass scope plus, for a target
// readback, a second submission into the same command buffer. Every frame slot owns one, so the pass
// markers and their query-pool reads stay with the slot they were recorded in. It owns:
//
// - the command-buffer lifetime (begin/finish);
// - the dynamic-rendering pass scope and viewport/scissor (begin_pass/end_pass);
// - the named GPU pass markers and the frame's own timestamps in the slot's query pool;
// - the attachment transitions and producer/consumer barriers recorded around a frame pass
//   (enter_attachments, leave_attachments, sampled_color_barrier, sampled_depth_barrier) and the
//   transfer copies that follow it (record_target_readback, record_capture);
// - the usage vocabulary and barrier recording the render graph shares (GraphUsage,
//   image_usage_barrier, buffer_usage_barrier, host_read_barrier).
//
// The command buffer, query pool and images belong to the frame slot, the renderer or a target; the
// recorder borrows them for the frame and records commands only. Shadow maps and atlases submit
// through their own command buffers, so they keep their direct recording.
struct FrameRecorder {
mut:
	cmd             vulkan.CommandBuffer
	pass_open       bool
	query_pool      vulkan.QueryPool
	query_used      bool
	marker_names    []string
	marker_count    int
	marker_open     bool
	classic         &ClassicRenderState = unsafe { nil }
	classic_enabled bool
}

// PassImages names the images a frame pass renders into and the layouts they are in when the pass
// starts. A zero image means the pass has no such attachment, and only the attachments that exist are
// transitioned. color_from and depth_from are .undefined (fresh contents) or
// .shader_read_only_optimal (already sampled by an earlier pass).
struct PassImages {
	color       vulkan.Image
	color_from  vulkan.ImageLayout
	multisample vulkan.Image
	depth       vulkan.Image
	depth_from  vulkan.ImageLayout
}

// GraphUsage is the access vocabulary the recorder and the render graph share. A frame pass or a
// graph pass names the access it makes on an image or a buffer range; only the recorder maps that to
// a layout, pipeline stage and access mask and records the barrier. The graph keeps the tracked
// layout and usage of its images, but no second copy of the barrier rules.
pub enum GraphUsage {
	unused
	transfer_read
	transfer_write
	shader_read
	shader_write
	vertex_read
	index_read
	indirect_read
	uniform_read
	color_attachment
	depth_attachment
}

// usage_access maps a graph usage to the Vulkan access mask a barrier needs.
fn usage_access(usage GraphUsage) u32 {
	return match usage {
		.transfer_read { vulkan.access_transfer_read_bit }
		.transfer_write { vulkan.access_transfer_write_bit }
		.shader_read { vulkan.access_shader_read_bit }
		.shader_write { vulkan.access_shader_write_bit }
		.vertex_read { vulkan.access_vertex_attribute_read_bit }
		.index_read { vulkan.access_index_read_bit }
		.indirect_read { vulkan.access_indirect_command_read_bit }
		.uniform_read { vulkan.access_uniform_read_bit }
		.color_attachment {
			vulkan.access_color_attachment_read_bit | vulkan.access_color_attachment_write_bit
		}
		.depth_attachment {
			vulkan.access_depth_stencil_attachment_read_bit | vulkan.access_depth_stencil_attachment_write_bit
		}
		.unused { u32(0) }
	}
}

// usage_stage maps a graph usage to the pipeline stage mask a barrier needs.
fn usage_stage(usage GraphUsage) u32 {
	return match usage {
		.transfer_read, .transfer_write { vulkan.pipeline_stage_transfer_bit }
		.shader_read, .shader_write {
			vulkan.pipeline_stage_vertex_shader_bit | vulkan.pipeline_stage_fragment_shader_bit |
				vulkan.pipeline_stage_compute_shader_bit
		}
		.vertex_read, .index_read { vulkan.pipeline_stage_vertex_input_bit }
		.indirect_read { vulkan.pipeline_stage_draw_indirect_bit }
		.uniform_read {
			vulkan.pipeline_stage_vertex_shader_bit | vulkan.pipeline_stage_fragment_shader_bit
		}
		.color_attachment, .depth_attachment {
			vulkan.pipeline_stage_color_attachment_output_bit | vulkan.pipeline_stage_early_fragment_tests_bit
		}
		.unused { u32(0) }
	}
}

// usage_layout maps a graph usage to the image layout it requires.
fn usage_layout(usage GraphUsage) GraphImageLayout {
	return match usage {
		.transfer_read { .transfer_src_optimal }
		.transfer_write { .transfer_dst_optimal }
		.shader_read { .shader_read_only_optimal }
		.shader_write { .general }
		.vertex_read, .index_read, .indirect_read, .uniform_read { .shader_read_only_optimal }
		.color_attachment { .color_attachment_optimal }
		.depth_attachment { .depth_stencil_attachment_optimal }
		.unused { .undefined }
	}
}

// vulkan_layout maps a graph image layout to the Vulkan layout used in an image barrier.
fn (layout GraphImageLayout) vulkan_layout() vulkan.ImageLayout {
	return match layout {
		.undefined { .undefined }
		.general { .general }
		.color_attachment_optimal { .color_attachment_optimal }
		.depth_stencil_attachment_optimal { .depth_stencil_attachment_optimal }
		.depth_stencil_read_only_optimal { .depth_stencil_read_only_optimal }
		.shader_read_only_optimal { .shader_read_only_optimal }
		.transfer_src_optimal { .transfer_src_optimal }
		.transfer_dst_optimal { .transfer_dst_optimal }
	}
}

// image_usage_barrier records the transition a graph image needs to reach `layout` for `usage`.
// `layout` must be defined; the graph's callers reject .undefined before they get here. GraphImage
// carries the lifetime token of the renderer resource that owns it, so a destroyed owner is rejected
// here, before the barrier reaches the command buffer. It returns whether a barrier was recorded,
// which is the graph's barrier count increment.
fn (mut rec FrameRecorder) image_usage_barrier(registry &ResourceRegistry, name string,
	image GraphImage, layout GraphImageLayout, usage GraphUsage) !bool {
	if !registry.valid(image.token(), image.resource_kind) {
		return error('graph image ${name} is owned by a resource that is no longer live')
	}
	if image.layout == layout && image.usage == usage {
		return false
	}
	barrier := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   usage_access(image.usage)
		dst_access_mask:   usage_access(usage)
		old_layout:        image.layout.vulkan_layout()
		new_layout:        layout.vulkan_layout()
		image:             image.image
		subresource_range: vulkan.ImageSubresourceRange{
			aspect_mask:      image.aspect_mask
			base_mip_level:   0
			level_count:      image.mip_levels
			base_array_layer: 0
			layer_count:      image.layers
		}
	}
	src_stage := if image.usage == .unused {
		vulkan.pipeline_stage_top_of_pipe_bit
	} else {
		usage_stage(image.usage)
	}
	vulkan.cmd_pipeline_barrier(rec.cmd, src_stage, usage_stage(usage),
		vulkan.DependencyFlags(0), 0, unsafe { nil }, 0, unsafe { nil }, 1, &barrier)
	return true
}

// host_read_barrier makes a range of transfer writes visible to a host read after the submission that
// recorded them; the graph's read_buffer uses it before mapping the staging buffer.
fn (mut rec FrameRecorder) host_read_barrier(buffer vulkan.Buffer, offset u64, size u64) {
	barrier := vulkan.BufferMemoryBarrier{
		s_type:                 .buffer_memory_barrier
		src_access_mask:        vulkan.access_transfer_write_bit
		dst_access_mask:        vulkan.access_host_read_bit
		src_queue_family_index: vulkan.queue_family_ignored
		dst_queue_family_index: vulkan.queue_family_ignored
		buffer:                 buffer
		offset:                 offset
		size:                   size
	}
	vulkan.cmd_pipeline_barrier(rec.cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_host_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 1,
		&barrier, 0, unsafe { nil })
}

// buffer_usage_barrier orders two accesses on a buffer range recorded through this recorder, using
// the same usage vocabulary as the graph's image transitions.
fn (mut rec FrameRecorder) buffer_usage_barrier(buffer vulkan.Buffer, from GraphUsage,
	to GraphUsage, offset u64, size u64) {
	barrier := vulkan.BufferMemoryBarrier{
		s_type:                 .buffer_memory_barrier
		src_access_mask:        usage_access(from)
		dst_access_mask:        usage_access(to)
		src_queue_family_index: vulkan.queue_family_ignored
		dst_queue_family_index: vulkan.queue_family_ignored
		buffer:                 buffer
		offset:                 offset
		size:                   size
	}
	vulkan.cmd_pipeline_barrier(rec.cmd, usage_stage(from), usage_stage(to),
		vulkan.DependencyFlags(0), 0, unsafe { nil }, 1, &barrier, 0, unsafe { nil })
}

// begin resets `cmd` and starts recording with the one-time-submit flag the frame paths use, then
// starts the slot's timestamp scope: the frame-begin timestamp is slot 0 and the named pass pairs
// follow. `what` names the recording in a failure, so a diagnostic still says which path failed.
fn (mut rec FrameRecorder) begin(cmd vulkan.CommandBuffer, query_pool vulkan.QueryPool,
	what string) ! {
	rec.begin_commands(cmd, what)!
	rec.marker_open = false
	rec.query_pool = query_pool
	rec.query_used = false
	rec.marker_names.clear()
	rec.marker_count = 0
	if query_pool != vulkan.QueryPool(0) {
		vulkan.cmd_reset_query_pool(cmd, query_pool, 0, u32(frame_query_count))
		vulkan.cmd_write_timestamp(cmd, vulkan.pipeline_stage_top_of_pipe_bit, query_pool, 0)
		rec.query_used = true
	}
}

// begin_commands resets `cmd` and starts recording without touching the slot's frame or pass markers.
// A target readback records a second submission into the same command buffer and must not reset the
// timestamps the frame just wrote.
fn (mut rec FrameRecorder) begin_commands(cmd vulkan.CommandBuffer, what string) ! {
	rec.cmd = cmd
	rec.pass_open = false
	if vulkan.reset_command_buffer(cmd, 0) != .success {
		return error('vkResetCommandBuffer${label_suffix(what)} failed')
	}
	info := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &info) != .success {
		return error('vkBeginCommandBuffer${label_suffix(what)} failed')
	}
}

// frame_end_timestamp writes the frame-end timestamp (slot 1). It stays separate from finish because
// the window path records its capture copy afterwards and a target readback is a second submission;
// both must remain outside the measured frame.
fn (rec &FrameRecorder) frame_end_timestamp() {
	if rec.query_pool != vulkan.QueryPool(0) {
		vulkan.cmd_write_timestamp(rec.cmd, vulkan.pipeline_stage_bottom_of_pipe_bit,
			rec.query_pool, 1)
	}
}

// marker_begin starts a named GPU phase at a render-pass boundary. Passes beyond the per-frame
// capacity are skipped, and a marker that is already open is left alone.
fn (mut rec FrameRecorder) marker_begin(name string) {
	if rec.marker_open {
		return
	}
	if rec.query_pool == vulkan.QueryPool(0) || rec.marker_count >= gpu_pass_capacity {
		return
	}
	vulkan.cmd_write_timestamp(rec.cmd, vulkan.pipeline_stage_top_of_pipe_bit, rec.query_pool,
		u32(2 + rec.marker_count * 2))
	rec.marker_names << name
	rec.marker_open = true
}

// marker_end closes the current named GPU pass and writes its ending timestamp when timestamp queries
// are available.
fn (mut rec FrameRecorder) marker_end() {
	if !rec.marker_open {
		return
	}
	rec.marker_open = false
	if rec.query_pool == vulkan.QueryPool(0) {
		return
	}
	vulkan.cmd_write_timestamp(rec.cmd, vulkan.pipeline_stage_bottom_of_pipe_bit,
		rec.query_pool, u32(3 + rec.marker_count * 2))
	rec.marker_count++
}

// pass_timings reads the named pass pairs recorded into this slot. The values are valid once the slot's
// fence has signalled; a device without timestamp support leaves the result empty.
fn (rec &FrameRecorder) pass_timings(device &GpuDevice) []PassTiming {
	mut timings := []PassTiming{}
	if rec.query_pool == vulkan.QueryPool(0) || rec.marker_count == 0 {
		return timings
	}
	for i in 0 .. rec.marker_count {
		mut stamps := [u64(0), 0]!
		if vulkan.get_query_pool_results(device.handle, rec.query_pool, u32(2 + i * 2), 2,
			u32(sizeof(u64) * 2), unsafe { voidptr(&stamps[0]) }, u64(sizeof(u64)),
			vulkan.query_result_64_bit) == .success && stamps[1] >= stamps[0] {
			name := if i < rec.marker_names.len { rec.marker_names[i] } else { 'pass_${i}' }
			timings << PassTiming{
				name:   name
				gpu_ms: f32(stamps[1] - stamps[0]) * device.timestamp_period / 1_000_000.0
			}
		}
	}
	return timings
}

// begin_pass opens dynamic rendering over `attachments` and sets the viewport and scissor to its
// render area, which is what every frame pass does before recording draws. On Vulkan 1.1 devices
// without dynamic rendering it opens the cached classic render pass instead.
fn (mut rec FrameRecorder) begin_pass(attachments DynamicAttachments) ! {
	if rec.classic_enabled && rec.classic != unsafe { nil } {
		mut classic := unsafe { rec.classic }
		classic.begin_classic_pass(rec.cmd, attachments)!
	} else {
		cmd_begin_dynamic_rendering(rec.cmd, attachments)
	}
	viewport := vulkan.Viewport{
		x:         0
		y:         0
		width:     f32(attachments.area.extent.width)
		height:    f32(attachments.area.extent.height)
		min_depth: 0.0
		max_depth: 1.0
	}
	scissor := attachments.area
	vulkan.cmd_set_viewport(rec.cmd, 0, 1, &viewport)
	vulkan.cmd_set_scissor(rec.cmd, 0, 1, &scissor)
	rec.pass_open = true
}

// enter_attachments transitions a pass's attachments from their previous layouts into the layouts
// dynamic rendering expects. Call it after marker_begin and before begin_pass.
fn (mut rec FrameRecorder) enter_attachments(images PassImages) {
	transition_for_color_attachment(rec.cmd, images.color,
		images.color_from == .shader_read_only_optimal)
	if images.multisample != vulkan.Image(0) {
		transition_image_layout(rec.cmd, images.multisample, vulkan.image_aspect_color_bit,
			.undefined, .color_attachment_optimal, vulkan.pipeline_stage_top_of_pipe_bit,
			vulkan.pipeline_stage_color_attachment_output_bit, 0,
			vulkan.access_color_attachment_write_bit)
	}
	if images.depth != vulkan.Image(0) {
		if images.depth_from == .shader_read_only_optimal {
			transition_image_layout(rec.cmd, images.depth, vulkan.image_aspect_depth_bit,
				.shader_read_only_optimal, .depth_stencil_attachment_optimal,
				vulkan.pipeline_stage_fragment_shader_bit,
				vulkan.pipeline_stage_early_fragment_tests_bit | vulkan.pipeline_stage_late_fragment_tests_bit,
				vulkan.access_shader_read_bit, vulkan.access_depth_stencil_attachment_write_bit)
		} else {
			transition_image_layout(rec.cmd, images.depth, vulkan.image_aspect_depth_bit,
				.undefined, .depth_stencil_attachment_optimal,
				vulkan.pipeline_stage_top_of_pipe_bit,
				vulkan.pipeline_stage_early_fragment_tests_bit | vulkan.pipeline_stage_late_fragment_tests_bit,
				0, vulkan.access_depth_stencil_attachment_write_bit)
		}
	}
}

// leave_attachments moves a pass's attachments out of their attachment layouts. color_to is the
// layout the next pass or present needs; a zero depth image or an .undefined depth_to skips the depth
// transition, which is how the colour-only overlay and post passes leave their target alone.
fn (mut rec FrameRecorder) leave_attachments(images PassImages, color_to vulkan.ImageLayout,
	depth_to vulkan.ImageLayout) {
	transition_from_color_attachment(rec.cmd, images.color, color_to)
	if images.depth != vulkan.Image(0) && depth_to != .undefined {
		transition_image_layout(rec.cmd, images.depth, vulkan.image_aspect_depth_bit,
			.depth_stencil_attachment_optimal, depth_to,
			vulkan.pipeline_stage_early_fragment_tests_bit | vulkan.pipeline_stage_late_fragment_tests_bit,
			vulkan.pipeline_stage_fragment_shader_bit | vulkan.pipeline_stage_compute_shader_bit,
			vulkan.access_depth_stencil_attachment_write_bit, vulkan.access_shader_read_bit)
	}
}

// end_pass closes the rendering scope opened by begin_pass. It is a no-op when no pass is open, so
// an early-return path can call it safely.
fn (mut rec FrameRecorder) end_pass() {
	if !rec.pass_open {
		return
	}
	if rec.classic_enabled {
		vulkan.cmd_end_render_pass(rec.cmd)
	} else {
		cmd_end_dynamic_rendering(rec.cmd)
	}
	rec.pass_open = false
}

// color_attachment_barrier orders the colour writes of one pass before a later pass loads the same
// colour image as an attachment. It keeps the colour-attachment layout; only the access changes.
fn (mut rec FrameRecorder) color_attachment_barrier(image vulkan.Image) {
	barrier := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   vulkan.access_color_attachment_write_bit
		dst_access_mask:   vulkan.access_color_attachment_read_bit |
			vulkan.access_color_attachment_write_bit
		old_layout:        .color_attachment_optimal
		new_layout:        .color_attachment_optimal
		image:             image
		subresource_range: image_subresource_range(vulkan.image_aspect_color_bit)
	}
	vulkan.cmd_pipeline_barrier(rec.cmd, vulkan.pipeline_stage_color_attachment_output_bit,
		vulkan.pipeline_stage_color_attachment_output_bit, vulkan.DependencyFlags(0), 0,
		unsafe { nil }, 0, unsafe { nil }, 1, &barrier)
}

// sampled_color_barrier makes colour-attachment writes visible to a following fragment-shader read.
// The PBR overlay samples the scene image that the previous pass wrote and left in shader-read layout.
fn (mut rec FrameRecorder) sampled_color_barrier(image vulkan.Image) {
	rec.sampled_barrier(image, vulkan.image_aspect_color_bit,
		vulkan.pipeline_stage_color_attachment_output_bit, vulkan.access_color_attachment_write_bit)
}

// color_to_sampled moves a colour image from its previous use (or first use) to shader-read. The
// masked PBR depth prepass samples the AO image through the scene set before the AO pass rewrites it;
// the transition discards the old contents, which the AO pass replaces.
fn (mut rec FrameRecorder) color_to_sampled(image vulkan.Image) {
	transition_image_layout(rec.cmd, image, vulkan.image_aspect_color_bit, .undefined,
		.shader_read_only_optimal, vulkan.pipeline_stage_top_of_pipe_bit,
		vulkan.pipeline_stage_fragment_shader_bit, 0, vulkan.access_shader_read_bit)
}

// depth_to_attachment moves a depth image from its previous use (or first use) to the depth-only
// attachment layout used by the PBR depth prepass. The prepass clears the image, so discarding the
// old contents from UNDEFINED is safe.
fn (mut rec FrameRecorder) depth_to_attachment(image vulkan.Image) {
	transition_image_layout(rec.cmd, image, vulkan.image_aspect_depth_bit, .undefined,
		.depth_stencil_attachment_optimal, vulkan.pipeline_stage_top_of_pipe_bit,
		vulkan.pipeline_stage_early_fragment_tests_bit | vulkan.pipeline_stage_late_fragment_tests_bit,
		0, vulkan.access_depth_stencil_attachment_write_bit)
}

// depth_to_sampled moves a depth image from an attachment to shader-read, so the AO pass can sample
// the current frame's prepass depth.
fn (mut rec FrameRecorder) depth_to_sampled(image vulkan.Image, from vulkan.ImageLayout) {
	transition_image_layout(rec.cmd, image, vulkan.image_aspect_depth_bit, from,
		.shader_read_only_optimal,
		vulkan.pipeline_stage_early_fragment_tests_bit | vulkan.pipeline_stage_late_fragment_tests_bit,
		vulkan.pipeline_stage_fragment_shader_bit, vulkan.access_depth_stencil_attachment_write_bit,
		vulkan.access_shader_read_bit)
}

// sampled_depth_barrier is the depth counterpart: the window SSAO pass samples the depth image the
// scene pass wrote after that image has been moved to shader-read layout.
fn (mut rec FrameRecorder) sampled_depth_barrier(image vulkan.Image) {
	rec.sampled_barrier(image, vulkan.image_aspect_depth_bit,
		vulkan.pipeline_stage_late_fragment_tests_bit,
		vulkan.access_depth_stencil_attachment_write_bit)
}

// sampled_barrier orders attachment writes before a shader read of the same image without changing
// its layout.
fn (mut rec FrameRecorder) sampled_barrier(image vulkan.Image, aspect vulkan.ImageAspectFlags,
	src_stage vulkan.PipelineStageFlags, src_access vulkan.AccessFlags) {
	barrier := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   src_access
		dst_access_mask:   vulkan.access_shader_read_bit
		old_layout:        .shader_read_only_optimal
		new_layout:        .shader_read_only_optimal
		image:             image
		subresource_range: image_subresource_range(aspect)
	}
	vulkan.cmd_pipeline_barrier(rec.cmd, src_stage, vulkan.pipeline_stage_fragment_shader_bit,
		vulkan.DependencyFlags(0), 0, unsafe { nil }, 0, unsafe { nil }, 1, &barrier)
}

// image_subresource_range builds the single-mip, single-layer range used by recorder image barriers.
fn image_subresource_range(aspect vulkan.ImageAspectFlags) vulkan.ImageSubresourceRange {
	return vulkan.ImageSubresourceRange{
		aspect_mask: aspect
		level_count: 1
		layer_count: 1
	}
}

// record_target_readback copies a target's colour image into its readback buffer and returns it to a
// sampleable layout.
fn (rec &FrameRecorder) record_target_readback(target &RenderTarget) {
	rec.record_image_copy(target.image, target.readback.handle, target.width, target.height,
		.shader_read_only_optimal, .shader_read_only_optimal,
		vulkan.pipeline_stage_color_attachment_output_bit, vulkan.access_color_attachment_write_bit)
}

// record_capture copies the presented swapchain image into the renderer's capture buffer and returns
// it to present layout.
fn (rec &FrameRecorder) record_capture(image vulkan.Image, buffer vulkan.Buffer, width u32,
	height u32) {
	rec.record_image_copy(image, buffer, width, height, .present_src_khr, .present_src_khr,
		vulkan.pipeline_stage_bottom_of_pipe_bit, 0)
}

// record_image_copy transitions a colour image from `from_layout` to transfer source, copies it into
// `buffer`, then transitions it to `to_layout` with the given destination scope.
fn (rec &FrameRecorder) record_image_copy(image vulkan.Image, buffer vulkan.Buffer, width u32,
	height u32, from_layout vulkan.ImageLayout, to_layout vulkan.ImageLayout,
	restore_stage vulkan.PipelineStageFlags, restore_access vulkan.AccessFlags) {
	to_transfer := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   vulkan.access_color_attachment_write_bit
		dst_access_mask:   vulkan.access_transfer_read_bit
		old_layout:        from_layout
		new_layout:        .transfer_src_optimal
		image:             image
		subresource_range: image_subresource_range(vulkan.image_aspect_color_bit)
	}
	vulkan.cmd_pipeline_barrier(rec.cmd, vulkan.pipeline_stage_color_attachment_output_bit,
		vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
		unsafe { nil }, 1, &to_transfer)
	region := vulkan.BufferImageCopy{
		image_subresource: vulkan.ImageSubresourceLayers{
			aspect_mask: vulkan.image_aspect_color_bit
			layer_count: 1
		}
		image_extent:      vulkan.Extent3D{
			width:  width
			height: height
			depth:  1
		}
	}
	vulkan.cmd_copy_image_to_buffer(rec.cmd, image, .transfer_src_optimal, buffer, 1, &region)
	restore := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   vulkan.access_transfer_read_bit
		dst_access_mask:   restore_access
		old_layout:        .transfer_src_optimal
		new_layout:        to_layout
		image:             image
		subresource_range: image_subresource_range(vulkan.image_aspect_color_bit)
	}
	vulkan.cmd_pipeline_barrier(rec.cmd, vulkan.pipeline_stage_transfer_bit, restore_stage,
		vulkan.DependencyFlags(0), 0, unsafe { nil }, 0, unsafe { nil }, 1, &restore)
}

// finish closes any open pass and ends the command buffer. Closing the pass here keeps a missed
// end_pass from leaking a rendering scope into the next frame's command buffer.
fn (mut rec FrameRecorder) finish(what string) ! {
	rec.end_pass()
	if vulkan.end_command_buffer(rec.cmd) != .success {
		return error('vkEndCommandBuffer${label_suffix(what)} failed')
	}
}
