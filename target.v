module neomys

import math
import neomys.vulkan

// RenderTargetOptions configures an offscreen target: colour format, sample count, depth allocation
// and preallocated CPU readback.
pub struct RenderTargetOptions {
pub mut:
	color_format TextureFormat = .rgba8_unorm
	samples      u32           = 1
	// depth allocates the depth image and depth_texture. False skips both; 3D draws then run without
	// depth testing, and SSAO rejects the target.
	depth bool = true
	// readback preallocates the CPU readback buffer. False allocates it on the first readback, so a
	// target that is only sampled never pays for the buffer.
	readback bool = true
}

// An offscreen colour + depth target. Rendering into one never acquires or presents a swapchain
// image: a target view's end_view submits the frame, waits for it and stores its pixels. `texture`
// exposes the resolved colour image as a regular sampler, so a target can be drawn into one pass and
// sampled in a later one. `depth_texture` exposes the single-sample depth for post effects; a post
// view (create_target_post_view) starts a colour-loading post pass that can sample it.
//
// Creation clears the colour and depth images once and leaves them in their sampleable layouts, so a
// target used only as a post destination is valid without an empty scene view first. The colour clear
// is transparent black and depth clears to 1.0. With samples > 1, the target adds multisampled
// colour and depth attachments and resolves into the sampled colour image.
pub struct RenderTarget {
pub:
	width        u32
	height       u32
	samples      u32
	color_format TextureFormat
pub mut:
	// The resolved colour image as a sampler; use it with set_texture/draw_mesh_textured.
	texture Texture
	// Camera depth as a sampler for post effects. Owns only its sampler and descriptor; the image
	// belongs to this target and is valid until destroy_render_target.
	depth_texture Texture
mut:
	image               vulkan.Image
	memory              vulkan.DeviceMemory
	view                vulkan.ImageView
	msaa_image          vulkan.Image
	msaa_memory         vulkan.DeviceMemory
	msaa_view           vulkan.ImageView
	depth_image         vulkan.Image
	depth_memory        vulkan.DeviceMemory
	depth_view          vulkan.ImageView
	pass                PassIdentity
	post_pass           PassIdentity
	depth_format        vulkan.Format
	pipeline_cache      PipelineCache
	readback            Buffer
	resource_id         u64
	resource_generation u64
	destroyed           bool
}

// token returns this target's generation-checked resource token, so stale handles are rejected after
// the target is destroyed.
fn (t &RenderTarget) token() ResourceToken {
	return ResourceToken{
		id:         t.resource_id
		generation: t.resource_generation
	}
}

