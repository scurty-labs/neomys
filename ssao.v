module neomys

import math
import neomys.vulkan

// The most AO taps a window pixel can use; the shader's kernel is sized for it.
const max_window_ssao_samples = 32

// Screen-space ambient occlusion settings. Radius and bias are in view-space units; intensity scales
// the darkening. `samples` is the tap count per pixel (1..max_window_ssao_samples): the window path
// rotates the kernel per pixel and its composite filter averages the residual noise. `full_resolution`
// computes AO at the swapchain's size instead of half of it, the HD mode for scenes whose contact
// occlusion spans only a few screen pixels. Both apply to the window path only; the single-sample
// target path runs its shader at the target's size.
pub struct SsaoSettings {
pub mut:
	radius          f32 = 0.45
	bias            f32 = 0.025
	intensity       f32 = 0.85
	samples         int = 16
	full_resolution bool
}

// Window SSAO computes AO into its own image (half the swapchain by default, the full size with
// SsaoSettings.full_resolution). On the HDR/PBR path the pass runs after a current-frame PBR depth
// prepass and before the scene; the PBR shader multiplies the image into IBL. The HDR path without
// PBR runs it after the scene and the tonemap multiplies it. On the legacy path it runs after the
// scene and a depth-aware composite multiplies it into the resolved colour. The frame is never read
// back to the CPU. The AO images follow the window attachment sets (frame slots, or swapchain images
// when the surface has fewer images than slots); recreate them with the swapchain.
struct WindowSsao {
mut:
	active bool
	// hdr is set when the pass feeds the HDR/PBR path instead of compositing into the swapchain.
	hdr                  bool
	ao_pass              PassIdentity
	composite_pass       PassIdentity
	ao_pipeline          vulkan.Pipeline
	ao_layout            vulkan.PipelineLayout
	composite_pipeline   vulkan.Pipeline
	composite_layout     vulkan.PipelineLayout
	composite_set_layout vulkan.DescriptorSetLayout
	ao_images            []vulkan.Image
	ao_memory            []vulkan.DeviceMemory
	ao_views             []vulkan.ImageView
	ao_textures          []Texture
	composite_sets       []vulkan.DescriptorSet
	depth_textures       []Texture
	pool                 vulkan.DescriptorPool
	settings             SsaoSettings
	tan_half             f32
	aspect               f32
	near                 f32
	far                  f32
	ao_width             u32
	ao_height            u32
}

struct SsaoImage {
mut:
	image  vulkan.Image
	memory vulkan.DeviceMemory
	view   vulkan.ImageView
}

// Loads the embedded window SSAO vertex, AO and composite SPIR-V modules as word arrays.
fn load_window_ssao_words() ([]u32, []u32, []u32) {
	vert_file := $embed_file('shaders/desktop/ssao_window.vert.spv')
	ao_file := $embed_file('shaders/desktop/ssao_window.frag.spv')
	composite_file := $embed_file('shaders/desktop/ssao_composite.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut ao_words := []u32{len: ao_file.len / 4}
	mut composite_words := []u32{len: composite_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(ao_words.data, voidptr(ao_file.data()), ao_file.len)
		vmemcpy(composite_words.data, voidptr(composite_file.data()), composite_file.len)
	}
	return vert_words, ao_words, composite_words
}

// Creates the two-sampler descriptor layout for the window composite: AO colour and MSAA depth.
fn create_window_ssao_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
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
	return device.create_descriptor_set_layout(ci, 'window SSAO')
}

