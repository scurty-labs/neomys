module neomys

import neomys.vulkan

// DynamicAttachments describes one colour attachment, an optional MSAA resolve target and an optional
// depth attachment. The layouts are the layouts used during dynamic rendering; callers transition
// images into and out of them around the rendering scope.
struct DynamicAttachments {
	color_view     vulkan.ImageView
	color_layout   vulkan.ImageLayout
	resolve_view   vulkan.ImageView
	depth_view     vulkan.ImageView
	depth_layout   vulkan.ImageLayout
	color_format   vulkan.Format
	resolve_format vulkan.Format
	depth_format   vulkan.Format
	color_samples  u32
	depth_samples  u32
	area           vulkan.Rect2D
	clear_color    [4]f32
	clear_depth    f32
	load_color     bool
	// load_depth preserves the depth attachment instead of clearing it. The masked PBR depth
	// prepass uses it to keep the opaque prepass depth it draws over.
	load_depth  bool
	has_resolve bool
	has_depth   bool
}

// Records an image-layout barrier for one mip and array layer. It skips the barrier when the layout
// and access masks already match.
fn transition_image_layout(cmd vulkan.CommandBuffer, image vulkan.Image,
	aspect vulkan.ImageAspectFlags, old_layout vulkan.ImageLayout, new_layout vulkan.ImageLayout,
	src_stage vulkan.PipelineStageFlags, dst_stage vulkan.PipelineStageFlags,
	src_access vulkan.AccessFlags, dst_access vulkan.AccessFlags) {
	if old_layout == new_layout && src_access == dst_access {
		return
	}
	range := vulkan.ImageSubresourceRange{
		aspect_mask:      aspect
		level_count:      1
		layer_count:      1
		base_mip_level:   0
		base_array_layer: 0
	}
	barrier := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   src_access
		dst_access_mask:   dst_access
		old_layout:        old_layout
		new_layout:        new_layout
		image:             image
		subresource_range: range
	}
	vulkan.cmd_pipeline_barrier(cmd, src_stage, dst_stage, vulkan.DependencyFlags(0), 0,
		unsafe { nil }, 0, unsafe { nil }, 1, &barrier)
}

// Starts a dynamic-rendering scope with the colour, optional resolve and optional depth attachments.
// Clear/load state and the render area come from DynamicAttachments.
fn cmd_begin_dynamic_rendering(cmd vulkan.CommandBuffer, attachments DynamicAttachments) {
	mut color := vulkan.RenderingAttachmentInfo{
		s_type:       .rendering_attachment_info
		image_view:   attachments.color_view
		image_layout: attachments.color_layout
		load_op:      if attachments.load_color {
			vulkan.AttachmentLoadOp.load
		} else {
			vulkan.AttachmentLoadOp.clear
		}
		store_op:     .store
	}
	if attachments.has_resolve {
		color.resolve_mode = vulkan.resolve_mode_average_bit
		color.resolve_image_view = attachments.resolve_view
		color.resolve_image_layout = attachments.color_layout
	}
	if !attachments.load_color {
		color.clear_value = vulkan.ClearValue{
			color: vulkan.ClearColorValue{
				float32: attachments.clear_color
			}
		}
	}
	mut depth := vulkan.RenderingAttachmentInfo{
		s_type:       .rendering_attachment_info
		image_view:   attachments.depth_view
		image_layout: attachments.depth_layout
		load_op:      if attachments.load_depth {
			vulkan.AttachmentLoadOp.load
		} else {
			vulkan.AttachmentLoadOp.clear
		}
		store_op:     .store
		clear_value:  vulkan.ClearValue{
			depth_stencil: vulkan.ClearDepthStencilValue{
				depth:   attachments.clear_depth
				stencil: 0
			}
		}
	}
	info := vulkan.RenderingInfo{
		s_type:                 .rendering_info
		render_area:            attachments.area
		layer_count:            1
		color_attachment_count: 1
		p_color_attachments:    &color
		p_depth_attachment:     if attachments.has_depth { &depth } else { unsafe { nil } }
	}
	vulkan.cmd_begin_rendering(cmd, &info)
}

// Ends the active dynamic-rendering scope. It keeps end calls symmetric with begin calls.
fn cmd_end_dynamic_rendering(cmd vulkan.CommandBuffer) {
	vulkan.cmd_end_rendering(cmd)
}

