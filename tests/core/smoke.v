module main

import neomys.vulkan

fn pick_graphics_family(props []vulkan.QueueFamilyProperties) int {
	for i, p in props {
		if p.queue_flags & vulkan.queue_graphics_bit != 0 {
			return i
		}
	}
	return -1
}

fn main() {
	// ---- loader ----
	mut loader := u32(0)
	assert vulkan.enumerate_instance_version(&loader) == .success
	println('loader  ${vulkan.version_string(loader)}')

	exts := vulkan.enumerate_instance_extensions()!
	layers := vulkan.enumerate_instance_layers()!
	println('globals ${exts.len} instance extensions, ${layers.len} layers')

	// ---- instance ----
	app := vulkan.ApplicationInfo{
		s_type:              .application_info
		p_application_name:  vulkan.cstr('neomys-smoke')
		application_version: vulkan.make_version(0, 1, 0)
		p_engine_name:       vulkan.cstr('neomys')
		engine_version:      vulkan.make_version(0, 1, 0)
		api_version:         vulkan.api_version_1_3
	}
	ci := vulkan.InstanceCreateInfo{
		s_type:             .instance_create_info
		p_application_info: &app
	}
	mut instance := vulkan.null_instance()
	assert vulkan.create_instance(&ci, unsafe { nil }, &instance) == .success
	println('instance ${voidptr(instance)}')

	// ---- physical devices ----
	mut count := u32(0)
	assert vulkan.enumerate_physical_devices(instance, &count, unsafe { nil }) == .success
	assert count > 0
	mut devices := []vulkan.PhysicalDevice{len: int(count), init: vulkan.PhysicalDevice(unsafe { nil })}
	vulkan.enumerate_physical_devices(instance, &count, unsafe { &devices[0] })
	physical := devices[0]
	mut props := vulkan.PhysicalDeviceProperties{}
	vulkan.get_physical_device_properties(physical, &props)
	name := unsafe { cstring_to_vstring(&props.device_name[0]) }
	println('device  "${name}" api ${vulkan.version_string(props.api_version)} max2d ${props.limits.max_image_dimension_2d}')

	// ---- queue families ----
	mut fam_count := u32(0)
	vulkan.get_physical_device_queue_family_properties(physical, &fam_count, unsafe { nil })
	mut families := []vulkan.QueueFamilyProperties{len: int(fam_count)}
	vulkan.get_physical_device_queue_family_properties(physical, &fam_count, unsafe { &families[0] })
	fam := pick_graphics_family(families)
	println('queues  ${fam_count} families, graphics=${fam}')
	assert fam >= 0

	// ---- logical device ----
	mut priority := f32(1.0)
	qci := vulkan.DeviceQueueCreateInfo{
		s_type:             .device_queue_create_info
		queue_family_index: u32(fam)
		queue_count:        1
		p_queue_priorities: &priority
	}
	dci := vulkan.DeviceCreateInfo{
		s_type:                     .device_create_info
		queue_create_info_count:    1
		p_queue_create_infos:       &qci
		enabled_extension_count:    0
		pp_enabled_extension_names: unsafe { nil }
	}
	mut device := vulkan.null_device()
	assert vulkan.create_device(physical, &dci, unsafe { nil }, &device) == .success
	mut queue := vulkan.Queue(unsafe { nil })
	vulkan.get_device_queue(device, u32(fam), 0, &queue)
	println('device  ${voidptr(device)} queue ${voidptr(queue)}')
	assert voidptr(queue) != unsafe { nil }

	vulkan.destroy_device(device, unsafe { nil })
	vulkan.destroy_instance(instance, unsafe { nil })
	println('ok')
}
