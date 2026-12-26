module neomys

import neomys.vulkan

// TextureFilter selects nearest or linear sampling for a texture.
pub enum TextureFilter {
	nearest
	linear
}

// TextureWrap selects clamp, repeat or mirrored addressing for texture coordinates outside 0..1.
pub enum TextureWrap {
	clamp
	repeat
	mirror
}

// TextureFormat lists the renderer's colour and compressed texture formats. Formats with an srgb
// suffix hold sRGB colour, and rgba16_sfloat is linear HDR; BC formats need caps.texture_compression_bc.
pub enum TextureFormat {
	rgba8_unorm
	rgba8_srgb
	r8_unorm
	bc1_rgb_unorm
	bc1_rgb_srgb
	bc1_rgba_unorm
	bc1_rgba_srgb
	bc5_unorm
	bc7_rgba_unorm
	bc7_rgba_srgb
	rgba16_sfloat
}

// TextureOptions controls sampling and storage. The defaults preserve the historical linear,
// clamp-to-edge, single-level texture. Pixel-art callers should request nearest filtering.
pub struct TextureOptions {
pub mut:
	filter  TextureFilter = .linear
	wrap    TextureWrap   = .clamp
	mipmaps bool
	srgb    bool
	format  TextureFormat = .rgba8_unorm
}

// An RGBA8 texture: image, memory, view, sampler and the descriptor set the batch binds. Pixels arrive
// top row first. Textures live until Renderer.destroy_texture, which waits for the GPU first; do not
// copy a Texture value, and never destroy one while a frame is open (its descriptor is already bound).
//
// A Texture created by a RenderTarget (`owned == false`) borrows that target's image and view: it owns
// only its sampler and descriptor set, so sampling a target does not duplicate its pixels.
pub struct Texture {
pub mut:
	width      u32
	height     u32
	mip_levels u32
	options    TextureOptions
mut:
	image               vulkan.Image
	format              vulkan.Format
	memory              vulkan.DeviceMemory
	view                vulkan.ImageView
	sampler             vulkan.Sampler
	descriptor          vulkan.DescriptorSet
	pool                vulkan.DescriptorPool
	owned               bool
	resource_id         u64
	resource_generation u64
	destroyed           bool
}

// A non-owning lease on a live Texture. Materials store handles instead of Texture values so they
// never free the image, view or sampler they sample. Renderer-side use counts reject destroying a
// texture while a material references it; copies of a handle do not keep the texture alive and become
// stale as soon as it is destroyed.
pub struct TextureHandle {
mut:
	view                vulkan.ImageView
	sampler             vulkan.Sampler
	resource_id         u64
	resource_generation u64
}

// token builds the registry token for this texture lease. Material and destroy paths use it to reject
// a handle whose texture has already been destroyed.
fn (h &TextureHandle) token() ResourceToken {
	return ResourceToken{
		id:         h.resource_id
		generation: h.resource_generation
	}
}

// handle returns a lease on this texture, or none once it has been destroyed. The texture remains the
// owner; the handle must not outlive it.
pub fn (t &Texture) handle() ?TextureHandle {
	if t.destroyed || t.resource_id == 0 {
		return none
	}
	return TextureHandle{
		view:                t.view
		sampler:             t.sampler
		resource_id:         t.resource_id
		resource_generation: t.resource_generation
	}
}

// token builds the registry token for this texture. It lets draw and destroy paths validate the
// texture against the renderer that created it.
fn (t &Texture) token() ResourceToken {
	return ResourceToken{
		id:         t.resource_id
		generation: t.resource_generation
	}
}

// track_texture registers a new texture with the renderer and stores its token. Every texture must be
// tracked once so stale handles and use counts work.
fn (mut r Renderer) track_texture(mut texture Texture) {
	token := r.resources.register(.texture)
	texture.resource_id = token.id
	texture.resource_generation = token.generation
	r.texture_count++
}

// Texture use counts: a material retains every texture handle it stores and releases them when it is
// destroyed. destroy_texture and destroy_render_target refuse while the count is non-zero.
fn (mut r Renderer) retain_texture_handle(handle TextureHandle) {
	r.texture_uses[handle.resource_id] = (r.texture_uses[handle.resource_id] or { 0 }) + 1
}

