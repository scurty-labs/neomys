module neomys

import neomys.vulkan

// WindowScene is the internal HDR target used by RendererOptions.hdr window mode. Every frame slot
// owns a matching RGBA16F colour image and depth image, so a frame never writes a scene target another
// in-flight frame is still reading. The overlay pass tonemaps the scene into the UNORM swapchain image
// and then draws sprites/2D UI into that same LDR image.
struct WindowScene {
mut:
	pass    PassIdentity
	samples u32
	// width and height are the internal scene extent after RendererOptions.render_scale. The
	// resolve pass samples this target into the full swapchain extent.
	width  u32
	height u32
	images []vulkan.Image
	memory []vulkan.DeviceMemory
	views  []vulkan.ImageView
	// When samples > 1 the colour image is multisampled and dynamic rendering
	// resolves into these single-sample images, which the tonemap pass samples.
	resolve_images []vulkan.Image
	resolve_memory []vulkan.DeviceMemory
	resolve_views  []vulkan.ImageView
	depth_images   []vulkan.Image
	depth_memory   []vulkan.DeviceMemory
	depth_views    []vulkan.ImageView
	// Soft particle pass, shared with the legacy window path. The depth is single-sample only.
	soft              SoftParticles
	sampler           vulkan.Sampler
	tonemap_layout    vulkan.DescriptorSetLayout
	tonemap_sets      []vulkan.DescriptorSet
	tonemap_target    PipelineTarget
	overlay_pass      PassIdentity
	overlay_pipelines PipelineCache
	tonemap_pipeline  Pipeline
}

// choose_pbr_format picks an 8-bit UNORM swapchain format with sRGB colour space for the HDR tonemap.
// The shader encodes sRGB itself, so an _SRGB image would double-encode.
fn choose_pbr_format(formats []vulkan.SurfaceFormatKHR) !vulkan.SurfaceFormatKHR {
	// The tonemap shader writes explicit sRGB-encoded values, so the swapchain image must be UNORM
	// with an sRGB colour space; an _SRGB image or a wide-gamut space would double-encode or
	// mislabel the output.
	for preferred in [vulkan.Format.b_8g8_r_8a8_unorm, .r_8g8_b_8a8_unorm] {
		for format in formats {
			if format.format == preferred && format.color_space == .srgb_nonlinear_khr {
				return format
			}
		}
	}
	return error('HDR window mode needs an 8-bit UNORM swapchain format with sRGB colour space')
}