// create_render_target allocates the colour image, optional MSAA and depth images, pipeline cache and
// optional readback buffer for an offscreen pass. It validates formats and sample counts before
// creating anything, so a failed request leaves no partial target behind.
fn create_render_target(device &GpuDevice, allocator voidptr,
	descriptor_layout vulkan.DescriptorSetLayout, scene_layout vulkan.DescriptorSetLayout,
	depth_format vulkan.Format, width u32, height u32, samples u32,
	color_format TextureFormat, depth bool, readback bool, pass PassIdentity,
	post_pass PassIdentity) !RenderTarget {
	if width == 0 || height == 0 {
		return error('render target needs a positive size')
	}
	if color_format !in [TextureFormat.rgba8_unorm, .rgba8_srgb, .rgba16_sfloat] {
		return error('render target colour format ${color_format} is not supported')
	}
	if samples != 1 && samples != 2 && samples != 4 && samples != 8 {
		return error('render target sample count must be 1, 2, 4 or 8')
	}
	format := texture_format(TextureOptions{
		format: color_format
	})
	mut format_properties := vulkan.FormatProperties{}
	vulkan.get_physical_device_format_properties(device.physical, format, &format_properties)
	required := vulkan.format_feature_color_attachment_bit |
		vulkan.format_feature_sampled_image_bit | vulkan.format_feature_transfer_src_bit
	if format_properties.optimal_tiling_features & required != required {
		return error('render target colour format ${color_format} lacks colour, sample or transfer support')
	}
	mut properties := vulkan.PhysicalDeviceProperties{}
	vulkan.get_physical_device_properties(device.physical, &properties)
	if properties.limits.framebuffer_color_sample_counts & samples == 0 {
		return error('${samples}x colour samples are not supported by this device')
	}
	if depth && properties.limits.framebuffer_depth_sample_counts & samples == 0 {
		return error('${samples}x depth samples are not supported by this device')
	}
	mut target := RenderTarget{
		width:        width
		height:       height
		samples:      samples
		color_format: color_format
		depth_format: if depth { depth_format } else { vulkan.Format.undefined }
		pass:         pass
	}
	mut ok := false
	defer {
		if !ok {
			target.destroy(device)
		}
	}
	// Resolve image (also the colour image when samples == 1). It stays sampleable between passes.
	image_ci := vulkan.ImageCreateInfo{
		s_type:         .image_create_info
		image_type:     .n2_d
		format:         format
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
			vulkan.image_usage_transfer_src_bit | vulkan.image_usage_sampled_bit |
			vulkan.image_usage_transfer_dst_bit
		sharing_mode:   .exclusive
		initial_layout: .undefined
	}
	if vulkan.create_image(device.handle, &image_ci, unsafe { nil }, &target.image) != .success {
		return error('vkCreateImage (render target) failed')
	}
	mut requirements := vulkan.MemoryRequirements{}
	vulkan.get_image_memory_requirements(device.handle, target.image, &requirements)
	memory_type := device.find_memory_type(requirements.memory_type_bits,
		vulkan.memory_property_device_local_bit)!
	target.memory = device.allocate_image_memory(requirements, memory_type, target.image)!
	view_ci := vulkan.ImageViewCreateInfo{
		s_type:            .image_view_create_info
		image:             target.image
		view_type:         .n2_d
		format:            format
		subresource_range: vulkan.ImageSubresourceRange{
			aspect_mask: vulkan.image_aspect_color_bit
			level_count: 1
			layer_count: 1
		}
	}
	if vulkan.create_image_view(device.handle, &view_ci, unsafe { nil }, &target.view) !=
		.success {
		return error('vkCreateImageView (render target) failed')
	}
	if samples > 1 {
		msaa_ci := vulkan.ImageCreateInfo{
			s_type:         .image_create_info
			image_type:     .n2_d
			format:         format
			extent:         vulkan.Extent3D{
				width:  width
				height: height
				depth:  1
			}
			mip_levels:     1
			array_layers:   1
			samples:        samples
			tiling:         .optimal
			usage:          vulkan.image_usage_color_attachment_bit
			sharing_mode:   .exclusive
			initial_layout: .undefined
		}
		if vulkan.create_image(device.handle, &msaa_ci, unsafe { nil }, &target.msaa_image) !=
			.success {
			return error('vkCreateImage (render target MSAA) failed')
		}
		mut msaa_requirements := vulkan.MemoryRequirements{}
		vulkan.get_image_memory_requirements(device.handle, target.msaa_image, &msaa_requirements)
		msaa_type := device.find_memory_type(msaa_requirements.memory_type_bits,
			vulkan.memory_property_device_local_bit)!
		target.msaa_memory = device.allocate_image_memory(msaa_requirements, msaa_type,
			target.msaa_image)!
		msaa_view_ci := vulkan.ImageViewCreateInfo{
			s_type:            .image_view_create_info
			image:             target.msaa_image
			view_type:         .n2_d
			format:            format
			subresource_range: vulkan.ImageSubresourceRange{
				aspect_mask: vulkan.image_aspect_color_bit
				level_count: 1
				layer_count: 1
			}
		}
		if vulkan.create_image_view(device.handle, &msaa_view_ci, unsafe { nil },
			&target.msaa_view) != .success {
			return error('vkCreateImageView (render target MSAA) failed')
		}
	}
	if depth {
		create_target_depth(device, mut target, depth_format, width, height, samples)!
	}
	pipeline_contract := pipeline_target(target.pass, format, target.depth_format, samples)
	precompile_pipelines(mut target.pipeline_cache, device, pipeline_contract, descriptor_layout,
		scene_layout, legacy_world_pipeline_kinds())!

	target.texture = create_texture_view_format(device, descriptor_layout, target.image, target.view,
		width, height, color_format)!
	if depth {
		target.depth_texture = create_texture_view(device, descriptor_layout, target.depth_image,
			target.depth_view, width, height)!
	}
	if color_format != .rgba16_sfloat {
		target.post_pass = post_pass
	}
	if readback {
		target.readback = device.create_readback_buffer_with_allocator(allocator, u64(width) * u64(height) * u64(texture_format_bytes_per_pixel(color_format)), vulkan.buffer_usage_transfer_dst_bit)!
	}
	initialize_target_images(device, &target, depth)!
	ok = true
	return target
}