// release_texture_handle drops one material's claim on a texture. The last release removes the count,
// which lets destroy_texture proceed.
fn (mut r Renderer) release_texture_handle(handle TextureHandle) {
	count := r.texture_uses[handle.resource_id] or { 0 }
	if count <= 1 {
		r.texture_uses.delete(handle.resource_id)
	} else {
		r.texture_uses[handle.resource_id] = count - 1
	}
}

// texture_use_count reports how many live materials reference this texture. Destroy paths use it to
// refuse freeing an image a material can still sample.
fn (r &Renderer) texture_use_count(texture &Texture) int {
	return r.texture_uses[texture.resource_id] or { 0 }
}

// destroy releases the descriptor, sampler and, for owned textures, the image and memory. Borrowed
// target views keep their image alive; the sampler and descriptor still belong to this texture.
fn (mut t Texture) destroy(device &GpuDevice) {
	debug_log('destroy ${t.width}x${t.height} format=${t.format} owned=${t.owned}')
	if t.destroyed {
		return
	}
	if t.pool != vulkan.DescriptorPool(0) {
		// Textures own a one-set descriptor pool, so destroying the pool releases the set.
		vulkan.destroy_descriptor_pool(device.handle, t.pool, unsafe { nil })
		t.pool = vulkan.DescriptorPool(0)
	}
	t.descriptor = vulkan.DescriptorSet(0)
	if t.sampler != vulkan.Sampler(0) {
		vulkan.destroy_sampler(device.handle, t.sampler, unsafe { nil })
	}
	if t.owned {
		if t.view != vulkan.ImageView(0) {
			vulkan.destroy_image_view(device.handle, t.view, unsafe { nil })
		}
		if t.image != vulkan.Image(0) {
			vulkan.destroy_image(device.handle, t.image, unsafe { nil })
		}
		if t.memory != vulkan.DeviceMemory(0) {
			device.free_memory(t.memory)
		}
	}
}

// texture_format maps the public format choice to the Vulkan format used by the image, view and
// sampler path. It also applies the legacy sRGB flag when no explicit format is set.
fn texture_format(options TextureOptions) vulkan.Format {
	return match options.format {
		.rgba8_srgb { vulkan.Format.r_8g8_b_8a8_srgb }
		.r8_unorm { vulkan.Format.r8_unorm }
		.bc1_rgb_unorm { vulkan.Format.bc1_rgb_unorm_block }
		.bc1_rgb_srgb { vulkan.Format.bc1_rgb_srgb_block }
		.bc1_rgba_unorm { vulkan.Format.bc1_rgba_unorm_block }
		.bc1_rgba_srgb { vulkan.Format.bc1_rgba_srgb_block }
		.bc5_unorm { vulkan.Format.bc5_unorm_block }
		.bc7_rgba_unorm { vulkan.Format.bc7_unorm_block }
		.bc7_rgba_srgb { vulkan.Format.bc7_srgb_block }
		.rgba16_sfloat { vulkan.Format.r16_g16_b16_a16_sfloat }
		else {
			if options.srgb {
				vulkan.Format.r_8g8_b_8a8_srgb
			} else {
				vulkan.Format.r_8g8_b_8a8_unorm
			}
		}
	}
}

// texture_format_is_compressed reports whether a Vulkan format stores 4x4 blocks. Upload validation
// uses it to enforce dimensions and to reject generated mipmaps.
fn texture_format_is_compressed(format vulkan.Format) bool {
	return format == .bc1_rgb_unorm_block || format == .bc1_rgb_srgb_block
		|| format == .bc1_rgba_unorm_block || format == .bc1_rgba_srgb_block
		|| format == .bc5_unorm_block || format == .bc7_unorm_block || format == .bc7_srgb_block
}

// texture_format_bytes_per_pixel returns the bytes for one pixel of an uncompressed format. Readback
// sizing uses it to allocate the right CPU buffer.
fn texture_format_bytes_per_pixel(format TextureFormat) u32 {
	return match format {
		.rgba16_sfloat { 8 }
		else { 4 }
	}
}

