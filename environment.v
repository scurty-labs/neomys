module neomys

import math
import os
import neomys.vulkan

// Settings for generating an environment from the renderer's current sky or a loaded HDR source.
// Generation dispatches one GPU prefilter pass; the visible sky and the sky-generated environment
// radiance include the same GLSL function.
pub struct EnvironmentSettings {
pub mut:
	width     u32 = 64
	height    u32 = 32
	intensity f32 = 1.0
	rotation  f32 = 0.0
}

// A handle to environment resources owned by the renderer. It is safe to copy within that renderer;
// destroy it with destroy_environment for deterministic cleanup. A handle is rejected by any other
// renderer. Renderer destruction also releases a live environment, but the handle becomes stale. The
// handle carries the SH9 irradiance so set_environment does not need to read GPU state.
pub struct Environment {
pub:
	id         u64
	intensity  f32
	rotation   f32
	max_lod    f32
	irradiance [9][3]f32
mut:
	owner     u64
	destroyed bool
}

// The renderer owns these resources. Keeping textures here instead of in the public handle means a
// copied Environment can never free them twice, and renderer destruction releases any un-destroyed
// environment before the descriptor pool goes away.
struct EnvironmentResource {
mut:
	pool        vulkan.DescriptorPool
	prefiltered Texture
	brdf_lut    Texture
	descriptor  vulkan.DescriptorSet
	destroyed   bool
}

// Releases the descriptor pool, prefiltered map and BRDF LUT owned by one environment.
// Safe to call twice; renderer teardown uses it to free environments that were never destroyed.
fn (mut resource EnvironmentResource) destroy(device &GpuDevice) {
	if resource.destroyed {
		return
	}
	if resource.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(device.handle, resource.pool, unsafe { nil })
		resource.pool = vulkan.DescriptorPool(0)
		resource.descriptor = vulkan.DescriptorSet(0)
	}
	resource.prefiltered.destroy(device)
	resource.brdf_lut.destroy(device)
	resource.destroyed = true
}

struct GeneratedEnvironment {
mut:
	texture    Texture
	irradiance [9][3]f32
	max_lod    f32
}

struct EnvironmentCompute {
mut:
	pipeline vulkan.Pipeline
	layout   vulkan.PipelineLayout
}

// Destroys the compute pipeline and its layout after a bake or a failed creation.
// Safe to call on a zero value, so callers can defer it before every allocation succeeds.
fn (mut compute EnvironmentCompute) destroy(device &GpuDevice) {
	if compute.pipeline != vulkan.Pipeline(0) {
		vulkan.destroy_pipeline(device.handle, compute.pipeline, unsafe { nil })
		compute.pipeline = vulkan.Pipeline(0)
	}
	if compute.layout != vulkan.PipelineLayout(0) {
		device.destroy_pipeline_layout(compute.layout)
		compute.layout = vulkan.PipelineLayout(0)
	}
}

struct EnvironmentPush {
	width       u32
	height      u32
	word_offset u32
	roughness   f32
}

// Creates the environment descriptor layout: a prefiltered radiance map and a BRDF LUT.
// PBR shaders use this set for image-based lighting.
fn create_environment_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	mut bindings := []vulkan.DescriptorSetLayoutBinding{cap: 2}
	for slot in 0 .. 2 {
		bindings << vulkan.DescriptorSetLayoutBinding{
			binding:          u32(slot)
			descriptor_type:  .combined_image_sampler
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_fragment_bit
		}
	}
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: u32(bindings.len)
		p_bindings:    unsafe { &bindings[0] }
	}
	return device.create_descriptor_set_layout(ci, 'environment')
}

// Writes the environment descriptor set for one prefiltered map and LUT. The descriptor keeps both
// textures alive for as long as the environment handle exists.
fn write_environment_descriptor(device &GpuDevice, descriptor vulkan.DescriptorSet,
	prefiltered &Texture, brdf &Texture) {
	images := [
		vulkan.DescriptorImageInfo{
			sampler:      prefiltered.sampler
			image_view:   prefiltered.view
			image_layout: .shader_read_only_optimal
		},
		vulkan.DescriptorImageInfo{
			sampler:      brdf.sampler
			image_view:   brdf.view
			image_layout: .shader_read_only_optimal
		},
	]
	mut writes := []vulkan.WriteDescriptorSet{cap: 2}
	for i in 0 .. 2 {
		writes << vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          descriptor
			dst_binding:      u32(i)
			descriptor_count: 1
			descriptor_type:  .combined_image_sampler
			p_image_info:     unsafe { &images[i] }
		}
	}
	vulkan.update_descriptor_sets(device.handle, 2, unsafe { &writes[0] }, 0, unsafe { nil })
}

// Allocates and writes an environment descriptor from a caller-provided internal pool.
fn create_environment_descriptor(device &GpuDevice, pool vulkan.DescriptorPool,
	layout vulkan.DescriptorSetLayout, prefiltered &Texture, brdf &Texture) !vulkan.DescriptorSet {
	descriptor := device.allocate_descriptor_set(pool, layout, 'environment')!
	write_environment_descriptor(device, descriptor, prefiltered, brdf)
	return descriptor
}