// One set per window attachment set: binding 0 is the AO image, binding 1 the MSAA depth used for
// the depth-aware filter weights.
fn create_window_ssao_composite_sets(device &GpuDevice, pool vulkan.DescriptorPool,
	layout vulkan.DescriptorSetLayout, ao_textures []Texture,
	depth_textures []Texture) ![]vulkan.DescriptorSet {
	mut sets := []vulkan.DescriptorSet{len: ao_textures.len}
	for i in 0 .. ao_textures.len {
		set := device.allocate_descriptor_set(pool, layout, 'window SSAO')!
		sets[i] = set
		ao_info := vulkan.DescriptorImageInfo{
			sampler:      ao_textures[i].sampler
			image_view:   ao_textures[i].view
			image_layout: .shader_read_only_optimal
		}
		depth_info := vulkan.DescriptorImageInfo{
			sampler:      depth_textures[i].sampler
			image_view:   depth_textures[i].view
			image_layout: .shader_read_only_optimal
		}
		writes := [
			vulkan.WriteDescriptorSet{
				s_type:           .write_descriptor_set
				dst_set:          set
				dst_binding:      0
				descriptor_count: 1
				descriptor_type:  .combined_image_sampler
				p_image_info:     &ao_info
			},
			vulkan.WriteDescriptorSet{
				s_type:           .write_descriptor_set
				dst_set:          set
				dst_binding:      1
				descriptor_count: 1
				descriptor_type:  .combined_image_sampler
				p_image_info:     &depth_info
			},
		]
		vulkan.update_descriptor_sets(device.handle, u32(writes.len), &writes[0], 0, unsafe {
			nil
		})
	}
	return sets
}

// Builds a fullscreen SSAO or composite pipeline with the given shaders and optional multiply blend.
// It returns both the pipeline and its layout.
fn create_window_ssao_pipeline(device &GpuDevice, target PipelineTarget,
	set_layout vulkan.DescriptorSetLayout, vertex_words []u32, fragment_words []u32,
	blend bool) !(vulkan.Pipeline, vulkan.PipelineLayout) {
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
	// No vertex buffer: the vertex shader emits a fullscreen triangle from gl_VertexIndex.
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
		rasterization_samples: vulkan.sample_count_1_bit
	}
	depth_state := vulkan.PipelineDepthStencilStateCreateInfo{
		s_type:              .pipeline_depth_stencil_state_create_info
		depth_test_enable:   0
		depth_write_enable:  0
		depth_compare_op:    .always
		stencil_test_enable: 0
	}
	blend_attachment := vulkan.PipelineColorBlendAttachmentState{
		blend_enable:           if blend { vulkan.vk_true } else { u32(0) }
		src_color_blend_factor: if blend {
			vulkan.BlendFactor.dst_color
		} else {
			vulkan.BlendFactor.one
		}
		dst_color_blend_factor: vulkan.BlendFactor.zero
		color_blend_op:         .add
		src_alpha_blend_factor: vulkan.BlendFactor.zero
		dst_alpha_blend_factor: vulkan.BlendFactor.one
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
	push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_vertex_bit | vulkan.shader_stage_fragment_bit
		offset:      0
		size:        u32(16 * sizeof(f32))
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
	pipeline := device.create_graphics_pipeline(layout_ci, ci, 'window SSAO')!
	return pipeline.handle, pipeline.layout
}

// AO image extent for a swapchain extent: the full size with `full_resolution`, half of it otherwise,
// and never smaller than one texel per axis so a minimized window still has valid images.
// window_ao_extent returns the AO image size for a window: half the extent by default, or the full
// extent with full_resolution. It is pure, so tests can check the policy without a display.
pub fn window_ao_extent(width u32, height u32, full_resolution bool) (u32, u32) {
	mut ao_width := if full_resolution { width } else { width / 2 }
	mut ao_height := if full_resolution { height } else { height / 2 }
	if ao_width == 0 {
		ao_width = 1
	}
	if ao_height == 0 {
		ao_height = 1
	}
	return ao_width, ao_height
}

