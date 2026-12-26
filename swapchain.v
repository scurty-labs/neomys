module neomys

import neomys.vulkan

struct Swapchain {
mut:
	handle      vulkan.SwapchainKHR
	format      vulkan.Format
	color_space vulkan.ColorSpaceKHR
	extent      vulkan.Extent2D
	samples     u32
	// ssao_path is true only when the application asked for window SSAO and the surface could give a
	// 4x MSAA swapchain. Without it the pass would be invalid, so the renderer runs without AO.
	ssao_path         bool
	present_mode      vulkan.PresentModeKHR
	present_modes     []PresentMode
	images            []vulkan.Image
	views             []vulkan.ImageView
	capture_supported bool
	depth_format      vulkan.Format
	render_done       []vulkan.Semaphore
	pass              PassIdentity
}

// choose_format picks the requested surface format when available, then a plain BGRA8 fallback, and
// finally the first offered format.
fn choose_format(formats []vulkan.SurfaceFormatKHR, prefer_format vulkan.Format,
	prefer_color_space vulkan.ColorSpaceKHR) vulkan.SurfaceFormatKHR {
	if prefer_format != .undefined {
		for format in formats {
			if format.format == prefer_format && format.color_space == prefer_color_space {
				return format
			}
		}
		for format in formats {
			if format.format == prefer_format {
				return format
			}
		}
	}
	for format in formats {
		if format.format == .b_8g8_r_8a8_unorm {
			return format
		}
	}
	return formats[0]
}

// choose_composite_alpha returns the first alpha mode the surface supports, preferring OPAQUE. A
// swapchain alpha mode the surface does not offer fails creation, and on Android the compositor can
// report PRE_MULTIPLIED as the only option.
fn choose_composite_alpha(supported u32) vulkan.CompositeAlphaFlagsKHR {
	for bit in [vulkan.composite_alpha_opaque_bit_khr, vulkan.composite_alpha_pre_multiplied_bit_khr,
		vulkan.composite_alpha_post_multiplied_bit_khr, vulkan.composite_alpha_inherit_bit_khr] {
		if supported & bit != 0 {
			return bit
		}
	}
	return vulkan.composite_alpha_opaque_bit_khr
}

// choose_pre_transform asks the presentation engine for identity pixels. On Android the SurfaceView
// window is already in display coordinates: copying the surface's current transform into the
// swapchain marks the landscape buffer as rotated and the compositor turns it 90 degrees sideways
// when the display rotation is ROTATE_90. Identity keeps the image upright for both landscape
// orientations. The surface may report VK_SUBOPTIMAL_KHR because of its rotation hint; the renderer
// logs that once and keeps the swapchain instead of rebuilding every frame.
fn choose_pre_transform(_ &vulkan.SurfaceCapabilitiesKHR) vulkan.SurfaceTransformFlagBitsKHR {
	return vulkan.surface_transform_identity_bit_khr
}

// choose_depth_format returns the first supported depth attachment format, preferring D32, then
// D24S8, then D16.
fn choose_depth_format(device &GpuDevice) !vulkan.Format {
	for format in [vulkan.Format.d32_sfloat, .d24_unorm_s8_uint, .d16_unorm] {
		mut properties := vulkan.FormatProperties{}
		vulkan.get_physical_device_format_properties(device.physical, format, &properties)
		if properties.optimal_tiling_features & vulkan.format_feature_depth_stencil_attachment_bit != 0 {
			return format
		}
	}
	return error('no depth attachment format is supported by this device')
}