// Allocates an environment descriptor with its own one-set pool, so live environments have no
// shared descriptor ceiling.
fn create_environment_descriptor_owned(device &GpuDevice, layout vulkan.DescriptorSetLayout,
	prefiltered &Texture, brdf &Texture) !OwnedDescriptorSet {
	sizes := [
		vulkan.DescriptorPoolSize{
			type_:            .combined_image_sampler
			descriptor_count: 2
		},
	]
	owned := device.create_owned_descriptor_set(sizes, layout, 'environment')!
	write_environment_descriptor(device, owned.set, prefiltered, brdf)
	return owned
}

// Creates the storage-buffer layout used by the environment prefilter compute shader.
// The shader writes every mip into this buffer before the texture copy.
fn create_environment_output_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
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
	return device.create_descriptor_set_layout(ci, 'environment output')
}

// Binds an output storage buffer to the prefilter compute shader.
// The size must cover every mip level, because the shader writes the whole chain in one dispatch.
fn create_environment_output_descriptor(device &GpuDevice, pool vulkan.DescriptorPool,
	layout vulkan.DescriptorSetLayout, buffer vulkan.Buffer, size u64) !vulkan.DescriptorSet {
	descriptor := device.allocate_descriptor_set(pool, layout, 'environment output')!
	info := vulkan.DescriptorBufferInfo{
		buffer: buffer
		offset: 0
		range:  size
	}
	write := vulkan.WriteDescriptorSet{
		s_type:           .write_descriptor_set
		dst_set:          descriptor
		dst_binding:      0
		descriptor_count: 1
		descriptor_type:  .storage_buffer
		p_buffer_info:    &info
	}
	vulkan.update_descriptor_sets(device.handle, 1, &write, 0, unsafe { nil })
	return descriptor
}

// Builds the common compute pipeline for environment prefiltering from SPIR-V words.
// It takes the source set and output set, so sky and HDR sources share one implementation.
fn create_environment_prefilter_pipeline(device &GpuDevice, first_layout vulkan.DescriptorSetLayout,
	output_layout vulkan.DescriptorSetLayout, words []u32) !EnvironmentCompute {
	module := device.create_shader_module(words)!
	defer {
		vulkan.destroy_shader_module(device.handle, module, unsafe { nil })
	}
	stage := vulkan.PipelineShaderStageCreateInfo{
		s_type:  .pipeline_shader_stage_create_info
		stage:   vulkan.shader_stage_compute_bit
		module_: module
		p_name:  vulkan.cstr('main')
	}
	set_layouts := [first_layout, output_layout]
	push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_compute_bit
		offset:      0
		size:        u32(sizeof(EnvironmentPush))
	}
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          2
		p_set_layouts:             unsafe { &set_layouts[0] }
		push_constant_range_count: 1
		p_push_constant_ranges:    &push_range
	}
	ci := vulkan.ComputePipelineCreateInfo{
		s_type: .compute_pipeline_create_info
		stage:  stage
	}
	pipeline := device.create_compute_pipeline(layout_ci, ci, 'environment prefilter')!
	return EnvironmentCompute{
		pipeline: pipeline.handle
		layout:   pipeline.layout
	}
}