// create_target_depth creates the sampleable depth image and view used for depth testing and SSAO on
// an offscreen target.
fn create_target_depth(device &GpuDevice, mut target RenderTarget, depth_format vulkan.Format,
	width u32, height u32, samples u32) ! {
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
			vulkan.image_usage_sampled_bit | vulkan.image_usage_transfer_dst_bit
		sharing_mode:   .exclusive
		initial_layout: .undefined
	}
	if vulkan.create_image(device.handle, &depth_ci, unsafe { nil }, &target.depth_image) !=
		.success {
		return error('vkCreateImage (render target depth) failed')
	}
	mut depth_requirements := vulkan.MemoryRequirements{}
	vulkan.get_image_memory_requirements(device.handle, target.depth_image, &depth_requirements)
	depth_type := device.find_memory_type(depth_requirements.memory_type_bits,
		vulkan.memory_property_device_local_bit)!
	target.depth_memory = device.allocate_image_memory(depth_requirements, depth_type,
		target.depth_image)!
	depth_view_ci := vulkan.ImageViewCreateInfo{
		s_type:            .image_view_create_info
		image:             target.depth_image
		view_type:         .n2_d
		format:            depth_format
		subresource_range: vulkan.ImageSubresourceRange{
			aspect_mask: vulkan.image_aspect_depth_bit
			level_count: 1
			layer_count: 1
		}
	}
	if vulkan.create_image_view(device.handle, &depth_view_ci, unsafe { nil }, &target.depth_view) !=
		.success {
		return error('vkCreateImageView (render target depth) failed')
	}
}

// ensure_readback allocates the target's CPU readback buffer on first use. A target created with
// readback:false pays nothing until pixels are requested.
fn (mut t RenderTarget) ensure_readback(device &GpuDevice, allocator voidptr) ! {
	if t.readback.handle != vulkan.Buffer(0) {
		return
	}
	t.readback = device.create_readback_buffer_with_allocator(allocator, u64(t.width) * u64(t.height) * u64(texture_format_bytes_per_pixel(t.color_format)), vulkan.buffer_usage_transfer_dst_bit)!
}