// create_swapchain creates the surface swapchain, its image views, present semaphores and optional
// depth resources for the requested renderer options.
fn create_swapchain(device &GpuDevice, surface vulkan.SurfaceKHR, width u32, height u32,
	old vulkan.SwapchainKHR, prefer_format vulkan.Format, prefer_color_space vulkan.ColorSpaceKHR,
	options RendererOptions, pass PassIdentity) !Swapchain {
	debug_log('create ${width}x${height} · requested ${options.present_mode} · old ${old}')
	mut sc := Swapchain{}
	mut ok := false
	defer {
		if !ok {
			sc.destroy(device)
		}
	}
	mut caps := vulkan.SurfaceCapabilitiesKHR{}
	if vulkan.get_physical_device_surface_capabilities_khr(device.physical, surface, &caps) !=
		.success {
		return error('vkGetPhysicalDeviceSurfaceCapabilitiesKHR failed')
	}
	mut mode_count := u32(0)
	if vulkan.get_physical_device_surface_present_modes_khr(device.physical, surface, &mode_count,
		unsafe { nil }) != .success || mode_count == 0 {
		return error('surface exposes no present modes')
	}
	mut available_modes := []vulkan.PresentModeKHR{len: int(mode_count)}
	vulkan.get_physical_device_surface_present_modes_khr(device.physical, surface, &mode_count,
		unsafe { &available_modes[0] })
	mut offered_modes := []PresentMode{}
	for mode in available_modes {
		if present := present_mode_from_vulkan(mode) {
			offered_modes << present
		}
	}
	sc.present_modes = offered_modes

	mut format_count := u32(0)
	vulkan.get_physical_device_surface_formats_khr(device.physical, surface, &format_count, unsafe {
		nil
	})
	if format_count == 0 {
		return error('surface exposes no formats')
	}
	mut formats := []vulkan.SurfaceFormatKHR{len: int(format_count)}
	vulkan.get_physical_device_surface_formats_khr(device.physical, surface, &format_count, unsafe {
		&formats[0]
	})
	format := if options.hdr {
		choose_pbr_format(formats)!
	} else {
		choose_format(formats, prefer_format, prefer_color_space)
	}
	// HDR renders into its RGBA16F scene target and resolves into a single-sample image before
	// tonemap. Direct-LDR PBR and legacy window mode use the swapchain sample count directly.
	samples := choose_sample_count(device, options.sample_count)

	mut extent := caps.current_extent
	if extent.width == 0xFFFFFFFF || extent.height == 0xFFFFFFFF {
		mut w := width
		mut h := height
		if w < caps.min_image_extent.width {
			w = caps.min_image_extent.width
		}
		if h < caps.min_image_extent.height {
			h = caps.min_image_extent.height
		}
		if w > caps.max_image_extent.width {
			w = caps.max_image_extent.width
		}
		if h > caps.max_image_extent.height {
			h = caps.max_image_extent.height
		}
		extent = vulkan.Extent2D{
			width:  w
			height: h
		}
	}
	if extent.width == 0 || extent.height == 0 {
		return error('surface has a zero-sized extent')
	}
	actual_present := present_mode_from_vulkan(choose_present_mode(available_modes, options.present_mode)) or {
		PresentMode.fifo
	}
	pre_transform := choose_pre_transform(&caps)
	composite_alpha := choose_composite_alpha(caps.supported_composite_alpha)
	debug_log('${extent.width}x${extent.height} · ${format.format} · ${format.color_space} · ${samples}x MSAA · present ${actual_present} (asked ${options.present_mode}) · offered ${offered_modes} · transform ${pre_transform} · alpha ${composite_alpha}')

	// min_image_count + 1 for double buffering, but never past the surface's maximum.
	mut min_images := caps.min_image_count + 1
	if caps.max_image_count > 0 && min_images > caps.max_image_count {
		min_images = caps.max_image_count
	}
	// Capture needs TRANSFER_SRC on the swapchain images, and surface capabilities do not have to
	// offer it. Ask only when supported, and let request_capture() report the gap.
	mut usage := u32(vulkan.image_usage_color_attachment_bit)
	if caps.supported_usage_flags & vulkan.image_usage_transfer_src_bit != 0 {
		usage |= vulkan.image_usage_transfer_src_bit
		sc.capture_supported = true
	} else {
		debug_log('capture unsupported · surface image has no transfer-src usage')
	}
	ci := vulkan.SwapchainCreateInfoKHR{
		s_type:             .swapchain_create_info_khr
		surface:            surface
		min_image_count:    min_images
		image_format:       format.format
		image_color_space:  format.color_space
		image_extent:       extent
		image_array_layers: 1
		image_usage:        usage
		image_sharing_mode: .exclusive
		pre_transform:      pre_transform
		composite_alpha:    composite_alpha
		present_mode:       choose_present_mode(available_modes, options.present_mode)
		clipped:            vulkan.vk_true
		old_swapchain:      old
	}
	sc.format = format.format
	sc.color_space = format.color_space
	sc.extent = extent
	sc.samples = samples
	// HDR renders the scene into its own target, so the scene sample count decides. SSAO is
	// rejected for direct-LDR PBR, so it only enables on the legacy or HDR paths.
	sc.ssao_path = options.ssao && options.depth && samples == vulkan.sample_count_4_bit
	sc.present_mode = ci.present_mode
	sc.depth_format = choose_depth_format(device)!
	if vulkan.create_swapchain_khr(device.handle, &ci, unsafe { nil }, &sc.handle) != .success {
		debug_log('vkCreateSwapchainKHR failed at ${extent.width}x${extent.height}')
		return error('vkCreateSwapchainKHR failed')
	}
	sc.pass = pass

	mut image_count := u32(0)
	vulkan.get_swapchain_images_khr(device.handle, sc.handle, &image_count, unsafe { nil })
	if image_count == 0 {
		return error('swapchain exposes no images')
	}
	sc.images = []vulkan.Image{len: int(image_count)}
	vulkan.get_swapchain_images_khr(device.handle, sc.handle, &image_count, unsafe {
		&sc.images[0]
	})
	sc.views = []vulkan.ImageView{len: int(image_count)}
	sc.render_done = []vulkan.Semaphore{len: int(image_count)}
	requested := options.present_mode
	debug_log('${extent.width}x${extent.height} · ${image_count} images · ${format.format} · ${samples}x MSAA · present ${actual_present} (asked ${requested}) · depth ${sc.depth_format} · capture ${sc.capture_supported}')

	semaphore_ci := vulkan.SemaphoreCreateInfo{
		s_type: .semaphore_create_info
	}
	for i, image in sc.images {
		view_ci := vulkan.ImageViewCreateInfo{
			s_type:            .image_view_create_info
			image:             image
			view_type:         .n2_d
			format:            sc.format
			subresource_range: vulkan.ImageSubresourceRange{
				aspect_mask: vulkan.image_aspect_color_bit
				level_count: 1
				layer_count: 1
			}
		}
		if vulkan.create_image_view(device.handle, &view_ci, unsafe { nil }, unsafe {
			&sc.views[i]
		}) != .success {
			return error('vkCreateImageView failed')
		}
		if options.hdr {
			// HDR renders into WindowScene's own depth image and overlay pass; the swapchain pass and
			// its depth image would never be used. The direct-LDR PBR path renders into the swapchain
			// pass, so it keeps the swapchain depth attachments.
			if vulkan.create_semaphore(device.handle, &semaphore_ci, unsafe { nil }, unsafe {
				&sc.render_done[i]
			}) != .success {
				return error('vkCreateSemaphore failed')
			}
			continue
		}
		if vulkan.create_semaphore(device.handle, &semaphore_ci, unsafe { nil }, unsafe {
			&sc.render_done[i]
		}) != .success {
			return error('vkCreateSemaphore failed')
		}
	}
	ok = true
	return sc
}