// Largest staging slice a large texture upload copies before it waits. Row bands keep one staging
// slot bounded while decoded pixels are still in memory.
const texture_staging_chunk_bytes = u64(4 * 1024 * 1024)

// texture_format_block_bytes returns the encoded size of one 4x4 block, or zero for uncompressed
// formats.
fn texture_format_block_bytes(format vulkan.Format) u64 {
	if format == .bc1_rgb_unorm_block || format == .bc1_rgb_srgb_block
		|| format == .bc1_rgba_unorm_block || format == .bc1_rgba_srgb_block {
		return 8
	}
	if format == .bc5_unorm_block || format == .bc7_unorm_block || format == .bc7_srgb_block {
		return 16
	}
	return 0
}

// texture_upload_steps describes how a tight pixel buffer maps to row bands. Uncompressed formats
// step one row at a time; block-compressed formats step four texel rows per block row.
fn texture_upload_steps(format vulkan.Format, width u32, height u32) (u64, u32, u32) {
	block_bytes := texture_format_block_bytes(format)
	if block_bytes > 0 {
		row_bytes := u64((width + 3) / 4) * block_bytes
		block_rows := (height + 3) / 4
		return row_bytes, 4, block_rows
	}
	bytes_per_pixel := match format {
		.r16_g16_b16_a16_sfloat { u64(8) }
		.r8_unorm { u64(1) }
		else { u64(4) }
	}
	return u64(width) * bytes_per_pixel, 1, height
}

// texture_expected_bytes computes the exact upload size for a width, height and Vulkan format. It
// covers 8-bit, half-float and block-compressed layouts so uploads fail before touching GPU memory.
fn texture_expected_bytes(format vulkan.Format, width u32, height u32) u64 {
	if format == .r16_g16_b16_a16_sfloat {
		return u64(width) * u64(height) * 8
	}
	if format == .r8_unorm {
		return u64(width) * u64(height)
	}
	blocks := u64((width + 3) / 4) * u64((height + 3) / 4)
	if format == .bc1_rgb_unorm_block || format == .bc1_rgb_srgb_block
		|| format == .bc1_rgba_unorm_block || format == .bc1_rgba_srgb_block {
		return blocks * 8
	}
	if format == .bc5_unorm_block || format == .bc7_unorm_block || format == .bc7_srgb_block {
		return blocks * 16
	}
	return u64(width) * u64(height) * 4
}

// texture_address_mode converts the public wrap choice into a Vulkan sampler address mode. The
// renderer uses it for all three axes.
fn texture_address_mode(wrap TextureWrap) vulkan.SamplerAddressMode {
	return match wrap {
		.clamp { vulkan.SamplerAddressMode.clamp_to_edge }
		.repeat { vulkan.SamplerAddressMode.repeat }
		.mirror { vulkan.SamplerAddressMode.mirrored_repeat }
	}
}

// create_texture_sampler builds the sampler for the requested filter, wrap and mip count. It is shared
// by uploaded textures and by views over render-target images.
fn create_texture_sampler(device &GpuDevice, options TextureOptions, mip_levels u32) !vulkan.Sampler {
	filter := if options.filter == .nearest {
		vulkan.Filter.nearest
	} else {
		vulkan.Filter.linear
	}
	address := texture_address_mode(options.wrap)
	sampler_ci := vulkan.SamplerCreateInfo{
		s_type:         .sampler_create_info
		mag_filter:     filter
		min_filter:     filter
		mipmap_mode:    if mip_levels > 1 {
			vulkan.SamplerMipmapMode.linear
		} else {
			vulkan.SamplerMipmapMode.nearest
		}
		address_mode_u: address
		address_mode_v: address
		address_mode_w: address
		max_anisotropy: 1.0
		max_lod:        if mip_levels > 1 { f32(mip_levels - 1) } else { 0.0 }
		border_color:   .float_opaque_black
	}
	mut sampler := vulkan.Sampler(0)
	if vulkan.create_sampler(device.handle, &sampler_ci, unsafe { nil }, &sampler) != .success {
		return error('vkCreateSampler failed')
	}
	return sampler
}

