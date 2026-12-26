module neomys

import neomys.vulkan

// PresentMode is the application-facing vsync/present policy. The renderer falls back to FIFO when
// the surface does not advertise the requested mode.
pub enum PresentMode {
	fifo
	mailbox
	immediate
}

// RendererOptions configures the parts of renderer creation that used to be fixed in code.
// Defaults preserve the original renderer: two frames in flight, no window MSAA and FIFO present.
pub struct RendererOptions {
pub mut:
	frames_in_flight int = 2
	sample_count     u32 = 1
	// FIFO is used when the surface does not offer the requested mode; present_mode() reports the
	// mode in effect.
	present_mode PresentMode = .fifo
	// target_fps paces begin_view with a sleep; 0 disables pacing.
	target_fps u32
	// ssao adds a window AO pass that samples the 4x MSAA depth image. The legacy path multiplies AO
	// into the resolved swapchain image. The HDR/PBR path records a current-frame PBR depth prepass,
	// then AO, then the scene, so the PBR shader multiplies current-frame AO into IBL only. The
	// non-PBR HDR path runs AO after the scene and the tonemap samples it. AO runs at half resolution
	// by default and at the swapchain size with SsaoSettings.full_resolution; it costs no CPU
	// readback. Without 4x MSAA the renderer logs it and runs without the pass.
	ssao bool
	// pbr renders the window through an internal RGBA16F scene target, an exposure/ACES tonemap into
	// a UNORM swapchain image, and a separate 2D/sprites overlay pass. sample_count applies to the
	// scene target, which resolves to a single-sample image before tonemap; the overlay stays
	// single-sample. Without pbr, sample_count applies to the legacy swapchain. When false the legacy
	// swapchain path is byte-for-byte unchanged.
	pbr bool
	// pbr_ldr renders pbr window frames directly into the LDR swapchain target, with exposure, ACES
	// and sRGB encoding applied in the built-in PBR fragment shader. It keeps the swapchain depth
	// attachment and skips the RGBA16F scene target and fullscreen tonemap pass. It requires pbr, rejects
	// hdr and ssao, and does not support custom PBR material shaders. Post effects are ignored on this
	// path. View.clear is treated as linear scene-referred colour and tonemapped like the HDR path.
	// Only the built-in PBR shader is tonemapped: sky, legacy world draws and custom shaders write
	// linear colours and should not be mixed into a pbr_ldr frame.
	pbr_ldr bool
	// hdr renders the window through an RGBA16F scene target and tonemaps it. pbr enables hdr for
	// compatibility unless pbr_ldr is set; hdr without pbr uses the legacy world pipelines in the
	// same HDR scene.
	hdr bool
	// depth allocates the window depth image. False skips it for 2D-only frames; 3D draws then run
	// without depth testing, and PBR/HDR still require depth.
	depth bool = true
	// precompile_pipelines builds the legacy world pipelines at creation. False builds them on the
	// first window view instead, which trades a first-frame hitch for a faster start.
	precompile_pipelines bool = true
	// render_scale scales the HDR/PBR window scene target in (0, 1]. The resolve pass upscales it
	// to the swapchain, while the 2D overlay stays at full output resolution. It requires hdr or pbr
	// and cannot be combined with ssao or pbr_ldr.
	render_scale f32 = 1.0
	// low_shading selects the cheap Lambert plus multiply-only highlight PBR response for standard
	// materials: vertex normals (no normal map), simple range falloff, no clearcoat, no GI and
	// diffuse-only IBL. Custom material shaders keep their own response.
	low_shading bool
	// mobile enables the mobile GPU profile: standard PBR materials use the dedicated mobile shader
	// variant, and mobile custom-shader variants are selected when available. Desktop output stays
	// unchanged when this is false (the default).
	mobile bool
}

// resolve_renderer_options applies the compatibility rules and validates feature dependencies.
// SSAO runs on the legacy window and on the HDR/PBR scene target; without 4x MSAA it runs without
// the pass. Optional paths that cannot work together return an error here.
fn resolve_renderer_options(options RendererOptions) !RendererOptions {
	mut effective := options
	if effective.pbr_ldr {
		if !effective.pbr {
			return error('pbr_ldr requires pbr: true')
		}
		if effective.hdr {
			return error('pbr_ldr cannot be combined with hdr: true')
		}
		if effective.ssao {
			return error('pbr_ldr does not support ssao')
		}
	}
	if effective.pbr && !effective.pbr_ldr {
		// Compatibility: pbr callers predate the hdr flag, and PBR window mode has never run SSAO.
		effective.hdr = true
	}
	if effective.pbr && !effective.depth {
		return error('pbr requires depth: true')
	}
	if effective.hdr && !effective.depth {
		return error('hdr requires depth: true')
	}
	if !(effective.render_scale > 0.0 && effective.render_scale <= 1.0) {
		return error('render_scale must be in (0, 1]')
	}
	if effective.render_scale < 1.0 {
		if effective.ssao {
			return error('render_scale below 1.0 cannot be combined with ssao: true')
		}
		if effective.pbr_ldr {
			return error('render_scale below 1.0 needs the HDR scene target, not pbr_ldr')
		}
		if !effective.hdr && !effective.pbr {
			return error('render_scale below 1.0 requires hdr: true or pbr: true')
		}
	}
	if effective.ssao && !effective.hdr && effective.sample_count == 4 && !effective.depth {
		return error('ssao requires depth: true')
	}
	return effective
}