// Builds the prefilter pipeline that reads the view's sky through the scene descriptor.
// Used by create_environment_from_sky to bake a visible sky into an environment map.
fn create_sky_environment_prefilter_pipeline(device &GpuDevice,
	scene_layout vulkan.DescriptorSetLayout, output_layout vulkan.DescriptorSetLayout) !EnvironmentCompute {
	file := $embed_file('shaders/desktop/environment_prefilter.comp.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	return create_environment_prefilter_pipeline(device, scene_layout, output_layout, words)
}

// Builds the prefilter pipeline that reads an uploaded equirectangular source texture.
// Used by load_environment_hdr after the Radiance image is decoded to RGBA16F.
fn create_source_environment_prefilter_pipeline(device &GpuDevice,
	source_layout vulkan.DescriptorSetLayout, output_layout vulkan.DescriptorSetLayout) !EnvironmentCompute {
	file := $embed_file('shaders/desktop/environment_prefilter_source.comp.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	return create_environment_prefilter_pipeline(device, source_layout, output_layout, words)
}

// Returns the number of mip levels needed to reach a 1x1 image.
// A full chain gives the PBR shader a roughness LOD for every sample.
fn environment_mip_levels(width u32, height u32) u32 {
	mut size := if width > height { width } else { height }
	mut levels := u32(1)
	for size > 1 {
		levels++
		size >>= 1
	}
	return levels
}

// Allocates the RGBA16F environment texture with a full mip chain, linear filtering and repeat wrap.
// The image is sampleable after the prefilter pass finishes.
fn create_environment_texture(device &GpuDevice, width u32, height u32, mip_levels u32) !Texture {
	format := texture_format(TextureOptions{
		format: .rgba16_sfloat
	})
	mut texture := Texture{
		width:      width
		height:     height
		mip_levels: mip_levels
		options:    TextureOptions{
			format:  .rgba16_sfloat
			filter:  .linear
			wrap:    .repeat
			mipmaps: true
		}
		format:     format
		owned:      true
	}
	mut ok := false
	defer {
		if !ok {
			texture.destroy(device)
		}
	}
	image_ci := vulkan.ImageCreateInfo{
		s_type:         .image_create_info
		image_type:     .n2_d
		format:         format
		extent:         vulkan.Extent3D{
			width:  width
			height: height
			depth:  1
		}
		mip_levels:     mip_levels
		array_layers:   1
		samples:        vulkan.sample_count_1_bit
		tiling:         .optimal
		usage:          vulkan.image_usage_sampled_bit | vulkan.image_usage_transfer_dst_bit
		sharing_mode:   .exclusive
		initial_layout: .undefined
	}
	if vulkan.create_image(device.handle, &image_ci, unsafe { nil }, &texture.image) != .success {
		return error('vkCreateImage (environment) failed')
	}
	mut requirements := vulkan.MemoryRequirements{}
	vulkan.get_image_memory_requirements(device.handle, texture.image, &requirements)
	memory_type := device.find_memory_type(requirements.memory_type_bits,
		vulkan.memory_property_device_local_bit)!
	texture.memory = device.allocate_memory(requirements.size, memory_type) or {
		return error('vkAllocateMemory (environment) failed')
	}
	if vulkan.bind_image_memory(device.handle, texture.image, texture.memory, 0) != .success {
		return error('vkBindImageMemory (environment) failed')
	}
	view_ci := vulkan.ImageViewCreateInfo{
		s_type:            .image_view_create_info
		image:             texture.image
		view_type:         .n2_d
		format:            format
		subresource_range: vulkan.ImageSubresourceRange{
			aspect_mask: vulkan.image_aspect_color_bit
			level_count: mip_levels
			layer_count: 1
		}
	}
	if vulkan.create_image_view(device.handle, &view_ci, unsafe { nil }, &texture.view) !=
		.success {
		return error('vkCreateImageView (environment) failed')
	}
	texture.sampler = create_texture_sampler(device, texture.options, mip_levels)!
	ok = true
	return texture
}

// Bakes an environment from the view's sky and sun settings.
// It creates a temporary scene descriptor and the sky prefilter pipeline, then runs the shared bake.
fn (mut r Renderer) generate_environment_prefiltered(view &View, settings EnvironmentSettings) !GeneratedEnvironment {
	output_layout := create_environment_output_layout(r.device)!
	defer {
		vulkan.destroy_descriptor_set_layout(r.device.handle, output_layout, unsafe { nil })
	}
	mut scene_buffer := r.create_host_buffer(u64(sizeof(SceneData)),
		vulkan.buffer_usage_uniform_buffer_bit)!
	defer {
		scene_buffer.destroy(r.device)
	}
	if scene_buffer.mapped == unsafe { nil } {
		return error('environment scene buffer was not mapped')
	}
	unsafe {
		vmemcpy(scene_buffer.mapped, &view.scene, int(sizeof(SceneData)))
	}
	mut tiles_buffer := r.create_host_buffer(light_tile_buffer_bytes(initial_light_tile_words),
		vulkan.buffer_usage_storage_buffer_bit)!
	defer {
		tiles_buffer.destroy(r.device)
	}
	mut lights_buffer := r.create_host_buffer(scene_light_buffer_bytes(initial_light_capacity),
		vulkan.buffer_usage_storage_buffer_bit)!
	defer {
		lights_buffer.destroy(r.device)
	}
	zero_tiles := [f32(0), 0, 0, 0]!
	if tiles_buffer.mapped != unsafe { nil } {
		unsafe {
			vmemcpy(tiles_buffer.mapped, &zero_tiles[0], int(light_tile_buffer_bytes(initial_light_tile_words)))
		}
	}
	scene_descriptor := create_scene_descriptor(r.device, r.descriptor_pool, r.scene_layout,
		scene_buffer.handle, tiles_buffer.handle, initial_light_tile_words, lights_buffer.handle,
		initial_light_capacity)!
	write_scene_ao(r.device, scene_descriptor, &r.white)
	defer {
		mut descriptor := scene_descriptor
		vulkan.free_descriptor_sets(r.device.handle, r.descriptor_pool, 1, &descriptor)
	}
	mut compute := create_sky_environment_prefilter_pipeline(r.device, r.scene_layout,
		output_layout)!
	defer {
		compute.destroy(r.device)
	}
	return r.generate_environment_prefiltered_with(settings, output_layout, scene_descriptor,
		compute)
}

// Bakes an environment from an already uploaded equirectangular source texture.
// The source texture is not retained; only the generated environment is returned.
fn (mut r Renderer) generate_environment_prefiltered_from_source(settings EnvironmentSettings,
	source &Texture) !GeneratedEnvironment {
	output_layout := create_environment_output_layout(r.device)!
	defer {
		vulkan.destroy_descriptor_set_layout(r.device.handle, output_layout, unsafe { nil })
	}
	mut compute := create_source_environment_prefilter_pipeline(r.device, r.descriptor_layout,
		output_layout)!
	defer {
		compute.destroy(r.device)
	}
	return r.generate_environment_prefiltered_with(settings, output_layout, source.descriptor,
		compute)
}

// Runs the shared environment bake: allocate output, dispatch every mip, copy to the image and read back mip 0.
// The readback feeds SH9 irradiance so diffuse IBL matches the prefiltered specular map.
fn (mut r Renderer) generate_environment_prefiltered_with(settings EnvironmentSettings,
	output_layout vulkan.DescriptorSetLayout, first_descriptor vulkan.DescriptorSet, compute EnvironmentCompute) !GeneratedEnvironment {
	mip_levels := environment_mip_levels(settings.width, settings.height)
	base_bytes := u64(settings.width) * u64(settings.height) * 8
	mut total_words := u32(0)
	mut mip_width := settings.width
	mut mip_height := settings.height
	for _ in 0 .. mip_levels {
		total_words += mip_width * mip_height * 2
		mip_width = if mip_width > 1 { mip_width / 2 } else { 1 }
		mip_height = if mip_height > 1 { mip_height / 2 } else { 1 }
	}

	mut output_buffer := r.create_device_buffer(u64(total_words) * 4,
		vulkan.buffer_usage_storage_buffer_bit | vulkan.buffer_usage_transfer_src_bit)!
	defer {
		output_buffer.destroy(r.device)
	}
	output_descriptor := create_environment_output_descriptor(r.device, r.descriptor_pool,
		output_layout, output_buffer.handle, u64(total_words) * 4)!
	defer {
		mut descriptor := output_descriptor
		vulkan.free_descriptor_sets(r.device.handle, r.descriptor_pool, 1, &descriptor)
	}

	mut readback := r.create_readback_buffer(base_bytes, vulkan.buffer_usage_transfer_dst_bit)!
	defer {
		readback.destroy(r.device)
	}

	mut texture := create_environment_texture(r.device, settings.width, settings.height, mip_levels)!
	mut texture_ok := false
	defer {
		if !texture_ok {
			texture.destroy(r.device)
		}
	}

	record_environment_prefilter(r, compute, first_descriptor, output_descriptor,
		output_buffer.handle, mut texture, settings.width, settings.height, mip_levels, total_words,
		readback)!

	pixels := []u8{len: int(base_bytes)}
	if readback.mapped == unsafe { nil } {
		return error('environment readback buffer was not mapped')
	}
	unsafe {
		vmemcpy(pixels.data, readback.mapped, int(base_bytes))
	}
	texture_ok = true
	return GeneratedEnvironment{
		texture:    texture
		irradiance: environment_irradiance_sh_from_half(settings.width, settings.height, pixels)
		max_lod:    f32(mip_levels - 1)
	}
}

// Records the one-shot compute work for an environment bake and waits for it to finish.
// Each mip gets its own roughness push constant; the base mip is also copied to the CPU readback buffer.
fn record_environment_prefilter(r Renderer, compute EnvironmentCompute,
	scene_descriptor vulkan.DescriptorSet, output_descriptor vulkan.DescriptorSet,
	output_buffer vulkan.Buffer, mut texture Texture, width u32, height u32, mip_levels u32,
	total_words u32, readback Buffer) ! {
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (environment) failed')
	}
	defer {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (environment) failed')
	}
	vulkan.cmd_bind_pipeline(cmd, .compute, compute.pipeline)
	sets := [scene_descriptor, output_descriptor]
	vulkan.cmd_bind_descriptor_sets(cmd, .compute, compute.layout, 0, 2, unsafe { &sets[0] }, 0,
		unsafe { nil })

	mut mip_width := width
	mut mip_height := height
	mut word_offset := u32(0)
	for level in 0 .. mip_levels {
		roughness := if mip_levels > 1 { f32(level) / f32(mip_levels - 1) } else { f32(0) }
		push := EnvironmentPush{
			width:       mip_width
			height:      mip_height
			word_offset: word_offset
			roughness:   roughness
		}
		vulkan.cmd_push_constants(cmd, compute.layout, vulkan.shader_stage_compute_bit, 0,
			u32(sizeof(EnvironmentPush)), unsafe { voidptr(&push) })
		vulkan.cmd_dispatch(cmd, (mip_width + 7) / 8, (mip_height + 7) / 8, 1)
		word_offset += mip_width * mip_height * 2
		mip_width = if mip_width > 1 { mip_width / 2 } else { 1 }
		mip_height = if mip_height > 1 { mip_height / 2 } else { 1 }
	}

	buffer_barrier := vulkan.BufferMemoryBarrier{
		s_type:                 .buffer_memory_barrier
		src_access_mask:        vulkan.access_shader_write_bit
		dst_access_mask:        vulkan.access_transfer_read_bit
		src_queue_family_index: vulkan.queue_family_ignored
		dst_queue_family_index: vulkan.queue_family_ignored
		buffer:                 output_buffer
		offset:                 0
		size:                   u64(total_words) * 4
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_compute_shader_bit,
		vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 1,
		&buffer_barrier, 0, unsafe { nil })

	image_range := vulkan.ImageSubresourceRange{
		aspect_mask:      vulkan.image_aspect_color_bit
		base_mip_level:   0
		level_count:      mip_levels
		base_array_layer: 0
		layer_count:      1
	}
	image_to_transfer := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   0
		dst_access_mask:   vulkan.access_transfer_write_bit
		old_layout:        .undefined
		new_layout:        .transfer_dst_optimal
		image:             texture.image
		subresource_range: image_range
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_top_of_pipe_bit,
		vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
		unsafe { nil }, 1, &image_to_transfer)

	mut copy_width := width
	mut copy_height := height
	mut buffer_offset := u64(0)
	for level in 0 .. mip_levels {
		region := vulkan.BufferImageCopy{
			buffer_offset:     buffer_offset
			image_subresource: vulkan.ImageSubresourceLayers{
				aspect_mask:      vulkan.image_aspect_color_bit
				mip_level:        level
				base_array_layer: 0
				layer_count:      1
			}
			image_extent:      vulkan.Extent3D{
				width:  copy_width
				height: copy_height
				depth:  1
			}
		}
		vulkan.cmd_copy_buffer_to_image(cmd, output_buffer, texture.image,
			.transfer_dst_optimal, 1, &region)
		buffer_offset += u64(copy_width) * u64(copy_height) * 8
		copy_width = if copy_width > 1 { copy_width / 2 } else { 1 }
		copy_height = if copy_height > 1 { copy_height / 2 } else { 1 }
	}
	base_copy := vulkan.BufferCopy{
		size: u64(width) * u64(height) * 8
	}
	vulkan.cmd_copy_buffer(cmd, output_buffer, readback.handle, 1, &base_copy)

	image_to_shader := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   vulkan.access_transfer_write_bit
		dst_access_mask:   vulkan.access_shader_read_bit
		old_layout:        .transfer_dst_optimal
		new_layout:        .shader_read_only_optimal
		image:             texture.image
		subresource_range: image_range
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_fragment_shader_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
		unsafe { nil }, 1, &image_to_shader)

	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (environment) failed')
	}
	r.device.submit_and_wait(cmd, 'environment')!
}