// create_texture_descriptor allocates and writes the combined image-sampler set a draw binds. Each
// texture gets a one-set pool, so the number of live textures has no fixed descriptor ceiling.
fn create_texture_descriptor(device &GpuDevice, set_layout vulkan.DescriptorSetLayout,
	sampler vulkan.Sampler, view vulkan.ImageView) !OwnedDescriptorSet {
	sizes := [
		vulkan.DescriptorPoolSize{
			type_:            .combined_image_sampler
			descriptor_count: 1
		},
	]
	owned := device.create_owned_descriptor_set(sizes, set_layout, 'texture')!
	image_info := vulkan.DescriptorImageInfo{
		sampler:      sampler
		image_view:   view
		image_layout: .shader_read_only_optimal
	}
	write := vulkan.WriteDescriptorSet{
		s_type:           .write_descriptor_set
		dst_set:          owned.set
		dst_binding:      0
		descriptor_count: 1
		descriptor_type:  .combined_image_sampler
		p_image_info:     &image_info
	}
	vulkan.update_descriptor_sets(device.handle, 1, &write, 0, unsafe { nil })
	return owned
}

// create_texture uploads RGBA8 pixels with the default sampler and format. It is the simple path used
// by tests, fonts and callers that do not need explicit texture options.
fn create_texture(device &GpuDevice, set_layout vulkan.DescriptorSetLayout,
	command_pool vulkan.CommandPool, mut staging StagingRing, width u32, height u32,
	rgba []u8) !Texture {
	return create_texture_with_options(device, set_layout, command_pool, mut staging, width, height,
		rgba.data, rgba.len, TextureOptions{}, true)
}

// Validation plus format and mip planning for an upload. The blocking path and the streamer share it,
// so an enqueue rejected by the streamer fails before any GPU memory is committed.
struct TextureLayout {
	format     vulkan.Format
	mip_levels u32
}

// texture_layout validates dimensions, compression support and byte count, then plans the mip chain.
// Both the blocking upload path and the streamer call it before committing GPU memory.
fn texture_layout(device &GpuDevice, width u32, height u32, bytes int,
	options TextureOptions) !TextureLayout {
	if width == 0 || height == 0 {
		return error('create_texture: width and height must be non-zero')
	}
	format := texture_format(options)
	if texture_format_is_compressed(format) {
		if !device.texture_compression_bc {
			return error('create_texture: BC compression is not supported by this device')
		}
		if options.mipmaps {
			return error('create_texture: mipmaps are not generated for compressed textures; use load_texture_ktx2 for a KTX2 mip chain')
		}
		if width % 4 != 0 || height % 4 != 0 {
			return error('create_texture: compressed dimensions must be multiples of 4')
		}
	}
	expected := texture_expected_bytes(format, width, height)
	if bytes != int(expected) {
		return error('create_texture: expected ${expected} bytes for ${format}, got ${bytes}')
	}
	mut mip_levels := u32(1)
	if options.mipmaps {
		mut size := if width > height { width } else { height }
		for size > 1 {
			mip_levels++
			size >>= 1
		}
	}
	return TextureLayout{
		format:     format
		mip_levels: mip_levels
	}
}

