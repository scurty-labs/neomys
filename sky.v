module neomys

import neomys.vulkan

// A procedural sky drawn as a fullscreen triangle before the scene. The camera basis is supplied by
// the application so the same pass works for any view direction, and the sun/moon/stars are derived
// from the first directional light. This replaces a static sky texture, so day/night can animate
// without uploading pixels every frame.
pub fn (mut r Renderer) draw_sky() ! {
	if !r.frame_active {
		return error('draw_sky called outside begin_view/end_view')
	}
	if r.sky_pipeline.handle == vulkan.Pipeline(0) {
		return error('draw_sky needs a renderer with a sky pipeline')
	}
	r.sky_pending = true
}

// Returns the cross product of two 3D vectors. The sky helpers use it to build a right-handed camera
// basis.
fn cross3(a [3]f32, b [3]f32) [3]f32 {
	return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]!
}

// Builds the sky's fullscreen pipeline: no vertex buffer, no depth test or write, and the scene
// descriptor set.
fn create_sky_pipeline(device &GpuDevice, target PipelineTarget,
	scene_layout vulkan.DescriptorSetLayout) !Pipeline {
	vert_file := $embed_file('shaders/desktop/sky.vert.spv')
	frag_file := $embed_file('shaders/desktop/sky.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	vert := device.create_shader_module(vert_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, vert, unsafe { nil })
	}
	frag := device.create_shader_module(frag_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, frag, unsafe { nil })
	}
	stages := [
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_vertex_bit
			module_: vert
			p_name:  vulkan.cstr('main')
		},
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_fragment_bit
			module_: frag
			p_name:  vulkan.cstr('main')
		},
	]
	vertex_input := vulkan.PipelineVertexInputStateCreateInfo{
		s_type: .pipeline_vertex_input_state_create_info
	}
	input_assembly := vulkan.PipelineInputAssemblyStateCreateInfo{
		s_type:   .pipeline_input_assembly_state_create_info
		topology: .triangle_list
	}
	viewport_state := vulkan.PipelineViewportStateCreateInfo{
		s_type:         .pipeline_viewport_state_create_info
		viewport_count: 1
		scissor_count:  1
	}
	raster := vulkan.PipelineRasterizationStateCreateInfo{
		s_type:       .pipeline_rasterization_state_create_info
		polygon_mode: .fill
		cull_mode:    vulkan.cull_mode_none
		front_face:   .counter_clockwise
		line_width:   1.0
	}
	multisample := vulkan.PipelineMultisampleStateCreateInfo{
		s_type:                .pipeline_multisample_state_create_info
		rasterization_samples: target.samples
	}
	depth_state := vulkan.PipelineDepthStencilStateCreateInfo{
		s_type:              .pipeline_depth_stencil_state_create_info
		depth_test_enable:   0
		depth_write_enable:  0
		depth_compare_op:    .always
		stencil_test_enable: 0
	}
	blend_attachment := vulkan.PipelineColorBlendAttachmentState{
		color_write_mask: vulkan.color_component_r_bit | vulkan.color_component_g_bit |
			vulkan.color_component_b_bit | vulkan.color_component_a_bit
	}
	color_blend := vulkan.PipelineColorBlendStateCreateInfo{
		s_type:           .pipeline_color_blend_state_create_info
		attachment_count: 1
		p_attachments:    &blend_attachment
	}
	dynamic_states := [vulkan.DynamicState.viewport, vulkan.DynamicState.scissor]
	dynamic := vulkan.PipelineDynamicStateCreateInfo{
		s_type:              .pipeline_dynamic_state_create_info
		dynamic_state_count: u32(dynamic_states.len)
		p_dynamic_states:    unsafe { &dynamic_states[0] }
	}
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:           .pipeline_layout_create_info
		set_layout_count: 1
		p_set_layouts:    &scene_layout
	}
	render_pass := target.render_pass(device)!
	mut rendering := target.rendering_info()
	ci := vulkan.GraphicsPipelineCreateInfo{
		s_type:                 .graphics_pipeline_create_info
		p_next:                 if render_pass == vulkan.RenderPass(0) {
			unsafe { voidptr(&rendering) }
		} else {
			unsafe { nil }
		}
		stage_count:            u32(stages.len)
		p_stages:               unsafe { &stages[0] }
		p_vertex_input_state:   &vertex_input
		p_input_assembly_state: &input_assembly
		p_viewport_state:       &viewport_state
		p_rasterization_state:  &raster
		p_multisample_state:    &multisample
		p_depth_stencil_state:  &depth_state
		p_color_blend_state:    &color_blend
		p_dynamic_state:        &dynamic
		render_pass:            render_pass
		subpass:                0
	}
	return device.create_graphics_pipeline(layout_ci, ci, 'sky')!
}