// Creates an AO image at ao_width x ao_height that the AO pass renders into and the composite samples.
fn create_window_ssao_ao_image(device &GpuDevice, width u32, height u32) !SsaoImage {
	ci := vulkan.ImageCreateInfo{
		s_type:         .image_create_info
		image_type:     .n2_d
		format:         vulkan.Format.r8_unorm
		extent:         vulkan.Extent3D{
			width:  width
			height: height
			depth:  1
		}
		mip_levels:     1
		array_layers:   1
		samples:        vulkan.sample_count_1_bit
		tiling:         .optimal
		usage:          vulkan.image_usage_color_attachment_bit | vulkan.image_usage_sampled_bit
		sharing_mode:   .exclusive
		initial_layout: .undefined
	}
	mut result := SsaoImage{}
	if vulkan.create_image(device.handle, &ci, unsafe { nil }, &result.image) != .success {
		return error('vkCreateImage (window SSAO) failed')
	}
	mut requirements := vulkan.MemoryRequirements{}
	vulkan.get_image_memory_requirements(device.handle, result.image, &requirements)
	memory_type := device.find_memory_type(requirements.memory_type_bits,
		vulkan.memory_property_device_local_bit)!
	result.memory = device.allocate_memory(requirements.size, memory_type) or {
		vulkan.destroy_image(device.handle, result.image, unsafe { nil })
		return error('vkAllocateMemory (window SSAO) failed')
	}
	if vulkan.bind_image_memory(device.handle, result.image, result.memory, 0) != .success {
		device.free_memory(result.memory)
		vulkan.destroy_image(device.handle, result.image, unsafe { nil })
		return error('vkBindImageMemory (window SSAO) failed')
	}
	view_ci := vulkan.ImageViewCreateInfo{
		s_type:            .image_view_create_info
		image:             result.image
		view_type:         .n2_d
		format:            vulkan.Format.r8_unorm
		subresource_range: vulkan.ImageSubresourceRange{
			aspect_mask: vulkan.image_aspect_color_bit
			level_count: 1
			layer_count: 1
		}
	}
	if vulkan.create_image_view(device.handle, &view_ci, unsafe { nil }, &result.view) != .success {
		device.free_memory(result.memory)
		vulkan.destroy_image(device.handle, result.image, unsafe { nil })
		return error('vkCreateImageView (window SSAO) failed')
	}
	return result
}

// Creates the window SSAO images, depth views, pipelines and composite sets for a 4x MSAA
// swapchain. It fails when the swapchain lacks the SSAO path.
fn create_window_ssao(r &Renderer, sc &Swapchain, ao_pass PassIdentity,
	composite_pass PassIdentity, settings SsaoSettings) !WindowSsao {
	if !sc.ssao_path || sc.samples != vulkan.sample_count_4_bit {
		return error('window SSAO needs a 4x MSAA swapchain')
	}
	mut ssao := WindowSsao{}
	mut ok := false
	defer {
		if !ok {
			ssao.destroy(r.device)
		}
	}
	ssao.pool = r.descriptor_pool
	ssao.ao_pass = ao_pass
	ssao.composite_pass = composite_pass
	ssao.settings = settings
	ssao.ao_width, ssao.ao_height = window_ao_extent(sc.extent.width, sc.extent.height,
		settings.full_resolution)

	ssao.create_ao_images(r)!
	for i in 0 .. r.window_attachments.attachment_count() {
		ssao.depth_textures << create_texture_view(r.device, r.descriptor_layout,
			r.window_attachments.depth_images[i],
			r.window_attachments.depth_views[i], sc.extent.width, sc.extent.height)!
	}
	vert_words, ao_words, composite_words := load_window_ssao_words()
	ao_target := pipeline_target(ssao.ao_pass, vulkan.Format.r8_unorm, .undefined, 1)
	ssao.ao_pipeline, ssao.ao_layout = create_window_ssao_pipeline(r.device, ao_target,
		r.descriptor_layout, vert_words, ao_words, false)!
	ssao.composite_set_layout = create_window_ssao_layout(r.device)!
	composite_target := pipeline_target(ssao.composite_pass, sc.format, .undefined, 1)
	ssao.composite_pipeline, ssao.composite_layout = create_window_ssao_pipeline(r.device,
		composite_target, ssao.composite_set_layout, vert_words, composite_words, true)!
	ssao.composite_sets = create_window_ssao_composite_sets(r.device, r.descriptor_pool,
		ssao.composite_set_layout, ssao.ao_textures, ssao.depth_textures)!
	ssao.tan_half = 0.7
	ssao.aspect = 1.6
	ssao.near = 0.1
	ssao.far = 500.0
	ssao.active = true
	ok = true
	return ssao
}

