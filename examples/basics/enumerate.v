module main

import neomys.vulkan

// Headless example: prints what the Vulkan loader and physical devices expose. It uses raw Vulkan
// bindings instead of Renderer, so it is useful for checking a driver or learning the layers below
// neomys. It needs no display or swapchain.
// Build: v -no-memory-limit -o enumerate enumerate.v
// Run:   ./enumerate          (no display needed)

fn main() {
	// The loader version is available before any instance exists.
	mut version := u32(0)
	vulkan.enumerate_instance_version(&version)
	app := vulkan.ApplicationInfo{
		s_type:             .application_info
		p_application_name: vulkan.cstr('neomys-enumerate')
		api_version:        vulkan.api_version_1_3
	}
	ci := vulkan.InstanceCreateInfo{
		s_type:             .instance_create_info
		p_application_info: &app
	}
	// Create a minimal instance. This example asks for no layers or extensions.
	mut instance := vulkan.null_instance()
	assert vulkan.create_instance(&ci, unsafe { nil }, &instance) == .success
	println('loader ${vulkan.version_string(version)}')

	// Instance extensions add optional loader features such as surface creation or debugging.
	exts := vulkan.enumerate_instance_extensions()!
	println('instance extensions: ${exts.len}')
	for e in exts {
		println('  ${unsafe { cstring_to_vstring(&e.extension_name[0]) }}')
	}

	// A machine can expose more than one physical device.
	mut count := u32(0)
	assert vulkan.enumerate_physical_devices(instance, &count, unsafe { nil }) == .success
	mut devices := []vulkan.PhysicalDevice{len: int(count), init: vulkan.PhysicalDevice(unsafe {
		nil
	})}
	vulkan.enumerate_physical_devices(instance, &count, unsafe { &devices[0] })

	for i, dev in devices {
		// Properties name the device and describe its API version and type.
		mut props := vulkan.PhysicalDeviceProperties{}
		vulkan.get_physical_device_properties(dev, &props)
		println('device ${i}: ${unsafe { cstring_to_vstring(&props.device_name[0]) }}')
		println('  api ${vulkan.version_string(props.api_version)}, type ${props.device_type}')

		// Queue families describe the work a device accepts: graphics, compute and transfer.
		mut family_count := u32(0)
		vulkan.get_physical_device_queue_family_properties(dev, &family_count, unsafe { nil })
		mut families := []vulkan.QueueFamilyProperties{len: int(family_count)}
		vulkan.get_physical_device_queue_family_properties(dev, &family_count, unsafe {
			&families[0]
		})
		for j, family in families {
			println('  queue family ${j}: ${family.queue_count} queues, flags 0x${family.queue_flags:x}')
		}

		// Memory heaps report how much device-local and host-visible memory is available.
		mut memory := vulkan.PhysicalDeviceMemoryProperties{}
		vulkan.get_physical_device_memory_properties(dev, &memory)
		for j in 0 .. int(memory.memory_heap_count) {
			heap := memory.memory_heaps[j]
			println('  heap ${j}: ${heap.size / (1024 * 1024)} MiB, flags 0x${heap.flags:x}')
		}
	}
	// The example owns this instance, so destroy it before exit.
	vulkan.destroy_instance(instance, unsafe { nil })
}