// create_window_scene allocates the per-frame RGBA16F colour and depth images, tonemap resources and
// overlay pipelines used by HDR window mode (including default PBR). Direct-LDR PBR skips it.
fn create_window_scene(device &GpuDevice, swapchain &Swapchain, descriptor_pool vulkan.DescriptorPool,
	texture_layout vulkan.DescriptorSetLayout, scene_layout vulkan.DescriptorSetLayout,
	frame_count int, samples u32, render_scale f32, pass PassIdentity, overlay_pass PassIdentity,
	postfx_shader PostFxShader) !WindowScene {
	if frame_count < 1 {
		return error('window scene needs at least one frame slot')
	}
	scale := if render_scale > 0.0 && render_scale <= 1.0 { render_scale } else { f32(1.0) }
	mut width := u32(f32(swapchain.extent.width) * scale)
	mut height := u32(f32(swapchain.extent.height) * scale)
	if width < 1 {
		width = 1
	}
	if height < 1 {
		height = 1
	}
	depth_format := swapchain.depth_format
	color_format := vulkan.Format.r16_g16_b16_a16_sfloat
	resolve := samples > 1
	mut scene := WindowScene{
		samples: samples
		width:   width
		height:  height
	}
	mut ok := false
	defer {
		if !ok {
			scene.destroy(device, descriptor_pool)
		}
	}
	mut color_props := vulkan.FormatProperties{}
	vulkan.get_physical_device_format_properties(device.physical, color_format, &color_props)
	required := vulkan.format_feature_color_attachment_bit | vulkan.format_feature_sampled_image_bit
	if color_props.optimal_tiling_features & required != required {
		return error('RGBA16F window scene target is not supported (needs colour attachment and sampling)')
	}
	filter := if color_props.optimal_tiling_features & vulkan.format_feature_sampled_image_filter_linear_bit != 0 {
		TextureFilter.linear
	} else {
		TextureFilter.nearest
	}

	scene.pass = pass
	scene.overlay_pass = overlay_pass
	scene.sampler = create_texture_sampler(device, TextureOptions{
		filter: filter
	}, 1)!
	scene.tonemap_layout = create_tonemap_layout(device)!

	scene.images = []vulkan.Image{len: frame_count}
	scene.memory = []vulkan.DeviceMemory{len: frame_count}
	scene.views = []vulkan.ImageView{len: frame_count}
	scene.resolve_images = []vulkan.Image{len: frame_count}
	scene.resolve_memory = []vulkan.DeviceMemory{len: frame_count}
	scene.resolve_views = []vulkan.ImageView{len: frame_count}
	scene.depth_images = []vulkan.Image{len: frame_count}
	scene.depth_memory = []vulkan.DeviceMemory{len: frame_count}
	scene.depth_views = []vulkan.ImageView{len: frame_count}

	for i in 0 .. frame_count {
		// A single-sample scene is sampled by tonemap; a multisample scene is
		// resolve-only and its separate resolve image is the sampled one.
		mut color_usage := u32(vulkan.image_usage_color_attachment_bit)
		if !resolve {
			color_usage |= vulkan.image_usage_sampled_bit
		}
		color_ci := vulkan.ImageCreateInfo{
			s_type:         .image_create_info
			image_type:     .n2_d
			format:         color_format
			extent:         vulkan.Extent3D{
				width:  width
				height: height
				depth:  1
			}
			mip_levels:     1
			array_layers:   1
			samples:        samples
			tiling:         .optimal
			usage:          color_usage
			sharing_mode:   .exclusive
			initial_layout: .undefined
		}
		if vulkan.create_image(device.handle, &color_ci, unsafe { nil }, unsafe {
			&scene.images[i]
		}) != .success {
			return error('vkCreateImage (window scene) failed')
		}
		mut color_req := vulkan.MemoryRequirements{}
		vulkan.get_image_memory_requirements(device.handle, scene.images[i], &color_req)
		color_type := device.find_memory_type(color_req.memory_type_bits,
			vulkan.memory_property_device_local_bit)!
		scene.memory[i] = device.allocate_memory(color_req.size, color_type) or {
			return error('vkAllocateMemory (window scene) failed')
		}
		if vulkan.bind_image_memory(device.handle, scene.images[i], scene.memory[i], 0) != .success {
			return error('vkBindImageMemory (window scene) failed')
		}
		if resolve {
			resolve_ci := vulkan.ImageCreateInfo{
				s_type:         .image_create_info
				image_type:     .n2_d
				format:         color_format
				extent:         vulkan.Extent3D{
					width:  width
					height: height
					depth:  1
				}
				mip_levels:     1
				array_layers:   1
				samples:        vulkan.sample_count_1_bit
				tiling:         .optimal
				usage:          vulkan.image_usage_color_attachment_bit |
					vulkan.image_usage_sampled_bit
				sharing_mode:   .exclusive
				initial_layout: .undefined
			}
			if vulkan.create_image(device.handle, &resolve_ci, unsafe { nil }, unsafe {
				&scene.resolve_images[i]
			}) != .success {
				return error('vkCreateImage (window scene resolve) failed')
			}
			mut resolve_req := vulkan.MemoryRequirements{}
			vulkan.get_image_memory_requirements(device.handle, scene.resolve_images[i],
				&resolve_req)
			resolve_type := device.find_memory_type(resolve_req.memory_type_bits,
				vulkan.memory_property_device_local_bit)!
			scene.resolve_memory[i] = device.allocate_memory(resolve_req.size, resolve_type) or {
				return error('vkAllocateMemory (window scene resolve) failed')
			}
			if vulkan.bind_image_memory(device.handle, scene.resolve_images[i],
				scene.resolve_memory[i], 0) != .success {
				return error('vkBindImageMemory (window scene resolve) failed')
			}
		}

		depth_ci := vulkan.ImageCreateInfo{
			s_type:         .image_create_info
			image_type:     .n2_d
			format:         depth_format
			extent:         vulkan.Extent3D{
				width:  width
				height: height
				depth:  1
			}
			mip_levels:     1
			array_layers:   1
			samples:        samples
			tiling:         .optimal
			usage:          vulkan.image_usage_depth_stencil_attachment_bit |
				vulkan.image_usage_sampled_bit
			sharing_mode:   .exclusive
			initial_layout: .undefined
		}
		if vulkan.create_image(device.handle, &depth_ci, unsafe { nil }, unsafe {
			&scene.depth_images[i]
		}) != .success {
			return error('vkCreateImage (window scene depth) failed')
		}
		mut depth_req := vulkan.MemoryRequirements{}
		vulkan.get_image_memory_requirements(device.handle, scene.depth_images[i], &depth_req)
		depth_type := device.find_memory_type(depth_req.memory_type_bits,
			vulkan.memory_property_device_local_bit)!
		scene.depth_memory[i] = device.allocate_memory(depth_req.size, depth_type) or {
			return error('vkAllocateMemory (window scene depth) failed')
		}
		if vulkan.bind_image_memory(device.handle, scene.depth_images[i], scene.depth_memory[i],
			0) != .success {
			return error('vkBindImageMemory (window scene depth) failed')
		}

		color_view_ci := vulkan.ImageViewCreateInfo{
			s_type:            .image_view_create_info
			image:             scene.images[i]
			view_type:         .n2_d
			format:            color_format
			subresource_range: vulkan.ImageSubresourceRange{
				aspect_mask: vulkan.image_aspect_color_bit
				level_count: 1
				layer_count: 1
			}
		}
		if vulkan.create_image_view(device.handle, &color_view_ci, unsafe { nil }, unsafe {
			&scene.views[i]
		}) != .success {
			return error('vkCreateImageView (window scene) failed')
		}
		if resolve {
			resolve_view_ci := vulkan.ImageViewCreateInfo{
				s_type:            .image_view_create_info
				image:             scene.resolve_images[i]
				view_type:         .n2_d
				format:            color_format
				subresource_range: vulkan.ImageSubresourceRange{
					aspect_mask: vulkan.image_aspect_color_bit
					level_count: 1
					layer_count: 1
				}
			}
			if vulkan.create_image_view(device.handle, &resolve_view_ci, unsafe { nil }, unsafe {
				&scene.resolve_views[i]
			}) != .success {
				return error('vkCreateImageView (window scene resolve) failed')
			}
		}
		depth_view_ci := vulkan.ImageViewCreateInfo{
			s_type:            .image_view_create_info
			image:             scene.depth_images[i]
			view_type:         .n2_d
			format:            depth_format
			subresource_range: vulkan.ImageSubresourceRange{
				aspect_mask: vulkan.image_aspect_depth_bit
				level_count: 1
				layer_count: 1
			}
		}
		if vulkan.create_image_view(device.handle, &depth_view_ci, unsafe { nil }, unsafe {
			&scene.depth_views[i]
		}) != .success {
			return error('vkCreateImageView (window scene depth) failed')
		}
	}

	if !resolve {
		// A driver that cannot build the soft pass must not take the whole scene down: the
		// draws then keep the hard transparent path.
		scene.soft = create_soft_particles(device, descriptor_pool, color_format, texture_layout,
			scene.depth_views, pass) or {
			debug_log('soft particles unavailable: ${err}')
			SoftParticles{}
		}
	}

	overlay_target := pipeline_target(scene.overlay_pass, swapchain.format, .undefined, 1)
	scene.tonemap_target = overlay_target
	scene.tonemap_pipeline = create_tonemap_pipeline(device, overlay_target, scene.tonemap_layout,
		postfx_shader)!
	precompile_pipelines(mut scene.overlay_pipelines, device, overlay_target, texture_layout,
		scene_layout, overlay_pipeline_kinds())!
	ok = true
	return scene
}