// Target images start from UNDEFINED, but the post scope loads colour from SHADER_READ_ONLY. A target
// never rendered into would still be UNDEFINED when its post scope starts, so creation clears both
// images once and leaves them sampleable. This is also the initial contents a post scope loads:
// transparent black for colour and 1.0 for depth.
fn initialize_target_images(device &GpuDevice, target &RenderTarget, depth bool) ! {
	pool := create_command_pool(device)!
	defer {
		vulkan.destroy_command_pool(device.handle, pool, unsafe { nil })
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (render target init) failed')
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (render target init) failed')
	}
	color_range := vulkan.ImageSubresourceRange{
		aspect_mask: vulkan.image_aspect_color_bit
		level_count: 1
		layer_count: 1
	}
	color_to_clear := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		dst_access_mask:   vulkan.access_transfer_write_bit
		old_layout:        .undefined
		new_layout:        .transfer_dst_optimal
		image:             target.image
		subresource_range: color_range
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_top_of_pipe_bit,
		vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
		unsafe { nil }, 1, &color_to_clear)
	color := vulkan.ClearColorValue{
		float32: [f32(0.0), 0.0, 0.0, 0.0]!
	}
	vulkan.cmd_clear_color_image(cmd, target.image, .transfer_dst_optimal, &color, 1,
		&color_range)
	color_to_sampled := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   vulkan.access_transfer_write_bit
		dst_access_mask:   vulkan.access_shader_read_bit
		old_layout:        .transfer_dst_optimal
		new_layout:        .shader_read_only_optimal
		image:             target.image
		subresource_range: color_range
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_fragment_shader_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
		unsafe { nil }, 1, &color_to_sampled)
	if depth {
		initialize_target_depth(cmd, target)
	}
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (render target init) failed')
	}
	device.submit_and_wait(cmd, 'render target init')!
}

// initialize_target_depth clears the depth image to 1.0 and leaves it sampleable, so a target that is
// never drawn into still has valid depth for a post pass.
fn initialize_target_depth(cmd vulkan.CommandBuffer, target &RenderTarget) {
	depth_range := vulkan.ImageSubresourceRange{
		aspect_mask: vulkan.image_aspect_depth_bit
		level_count: 1
		layer_count: 1
	}
	depth_to_clear := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		dst_access_mask:   vulkan.access_transfer_write_bit
		old_layout:        .undefined
		new_layout:        .transfer_dst_optimal
		image:             target.depth_image
		subresource_range: depth_range
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_top_of_pipe_bit,
		vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
		unsafe { nil }, 1, &depth_to_clear)
	depth := vulkan.ClearDepthStencilValue{
		depth:   1.0
		stencil: 0
	}
	vulkan.cmd_clear_depth_stencil_image(cmd, target.depth_image, .transfer_dst_optimal,
		&depth, 1, &depth_range)
	depth_to_sampled := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   vulkan.access_transfer_write_bit
		dst_access_mask:   vulkan.access_shader_read_bit
		old_layout:        .transfer_dst_optimal
		new_layout:        .shader_read_only_optimal
		image:             target.depth_image
		subresource_range: depth_range
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_fragment_shader_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
		unsafe { nil }, 1, &depth_to_sampled)
}

// aces_tonemap applies the ACES fitted curve to one linear HDR value. It keeps CPU readback
// consistent with the GPU tonemap shader.
fn aces_tonemap(value f32) f32 {
	v := if value > 0 { value } else { f32(0) }
	return v * (2.51 * v + 0.03) / (v * (2.43 * v + 0.59) + 0.14)
}

// srgb_encode converts one linear value to an 8-bit-ready sRGB value with the standard transfer
// curve.
fn srgb_encode(value f32) f32 {
	v := if value > 1 {
		f32(1)
	} else if value > 0 {
		value
	} else {
		f32(0)
	}
	if v <= 0.0031308 {
		return 12.92 * v
	}
	return f32(1.055 * math.pow(f64(v), 1.0 / 2.4) - 0.055)
}

// ldr_clear_color applies the same exposure, ACES curve and sRGB encoding as the direct-LDR window
// shader to a linear clear colour. It keeps the swapchain clear consistent with the HDR tonemap
// path, where the clear is tonemapped together with the scene.
fn ldr_clear_color(clear [4]f32, ev100 f32) [4]f32 {
	exposure := exposure_scale(ev100)
	return [
		srgb_encode(aces_tonemap(clear[0] * exposure)),
		srgb_encode(aces_tonemap(clear[1] * exposure)),
		srgb_encode(aces_tonemap(clear[2] * exposure)),
		f32(1.0),
	]!
}

