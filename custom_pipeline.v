module neomys

import neomys.vulkan

// CustomBlendMode selects how a custom pipeline combines with the target: alpha for standard
// transparency or multiply for a multiply composite.
pub enum CustomBlendMode {
	alpha
	multiply
}

// CustomPipelineOptions describes the fixed-function state around user SPIR-V. With
// reflect_vertex_layout (the default), the vertex attributes come from the vertex entry point's
// Input locations and float/int scalar/vector types. Locations 0-2 use the Vertex binding (position,
// colour, uv payload layout), and 3-7 use the Instance binding (matrix rows and tint). A shader with
// only built-ins falls back to the fixed Vertex/Instance contract. Set 0 is the normal texture
// descriptor set, so a custom fragment shader can sample the active texture. The only push constant is
// one Mat4 at offset 0, visible to both stages. blend_mode selects ordinary alpha blending or a
// multiply composite (used by the SSAO post pass).
pub struct CustomPipelineOptions {
pub mut:
	blend       bool = true
	depth_test  bool
	depth_write bool
	cull_back   bool
	blend_mode  CustomBlendMode = .alpha
	// reflect_vertex_layout reads the vertex entry point's Input variables and builds the pipeline's
	// vertex attributes from them. If the shader uses only built-ins or cannot be reflected, the
	// fixed Vertex/Instance contract is used as a fallback.
	reflect_vertex_layout bool = true
}

// A user-owned graphics pipeline. Destroy it with destroy_custom_pipeline outside a frame. It records
// the PassIdentity it was built for, so a draw after automatic swapchain recreation is rejected; build
// a new pipeline for the new pass.
pub struct CustomPipeline {
mut:
	handle              vulkan.Pipeline
	layout              vulkan.PipelineLayout
	pass                PassIdentity
	resource_id         u64
	resource_generation u64
	reflection          PipelineReflection
pub mut:
	destroyed bool
}

// The reflected vertex layout and fixed descriptor/push-constant contract, for shader/tooling checks.
pub fn (p &CustomPipeline) reflection() PipelineReflection {
	return p.reflection
}

// fixed_custom_attributes returns the fixed vertex layout custom pipelines use: Vertex in binding 0
// and Instance in binding 1.
fn fixed_custom_attributes() []PipelineAttribute {
	return [
		attribute(0, 0, 'vec3', 0),
		attribute(1, 0, 'vec4', 12),
		attribute(2, 0, 'vec2', 28),
		attribute(3, 1, 'vec4', 0),
		attribute(4, 1, 'vec4', 16),
		attribute(5, 1, 'vec4', 32),
		attribute(6, 1, 'vec4', 48),
		attribute(7, 1, 'vec4', 64),
	]
}

// custom_reflection builds the pipeline reflection for a custom vertex layout and marks the instance
// binding when it is present.
fn custom_reflection(attributes []PipelineAttribute) PipelineReflection {
	mut bindings := 1
	for attribute in attributes {
		if attribute.binding == 1 {
			bindings = 2
			break
		}
	}
	return PipelineReflection{
		kind:                .three_d
		vertex_bindings:     bindings
		vertex_attributes:   attributes
		descriptor_sets:     1
		push_constant_bytes: u32(sizeof(Mat4))
	}
}

// token returns this custom pipeline's generation-checked resource token for stale-handle checks.
fn (p &CustomPipeline) token() ResourceToken {
	return ResourceToken{
		id:         p.resource_id
		generation: p.resource_generation
	}
}

// custom_pipeline_current reports whether a custom pipeline is still alive in this renderer's
// resource registry.
fn (r &Renderer) custom_pipeline_current(pipeline &CustomPipeline) bool {
	return r.resources.valid(pipeline.token(), .custom_pipeline)
}

struct CustomDraw {
	vertex_buffer  vulkan.Buffer
	index_buffer   vulkan.Buffer
	index_count    u32
	instance_count u32
	first_instance u32
	mvp            Mat4
	pipeline       vulkan.Pipeline
	layout         vulkan.PipelineLayout
	descriptor     vulkan.DescriptorSet
}

// Creates a custom pipeline for the renderer's world pass. In legacy and direct-LDR PBR modes that
// is the swapchain pass; HDR PBR mode points it at the RGBA16F scene pass, so world shaders keep one
// API. Destroy it before resize/recreate, because a custom pipeline is tied to the target/pass
// identity it was built with.
pub fn (mut r Renderer) create_custom_pipeline(vertex_words []u32, fragment_words []u32,
	options CustomPipelineOptions) !CustomPipeline {
	if r.destroyed {
		return error('create_custom_pipeline called after destroy')
	}
	if !r.world_pass.valid() {
		return error('create_custom_pipeline needs a window renderer; use create_custom_pipeline_for_target')
	}
	color_format := if r.options.hdr {
		vulkan.Format.r16_g16_b16_a16_sfloat
	} else {
		r.swapchain.format
	}
	world_target := pipeline_target(r.world_pass, color_format, r.swapchain.depth_format,
		r.world_samples)
	mut pipeline := create_custom_graphics_pipeline(r.device, world_target, r.descriptor_layout,
		vertex_words, fragment_words, options)!
	r.track_custom_pipeline(mut pipeline)
	return pipeline
}