// Creates the image, memory, view, sampler and descriptor set but leaves the pixels alone. The caller
// uploads: create_texture_with_options blocks on its own submission, the streamer records the copy into
// a shared transfer batch.
fn create_texture_resources(device &GpuDevice, set_layout vulkan.DescriptorSetLayout,
	width u32, height u32, layout TextureLayout, options TextureOptions,
	with_descriptor bool) !Texture {
	format := layout.format
	mip_levels := layout.mip_levels
	mut texture := Texture{
		width:      width
		height:     height
		mip_levels: mip_levels
		options:    options
		format:     format
		owned:      true
	}
	mut ok := false
	defer {
		if !ok {
			texture.destroy(device)
		}
	}
	mut usage := u32(vulkan.image_usage_sampled_bit | vulkan.image_usage_transfer_dst_bit)
	if mip_levels > 1 {
		usage |= vulkan.image_usage_transfer_src_bit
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
		usage:          usage
		sharing_mode:   .exclusive
		initial_layout: .undefined
	}
	if vulkan.create_image(device.handle, &image_ci, unsafe { nil }, &texture.image) != .success {
		return error('vkCreateImage (texture) failed')
	}
	debug_log('created image handle=${texture.image} mip_levels=${mip_levels}')
	mut requirements := vulkan.MemoryRequirements{}
	vulkan.get_image_memory_requirements(device.handle, texture.image, &requirements)
	memory_type := device.find_memory_type(requirements.memory_type_bits,
		vulkan.memory_property_device_local_bit)!
	texture.memory = device.allocate_memory(requirements.size, memory_type) or {
		return error('vkAllocateMemory (texture) failed')
	}
	if vulkan.bind_image_memory(device.handle, texture.image, texture.memory, 0) != .success {
		return error('vkBindImageMemory (texture) failed')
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
		return error('vkCreateImageView (texture) failed')
	}
	texture.sampler = create_texture_sampler(device, options, mip_levels)!
	if with_descriptor {
		descriptor := create_texture_descriptor(device, set_layout, texture.sampler, texture.view)!
		texture.descriptor = descriptor.set
		texture.pool = descriptor.pool
	}
	ok = true
	return texture
}

// create_texture_with_options creates the image resources and blocks until the pixels and mip chain
// are uploaded. Use it for setup-time textures; the streamer records the same upload without waiting.
// It takes a raw pixel pointer so callers with decoded image memory can stage it directly.
fn create_texture_with_options(device &GpuDevice, set_layout vulkan.DescriptorSetLayout,
	command_pool vulkan.CommandPool, mut staging StagingRing, width u32, height u32,
	pixels voidptr, byte_count int, options TextureOptions, with_descriptor bool) !Texture {
	layout := texture_layout(device, width, height, byte_count, options)!
	debug_log('create ${width}x${height} format=${layout.format} mipmaps=${options.mipmaps} srgb=${options.srgb} bytes=${byte_count}')
	mut texture := create_texture_resources(device, set_layout, width, height, layout, options,
		with_descriptor)!
	mut ok := false
	defer {
		if !ok {
			texture.destroy(device)
		}
	}
	upload_texture_pixels(device, command_pool, mut staging, texture.image, width, height,
		layout.format, layout.mip_levels, pixels, u64(byte_count), .undefined)!
	ok = true
	return texture
}

// A texture over an image and view owned by somebody else (a RenderTarget): the sampler and descriptor
// set are created here, the image, its memory and its view are not freed by destroy.
fn create_texture_view(device &GpuDevice, set_layout vulkan.DescriptorSetLayout,
	image vulkan.Image, view vulkan.ImageView, width u32, height u32) !Texture {
	return create_texture_view_format(device, set_layout, image, view, width, height, .rgba8_unorm)
}

// create_texture_view_format wraps a target image and view in a sampleable texture without owning the
// pixels. Render targets use it so their colour image can be drawn or sampled directly.
fn create_texture_view_format(device &GpuDevice, set_layout vulkan.DescriptorSetLayout,
	image vulkan.Image, view vulkan.ImageView, width u32, height u32, format TextureFormat) !Texture {
	mut texture := Texture{
		width:      width
		height:     height
		mip_levels: 1
		image:      image
		view:       view
		format:     texture_format(TextureOptions{
			format: format
		})
		options:    TextureOptions{
			format: format
		}
	}
	mut ok := false
	defer {
		if !ok {
			texture.destroy(device)
		}
	}
	texture.sampler = create_texture_sampler(device, TextureOptions{}, 1)!
	descriptor := create_texture_descriptor(device, set_layout, texture.sampler, view)!
	texture.descriptor = descriptor.set
	texture.pool = descriptor.pool
	ok = true
	return texture
}