// half_to_f32 decodes an IEEE 754 half-float from the RGBA16F readback into a 32-bit float.
fn half_to_f32(half u16) f32 {
	sign := u32(half >> 15) << 31
	exponent := u32(half >> 10) & 0x1f
	mantissa := u32(half) & 0x3ff
	mut bits := u32(0)
	if exponent == 0 {
		if mantissa == 0 {
			bits = sign
		} else {
			mut exp := i32(-14)
			mut m := mantissa
			for m & 0x400 == 0 {
				m <<= 1
				exp--
			}
			m &= 0x3ff
			bits = sign | (u32(exp + 127) << 23) | (m << 13)
		}
	} else if exponent == 0x1f {
		bits = sign | 0x7f800000 | (mantissa << 13)
	} else {
		bits = sign | ((exponent + 112) << 23) | (mantissa << 13)
	}
	return math.f32_from_bits(bits)
}

// tonemap_hdr_rgba8 converts an RGBA16F target readback to RGBA8 by applying exposure, ACES
// tonemapping and sRGB encoding per channel. It is the CPU counterpart of the window tonemap pass.
fn tonemap_hdr_rgba8(bytes []u8, width u32, height u32, ev100 f32) []u8 {
	exposure := exposure_scale(ev100)
	mut pixels := []u8{len: int(width) * int(height) * 4}
	for pixel in 0 .. int(width) * int(height) {
		for channel in 0 .. 3 {
			offset := (pixel * 4 + channel) * 2
			half := u16(bytes[offset]) | (u16(bytes[offset + 1]) << 8)
			value := aces_tonemap(half_to_f32(half) * exposure)
			pixels[pixel * 4 + channel] = u8(srgb_encode(value) * 255.0 + 0.5)
		}
		pixels[pixel * 4 + 3] = 255
	}
	return pixels
}

// EV100 exposure factor shared by readback and documentation. The GPU tonemap shader applies the
// same formula: exposure = 1 / (1.2 * 2^EV100), where 1.2 is the middle-grey calibration constant.
pub fn exposure_scale(ev100 f32) f32 {
	return f32(1.0 / (1.2 * math.pow(2.0, f64(ev100))))
}

// destroy releases the target's images, views, readback buffer and pipeline cache. It is idempotent
// for zero handles so a failed creation can call it safely.
fn (mut t RenderTarget) destroy(device &GpuDevice) {
	if !t.depth_texture.destroyed {
		t.depth_texture.destroy(device)
	}
	if !t.texture.destroyed {
		t.texture.destroy(device)
	}
	if t.readback.handle != vulkan.Buffer(0) {
		t.readback.destroy(device)
	}
	t.pipeline_cache.destroy(device)
	if t.msaa_view != vulkan.ImageView(0) {
		vulkan.destroy_image_view(device.handle, t.msaa_view, unsafe { nil })
	}
	if t.view != vulkan.ImageView(0) {
		vulkan.destroy_image_view(device.handle, t.view, unsafe { nil })
	}
	if t.depth_view != vulkan.ImageView(0) {
		vulkan.destroy_image_view(device.handle, t.depth_view, unsafe { nil })
	}
	if t.msaa_image != vulkan.Image(0) {
		vulkan.destroy_image(device.handle, t.msaa_image, unsafe { nil })
	}
	if t.msaa_memory != vulkan.DeviceMemory(0) {
		device.free_memory(t.msaa_memory)
	}
	if t.image != vulkan.Image(0) {
		vulkan.destroy_image(device.handle, t.image, unsafe { nil })
	}
	if t.memory != vulkan.DeviceMemory(0) {
		device.free_memory(t.memory)
	}
	if t.depth_image != vulkan.Image(0) {
		vulkan.destroy_image(device.handle, t.depth_image, unsafe { nil })
	}
	if t.depth_memory != vulkan.DeviceMemory(0) {
		device.free_memory(t.depth_memory)
	}
}
