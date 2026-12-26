module main

import neomys.vulkan

// Xlib via direct externs: four functions, no wrapper library. The window exists only to own a surface.
#flag -lX11

fn C.XOpenDisplay(name &char) voidptr
fn C.XDefaultRootWindow(dpy voidptr) u64
fn C.XCreateSimpleWindow(dpy voidptr, parent u64, x int, y int, width u32, height u32, border_width u32, border u64, background u64) u64
fn C.XMapWindow(dpy voidptr, win u64) int
fn C.XFlush(dpy voidptr) int
fn C.XDestroyWindow(dpy voidptr, win u64) int

fn main() {
	// ---- window ----
	dpy := C.XOpenDisplay(unsafe { nil })
	if dpy == unsafe { nil } {
		println('no X display (run under xvfb-run)')
		return
	}
	root := C.XDefaultRootWindow(dpy)
	win := C.XCreateSimpleWindow(dpy, root, 0, 0, 640, 360, 0, 0, 0xFFFFFF)
	assert win != 0
	C.XMapWindow(dpy, win)
	C.XFlush(dpy)
	println('window   ${win}')

	// ---- instance with the two surface extensions ----
	wanted := ['VK_KHR_surface', 'VK_KHR_xlib_surface']
	available := vulkan.enumerate_instance_extensions()!
	for w in wanted {
		assert available.any(unsafe { cstring_to_vstring(&it.extension_name[0]) } == w), '${w} not available'
	}
	mut ext_ptrs := []&char{cap: wanted.len}
	for w in wanted {
		ext_ptrs << vulkan.cstr(w)
	}
	app := vulkan.ApplicationInfo{
		s_type:             .application_info
		p_application_name: vulkan.cstr('neomys-surface')
		api_version:        vulkan.api_version_1_3
	}
	ci := vulkan.InstanceCreateInfo{
		s_type:                     .instance_create_info
		p_application_info:         &app
		enabled_extension_count:    u32(wanted.len)
		pp_enabled_extension_names: unsafe { &ext_ptrs[0] }
	}
	mut instance := vulkan.null_instance()
	assert vulkan.create_instance(&ci, unsafe { nil }, &instance) == .success

	// ---- surface ----
	sci := vulkan.XlibSurfaceCreateInfoKHR{
		s_type: .xlib_surface_create_info_khr
		dpy:    dpy
		window: win
	}
	mut surface := vulkan.SurfaceKHR(0)
	assert vulkan.create_xlib_surface_khr(instance, &sci, unsafe { nil }, &surface) == .success
	println('surface  ${surface}')

	// ---- device ----
	mut dev_count := u32(0)
	assert vulkan.enumerate_physical_devices(instance, &dev_count, unsafe { nil }) == .success
	assert dev_count > 0
	mut devices := []vulkan.PhysicalDevice{len: int(dev_count), init: vulkan.PhysicalDevice(unsafe { nil })}
	vulkan.enumerate_physical_devices(instance, &dev_count, unsafe { &devices[0] })
	physical := devices[0]

	mut fam_count := u32(0)
	vulkan.get_physical_device_queue_family_properties(physical, &fam_count, unsafe { nil })
	mut families := []vulkan.QueueFamilyProperties{len: int(fam_count)}
	vulkan.get_physical_device_queue_family_properties(physical, &fam_count, unsafe { &families[0] })

	mut family := -1
	for i in 0 .. int(fam_count) {
		mut supported := u32(0)
		vulkan.get_physical_device_surface_support_khr(physical, u32(i), surface, &supported)
		if supported != 0 && families[i].queue_flags & vulkan.queue_graphics_bit != 0 {
			family = i
			break
		}
	}
	assert family >= 0, 'no graphics+present queue family'

	mut priority := f32(1.0)
	qci := vulkan.DeviceQueueCreateInfo{
		s_type:             .device_queue_create_info
		queue_family_index: u32(family)
		queue_count:        1
		p_queue_priorities: &priority
	}
	dev_ext := vulkan.cstr('VK_KHR_swapchain')
	dci := vulkan.DeviceCreateInfo{
		s_type:                     .device_create_info
		queue_create_info_count:    1
		p_queue_create_infos:       &qci
		enabled_extension_count:    1
		pp_enabled_extension_names: &dev_ext
	}
	mut device := vulkan.null_device()
	assert vulkan.create_device(physical, &dci, unsafe { nil }, &device) == .success

	// ---- surface capabilities ----
	mut caps := vulkan.SurfaceCapabilitiesKHR{}
	assert vulkan.get_physical_device_surface_capabilities_khr(physical, surface, &caps) == .success
	mut fmt_count := u32(0)
	assert vulkan.get_physical_device_surface_formats_khr(physical, surface, &fmt_count, unsafe { nil }) == .success
	assert fmt_count > 0
	mut formats := []vulkan.SurfaceFormatKHR{len: int(fmt_count)}
	vulkan.get_physical_device_surface_formats_khr(physical, surface, &fmt_count, unsafe { &formats[0] })
	mut mode_count := u32(0)
	vulkan.get_physical_device_surface_present_modes_khr(physical, surface, &mode_count, unsafe { nil })
	mut modes := []vulkan.PresentModeKHR{len: int(mode_count)}
	vulkan.get_physical_device_surface_present_modes_khr(physical, surface, &mode_count, unsafe { &modes[0] })

	extent := if caps.current_extent.width != 0xFFFFFFFF {
		caps.current_extent
	} else {
		vulkan.Extent2D{
			width:  640
			height: 360
		}
	}
	println('caps     images ${caps.min_image_count}..${caps.max_image_count} extent ${extent.width}x${extent.height} formats=${fmt_count} modes=${mode_count}')

	// ---- swapchain ----
	sc := vulkan.SwapchainCreateInfoKHR{
		s_type:             .swapchain_create_info_khr
		surface:            surface
		min_image_count:    caps.min_image_count + 1
		image_format:       formats[0].format
		image_color_space:  formats[0].color_space
		image_extent:       extent
		image_array_layers: 1
		image_usage:        vulkan.image_usage_color_attachment_bit
		image_sharing_mode: .exclusive
		pre_transform:      vulkan.surface_transform_identity_bit_khr
		composite_alpha:    vulkan.composite_alpha_opaque_bit_khr
		present_mode:       .fifo_khr
		clipped:            vulkan.vk_true
	}
	mut swapchain := vulkan.SwapchainKHR(0)
	assert vulkan.create_swapchain_khr(device, &sc, unsafe { nil }, &swapchain) == .success

	mut image_count := u32(0)
	assert vulkan.get_swapchain_images_khr(device, swapchain, &image_count, unsafe { nil }) == .success
	assert image_count > 0
	println('swapchain ${swapchain} with ${image_count} images')

	vulkan.destroy_swapchain_khr(device, swapchain, unsafe { nil })
	vulkan.destroy_surface_khr(instance, surface, unsafe { nil })
	vulkan.destroy_device(device, unsafe { nil })
	vulkan.destroy_instance(instance, unsafe { nil })
	C.XDestroyWindow(dpy, win)
	// XCloseDisplay is deliberately skipped: with the NVIDIA driver, closing the display after
	// Vulkan WSI teardown can crash inside libX11. Process exit closes the connection anyway.
	println('ok')
}