// Records the copy and layout transitions for one texture upload into an existing command buffer. The
// streamer uses it to batch several uploads into a single transfer submission.
fn record_texture_upload(cmd vulkan.CommandBuffer, source vulkan.Buffer, source_offset u64,
	image vulkan.Image, width u32, height u32, mip_levels u32,
	initial_layout vulkan.ImageLayout) ! {
	range := vulkan.ImageSubresourceRange{
		aspect_mask:      vulkan.image_aspect_color_bit
		base_mip_level:   0
		level_count:      mip_levels
		base_array_layer: 0
		layer_count:      1
	}
	to_transfer := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		dst_access_mask:   vulkan.access_transfer_write_bit
		old_layout:        initial_layout
		new_layout:        .transfer_dst_optimal
		image:             image
		subresource_range: range
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_top_of_pipe_bit,
		vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
		unsafe { nil }, 1, &to_transfer)
	region := vulkan.BufferImageCopy{
		buffer_offset:     source_offset
		image_subresource: vulkan.ImageSubresourceLayers{
			aspect_mask: vulkan.image_aspect_color_bit
			mip_level:   0
			layer_count: 1
		}
		image_extent:      vulkan.Extent3D{
			width:  width
			height: height
			depth:  1
		}
	}
	vulkan.cmd_copy_buffer_to_image(cmd, source, image, .transfer_dst_optimal, 1, &region)
	record_texture_mip_chain(cmd, image, width, height, mip_levels)
}

// Releases the base level to mip generation, blits the remaining mip chain and transitions every
// level to shader-read layout. The image must already be in transfer-dst layout on all levels.
fn record_texture_mip_chain(cmd vulkan.CommandBuffer, image vulkan.Image, width u32, height u32,
	mip_levels u32) {
	range := vulkan.ImageSubresourceRange{
		aspect_mask:      vulkan.image_aspect_color_bit
		base_mip_level:   0
		level_count:      mip_levels
		base_array_layer: 0
		layer_count:      1
	}
	if mip_levels > 1 {
		base_range := vulkan.ImageSubresourceRange{
			aspect_mask:      vulkan.image_aspect_color_bit
			base_mip_level:   0
			level_count:      1
			base_array_layer: 0
			layer_count:      1
		}
		to_src := vulkan.ImageMemoryBarrier{
			s_type:            .image_memory_barrier
			src_access_mask:   vulkan.access_transfer_write_bit
			dst_access_mask:   vulkan.access_transfer_read_bit
			old_layout:        .transfer_dst_optimal
			new_layout:        .transfer_src_optimal
			image:             image
			subresource_range: base_range
		}
		vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
			vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
			unsafe { nil }, 1, &to_src)
		mut src_width := width
		mut src_height := height
		for level in 1 .. int(mip_levels) {
			dst_width := if src_width > 1 { src_width / 2 } else { 1 }
			dst_height := if src_height > 1 { src_height / 2 } else { 1 }
			blit := vulkan.ImageBlit{
				src_subresource: vulkan.ImageSubresourceLayers{
					aspect_mask: vulkan.image_aspect_color_bit
					mip_level:   u32(level - 1)
					layer_count: 1
				}
				src_offsets:     [
					vulkan.Offset3D{},
					vulkan.Offset3D{
						x: i32(src_width)
						y: i32(src_height)
						z: 1
					},
				]!
				dst_subresource: vulkan.ImageSubresourceLayers{
					aspect_mask: vulkan.image_aspect_color_bit
					mip_level:   u32(level)
					layer_count: 1
				}
				dst_offsets:     [
					vulkan.Offset3D{},
					vulkan.Offset3D{
						x: i32(dst_width)
						y: i32(dst_height)
						z: 1
					},
				]!
			}
			vulkan.cmd_blit_image(cmd, image, .transfer_src_optimal, image, .transfer_dst_optimal,
				1, &blit, .linear)
			dst_range := vulkan.ImageSubresourceRange{
				aspect_mask:      vulkan.image_aspect_color_bit
				base_mip_level:   u32(level)
				level_count:      1
				base_array_layer: 0
				layer_count:      1
			}
			to_next_src := vulkan.ImageMemoryBarrier{
				s_type:            .image_memory_barrier
				src_access_mask:   vulkan.access_transfer_write_bit
				dst_access_mask:   vulkan.access_transfer_read_bit
				old_layout:        .transfer_dst_optimal
				new_layout:        .transfer_src_optimal
				image:             image
				subresource_range: dst_range
			}
			vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
				vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
				0, unsafe { nil }, 1, &to_next_src)
			src_width = dst_width
			src_height = dst_height
		}
		to_shader := vulkan.ImageMemoryBarrier{
			s_type:            .image_memory_barrier
			src_access_mask:   vulkan.access_transfer_read_bit
			dst_access_mask:   vulkan.access_shader_read_bit
			old_layout:        .transfer_src_optimal
			new_layout:        .shader_read_only_optimal
			image:             image
			subresource_range: range
		}
		vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
			vulkan.pipeline_stage_fragment_shader_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
			0, unsafe { nil }, 1, &to_shader)
	} else {
		to_shader := vulkan.ImageMemoryBarrier{
			s_type:            .image_memory_barrier
			src_access_mask:   vulkan.access_transfer_write_bit
			dst_access_mask:   vulkan.access_shader_read_bit
			old_layout:        .transfer_dst_optimal
			new_layout:        .shader_read_only_optimal
			image:             image
			subresource_range: range
		}
		vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
			vulkan.pipeline_stage_fragment_shader_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
			0, unsafe { nil }, 1, &to_shader)
	}
}