// Creates the AO pass for the HDR window path. There is no composite pass: the PBR shader samples
// the AO image for IBL, and the HDR path without PBR lets the tonemap multiply it.
fn create_window_ssao_hdr(r &Renderer, ao_pass PassIdentity, settings SsaoSettings) !WindowSsao {
	if !r.swapchain.ssao_path || r.swapchain.samples != vulkan.sample_count_4_bit {
		return error('window SSAO needs 4x MSAA')
	}
	mut ssao := WindowSsao{
		hdr: true
	}
	mut ok := false
	defer {
		if !ok {
			ssao.destroy(r.device)
		}
	}
	ssao.pool = r.descriptor_pool
	ssao.ao_pass = ao_pass
	ssao.settings = settings
	ssao.ao_width, ssao.ao_height = window_ao_extent(r.swapchain.extent.width,
		r.swapchain.extent.height, settings.full_resolution)
	count := r.window_scene.images.len
	ssao.create_ao_images_for(r, count)!
	for i in 0 .. count {
		ssao.depth_textures << create_texture_view(r.device, r.descriptor_layout,
			r.window_scene.depth_images[i], r.window_scene.depth_views[i],
			r.swapchain.extent.width, r.swapchain.extent.height)!
	}
	vert_words, ao_words, _ := load_window_ssao_words()
	ao_target := pipeline_target(ssao.ao_pass, vulkan.Format.r8_unorm, .undefined, 1)
	ssao.ao_pipeline, ssao.ao_layout = create_window_ssao_pipeline(r.device, ao_target,
		r.descriptor_layout, vert_words, ao_words, false)!
	ssao.tan_half = 0.7
	ssao.aspect = 1.6
	ssao.near = 0.1
	ssao.far = 500.0
	ssao.active = true
	ok = true
	return ssao
}

// Allocates the AO image for each window attachment set at the current ao_width/ao_height, plus the
// sampled views the AO and composite passes read.
fn (mut ssao WindowSsao) create_ao_images(r &Renderer) ! {
	ssao.create_ao_images_for(r, r.window_attachments.attachment_count())!
}

// create_ao_images_for allocates count AO images. The legacy path uses one per window attachment
// set; the HDR path uses one per frame slot, because the scene target owns the depth.
fn (mut ssao WindowSsao) create_ao_images_for(r &Renderer, count int) ! {
	for _ in 0 .. count {
		ao := create_window_ssao_ao_image(r.device, ssao.ao_width, ssao.ao_height)!
		ssao.ao_images << ao.image
		ssao.ao_memory << ao.memory
		ssao.ao_views << ao.view
		ssao.ao_textures << create_texture_view(r.device, r.descriptor_layout, ao.image, ao.view,
			ssao.ao_width, ssao.ao_height)!
	}
}

// Releases the AO colour targets. Their sampled views are not owned by the textures (the view is also
// handed to the composite pass), so the views, images and memory are freed here.
fn (mut ssao WindowSsao) destroy_ao_images(device &GpuDevice) {
	for mut texture in ssao.ao_textures {
		texture.destroy(device)
	}
	ssao.ao_textures.clear()
	for view in ssao.ao_views {
		if view != vulkan.ImageView(0) {
			vulkan.destroy_image_view(device.handle, view, unsafe { nil })
		}
	}
	for i, image in ssao.ao_images {
		if image != vulkan.Image(0) {
			vulkan.destroy_image(device.handle, image, unsafe { nil })
		}
		if ssao.ao_memory[i] != vulkan.DeviceMemory(0) {
			device.free_memory(ssao.ao_memory[i])
		}
	}
	ssao.ao_views.clear()
	ssao.ao_images.clear()
	ssao.ao_memory.clear()
}

// Releases every window SSAO image, view, texture, pipeline, layout and descriptor set, and marks the
// pass inactive.
fn (mut ssao WindowSsao) destroy(device &GpuDevice) {
	ssao.active = false
	// The getter reports 0x0 once nothing is allocated, not the last allocated size.
	ssao.ao_width = 0
	ssao.ao_height = 0
	if ssao.composite_sets.len > 0 && ssao.pool != vulkan.DescriptorPool(0) {
		vulkan.free_descriptor_sets(device.handle, ssao.pool, u32(ssao.composite_sets.len),
			unsafe { &ssao.composite_sets[0] })
	}
	ssao.composite_sets.clear()
	ssao.destroy_ao_images(device)
	for mut texture in ssao.depth_textures {
		texture.destroy(device)
	}
	ssao.depth_textures.clear()
	if ssao.ao_pipeline != vulkan.Pipeline(0) {
		vulkan.destroy_pipeline(device.handle, ssao.ao_pipeline, unsafe { nil })
	}
	if ssao.composite_pipeline != vulkan.Pipeline(0) {
		vulkan.destroy_pipeline(device.handle, ssao.composite_pipeline, unsafe { nil })
	}
	if ssao.ao_layout != vulkan.PipelineLayout(0) {
		device.destroy_pipeline_layout(ssao.ao_layout)
	}
	if ssao.composite_layout != vulkan.PipelineLayout(0) {
		device.destroy_pipeline_layout(ssao.composite_layout)
	}
	if ssao.composite_set_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(device.handle, ssao.composite_set_layout, unsafe {
			nil
		})
	}
	ssao.ao_pipeline = vulkan.Pipeline(0)
	ssao.composite_pipeline = vulkan.Pipeline(0)
	ssao.ao_layout = vulkan.PipelineLayout(0)
	ssao.composite_layout = vulkan.PipelineLayout(0)
	ssao.ao_pass = PassIdentity(0)
	ssao.composite_pass = PassIdentity(0)
	ssao.composite_set_layout = vulkan.DescriptorSetLayout(0)
}