// destroy releases the swapchain's image views, semaphores and swapchain handle. It is safe to call
// on a partially created swapchain.
fn (sc &Swapchain) destroy(device &GpuDevice) {
	for view in sc.views {
		if view != vulkan.ImageView(0) {
			vulkan.destroy_image_view(device.handle, view, unsafe { nil })
		}
	}
	for semaphore in sc.render_done {
		if semaphore != vulkan.Semaphore(0) {
			vulkan.destroy_semaphore(device.handle, semaphore, unsafe { nil })
		}
	}
	if sc.handle != vulkan.SwapchainKHR(0) {
		vulkan.destroy_swapchain_khr(device.handle, sc.handle, unsafe { nil })
	}
}

// WindowAttachments owns the legacy and direct-LDR window pass's multisampled colour and depth
// images. HDR window mode uses its own WindowScene targets instead. A legacy or direct-LDR frame
// renders into the attachment set of its frame slot: the slot's fence is waited before the slot is
// reused, so two in-flight frames never share one. When the surface exposes fewer images than frame
// slots, one set per image is smaller and the old layout is kept.
struct WindowAttachments {
mut:
	per_slot     bool
	msaa_images  []vulkan.Image
	msaa_memory  []vulkan.DeviceMemory
	msaa_views   []vulkan.ImageView
	depth_images []vulkan.Image
	depth_memory []vulkan.DeviceMemory
	depth_views  []vulkan.ImageView
}