// Returns a stable owner token for this renderer.
// Environment handles use it to reject a destroy call from a different renderer.
fn environment_owner(r &Renderer) u64 {
	return u64(voidptr(r))
}

// Checks the environment resolution limits and rejects a negative intensity.
// Both sky and HDR bakes call it before allocating GPU resources.
fn validate_environment_settings(settings EnvironmentSettings) ! {
	if settings.width < 4 || settings.width > 512 || settings.height < 2 || settings.height > 256 {
		return error('environment width must be 4..512 and height 2..256')
	}
	if !math.is_finite(f64(settings.intensity)) || settings.intensity < 0 {
		return error('environment intensity must be finite and non-negative')
	}
	if !math.is_finite(f64(settings.rotation)) {
		return error('environment rotation must be finite')
	}
}

// Builds the BRDF LUT, descriptor set and renderer-owned resources for a generated environment.
// Returns the public handle with the requested intensity, rotation and baked SH9 irradiance.
fn (mut r Renderer) finish_environment(generated GeneratedEnvironment,
	settings EnvironmentSettings) !Environment {
	mut prefiltered := generated.texture
	mut ok := false
	defer {
		if !ok {
			prefiltered.destroy(r.device)
		}
	}
	mut brdf_data := []u8{len: 64 * 64 * 8}
	for y in 0 .. 64 {
		for x in 0 .. 64 {
			n_dot_v := (f32(x) + 0.5) / 64.0
			roughness := (f32(y) + 0.5) / 64.0
			ab := integrate_brdf(n_dot_v, roughness)
			write_half_rgba(mut brdf_data, (y * 64 + x) * 8, [ab[0], ab[1], 0.0]!, 1.0)
		}
	}
	mut brdf := create_texture_with_options(r.device, r.descriptor_layout, r.command_pool,
		mut r.staging, 64, 64, brdf_data.data, brdf_data.len, TextureOptions{
			format: .rgba16_sfloat
			filter: .linear
			wrap:   .clamp
		}, false)!
	defer {
		if !ok {
			brdf.destroy(r.device)
		}
	}
	descriptor := create_environment_descriptor_owned(r.device, r.environment_layout, &prefiltered,
		&brdf)!
	r.environment_next_id++
	id := r.environment_next_id
	r.environments[id] = EnvironmentResource{
		pool:        descriptor.pool
		prefiltered: prefiltered
		brdf_lut:    brdf
		descriptor:  descriptor.set
	}
	ok = true
	return Environment{
		id:         id
		owner:      environment_owner(&r)
		intensity:  settings.intensity
		rotation:   settings.rotation
		max_lod:    generated.max_lod
		irradiance: generated.irradiance
	}
}