// Creates a custom pipeline for one offscreen target. It can only be recorded while that target is
// active, because a custom pipeline is tied to its target format and sample count. Destroy it before
// destroying or recreating the target.
pub fn (mut r Renderer) create_custom_pipeline_for_target(target &RenderTarget, vertex_words []u32,
	fragment_words []u32, options CustomPipelineOptions) !CustomPipeline {
	if r.destroyed {
		return error('create_custom_pipeline_for_target called after destroy')
	}
	if target.destroyed {
		return error('create_custom_pipeline_for_target: target was destroyed')
	}
	if !r.resources.valid(target.token(), .render_target) {
		return error('create_custom_pipeline_for_target: target handle is stale')
	}
	target_contract := pipeline_target(target.pass, texture_format(TextureOptions{
		format: target.color_format
	}), target.depth_format, target.samples)
	mut pipeline := create_custom_graphics_pipeline(r.device, target_contract,
		r.descriptor_layout, vertex_words, fragment_words, options)!
	r.track_custom_pipeline(mut pipeline)
	return pipeline
}

// Creates a pipeline for the target's post pass. Use it with create_target_post_view and draw a
// fullscreen mesh sampling target.depth_texture; the post pass loads the already-rendered colour.
pub fn (mut r Renderer) create_custom_pipeline_for_target_post(target &RenderTarget,
	vertex_words []u32, fragment_words []u32, options CustomPipelineOptions) !CustomPipeline {
	if r.destroyed {
		return error('create_custom_pipeline_for_target_post called after destroy')
	}
	if target.destroyed {
		return error('create_custom_pipeline_for_target_post: target was destroyed')
	}
	if target.color_format == .rgba16_sfloat {
		return error('create_custom_pipeline_for_target_post needs an RGBA8 target')
	}
	if target.samples != 1 {
		return error('create_custom_pipeline_for_target_post needs a single-sample target')
	}
	if !r.resources.valid(target.token(), .render_target) {
		return error('create_custom_pipeline_for_target_post: target handle is stale')
	}
	post_target := pipeline_target(target.post_pass, texture_format(TextureOptions{
		format: target.color_format
	}), .undefined, 1)
	mut pipeline := create_custom_graphics_pipeline(r.device, post_target,
		r.descriptor_layout, vertex_words, fragment_words, options)!
	r.track_custom_pipeline(mut pipeline)
	return pipeline
}

// track_custom_pipeline registers a new custom pipeline with the renderer so its handle can be
// validated and released safely.
fn (mut r Renderer) track_custom_pipeline(mut pipeline CustomPipeline) {
	token := r.resources.register(.custom_pipeline)
	pipeline.resource_id = token.id
	pipeline.resource_generation = token.generation
}