// Caps reports what the selected physical device and surface actually support. Values are sampled once
// at renderer creation; they never require a native Vulkan type at the call site. Recorder ceilings and
// pool capacities are reported separately by Renderer.limits().
pub struct Caps {
pub:
	device_name            string
	api_version            u32
	device_type            string
	sample_counts          []u32
	present_modes          []PresentMode
	timestamp_supported    bool
	multi_draw_indirect    bool
	draw_indirect_count    bool
	texture_compression_bc bool
	debug_utils            bool
	pipeline_cache_bytes   u64
	swapchain_capture      bool
}

// FrameLimits reports current capacities, not fixed ceilings. Geometry buffers double when a frame
// needs more, the scene light storage buffer doubles with the light list, and the material and
// texture descriptor budgets double as live counts pass the reported size. Read limits() again after
// adding content or rendering a heavy frame to see the new capacities.
pub struct FrameLimits {
pub:
	grows_on_demand      bool
	max_vertices         int
	max_indices          int
	max_instances        int
	max_lights           int
	material_descriptors int
	texture_descriptors  int
}

// Maps the public present mode to its Vulkan enum. The renderer uses it when creating or recreating
// a swapchain.
fn (mode PresentMode) vulkan_mode() vulkan.PresentModeKHR {
	return match mode {
		.fifo { vulkan.PresentModeKHR.fifo_khr }
		.mailbox { vulkan.PresentModeKHR.mailbox_khr }
		.immediate { vulkan.PresentModeKHR.immediate_khr }
	}
}

// Maps a Vulkan present mode back to the public enum. Unknown modes return none so callers can keep
// the requested fallback.
fn present_mode_from_vulkan(mode vulkan.PresentModeKHR) ?PresentMode {
	return match mode {
		.fifo_khr { PresentMode.fifo }
		.mailbox_khr { PresentMode.mailbox }
		.immediate_khr { PresentMode.immediate }
		else { none }
	}
}

// Picks the requested present mode when the surface supports it, otherwise FIFO. FIFO is the safe
// fallback required by Vulkan.
fn choose_present_mode(available []vulkan.PresentModeKHR, requested PresentMode) vulkan.PresentModeKHR {
	wanted := requested.vulkan_mode()
	if wanted in available {
		return wanted
	}
	// FIFO is the only mode the Vulkan specification requires, so it is the safe fallback.
	return vulkan.PresentModeKHR.fifo_khr
}

// sample_counts returns the power-of-two sample counts the device supports for a colour attachment.
fn supported_sample_counts(device &GpuDevice) []u32 {
	mut properties := vulkan.PhysicalDeviceProperties{}
	vulkan.get_physical_device_properties(device.physical, &properties)
	mut counts := []u32{}
	mut samples := u32(1)
	for samples <= 64 {
		if properties.limits.framebuffer_color_sample_counts & samples != 0
			&& properties.limits.framebuffer_depth_sample_counts & samples != 0 {
			counts << samples
		}
		samples <<= 1
	}
	if counts.len == 0 {
		counts << 1
	}
	return counts
}

// Clamps a requested MSAA sample count to the highest supported value at or below it. A request of
// zero becomes one sample.
fn choose_sample_count(device &GpuDevice, requested u32) u32 {
	counts := supported_sample_counts(device)
	mut wanted := requested
	if wanted == 0 {
		wanted = 1
	}
	if wanted in counts {
		return wanted
	}
	mut best := u32(1)
	for count in counts {
		if count <= wanted && count > best {
			best = count
		}
	}
	return best
}

// Reads the physical device name for Caps. It is called once during renderer creation.
fn device_name(device &GpuDevice) string {
	mut properties := vulkan.PhysicalDeviceProperties{}
	vulkan.get_physical_device_properties(device.physical, &properties)
	return unsafe { cstring_to_vstring(&properties.device_name[0]) }
}

// Reads the physical device's Vulkan API version for Caps.
fn device_api_version(device &GpuDevice) u32 {
	mut properties := vulkan.PhysicalDeviceProperties{}
	vulkan.get_physical_device_properties(device.physical, &properties)
	return properties.api_version
}

// Maps the Vulkan device type to a short public label for Caps.
fn device_type_name(device &GpuDevice) string {
	mut properties := vulkan.PhysicalDeviceProperties{}
	vulkan.get_physical_device_properties(device.physical, &properties)
	return match properties.device_type {
		.integrated_gpu { 'integrated' }
		.discrete_gpu { 'discrete' }
		.virtual_gpu { 'virtual' }
		.cpu { 'cpu' }
		else { 'other' }
	}
}