// Generates a GGX-prefiltered equirectangular environment from the view's sky and sun and returns a
// renderer-owned handle. This is a setup operation: it waits for the GPU and is rejected while a
// frame is open.
pub fn (mut r Renderer) create_environment_from_sky(view &View, settings EnvironmentSettings) !Environment {
	r.check_owner_thread()
	if r.destroyed {
		return error('create_environment_from_sky called after destroy')
	}
	r.check_not_recording('create_environment_from_sky')!
	validate_environment_settings(settings)!
	generated := r.generate_environment_prefiltered(view, settings)!
	return r.finish_environment(generated, settings)
}

// Loads a Radiance RGBE (.hdr) equirectangular image and generates a GGX-prefiltered environment
// from its radiance. The decoded pixels are uploaded as RGBA16F and never exposed as a texture; only
// the environment handle is retained. This is a setup operation and is rejected while a frame is open.
pub fn (mut r Renderer) load_environment_hdr(path string, settings EnvironmentSettings) !Environment {
	r.check_owner_thread()
	if r.destroyed {
		return error('load_environment_hdr called after destroy')
	}
	r.check_not_recording('load_environment_hdr')!
	validate_environment_settings(settings)!
	image := read_hdr_rgba16f(path)!
	mut source := create_texture_with_options(r.device, r.descriptor_layout, r.command_pool,
		mut r.staging, image.width, image.height, image.pixels.data, image.pixels.len, TextureOptions{
			format: .rgba16_sfloat
			filter: .linear
			wrap:   .repeat
		}, true)!
	defer {
		source.destroy(r.device)
	}
	generated := r.generate_environment_prefiltered_from_source(settings, &source)!
	return r.finish_environment(generated, settings)
}