// create_custom_graphics_pipeline builds a dynamic-rendering pipeline from caller SPIR-V and the fixed
// descriptor/push-constant contract. The caller owns the shader inputs.
fn create_custom_graphics_pipeline(device &GpuDevice, target PipelineTarget,
	set_layout vulkan.DescriptorSetLayout, vertex_words []u32, fragment_words []u32,
	options CustomPipelineOptions) !CustomPipeline {
	if vertex_words.len == 0 || fragment_words.len == 0 {
		return error('custom pipeline needs non-empty vertex and fragment SPIR-V')
	}
	vert := device.create_shader_module(vertex_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, vert, unsafe { nil })
	}
	frag := device.create_shader_module(fragment_words)!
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
	mut bindings := [
		vulkan.VertexInputBindingDescription{
			binding:    0
			stride:     u32(sizeof(Vertex))
			input_rate: .vertex
		},
		vulkan.VertexInputBindingDescription{
			binding:    1
			stride:     u32(sizeof(Instance))
			input_rate: .instance
		},
	]
	mut layout_attributes := fixed_custom_attributes()
	if options.reflect_vertex_layout {
		layout_attributes = reflect_vertex_inputs(vertex_words) or {
			debug_log('custom vertex reflection unavailable (${err}); using fixed layout')
			fixed_custom_attributes()
		}
	}
	mut has_instance_input := false
	for attribute in layout_attributes {
		if attribute.binding == 1 {
			has_instance_input = true
		}
	}
	if !has_instance_input {
		bindings = [bindings[0]]
	}
	mut attributes := []vulkan.VertexInputAttributeDescription{cap: layout_attributes.len}
	for attribute in layout_attributes {
		attributes << vulkan.VertexInputAttributeDescription{
			location: attribute.location
			binding:  attribute.binding
			format:   spirv_vertex_format(attribute.format)!
			offset:   attribute.offset
		}
	}
	vertex_input := vulkan.PipelineVertexInputStateCreateInfo{
		s_type:                             .pipeline_vertex_input_state_create_info
		vertex_binding_description_count:   u32(bindings.len)
		p_vertex_binding_descriptions:      unsafe { &bindings[0] }
		vertex_attribute_description_count: u32(attributes.len)
		p_vertex_attribute_descriptions:    unsafe { &attributes[0] }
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
		cull_mode:    if options.cull_back {
			vulkan.cull_mode_back_bit
		} else {
			vulkan.cull_mode_none
		}
		front_face:   .counter_clockwise
		line_width:   1.0
	}
	multisample := vulkan.PipelineMultisampleStateCreateInfo{
		s_type:                .pipeline_multisample_state_create_info
		rasterization_samples: target.samples
	}
	depth_state := vulkan.PipelineDepthStencilStateCreateInfo{
		s_type:              .pipeline_depth_stencil_state_create_info
		depth_test_enable:   if options.depth_test { vulkan.vk_true } else { 0 }
		depth_write_enable:  if options.depth_write { vulkan.vk_true } else { 0 }
		depth_compare_op:    if options.depth_test {
			vulkan.CompareOp.less
		} else {
			vulkan.CompareOp.always
		}
		stencil_test_enable: 0
	}
	multiply := options.blend && options.blend_mode == .multiply
	blend_attachment := vulkan.PipelineColorBlendAttachmentState{
		blend_enable:           if options.blend { vulkan.vk_true } else { 0 }
		src_color_blend_factor: if multiply {
			vulkan.BlendFactor.dst_color
		} else {
			vulkan.BlendFactor.src_alpha
		}
		dst_color_blend_factor: if multiply {
			vulkan.BlendFactor.zero
		} else {
			vulkan.BlendFactor.one_minus_src_alpha
		}
		color_blend_op:         .add
		src_alpha_blend_factor: if multiply {
			vulkan.BlendFactor.zero
		} else {
			vulkan.BlendFactor.one
		}
		dst_alpha_blend_factor: if multiply {
			vulkan.BlendFactor.one
		} else {
			vulkan.BlendFactor.one_minus_src_alpha
		}
		alpha_blend_op:         .add
		color_write_mask:       vulkan.color_component_r_bit | vulkan.color_component_g_bit |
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
	// The Mat4 is available to both stages: the vertex shader can use it as an MVP and a fragment
	// shader can use it for time/aspect-style parameters without a second uniform buffer.
	push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_vertex_bit | vulkan.shader_stage_fragment_bit
		offset:      0
		size:        u32(sizeof(Mat4))
	}
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          1
		p_set_layouts:             &set_layout
		push_constant_range_count: 1
		p_push_constant_ranges:    &push_range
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
	pipeline := device.create_graphics_pipeline(layout_ci, ci, 'custom')!
	return CustomPipeline{
		handle:     pipeline.handle
		layout:     pipeline.layout
		pass:       target.pass
		reflection: custom_reflection(layout_attributes)
	}
}

// Queues a custom draw using the renderer's white texture. The pipeline must have been made for the
// active dynamic-rendering scope. Drawing is recorded with the other 3D work.
pub fn (mut r Renderer) draw_custom_handle(handle &MeshHandle, mvp Mat4,
	pipeline &CustomPipeline) ! {
	r.queue_custom_draw(handle, mvp, pipeline, r.white.descriptor, 0, 0)!
}

// Draws handle once per instance. The vertex shader can read the instance rows at locations 3-6 and
// the tint at 7; view_projection is pushed as the usual Mat4, so a shader using both multiplies the
// instance rows by it the same way batch_instanced.vert does. Instances are copied into this frame.
pub fn (mut r Renderer) draw_custom_instanced_handle(handle &MeshHandle, view_projection Mat4,
	instances []Instance, pipeline &CustomPipeline) ! {
	r.queue_custom_instanced(handle, view_projection, instances, pipeline, r.white.descriptor)!
}

// draw_custom_instanced_handle with an explicit texture for descriptor set 0.
pub fn (mut r Renderer) draw_custom_instanced_textured_handle(handle &MeshHandle,
	view_projection Mat4, instances []Instance, texture &Texture, pipeline &CustomPipeline) ! {
	if texture.destroyed {
		return error('draw_custom_instanced_textured_handle: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_custom_instanced_textured_handle: texture handle is stale')
	}
	r.queue_custom_instanced(handle, view_projection, instances, pipeline, texture.descriptor)!
}