// SoftParticles owns the depth descriptor sets and four blend pipelines for the depth-fading pass.
// The HDR scene and the legacy window share it; the only difference is the depth view list and the
// colour format.
struct SoftParticles {
mut:
	layout   vulkan.DescriptorSetLayout
	sampler  vulkan.Sampler
	sets     []vulkan.DescriptorSet
	alpha    Pipeline
	additive Pipeline
	multiply Pipeline
	screen   Pipeline
	// failed stops a legacy renderer from retrying a creation the driver rejected on every draw.
	failed bool
}

// pipeline selects the blend's soft pipeline. A zero handle means the pass was not created.
fn (soft &SoftParticles) pipeline(blend BlendMode) Pipeline {
	return match blend {
		.alpha { soft.alpha }
		.additive { soft.additive }
		.multiply { soft.multiply }
		.screen { soft.screen }
	}
}

// create_soft_particles builds the shared soft resources for one list of depth views. The caller
// passes the colour format of the pass the particles draw into.
fn create_soft_particles(device &GpuDevice, pool vulkan.DescriptorPool, color_format vulkan.Format,
	texture_layout vulkan.DescriptorSetLayout, depth_views []vulkan.ImageView,
	pass PassIdentity) !SoftParticles {
	mut soft := SoftParticles{}
	mut ok := false
	defer {
		if !ok {
			soft.destroy(device, pool)
		}
	}
	soft.sampler = create_texture_sampler(device, TextureOptions{
		filter: .nearest
	}, 1)!
	soft.layout = create_soft_layout(device)!
	soft.sets = create_depth_sets(device, pool, soft.layout, soft.sampler, depth_views)!
	target := pipeline_target(pass, color_format, .undefined, 1)
	soft.alpha = create_soft_pipeline(device, target, texture_layout, soft.layout, .alpha)!
	soft.additive = create_soft_pipeline(device, target, texture_layout, soft.layout, .additive)!
	soft.multiply = create_soft_pipeline(device, target, texture_layout, soft.layout, .multiply)!
	soft.screen = create_soft_pipeline(device, target, texture_layout, soft.layout, .screen)!
	ok = true
	return soft
}