// True when the renderer was created with RendererOptions.ssao and the swapchain could supply 4x
// MSAA. When this is false the renderer still works; the window SSAO pass is simply not recorded.
pub fn (r &Renderer) window_ssao_active() bool {
	return r.ssao_window.active
}

// Size of the window AO image the composite currently reads: the swapchain extent when
// SsaoSettings.full_resolution is set, half of it otherwise, and 0x0 while the pass is inactive.
pub fn (r &Renderer) window_ssao_ao_size() (u32, u32) {
	return r.ssao_window.ao_width, r.ssao_window.ao_height
}

// Sets the AO radius/bias/intensity for the window pass. The nature scene uses a larger radius than
// the close-up target example because its trees and rocks are metre-scale. Calling this while the
// pass is unavailable (4x MSAA missing) is a no-op, so scenes can keep one setup path.
pub fn (mut r Renderer) set_window_ssao(settings SsaoSettings) ! {
	if !r.options.ssao {
		return error('set_window_ssao needs a renderer created with RendererOptions.ssao')
	}
	// NaN fails every comparison, so it is rejected here instead of reaching the shader and poisoning
	// the kernel or the composite weights.
	if !(settings.radius > 0) || !(settings.bias >= 0) || !(settings.intensity >= 0) {
		return error('set_window_ssao needs a positive radius and a non-negative bias and intensity')
	}
	if settings.samples < 1 || settings.samples > max_window_ssao_samples {
		return error('set_window_ssao needs samples between 1 and ${max_window_ssao_samples}')
	}
	// A resolution change has to rebuild the AO images; the sample count is a push constant, so it only
	// needs the new settings. Call this outside a frame, as with any other swapchain-sized resource.
	if r.ssao_window.active && settings.full_resolution != r.ssao_window.settings.full_resolution {
		r.rebuild_window_ssao_ao(settings)!
		return
	}
	r.ssao_window.settings = settings
}

// Recreates the AO colour targets at the resolution the new settings ask for and re-points the
// per-attachment composite sets at them. The depth textures follow the attachments and stay as they
// are.
fn (mut r Renderer) rebuild_window_ssao_ao(settings SsaoSettings) ! {
	if !r.ssao_window.active {
		return
	}
	if r.ssao_window.hdr {
		// The tonemap sets point at the AO textures (white on the PBR path), so they are rebuilt
		// with the images.
		r.device.wait_idle()!
		r.device.clear_classic_framebuffers()
		r.ssao_window.destroy_ao_images(r.device)
		r.ssao_window.ao_width, r.ssao_window.ao_height = window_ao_extent(r.swapchain.extent.width, r.swapchain.extent.height, settings.full_resolution)
		r.ssao_window.create_ao_images_for(r, r.window_scene.images.len)!
		tonemap_ao := if r.options.pbr { []Texture{} } else { r.ssao_window.ao_textures }
		r.rebuild_window_tonemap_sets(tonemap_ao)!
		r.update_scene_ao_bindings()
		r.ssao_window.settings = settings
		return
	}
	sc := r.swapchain
	// Nothing may sample the old AO images while they are released.
	r.device.wait_idle()!
	r.device.clear_classic_framebuffers()
	if r.ssao_window.composite_sets.len > 0 && r.descriptor_pool != vulkan.DescriptorPool(0) {
		vulkan.free_descriptor_sets(r.device.handle, r.descriptor_pool,
			u32(r.ssao_window.composite_sets.len), unsafe { &r.ssao_window.composite_sets[0] })
	}
	r.ssao_window.composite_sets.clear()
	r.ssao_window.destroy_ao_images(r.device)
	r.ssao_window.ao_width, r.ssao_window.ao_height = window_ao_extent(sc.extent.width,
		sc.extent.height, settings.full_resolution)
	r.ssao_window.create_ao_images(r)!
	r.ssao_window.composite_sets = create_window_ssao_composite_sets(r.device,
		r.descriptor_pool, r.ssao_window.composite_set_layout, r.ssao_window.ao_textures,
		r.ssao_window.depth_textures)!
	r.ssao_window.settings = settings
}