// attachment_count returns how many legacy window attachment sets exist.
fn (a &WindowAttachments) attachment_count() int {
	return a.depth_images.len
}

// attachment_index resolves the set a frame uses: the frame slot normally, or the acquired image
// when the surface has fewer images than slots.
fn (a &WindowAttachments) attachment_index(frame_index int, image_index int) int {
	if a.per_slot {
		return frame_index
	}
	return image_index
}

// Creates the legacy window pass's MSAA colour and depth images. It keeps one set per frame slot, or
// one per swapchain image when the surface exposes fewer images than slots.
fn create_window_attachments(device &GpuDevice, swapchain &Swapchain, frame_count int,
	depth bool) !WindowAttachments {
	image_count := swapchain.images.len
	if frame_count < 1 || image_count < 1 {
		return error('window attachments need a frame slot and a swapchain image')
	}
	samples := swapchain.samples
	extent := swapchain.extent
	color_format := swapchain.format
	depth_format := swapchain.depth_format
	// SSAO samples the depth, and so does the single-sample soft particle pass.
	sampled_depth := swapchain.ssao_path || (samples == 1 && depth)
	mut attachments := WindowAttachments{
		per_slot: frame_count <= image_count
	}
	mut ok := false
	defer {
		if !ok {
			attachments.destroy(device)
		}
	}
	count := if attachments.per_slot { frame_count } else { image_count }
	if samples > 1 {
		attachments.msaa_images = []vulkan.Image{len: count}
		attachments.msaa_memory = []vulkan.DeviceMemory{len: count}
		attachments.msaa_views = []vulkan.ImageView{len: count}
	}
	attachments.depth_images = []vulkan.Image{len: count}
	attachments.depth_memory = []vulkan.DeviceMemory{len: count}
	attachments.depth_views = []vulkan.ImageView{len: count}

	for i in 0 .. count {
		if samples > 1 {
			msaa_ci := vulkan.ImageCreateInfo{
				s_type:         .image_create_info
				image_type:     .n2_d
				format:         color_format
				extent:         vulkan.Extent3D{
					width:  extent.width
					height: extent.height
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
			if vulkan.create_image(device.handle, &msaa_ci, unsafe { nil }, unsafe {
				&attachments.msaa_images[i]
			}) != .success {
				return error('vkCreateImage (window MSAA) failed')
			}
			mut msaa_requirements := vulkan.MemoryRequirements{}
			vulkan.get_image_memory_requirements(device.handle, attachments.msaa_images[i],
				&msaa_requirements)
			msaa_type := device.find_memory_type(msaa_requirements.memory_type_bits,
				vulkan.memory_property_device_local_bit)!
			attachments.msaa_memory[i] = device.allocate_memory(msaa_requirements.size,
				msaa_type) or { return error('vkAllocateMemory (window MSAA) failed') }
			if vulkan.bind_image_memory(device.handle, attachments.msaa_images[i],
				attachments.msaa_memory[i], 0) != .success {
				return error('vkBindImageMemory (window MSAA) failed')
			}
			msaa_view_ci := vulkan.ImageViewCreateInfo{
				s_type:            .image_view_create_info
				image:             attachments.msaa_images[i]
				view_type:         .n2_d
				format:            color_format
				subresource_range: vulkan.ImageSubresourceRange{
					aspect_mask: vulkan.image_aspect_color_bit
					level_count: 1
					layer_count: 1
				}
			}
			if vulkan.create_image_view(device.handle, &msaa_view_ci, unsafe { nil }, unsafe {
				&attachments.msaa_views[i]
			}) != .success {
				return error('vkCreateImageView (window MSAA) failed')
			}
		}

		if depth {
			mut depth_usage := u32(vulkan.image_usage_depth_stencil_attachment_bit)
			if sampled_depth {
				depth_usage |= vulkan.image_usage_sampled_bit
			}
			depth_ci := vulkan.ImageCreateInfo{
				s_type:         .image_create_info
				image_type:     .n2_d
				format:         depth_format
				extent:         vulkan.Extent3D{
					width:  extent.width
					height: extent.height
					depth:  1
				}
				mip_levels:     1
				array_layers:   1
				samples:        samples
				tiling:         .optimal
				usage:          depth_usage
				sharing_mode:   .exclusive
				initial_layout: .undefined
			}
			if vulkan.create_image(device.handle, &depth_ci, unsafe { nil }, unsafe {
				&attachments.depth_images[i]
			}) != .success {
				return error('vkCreateImage (window depth) failed')
			}
			mut depth_requirements := vulkan.MemoryRequirements{}
			vulkan.get_image_memory_requirements(device.handle, attachments.depth_images[i],
				&depth_requirements)
			depth_type := device.find_memory_type(depth_requirements.memory_type_bits,
				vulkan.memory_property_device_local_bit)!
			attachments.depth_memory[i] = device.allocate_memory(depth_requirements.size,
				depth_type) or { return error('vkAllocateMemory (window depth) failed') }
			if vulkan.bind_image_memory(device.handle, attachments.depth_images[i],
				attachments.depth_memory[i], 0) != .success {
				return error('vkBindImageMemory (window depth) failed')
			}
			depth_view_ci := vulkan.ImageViewCreateInfo{
				s_type:            .image_view_create_info
				image:             attachments.depth_images[i]
				view_type:         .n2_d
				format:            depth_format
				subresource_range: vulkan.ImageSubresourceRange{
					aspect_mask: vulkan.image_aspect_depth_bit
					level_count: 1
					layer_count: 1
				}
			}
			if vulkan.create_image_view(device.handle, &depth_view_ci, unsafe { nil }, unsafe {
				&attachments.depth_views[i]
			}) != .success {
				return error('vkCreateImageView (window depth) failed')
			}
		}
	}
	ok = true
	return attachments
}

// destroy releases the window MSAA colour and depth images, views and memory. Zero handles are
// skipped for partially created sets.
fn (a &WindowAttachments) destroy(device &GpuDevice) {
	for view in a.msaa_views {
		if view != vulkan.ImageView(0) {
			vulkan.destroy_image_view(device.handle, view, unsafe { nil })
		}
	}
	for view in a.depth_views {
		if view != vulkan.ImageView(0) {
			vulkan.destroy_image_view(device.handle, view, unsafe { nil })
		}
	}
	for i, image in a.msaa_images {
		if image != vulkan.Image(0) {
			vulkan.destroy_image(device.handle, image, unsafe { nil })
		}
		if a.msaa_memory[i] != vulkan.DeviceMemory(0) {
			device.free_memory(a.msaa_memory[i])
		}
	}
	for i, image in a.depth_images {
		if image != vulkan.Image(0) {
			vulkan.destroy_image(device.handle, image, unsafe { nil })
		}
		if a.depth_memory[i] != vulkan.DeviceMemory(0) {
			device.free_memory(a.depth_memory[i])
		}
	}
}