const hdr_max_dimension = 8192
const hdr_max_pixels = 4_194_304
const hdr_half_max = f32(65504.0)

struct HdrResolution {
	width  u32
	height u32
	flip_x bool
	flip_y bool
}

struct HdrImage {
	width  u32
	height u32
	pixels []u8
}

struct HdrReader {
mut:
	data   []u8
	cursor int
}

// Reads one header line from the Radiance data and advances the cursor.
// It strips a trailing carriage return and reports a truncated header instead of looping.
fn (mut reader HdrReader) next_line() !string {
	mut end := reader.cursor
	for end < reader.data.len && reader.data[end] != `\n` {
		end++
	}
	if end >= reader.data.len {
		return error('HDR: truncated header')
	}
	mut line := reader.data[reader.cursor..end].bytestr()
	if line.len > 0 && line[line.len - 1] == `\r` {
		line = line[..line.len - 1]
	}
	reader.cursor = end + 1
	return line
}

// Parses a Radiance resolution line such as '-Y 256 +X 512'.
// It records axis flips, checks both axes and rejects images above the size limits.
fn parse_hdr_resolution(line string) !HdrResolution {
	fields := line.fields()
	if fields.len != 4 {
		return error('HDR: expected a resolution line like "-Y 256 +X 512"')
	}
	mut width := u32(0)
	mut height := u32(0)
	mut flip_x := false
	mut flip_y := false
	for i := 0; i < 4; i += 2 {
		token := fields[i]
		if token.len != 2 || (token[0] != `+` && token[0] != `-`) {
			return error('HDR: invalid resolution axis "${token}"')
		}
		value := fields[i + 1].int()
		if value <= 0 || value > hdr_max_dimension {
			return error('HDR: invalid resolution value "${fields[i + 1]}"')
		}
		match token[1] {
			`Y` {
				height = u32(value)
				flip_y = token[0] == `+`
			}
			`X` {
				width = u32(value)
				flip_x = token[0] == `-`
			}
			else {
				return error('HDR: invalid resolution axis "${token}"')
			}
		}
	}
	if width == 0 || height == 0 {
		return error('HDR: resolution must contain both X and Y')
	}
	if u64(width) * u64(height) > hdr_max_pixels {
		return error('HDR: image is too large (${width}x${height})')
	}
	return HdrResolution{
		width:  width
		height: height
		flip_x: flip_x
		flip_y: flip_y
	}
}

// Radiance RGBE never encodes negative radiance, so only the upper half-float bound can overflow.
fn clamp_hdr_half(value f32) f32 {
	return if value > hdr_half_max { hdr_half_max } else { value }
}

// Converts one RGBE pixel to RGBA16F at the given byte offset.
// A zero exponent means black; other values are scaled and clamped to the half-float range.
fn write_hdr_pixel(mut pixels []u8, offset int, r u8, g u8, b u8, exponent u8) {
	if exponent == 0 {
		write_half_rgba(mut pixels, offset, [f32(0), 0, 0]!, 1.0)
		return
	}
	scale := f32(math.pow(2.0, f64(int(exponent) - 136)))
	write_half_rgba(mut pixels, offset, [clamp_hdr_half(f32(r) * scale),
		clamp_hdr_half(f32(g) * scale), clamp_hdr_half(f32(b) * scale)]!, 1.0)
}

// Loads a Radiance RGBE file and converts it to RGBA16F pixels.
// It supports flat and run-length scanlines plus both resolution orientations.
fn read_hdr_rgba16f(path string) !HdrImage {
	data := os.read_bytes(path) or { return error('HDR: cannot read ${path}') }
	mut reader := HdrReader{
		data: data
	}
	magic := reader.next_line()!
	if magic != '#?RADIANCE' && magic != '#?RGBE' {
		return error('HDR: ${path} is not a Radiance RGBE file')
	}
	mut format := ''
	for {
		line := reader.next_line()!
		if line == '' {
			break
		}
		if line.starts_with('FORMAT=') {
			format = line[7..]
		}
	}
	if format != '32-bit_rle_rgbe' {
		return error('HDR: ${path} uses unsupported format "${format}"')
	}
	resolution := parse_hdr_resolution(reader.next_line()!)!
	width := int(resolution.width)
	height := int(resolution.height)
	mut pixels := []u8{len: width * height * 8}
	mut channel := []u8{len: width * 4}
	for y in 0 .. height {
		mut rle := false
		if width >= 8 && width <= 32767 && reader.cursor + 4 <= data.len
			&& data[reader.cursor] == 2 && data[reader.cursor + 1] == 2 {
			encoded_width := (int(data[reader.cursor + 2]) << 8) | int(data[reader.cursor + 3])
			if encoded_width == width {
				reader.cursor += 4
				for c in 0 .. 4 {
					mut x := 0
					for x < width {
						if reader.cursor >= data.len {
							return error('HDR: truncated RLE scanline')
						}
						count := int(data[reader.cursor])
						reader.cursor++
						if count > 128 {
							run := count - 128
							if x + run > width || reader.cursor >= data.len {
								return error('HDR: invalid RLE run length')
							}
							value := data[reader.cursor]
							reader.cursor++
							for _ in 0 .. run {
								channel[c * width + x] = value
								x++
							}
						} else {
							if count == 0 || x + count > width || reader.cursor + count > data.len {
								return error('HDR: invalid RLE literal length')
							}
							for _ in 0 .. count {
								channel[c * width + x] = data[reader.cursor]
								reader.cursor++
								x++
							}
						}
					}
				}
				rle = true
			}
		}
		if !rle {
			if reader.cursor + width * 4 > data.len {
				return error('HDR: truncated scanline')
			}
			for x in 0 .. width {
				offset := reader.cursor + x * 4
				for c in 0 .. 4 {
					channel[c * width + x] = data[offset + c]
				}
			}
			reader.cursor += width * 4
		}
		// Both scanline forms fill `channel` as four planes, so decode them the same way.
		for x in 0 .. width {
			dst_x := if resolution.flip_x { width - 1 - x } else { x }
			dst_y := if resolution.flip_y { height - 1 - y } else { y }
			write_hdr_pixel(mut pixels, (dst_y * width + dst_x) * 8, channel[x],
				channel[width + x], channel[2 * width + x], channel[3 * width + x])
		}
	}
	return HdrImage{
		width:  u32(width)
		height: u32(height)
		pixels: pixels
	}
}