// Camera projection values used to reconstruct view-space positions from the depth image.
pub fn (mut r Renderer) set_window_ssao_camera(tan_half_fov f32, aspect f32, near f32,
	far f32) ! {
	if !r.options.ssao {
		return error('set_window_ssao_camera needs a renderer created with RendererOptions.ssao')
	}
	if !math.is_finite(f64(tan_half_fov)) || !math.is_finite(f64(aspect))
		|| !math.is_finite(f64(near)) || !math.is_finite(f64(far)) || tan_half_fov <= 0
		|| aspect <= 0 || near <= 0 || far <= near {
		return error('set_window_ssao_camera needs a valid projection')
	}
	r.ssao_window.tan_half = tan_half_fov
	r.ssao_window.aspect = aspect
	r.ssao_window.near = near
	r.ssao_window.far = far
}

// Records the window SSAO pass. On HDR it writes only the AO image: the PBR path runs it after the
// current-frame depth prepass and before the scene, and the non-PBR path runs it after the scene so
// the tonemap can sample it. On the legacy path it runs after the scene and also composites the AO
// into the colour.
fn (mut r Renderer) record_window_ssao() ! {
	if !r.ssao_window.active {
		return
	}
	cmd := r.frames[r.frame_index].recorder.cmd
	if r.ssao_window.hdr {
		// AO pass only: the tonemap samples the AO image after this pass.
		if r.ssao_window.depth_textures.len != r.window_scene.images.len {
			return error('window SSAO depth images do not match the HDR scene')
		}
		frame_i := r.frame_index
		// The depth image is already shader-read: the PBR prepass leaves it there, and the non-PBR
		// scene pass leaves it there when AO follows. The pass therefore always reads current-frame
		// depth, never the previous frame's.
		ao_image := r.ssao_window.ao_images[frame_i]
		r.frames[frame_i].recorder.enter_attachments(PassImages{
			color: ao_image
		})
		r.frames[frame_i].recorder.begin_pass(DynamicAttachments{
			color_view:    r.ssao_window.ao_views[frame_i]
			color_layout:  .color_attachment_optimal
			color_format:  vulkan.Format.r8_unorm
			color_samples: vulkan.sample_count_1_bit
			area:          vulkan.Rect2D{
				offset: vulkan.Offset2D{}
				extent: vulkan.Extent2D{
					width:  r.ssao_window.ao_width
					height: r.ssao_window.ao_height
				}
			}
			clear_color:   [f32(1.0), 0.0, 0.0, 1.0]!
		})!
		vulkan.cmd_bind_pipeline(cmd, .graphics, r.ssao_window.ao_pipeline)
		depth_set := r.ssao_window.depth_textures[frame_i].descriptor
		vulkan.cmd_bind_descriptor_sets(cmd, .graphics, r.ssao_window.ao_layout, 0, 1,
			&depth_set, 0, unsafe { nil })
		ao_params := [
			[r.ssao_window.tan_half, r.ssao_window.aspect, r.ssao_window.near, r.ssao_window.far]!,
			[f32(r.ssao_window.ao_width), f32(r.ssao_window.ao_height), r.ssao_window.settings.radius,
				r.ssao_window.settings.bias]!,
			[f32(r.swapchain.extent.width), f32(r.swapchain.extent.height),
				r.ssao_window.settings.intensity, 0]!,
			[f32(r.ssao_window.settings.samples), 1, 0, 0]!,
		]!
		vulkan.cmd_push_constants(cmd, r.ssao_window.ao_layout, vulkan.shader_stage_vertex_bit |
			vulkan.shader_stage_fragment_bit, 0, u32(16 * sizeof(f32)),
			unsafe { voidptr(&ao_params[0][0]) })
		vulkan.cmd_draw(cmd, 3, 1, 0, 0)
		r.frames[frame_i].recorder.end_pass()
		r.frames[frame_i].recorder.leave_attachments(PassImages{
			color: ao_image
		}, .shader_read_only_optimal, .undefined)
		return
	}
	if r.ssao_window.depth_textures.len != r.window_attachments.attachment_count() {
		return error('window SSAO depth images do not match the window attachments')
	}
	image_index := int(r.image_index)
	// The acquired swapchain image is the composite target. The AO image and depth belong to the
	// window attachment set, which follows the frame slot (or the image when the fallback is on).
	set_index := r.window_attachments.attachment_index(r.frame_index, image_index)
	// The main pass leaves depth in shader-read layout; make its writes visible to the AO pass.
	r.frames[r.frame_index].recorder.sampled_depth_barrier(r.window_attachments.depth_images[set_index])

	// AO pass: the AO-sized colour target, with depth sampled by the shader.
	ao_image := r.ssao_window.ao_images[set_index]
	r.frames[r.frame_index].recorder.enter_attachments(PassImages{
		color: ao_image
	})
	ao_attachments := DynamicAttachments{
		color_view:    r.ssao_window.ao_views[set_index]
		color_layout:  .color_attachment_optimal
		color_format:  vulkan.Format.r8_unorm
		color_samples: vulkan.sample_count_1_bit
		area:          vulkan.Rect2D{
			offset: vulkan.Offset2D{}
			extent: vulkan.Extent2D{
				width:  r.ssao_window.ao_width
				height: r.ssao_window.ao_height
			}
		}
		clear_color:   [f32(1.0), 0.0, 0.0, 1.0]!
	}
	r.frames[r.frame_index].recorder.begin_pass(ao_attachments)!
	vulkan.cmd_bind_pipeline(cmd, .graphics, r.ssao_window.ao_pipeline)
	depth_set := r.ssao_window.depth_textures[set_index].descriptor
	vulkan.cmd_bind_descriptor_sets(cmd, .graphics, r.ssao_window.ao_layout, 0, 1, &depth_set,
		0, unsafe { nil })
	ao_params := [
		[r.ssao_window.tan_half, r.ssao_window.aspect, r.ssao_window.near, r.ssao_window.far]!,
		[f32(r.ssao_window.ao_width), f32(r.ssao_window.ao_height), r.ssao_window.settings.radius,
			r.ssao_window.settings.bias]!,
		[f32(r.swapchain.extent.width), f32(r.swapchain.extent.height), 0, 0]!,
		[f32(r.ssao_window.settings.samples), 0, 0, 0]!,
	]!
	vulkan.cmd_push_constants(cmd, r.ssao_window.ao_layout, vulkan.shader_stage_vertex_bit |
		vulkan.shader_stage_fragment_bit, 0, u32(16 * sizeof(f32)), unsafe { voidptr(&ao_params[0][0]) })
	vulkan.cmd_draw(cmd, 3, 1, 0, 0)
	r.frames[r.frame_index].recorder.end_pass()
	r.frames[r.frame_index].recorder.leave_attachments(PassImages{
		color: ao_image
	}, .shader_read_only_optimal, .undefined)

	// Composite pass: filter and upsample the AO image, multiplying it into the loaded scene colour.
	composite_attachments := DynamicAttachments{
		color_view:    r.swapchain.views[image_index]
		color_layout:  .color_attachment_optimal
		color_format:  r.swapchain.format
		color_samples: vulkan.sample_count_1_bit
		area:          vulkan.Rect2D{
			offset: vulkan.Offset2D{}
			extent: r.swapchain.extent
		}
		clear_color:   [f32(1.0), 0.0, 0.0, 1.0]!
		load_color:    true
	}
	r.frames[r.frame_index].recorder.begin_pass(composite_attachments)!
	vulkan.cmd_bind_pipeline(cmd, .graphics, r.ssao_window.composite_pipeline)
	composite_set := r.ssao_window.composite_sets[set_index]
	vulkan.cmd_bind_descriptor_sets(cmd, .graphics, r.ssao_window.composite_layout, 0, 1,
		&composite_set, 0, unsafe { nil })
	params := [
		[f32(r.swapchain.extent.width), f32(r.swapchain.extent.height), f32(r.ssao_window.ao_width),
			f32(r.ssao_window.ao_height)]!,
		[r.ssao_window.settings.intensity, r.ssao_window.settings.radius, r.ssao_window.near,
			r.ssao_window.far]!,
		[f32(0), 0, 0, 0]!,
		[f32(0), 0, 0, 0]!,
	]!
	vulkan.cmd_push_constants(cmd, r.ssao_window.composite_layout, vulkan.shader_stage_vertex_bit |
		vulkan.shader_stage_fragment_bit, 0, u32(16 * sizeof(f32)), unsafe { voidptr(&params[0][0]) })
	vulkan.cmd_draw(cmd, 3, 1, 0, 0)
	r.frames[r.frame_index].recorder.end_pass()
	r.frames[r.frame_index].recorder.leave_attachments(PassImages{
		color: r.swapchain.images[image_index]
	}, .present_src_khr, .undefined)
}

