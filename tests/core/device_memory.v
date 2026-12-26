module main

import neomys.vulkan

// Second smoke test: the device-memory path a renderer needs before it can draw anything.
// Creates a buffer, finds host-visible memory, binds it, maps and writes, then tears down.

fn main() {
	app := vulkan.ApplicationInfo{
		s_type:             .application_info
		p_application_name: vulkan.cstr('neomys-memory')
		api_version:        vulkan.api_version_1_3
	}
	ci := vulkan.InstanceCreateInfo{
		s_type:             .instance_create_info
		p_application_info: &app
	}
	mut instance := vulkan.null_instance()
	assert vulkan.create_instance(&ci, unsafe { nil }, &instance) == .success

	mut count := u32(0)
	assert vulkan.enumerate_physical_devices(instance, &count, unsafe { nil }) == .success
	assert count > 0
	mut devices := []vulkan.PhysicalDevice{len: int(count), init: vulkan.PhysicalDevice(unsafe { nil })}
	vulkan.enumerate_physical_devices(instance, &count, unsafe { &devices[0] })
	physical := devices[0]

	mut fam_count := u32(0)
	vulkan.get_physical_device_queue_family_properties(physical, &fam_count, unsafe { nil })
	mut families := []vulkan.QueueFamilyProperties{len: int(fam_count)}
	vulkan.get_physical_device_queue_family_properties(physical, &fam_count, unsafe { &families[0] })

	mut priority := f32(1.0)
	qci := vulkan.DeviceQueueCreateInfo{
		s_type:             .device_queue_create_info
		queue_family_index: 0
		queue_count:        1
		p_queue_priorities: &priority
	}
	dci := vulkan.DeviceCreateInfo{
		s_type:                  .device_create_info
		queue_create_info_count: 1
		p_queue_create_infos:    &qci
	}
	mut device := vulkan.null_device()
	assert vulkan.create_device(physical, &dci, unsafe { nil }, &device) == .success

	// ---- buffer ----
	size := u64(1024)
	bci := vulkan.BufferCreateInfo{
		s_type:       .buffer_create_info
		size:         size
		usage:        vulkan.buffer_usage_vertex_buffer_bit | vulkan.buffer_usage_transfer_dst_bit
		sharing_mode: .exclusive
	}
	mut buffer := vulkan.Buffer(0)
	assert vulkan.create_buffer(device, &bci, unsafe { nil }, &buffer) == .success

	mut reqs := vulkan.MemoryRequirements{}
	vulkan.get_buffer_memory_requirements(device, buffer, &reqs)
	println('buffer   size=${reqs.size} alignment=${reqs.alignment} type_bits=0x${reqs.memory_type_bits:x}')
	assert reqs.size >= size

	// ---- memory ----
	mut mem_props := vulkan.PhysicalDeviceMemoryProperties{}
	vulkan.get_physical_device_memory_properties(physical, &mem_props)
	mut type_index := -1
	for i in 0 .. int(mem_props.memory_type_count) {
		mt := mem_props.memory_types[i]
		if mt.property_flags & vulkan.memory_property_host_visible_bit != 0
			&& mt.property_flags & vulkan.memory_property_host_coherent_bit != 0 {
			type_index = i
			break
		}
	}
	assert type_index >= 0
	println('memory   ${mem_props.memory_type_count} types, ${mem_props.memory_heap_count} heaps, picked ${type_index}')

	ai := vulkan.MemoryAllocateInfo{
		s_type:            .memory_allocate_info
		allocation_size:   reqs.size
		memory_type_index: u32(type_index)
	}
	mut memory := vulkan.DeviceMemory(0)
	assert vulkan.allocate_memory(device, &ai, unsafe { nil }, &memory) == .success
	assert vulkan.bind_buffer_memory(device, buffer, memory, 0) == .success

	// ---- map, write, unmap ----
	mut mapped := voidptr(unsafe { nil })
	assert vulkan.map_memory(device, memory, 0, reqs.size, 0, &mapped) == .success
	assert voidptr(mapped) != unsafe { nil }
	mut payload := []u8{len: int(size), init: 0x5A}
	unsafe { vmemcpy(mapped, payload.data, payload.len) }
	vulkan.unmap_memory(device, memory)

	// ---- teardown, reverse order ----
	vulkan.destroy_buffer(device, buffer, unsafe { nil })
	vulkan.free_memory(device, memory, unsafe { nil })
	vulkan.destroy_device(device, unsafe { nil })
	vulkan.destroy_instance(instance, unsafe { nil })
	println('ok')
}