// Depth-only dynamic-rendering scope for shadow submissions: one attachment cleared to
// `clear_depth` over the whole shadow image.
fn cmd_begin_depth_rendering(cmd vulkan.CommandBuffer, view vulkan.ImageView,
	extent vulkan.Extent2D, clear_depth f32) {
	mut depth := vulkan.RenderingAttachmentInfo{
		s_type:       .rendering_attachment_info
		image_view:   view
		image_layout: .depth_stencil_attachment_optimal
		load_op:      .clear
		store_op:     .store
		clear_value:  vulkan.ClearValue{
			depth_stencil: vulkan.ClearDepthStencilValue{
				depth:   clear_depth
				stencil: 0
			}
		}
	}
	info := vulkan.RenderingInfo{
		s_type:             .rendering_info
		render_area:        vulkan.Rect2D{
			extent: extent
		}
		layer_count:        1
		p_depth_attachment: &depth
	}
	vulkan.cmd_begin_rendering(cmd, &info)
}

// Common barriers around a colour attachment that was previously sampled and must be sampled again
// after the pass. Depth and resolve images use the same helper with their own aspects.
fn transition_for_color_attachment(cmd vulkan.CommandBuffer, image vulkan.Image,
	from_sampled bool) {
	if from_sampled {
		transition_image_layout(cmd, image, vulkan.image_aspect_color_bit,
			.shader_read_only_optimal, .color_attachment_optimal,
			vulkan.pipeline_stage_fragment_shader_bit,
			vulkan.pipeline_stage_color_attachment_output_bit,
			vulkan.access_shader_read_bit, vulkan.access_color_attachment_write_bit)
	} else {
		transition_image_layout(cmd, image, vulkan.image_aspect_color_bit, .undefined,
			.color_attachment_optimal, vulkan.pipeline_stage_top_of_pipe_bit,
			vulkan.pipeline_stage_color_attachment_output_bit, 0,
			vulkan.access_color_attachment_write_bit)
	}
}

// Depth counterpart of transition_for_color_attachment for shadow maps. The pass clears everything
// it renders, so the old contents are always discarded; the fragment-shader source scope still
// orders the transition after any sampling of the previous frame's map.
fn transition_for_depth_attachment(cmd vulkan.CommandBuffer, image vulkan.Image) {
	transition_image_layout(cmd, image, vulkan.image_aspect_depth_bit, .undefined,
		.depth_stencil_attachment_optimal, vulkan.pipeline_stage_fragment_shader_bit,
		vulkan.pipeline_stage_early_fragment_tests_bit | vulkan.pipeline_stage_late_fragment_tests_bit,
		vulkan.access_shader_read_bit, vulkan.access_depth_stencil_attachment_write_bit)
}

// Moves a depth image from attachment use to shader-read use. Post effects and SSAO call it after a
// depth-writing pass.
fn transition_from_depth_attachment(cmd vulkan.CommandBuffer, image vulkan.Image) {
	transition_image_layout(cmd, image, vulkan.image_aspect_depth_bit,
		.depth_stencil_attachment_optimal, .shader_read_only_optimal,
		vulkan.pipeline_stage_early_fragment_tests_bit | vulkan.pipeline_stage_late_fragment_tests_bit,
		vulkan.pipeline_stage_fragment_shader_bit, vulkan.access_depth_stencil_attachment_write_bit,
		vulkan.access_shader_read_bit)
}

// Moves a colour image from attachment use to the requested next layout. The target readback and
// post paths use it before sampling or copying.
fn transition_from_color_attachment(cmd vulkan.CommandBuffer, image vulkan.Image,
	new_layout vulkan.ImageLayout) {
	transition_image_layout(cmd, image, vulkan.image_aspect_color_bit,
		.color_attachment_optimal, new_layout,
		vulkan.pipeline_stage_color_attachment_output_bit,
		vulkan.pipeline_stage_fragment_shader_bit | vulkan.pipeline_stage_transfer_bit,
		vulkan.access_color_attachment_write_bit,
		if new_layout == .transfer_src_optimal {
			vulkan.access_transfer_read_bit
		} else {
			vulkan.access_shader_read_bit
		})
}