// queue_custom_instanced appends instance data and queues one instanced custom draw. It rolls back the
// instance range if validation fails.
fn (mut r Renderer) queue_custom_instanced(handle &MeshHandle, view_projection Mat4,
	instances []Instance, pipeline &CustomPipeline, descriptor vulkan.DescriptorSet) ! {
	if instances.len == 0 {
		return error('draw_custom_instanced needs at least one instance')
	}
	first_instance := u32(r.instances.len)
	for instance in instances {
		r.instances << instance
	}
	r.queue_custom_draw(handle, view_projection, pipeline, descriptor, u32(instances.len),
		first_instance) or {
		r.instances.trim(r.instances.len - instances.len)
		return err
	}
}

// Queues a custom draw sampling texture from descriptor set 0.
pub fn (mut r Renderer) draw_custom_textured_handle(handle &MeshHandle, mvp Mat4,
	texture &Texture, pipeline &CustomPipeline) ! {
	if texture.destroyed {
		return error('draw_custom_textured_handle: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_custom_textured_handle: texture handle is stale')
	}
	r.queue_custom_draw(handle, mvp, pipeline, texture.descriptor, 0, 0)!
}

// queue_custom_draw validates the mesh, pipeline and pass, then records a custom draw for the current
// frame.
fn (mut r Renderer) queue_custom_draw(handle &MeshHandle, mvp Mat4, pipeline &CustomPipeline,
	descriptor vulkan.DescriptorSet, instance_count u32, first_instance u32) ! {
	if !r.frame_active {
		return error('draw_custom called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('draw_custom: mesh handle was destroyed')
	}
	if !r.mesh_current(handle) {
		return error('draw_custom: mesh handle is stale')
	}
	if pipeline.destroyed {
		return error('draw_custom: pipeline was destroyed')
	}
	if !r.custom_pipeline_current(pipeline) {
		return error('draw_custom: pipeline handle is stale')
	}
	if pipeline.pass != r.active_custom_pass {
		return error('draw_custom: pipeline belongs to a different pass; recreate it after resize')
	}
	r.custom_draws << CustomDraw{
		vertex_buffer:  handle.vertex_buffer.handle
		index_buffer:   handle.index_buffer.handle
		index_count:    handle.index_count
		instance_count: instance_count
		first_instance: first_instance
		mvp:            mvp
		pipeline:       pipeline.handle
		layout:         pipeline.layout
		descriptor:     descriptor
	}
}

// record_custom_draws binds and submits every queued custom draw with its texture set, instance
// buffer and model matrix.
fn (mut r Renderer) record_custom_draws(cmd vulkan.CommandBuffer, frame &FrameSlot) {
	for draw in r.custom_draws {
		vulkan.cmd_bind_pipeline(cmd, .graphics, draw.pipeline)
		r.frame_stats.pipeline_binds++
		set := draw.descriptor
		vulkan.cmd_bind_descriptor_sets(cmd, .graphics, draw.layout, 0, 1, &set, 0, unsafe {
			nil
		})
		mut vertex := draw.vertex_buffer
		vertex_offset := u64(0)
		vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex, &vertex_offset)
		// Every custom pipeline declares the instance binding, so it must be bound even when the
		// draw is not instanced and the shader never reads it.
		mut instance_buffer := frame.instance_buffer.handle
		instance_offset := frame.instance_byte_offset()
		vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
		index := draw.index_buffer
		vulkan.cmd_bind_index_buffer(cmd, index, 0, .uint32)
		push := draw.mvp
		vulkan.cmd_push_constants(cmd, draw.layout, vulkan.shader_stage_vertex_bit |
			vulkan.shader_stage_fragment_bit, 0, u32(sizeof(Mat4)), unsafe { voidptr(&push) })
		if draw.instance_count > 0 {
			vulkan.cmd_draw_indexed(cmd, draw.index_count, draw.instance_count, 0, 0, draw
				.first_instance)
			r.frame_stats.instance_count += int(draw.instance_count)
		} else {
			vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, 0, 0, 0)
		}
		r.frame_stats.draw_calls++
	}
}

// Waits for the GPU before freeing a user-owned custom pipeline.
pub fn (mut r Renderer) destroy_custom_pipeline(mut pipeline CustomPipeline) ! {
	if r.destroyed || pipeline.destroyed {
		return
	}
	r.check_not_recording('destroy_custom_pipeline')!
	if !r.custom_pipeline_current(pipeline) {
		return error('destroy_custom_pipeline: pipeline handle is stale')
	}
	r.device.wait_idle()!
	if pipeline.handle != vulkan.Pipeline(0) {
		vulkan.destroy_pipeline(r.device.handle, pipeline.handle, unsafe { nil })
	}
	if pipeline.layout != vulkan.PipelineLayout(0) {
		r.device.destroy_pipeline_layout(pipeline.layout)
	}
	r.resources.release(pipeline.token(), .custom_pipeline)
	pipeline.destroyed = true
}