// destroy releases the pipelines, descriptor sets, sampler and layout. A partial creation cleans up
// the handles it made before it failed.
fn (mut soft SoftParticles) destroy(device &GpuDevice, pool vulkan.DescriptorPool) {
	soft.alpha.destroy(device)
	soft.additive.destroy(device)
	soft.multiply.destroy(device)
	soft.screen.destroy(device)
	if soft.sets.len > 0 && pool != vulkan.DescriptorPool(0) {
		vulkan.free_descriptor_sets(device.handle, pool, u32(soft.sets.len), unsafe { &soft.sets[0] })
	}
	if soft.sampler != vulkan.Sampler(0) {
		vulkan.destroy_sampler(device.handle, soft.sampler, unsafe { nil })
	}
	if soft.layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(device.handle, soft.layout, unsafe { nil })
	}
}

// create_soft_layout is the fragment-stage depth sampler for the soft particle shader.
fn create_soft_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	binding := vulkan.DescriptorSetLayoutBinding{
		binding:          0
		descriptor_type:  .combined_image_sampler
		descriptor_count: 1
		stage_flags:      vulkan.shader_stage_fragment_bit
	}
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: 1
		p_bindings:    &binding
	}
	return device.create_descriptor_set_layout(ci, 'window soft particles')
}

// create_depth_sets writes one scene-depth descriptor set per frame slot. The depth image is left in
// shader-read layout by the scene pass and samples with a nearest filter.
fn create_depth_sets(device &GpuDevice, pool vulkan.DescriptorPool,
	layout vulkan.DescriptorSetLayout, sampler vulkan.Sampler,
	views []vulkan.ImageView) ![]vulkan.DescriptorSet {
	mut sets := []vulkan.DescriptorSet{cap: views.len}
	mut ok := false
	defer {
		if !ok && sets.len > 0 {
			vulkan.free_descriptor_sets(device.handle, pool, u32(sets.len), unsafe { &sets[0] })
		}
	}
	for view in views {
		set := device.allocate_descriptor_set(pool, layout, 'window soft particles')!
		sets << set
		image_info := vulkan.DescriptorImageInfo{
			sampler:      sampler
			image_view:   view
			image_layout: .shader_read_only_optimal
		}
		write := vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          set
			dst_binding:      0
			descriptor_count: 1
			descriptor_type:  .combined_image_sampler
			p_image_info:     &image_info
		}
		vulkan.update_descriptor_sets(device.handle, 1, &write, 0, unsafe { nil })
	}
	ok = true
	return sets
}