// Blocking texture upload: its own command buffer, one submit, then wait-idle.
fn upload_texture(device &GpuDevice, command_pool vulkan.CommandPool, source vulkan.Buffer,
	source_offset u64, image vulkan.Image, width u32, height u32, mip_levels u32,
	initial_layout vulkan.ImageLayout) ! {
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (texture) failed')
	}
	defer {
		vulkan.free_command_buffers(device.handle, command_pool, 1, &cmd)
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (texture) failed')
	}
	record_texture_upload(cmd, source, source_offset, image, width, height, mip_levels,
		initial_layout)!
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (texture) failed')
	}
	device.submit_and_wait(cmd, 'texture')!
}

// Uploads texture pixels directly from host memory. Small textures stage everything in one go; large
// textures copy row bands through the staging ring so one slot stays within its budget. Chunked bands
// wait before the next band reuses the current slot.
fn upload_texture_pixels(device &GpuDevice, command_pool vulkan.CommandPool, mut staging StagingRing,
	image vulkan.Image, width u32, height u32, format vulkan.Format, mip_levels u32,
	pixels voidptr, byte_count u64, initial_layout vulkan.ImageLayout) ! {
	chunk_limit := staging.chunk_limit(texture_staging_chunk_bytes)
	if byte_count <= chunk_limit {
		slice := staging.stage(device, pixels, byte_count)!
		defer {
			staging.finish()
		}
		upload_texture(device, command_pool, slice.buffer, slice.offset, image, width, height,
			mip_levels, initial_layout)!
		return
	}
	row_bytes, row_step, total_rows := texture_upload_steps(format, width, height)
	if row_bytes == 0 || total_rows == 0 {
		return error('texture upload has no copy rows')
	}
	if row_bytes > chunk_limit {
		return error('texture row of ${row_bytes} bytes exceeds the ${chunk_limit}-byte staging slot limit; raise max_staging_bytes')
	}
	rows_per_chunk := chunk_limit / row_bytes
	mut unit := u64(0)
	total := u64(total_rows)
	mut started := false
	for unit < total {
		mut take := total - unit
		if take > rows_per_chunk {
			take = rows_per_chunk
		}
		band_bytes := take * row_bytes
		band_y := u32(unit * u64(row_step))
		band_height := u32(take * u64(row_step))
		slice := staging.stage(device, voidptr(u64(pixels) + unit * row_bytes), band_bytes) or {
			if started {
				restore_texture_layout(device, command_pool, image, mip_levels)
			}
			return err
		}
		upload_texture_band(device, command_pool, slice.buffer, slice.offset, image, width,
			band_y, band_height, height, mip_levels, initial_layout, unit == 0,
			unit + take >= total) or {
			if started {
				restore_texture_layout(device, command_pool, image, mip_levels)
			}
			return err
		}
		started = true
		unit += take
	}
}