// Binds an environment for this view's PBR draws. The binding is per-view and persists across frames:
// another view keeps its own environment (or the black fallback), and this view keeps the environment
// until clear_environment or until the environment is destroyed. The handle stays valid until
// destroy_environment; the renderer owns the textures, descriptor pool and set.
pub fn (mut r Renderer) set_environment(mut view View, environment &Environment) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('set_environment called after destroy')
	}
	if environment.destroyed || environment.id == 0 {
		return error('set_environment: environment was destroyed')
	}
	if environment.owner != environment_owner(&r) {
		return error('set_environment: environment belongs to another renderer')
	}
	if environment.id !in r.environments {
		return error('set_environment: unknown environment handle')
	}
	view.environment_id = environment.id
	view.scene.environment_params = [environment.intensity, environment.rotation, environment.max_lod,
		1.0]!
	for i in 0 .. 9 {
		view.scene.irradiance_sh[i] = [environment.irradiance[i][0], environment.irradiance[i][1],
			environment.irradiance[i][2], 0.0]!
	}
}

// view_environment_descriptor resolves the IBL set a view samples. The descriptor is looked up by id
// when the frame is recorded, so a view that still names a destroyed environment binds the black
// fallback instead of a freed set.
fn (r &Renderer) view_environment_descriptor(view &View) vulkan.DescriptorSet {
	if view.environment_id == 0 {
		return r.default_environment_descriptor
	}
	resource := r.environments[view.environment_id] or {
		return r.default_environment_descriptor
	}
	return resource.descriptor
}

// Restores the black fallback environment and disables the IBL terms in the PBR shader.
pub fn (mut r Renderer) clear_environment(mut view View) {
	view.environment_id = 0
	view.scene.environment_params = [f32(0), 0, 0, 0]!
	for i in 0 .. 9 {
		view.scene.irradiance_sh[i] = [f32(0), 0, 0, 0]!
	}
}

// Releases the renderer-owned textures, descriptor pool and set for an environment. It waits for the GPU
// and is rejected while a frame is open or after renderer destruction. Views that still name the
// environment fall back to the black environment on their next frame instead of binding the freed set.
pub fn (mut r Renderer) destroy_environment(mut environment Environment) ! {
	r.check_owner_thread()
	if environment.destroyed {
		return
	}
	if r.destroyed {
		return error('destroy_environment called after renderer destroy')
	}
	r.check_not_recording('destroy_environment')!
	if environment.owner != environment_owner(&r) {
		return error('destroy_environment: environment belongs to another renderer')
	}
	mut resource := r.environments[environment.id] or {
		return error('destroy_environment: unknown environment handle')
	}
	r.device.wait_idle()!
	r.environments.delete(environment.id)
	resource.destroy(r.device)
	environment.destroyed = true
}

// Maps an equirectangular UV to a unit direction vector.
// The SH integrator uses it to weight each texel by its solid angle.
fn equirect_direction(u f32, v f32) [3]f32 {
	phi := (u - 0.5) * 2.0 * f32(math.pi)
	theta := v * f32(math.pi)
	sin_theta := f32(math.sin(f64(theta)))
	return [sin_theta * f32(math.cos(f64(phi))), f32(math.cos(f64(theta))),
		sin_theta * f32(math.sin(f64(phi)))]!
}