// create_soft_pipeline builds a batch-textured pipeline that samples the scene depth from set 1 and
// fades its alpha where the card meets opaque geometry. Set 0 stays the ordinary texture layout, so a
// particle texture does not need a special descriptor. The pass has no depth attachment; the sampled
// depth does the occlusion test.
fn create_soft_pipeline(device &GpuDevice, target PipelineTarget,
	texture_layout vulkan.DescriptorSetLayout, depth_layout vulkan.DescriptorSetLayout,
	blend BlendMode) !Pipeline {
	vert_file := $embed_file('shaders/desktop/batch.vert.spv')
	frag_file := if blend_is_premultiplied(blend) {
		$embed_file('shaders/desktop/batch_soft_premul.frag.spv')
	} else {
		$embed_file('shaders/desktop/batch_soft.frag.spv')
	}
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
	bindings := [vulkan.VertexInputBindingDescription{
		binding:    0
		stride:     u32(sizeof(Vertex))
		input_rate: .vertex
	}]
	attributes := [
		vulkan.VertexInputAttributeDescription{
			location: 0
			binding:  0
			format:   .r32_g32_b32_sfloat
			offset:   0
		},
		vulkan.VertexInputAttributeDescription{
			location: 1
			binding:  0
			format:   .r32_g32_b32_a32_sfloat
			offset:   12
		},
		vulkan.VertexInputAttributeDescription{
			location: 2
			binding:  0
			format:   .r32_g32_sfloat
			offset:   28
		},
	]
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
		depth_compare_op:    vulkan.CompareOp.always
		stencil_test_enable: 0
	}
	blend_attachment := blend_state(blend)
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
	// The shader declares one 80-byte block, so both stages share one range. Each push call names
	// both stages: the bytes it writes must cover every stage of the range it overlaps.
	push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_vertex_bit | vulkan.shader_stage_fragment_bit
		offset:      0
		size:        u32(sizeof(Mat4) + 16)
	}
	set_layouts := [texture_layout, depth_layout]
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          u32(set_layouts.len)
		p_set_layouts:             unsafe { &set_layouts[0] }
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
	return device.create_graphics_pipeline(layout_ci, ci, 'window soft particles')!
}

// create_tonemap_layout creates the two-sampler descriptor layout the tonemap pass uses: the HDR
// scene colour and the ambient-occlusion image (a white 1x1 texture when SSAO is off).
fn create_tonemap_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	bindings := [
		vulkan.DescriptorSetLayoutBinding{
			binding:          0
			descriptor_type:  .combined_image_sampler
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_fragment_bit
		},
		vulkan.DescriptorSetLayoutBinding{
			binding:          1
			descriptor_type:  .combined_image_sampler
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_fragment_bit
		},
	]
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: u32(bindings.len)
		p_bindings:    unsafe { &bindings[0] }
	}
	return device.create_descriptor_set_layout(ci, 'window tonemap')
}

// create_tonemap_sets allocates and writes one tonemap descriptor set per scene colour view.
// ao holds one AO texture per view; a missing entry uses the white fallback, so the shader's AO tap
// returns 1.0 and the frame is unchanged.
fn create_tonemap_sets(device &GpuDevice, pool vulkan.DescriptorPool,
	layout vulkan.DescriptorSetLayout, sampler vulkan.Sampler, views []vulkan.ImageView,
	ao []Texture, fallback &Texture) ![]vulkan.DescriptorSet {
	mut sets := []vulkan.DescriptorSet{cap: views.len}
	mut ok := false
	defer {
		if !ok && sets.len > 0 {
			vulkan.free_descriptor_sets(device.handle, pool, u32(sets.len), unsafe { &sets[0] })
		}
	}
	for i, view in views {
		set := device.allocate_descriptor_set(pool, layout, 'window tonemap')!
		sets << set
		ao_view := if i < ao.len { ao[i].view } else { fallback.view }
		ao_sampler := if i < ao.len { ao[i].sampler } else { fallback.sampler }
		image_info := vulkan.DescriptorImageInfo{
			sampler:      sampler
			image_view:   view
			image_layout: .shader_read_only_optimal
		}
		ao_info := vulkan.DescriptorImageInfo{
			sampler:      ao_sampler
			image_view:   ao_view
			image_layout: .shader_read_only_optimal
		}
		writes := [
			vulkan.WriteDescriptorSet{
				s_type:           .write_descriptor_set
				dst_set:          set
				dst_binding:      0
				descriptor_count: 1
				descriptor_type:  .combined_image_sampler
				p_image_info:     &image_info
			},
			vulkan.WriteDescriptorSet{
				s_type:           .write_descriptor_set
				dst_set:          set
				dst_binding:      1
				descriptor_count: 1
				descriptor_type:  .combined_image_sampler
				p_image_info:     &ao_info
			},
		]
		vulkan.update_descriptor_sets(device.handle, u32(writes.len), &writes[0], 0, unsafe { nil })
	}
	ok = true
	return sets
}