// Best-effort layout recovery when a chunked update fails after an earlier band already moved the
// image to transfer-dst layout. The failed update may leave partial pixels, but the image returns
// to a legal shader-read layout instead of stranding a live texture.
fn restore_texture_layout(device &GpuDevice, command_pool vulkan.CommandPool, image vulkan.Image,
	mip_levels u32) {
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(device.handle, &allocate, &cmd) != .success {
		return
	}
	defer {
		vulkan.free_command_buffers(device.handle, command_pool, 1, &cmd)
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return
	}
	range := vulkan.ImageSubresourceRange{
		aspect_mask:      vulkan.image_aspect_color_bit
		base_mip_level:   0
		level_count:      mip_levels
		base_array_layer: 0
		layer_count:      1
	}
	to_shader := vulkan.ImageMemoryBarrier{
		s_type:            .image_memory_barrier
		src_access_mask:   vulkan.access_transfer_write_bit
		dst_access_mask:   vulkan.access_shader_read_bit
		old_layout:        .transfer_dst_optimal
		new_layout:        .shader_read_only_optimal
		image:             image
		subresource_range: range
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_fragment_shader_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
		unsafe { nil }, 1, &to_shader)
	if vulkan.end_command_buffer(cmd) != .success {
		return
	}
	device.submit_and_wait(cmd, 'texture restore') or {}
}

// Records one band of base-level pixel rows into an existing command buffer. Only the first band
// transitions the image from its initial layout to transfer-dst layout.
fn record_texture_band(cmd vulkan.CommandBuffer, source vulkan.Buffer, source_offset u64,
	image vulkan.Image, width u32, y u32, band_height u32, mip_levels u32,
	initial_layout vulkan.ImageLayout, first bool) {
	if first {
		range := vulkan.ImageSubresourceRange{
			aspect_mask:      vulkan.image_aspect_color_bit
			base_mip_level:   0
			level_count:      mip_levels
			base_array_layer: 0
			layer_count:      1
		}
		to_transfer := vulkan.ImageMemoryBarrier{
			s_type:            .image_memory_barrier
			dst_access_mask:   vulkan.access_transfer_write_bit
			old_layout:        initial_layout
			new_layout:        .transfer_dst_optimal
			image:             image
			subresource_range: range
		}
		vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_top_of_pipe_bit,
			vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
			unsafe { nil }, 1, &to_transfer)
	}
	region := vulkan.BufferImageCopy{
		buffer_offset:     source_offset
		image_subresource: vulkan.ImageSubresourceLayers{
			aspect_mask: vulkan.image_aspect_color_bit
			mip_level:   0
			layer_count: 1
		}
		image_offset:      vulkan.Offset3D{
			y: i32(y)
		}
		image_extent:      vulkan.Extent3D{
			width:  width
			height: band_height
			depth:  1
		}
	}
	vulkan.cmd_copy_buffer_to_image(cmd, source, image, .transfer_dst_optimal, 1, &region)
}

// Blocking upload for one row band: its own command buffer, one submit, then wait-idle. The caller
// records mip generation and the final shader-read transition with the last band.
fn upload_texture_band(device &GpuDevice, command_pool vulkan.CommandPool, source vulkan.Buffer,
	source_offset u64, image vulkan.Image, width u32, y u32, band_height u32, height u32,
	mip_levels u32, initial_layout vulkan.ImageLayout, first bool, last bool) ! {
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (texture) failed')
	}
	defer {
		vulkan.free_command_buffers(device.handle, command_pool, 1, &cmd)
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (texture) failed')
	}
	record_texture_band(cmd, source, source_offset, image, width, y, band_height, mip_levels,
		initial_layout, first)
	if last {
		record_texture_mip_chain(cmd, image, width, height, mip_levels)
	}
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (texture) failed')
	}
	device.submit_and_wait(cmd, 'texture')!
}