// Integrates an RGBA16F equirectangular image into nine SH9 irradiance coefficients.
// PBR diffuse IBL uses these coefficients without sampling the environment map.
fn environment_irradiance_sh_from_half(width u32, height u32, bytes []u8) [9][3]f32 {
	mut coefficients := [9][3]f32{}
	dtheta := f32(math.pi) / f32(height)
	dphi := 2.0 * f32(math.pi) / f32(width)
	for y in 0 .. height {
		v := (f32(y) + 0.5) / f32(height)
		theta := v * f32(math.pi)
		weight := f32(math.sin(f64(theta))) * dtheta * dphi
		for x in 0 .. width {
			offset := (int(y) * int(width) + int(x)) * 8
			color := [half_to_f32(u16(bytes[offset]) | (u16(bytes[offset + 1]) << 8)),
				half_to_f32(u16(bytes[offset + 2]) | (u16(bytes[offset + 3]) << 8)),
				half_to_f32(u16(bytes[offset + 4]) | (u16(bytes[offset + 5]) << 8))]!
			u := (f32(x) + 0.5) / f32(width)
			basis := sh_basis(equirect_direction(u, v))
			for i in 0 .. 9 {
				coefficients[i][0] += color[0] * basis[i] * weight
				coefficients[i][1] += color[1] * basis[i] * weight
				coefficients[i][2] += color[2] * basis[i] * weight
			}
		}
	}
	weights := [f32(math.pi), 2.0 * f32(math.pi) / 3.0, 2.0 * f32(math.pi) / 3.0,
		2.0 * f32(math.pi) / 3.0, f32(math.pi) / 4.0, f32(math.pi) / 4.0, f32(math.pi) / 4.0,
		f32(math.pi) / 4.0, f32(math.pi) / 4.0]
	for i in 0 .. 9 {
		for channel in 0 .. 3 {
			coefficients[i][channel] *= weights[i]
		}
	}
	return coefficients
}

// Evaluates the nine real spherical-harmonic basis functions for a direction.
// The result is used to project radiance into SH9.
fn sh_basis(direction [3]f32) [9]f32 {
	x := direction[0]
	y := direction[1]
	z := direction[2]
	return [0.282095, 0.488603 * y, 0.488603 * z, 0.488603 * x, 1.092548 * x * y, 1.092548 * y * z,
		0.315392 * (3.0 * z * z - 1.0), 1.092548 * x * z, 0.546274 * (x * x - y * y)]!
}

// Integrates the split-sum BRDF for one N dot V and roughness pair.
// The two outputs form the BRDF LUT that scales specular IBL.
fn integrate_brdf(n_dot_v f32, roughness f32) [2]f32 {
	v := [f32(math.sqrt(f64(1.0 - n_dot_v * n_dot_v))), 0.0, n_dot_v]!
	mut a := f32(0)
	mut b := f32(0)
	sample_count := 64
	for i in 0 .. sample_count {
		xi := (f32(i) + 0.5) / f32(sample_count)
		yi := f32((i * 37) % sample_count) / f32(sample_count)
		h := importance_sample_ggx(xi, yi, roughness)
		dot_vh := v[0] * h[0] + v[1] * h[1] + v[2] * h[2]
		l := [2.0 * dot_vh * h[0] - v[0], 2.0 * dot_vh * h[1] - v[1], 2.0 * dot_vh * h[2] - v[2]]!
		if l[2] <= 0 {
			continue
		}
		n_dot_l := l[2]
		n_dot_h := if h[2] > 0 { h[2] } else { 0 }
		v_dot_h := if dot_vh > 0 { dot_vh } else { 0 }
		k := roughness * roughness * 0.5
		g1_v := n_dot_v / (n_dot_v * (1.0 - k) + k)
		g1_l := n_dot_l / (n_dot_l * (1.0 - k) + k)
		g_vis := g1_v * g1_l * v_dot_h / (n_dot_h * n_dot_v)
		fc := f32(math.pow(f64(1.0 - v_dot_h), 5.0))
		a += (1.0 - fc) * g_vis
		b += fc * g_vis
	}
	return [a / f32(sample_count), b / f32(sample_count)]!
}

// Samples a GGX half vector from two uniform inputs and a roughness value.
// The BRDF integrator uses it to build the split-sum lookup table.
fn importance_sample_ggx(xi f32, yi f32, roughness f32) [3]f32 {
	a := roughness * roughness
	phi := 2.0 * f32(math.pi) * xi
	cos_theta := f32(math.sqrt(f64((1.0 - yi) / (1.0 + (a * a - 1.0) * yi))))
	sin_theta := f32(math.sqrt(f64(1.0 - cos_theta * cos_theta)))
	return [sin_theta * f32(math.cos(f64(phi))), sin_theta * f32(math.sin(f64(phi))), cos_theta]!
}

// Writes three colour floats and alpha as four half floats at a byte offset.
// Environment and BRDF textures use it to pack RGBA16F data for upload.
fn write_half_rgba(mut bytes []u8, offset int, color [3]f32, alpha f32) {
	values := [color[0], color[1], color[2], alpha]
	for i in 0 .. 4 {
		half := f32_to_half(values[i])
		bytes[offset + i * 2] = u8(half & 0xff)
		bytes[offset + i * 2 + 1] = u8(half >> 8)
	}
}

// Converts a 32-bit float to IEEE half-float bits.
// It handles infinities, overflow, subnormals and underflow for RGBA16F uploads.
fn f32_to_half(value f32) u16 {
	bits := math.f32_bits(value)
	sign := u16((bits >> 16) & 0x8000)
	exponent := int((bits >> 23) & 0xff)
	mut mantissa := bits & 0x7fffff
	if exponent == 0xff {
		return sign | u16(0x7c00) | u16(mantissa >> 13)
	}
	mut half_exponent := exponent - 127 + 15
	if half_exponent >= 31 {
		return sign | u16(0x7c00)
	}
	if half_exponent <= 0 {
		if half_exponent < -10 {
			return sign
		}
		mantissa = (mantissa | 0x800000) >> u32(1 - half_exponent)
		return sign | u16(mantissa >> 13)
	}
	return sign | u16(u32(half_exponent) << 10) | u16(mantissa >> 13)
}