// rebuild_window_tonemap_sets frees the current HDR tonemap sets and writes new ones. ao is empty
// when SSAO is off or unavailable; the sets then sample the renderer's 1x1 white texture.
fn (mut r Renderer) rebuild_window_tonemap_sets(ao []Texture) ! {
	if r.window_scene.tonemap_sets.len > 0 && r.descriptor_pool != vulkan.DescriptorPool(0) {
		vulkan.free_descriptor_sets(r.device.handle, r.descriptor_pool,
			u32(r.window_scene.tonemap_sets.len), unsafe { &r.window_scene.tonemap_sets[0] })
	}
	r.window_scene.tonemap_sets.clear()
	if r.window_scene.tonemap_layout == vulkan.DescriptorSetLayout(0) {
		return
	}
	views := if r.window_scene.samples > 1 {
		r.window_scene.resolve_views
	} else {
		r.window_scene.views
	}
	r.window_scene.tonemap_sets = create_tonemap_sets(r.device, r.descriptor_pool,
		r.window_scene.tonemap_layout, r.window_scene.sampler, views, ao, &r.white)!
}

// create_tonemap_pipeline builds the fullscreen tonemap pipeline for the window overlay pass.
fn create_tonemap_pipeline(device &GpuDevice, target PipelineTarget,
	set_layout vulkan.DescriptorSetLayout, shader PostFxShader) !Pipeline {
	mut vert_words := shader.vertex.clone()
	mut frag_words := shader.fragment.clone()
	if vert_words.len == 0 {
		vert_file := $embed_file('shaders/desktop/tonemap.vert.spv')
		vert_words = []u32{len: vert_file.len / 4}
		unsafe {
			vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		}
	}
	if frag_words.len == 0 {
		frag_file := $embed_file('shaders/desktop/tonemap.frag.spv')
		frag_words = []u32{len: frag_file.len / 4}
		unsafe {
			vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
		}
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
		depth_compare_op:    vulkan.CompareOp.always
		stencil_test_enable: 0
	}
	blend_attachment := vulkan.PipelineColorBlendAttachmentState{
		blend_enable:     0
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
	// exposure plus the post chain parameters; see postfx.v.
	push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_fragment_bit
		offset:      0
		size:        u32(sizeof(PostFxPush))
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
	return device.create_graphics_pipeline(layout_ci, ci, 'window tonemap')!
}

// destroy releases the window scene's images, views, descriptor sets, tonemap pipeline and overlay
// pipelines. Zero handles are skipped so partial creation can clean up safely.
fn (mut scene WindowScene) destroy(device &GpuDevice, descriptor_pool vulkan.DescriptorPool) {
	scene.tonemap_pipeline.destroy(device)
	scene.overlay_pipelines.destroy(device)
	// Free the soft descriptor sets while the depth views they reference are still alive.
	scene.soft.destroy(device, descriptor_pool)
	if scene.tonemap_sets.len > 0 && descriptor_pool != vulkan.DescriptorPool(0) {
		vulkan.free_descriptor_sets(device.handle, descriptor_pool, u32(scene.tonemap_sets.len),
			unsafe { &scene.tonemap_sets[0] })
	}
	for view in scene.views {
		if view != vulkan.ImageView(0) {
			vulkan.destroy_image_view(device.handle, view, unsafe { nil })
		}
	}
	for view in scene.resolve_views {
		if view != vulkan.ImageView(0) {
			vulkan.destroy_image_view(device.handle, view, unsafe { nil })
		}
	}
	for view in scene.depth_views {
		if view != vulkan.ImageView(0) {
			vulkan.destroy_image_view(device.handle, view, unsafe { nil })
		}
	}
	for i, image in scene.images {
		if image != vulkan.Image(0) {
			vulkan.destroy_image(device.handle, image, unsafe { nil })
		}
		if scene.memory[i] != vulkan.DeviceMemory(0) {
			device.free_memory(scene.memory[i])
		}
	}
	for i, image in scene.resolve_images {
		if image != vulkan.Image(0) {
			vulkan.destroy_image(device.handle, image, unsafe { nil })
		}
		if scene.resolve_memory[i] != vulkan.DeviceMemory(0) {
			device.free_memory(scene.resolve_memory[i])
		}
	}
	for i, image in scene.depth_images {
		if image != vulkan.Image(0) {
			vulkan.destroy_image(device.handle, image, unsafe { nil })
		}
		if scene.depth_memory[i] != vulkan.DeviceMemory(0) {
			device.free_memory(scene.depth_memory[i])
		}
	}
	if scene.sampler != vulkan.Sampler(0) {
		vulkan.destroy_sampler(device.handle, scene.sampler, unsafe { nil })
	}
	if scene.tonemap_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(device.handle, scene.tonemap_layout, unsafe { nil })
	}
}