// Loads the embedded target-SSAO vertex and fragment SPIR-V modules as word arrays.
fn load_ssao_words() ([]u32, []u32) {
	vert_file := $embed_file('shaders/desktop/ssao.vert.spv')
	frag_file := $embed_file('shaders/desktop/ssao.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	return vert_words, frag_words
}

// Creates a post-pass pipeline that multiplies depth-derived AO into the loaded colour. It is built
// for target.post_pass, so it must be recreated if the target is recreated.
pub fn (mut r Renderer) create_ssao_pipeline(target &RenderTarget) !CustomPipeline {
	vert_words, frag_words := load_ssao_words()
	return r.create_custom_pipeline_for_target_post(target, vert_words, frag_words,
		CustomPipelineOptions{
			blend:       true
			blend_mode:  .multiply
			depth_test:  false
			depth_write: false
			cull_back:   false
		})
}

// Records SSAO into a target after its scene view has ended, without reading anything back: the
// target's colour is updated in place, so a later view can sample it as a texture. The caller
// supplies a fullscreen triangle mesh (positions in clip space), the pipeline from
// create_ssao_pipeline and the camera projection values used to render the scene.
pub fn (mut r Renderer) record_ssao(mut target RenderTarget, mesh &MeshHandle,
	pipeline &CustomPipeline, settings SsaoSettings, tan_half f32, aspect f32, near f32,
	far f32) ! {
	r.run_ssao(mut target, mesh, pipeline, settings, tan_half, aspect, near, far, false)!
}

// Applies SSAO to a target after its scene view has ended, like record_ssao, and also returns the
// target's pixels. That readback adds a submit, a wait and a full-image CPU copy, so prefer
// record_ssao when the result stays on the GPU.
pub fn (mut r Renderer) apply_ssao(mut target RenderTarget, mesh &MeshHandle,
	pipeline &CustomPipeline, settings SsaoSettings, tan_half f32, aspect f32, near f32,
	far f32) ![]u8 {
	return r.run_ssao(mut target, mesh, pipeline, settings, tan_half, aspect, near, far, true)
}

// Runs target SSAO as a post pass over a single-sample target with depth. It optionally reads the
// result back after recording.
fn (mut r Renderer) run_ssao(mut target RenderTarget, mesh &MeshHandle,
	pipeline &CustomPipeline, settings SsaoSettings, tan_half f32, aspect f32, near f32,
	far f32, readback bool) ![]u8 {
	if target.destroyed {
		return error('ssao: render target was destroyed')
	}
	if target.depth_format == .undefined {
		return error('ssao needs a target with depth')
	}
	if target.samples != 1 {
		return error('ssao needs a single-sample target')
	}
	mut view := r.create_target_post_view(target)!
	view.set_readback(readback)!
	r.begin_view(mut view)!
	params := [
		[tan_half, aspect, near, far]!,
		[f32(target.width), f32(target.height), settings.radius, settings.bias]!,
		[settings.intensity, 0, 0, 0]!,
		[f32(0), 0, 0, 0]!,
	]!
	r.draw_custom_textured_handle(mesh, params, &target.depth_texture, pipeline)!
	r.end_view(mut view)!
	return view.pixels()
}
