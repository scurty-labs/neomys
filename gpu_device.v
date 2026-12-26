module neomys

import os
import neomys.vulkan

// An instance plus the first physical device that can both draw to the surface and present to it.
struct GpuDevice {
mut:
	instance     vulkan.Instance
	physical     vulkan.PhysicalDevice
	handle       vulkan.Device
	queue        vulkan.Queue
	queue_family u32
	// Timestamp support is optional (lavapipe often exposes none); 0 means do not create query pools.
	timestamp_valid_bits      u32
	timestamp_period          f32
	multi_draw_indirect       bool
	draw_indirect_count       bool
	dynamic_rendering         bool
	max_bound_descriptor_sets u32
	texture_compression_bc    bool
	debug_utils               bool
	debug_messenger           vulkan.DebugUtilsMessengerEXT
	validation_sink           voidptr
	// DeviceMemoryTracker behind every VkDeviceMemory allocation; see metrics.v.
	memory_tracker voidptr
	// Buffers whose handles may still be referenced by an in-flight frame; released on reap.
	retired_buffers      []Buffer
	debug_create_proc    voidptr
	debug_destroy_proc   voidptr
	debug_begin_proc     voidptr
	debug_end_proc       voidptr
	pipeline_cache       vulkan.PipelineCache
	pipeline_cache_path  string
	pipeline_cache_bytes u64
	// classic holds the render-pass and framebuffer cache used when dynamic rendering is absent.
	classic &ClassicRenderState = unsafe { nil }
}

// vulkan_version formats a packed Vulkan version as major.minor.patch.
fn vulkan_version(version u32) string {
	return '${version >> 22}.${(version >> 12) & 0x3ff}.${version & 0xfff}'
}

// driver_version_label keeps the packed vendor driver number readable in startup output. Mesa,
// AMD and Intel use the Vulkan 1.0 packing; NVIDIA uses its own variant 3 packing.
fn driver_version_label(version u32) string {
	variant := (version >> 29) & 0x7
	if variant == 3 {
		major := (version >> 22) & 0x3ff
		minor := (version >> 14) & 0xff
		patch := (version >> 6) & 0xff
		build := version & 0x3f
		return '${major}.${minor}.${patch}.${build}'
	}
	major := (version >> 22) & 0x7f
	minor := (version >> 12) & 0x3ff
	patch := version & 0xfff
	return '${major}.${minor}.${patch}'
}

// device_label names the GPU without repeating a vendor that is already in the Vulkan name.
fn device_label(vendor_id u32, name string) string {
	label := vendor_label(vendor_id)
	if label.starts_with('0x') || name.to_lower().starts_with(label.to_lower()) {
		return name
	}
	return '${label} ${name}'
}

// vendor_label names the driver vendor without exposing numeric vendor IDs in the startup line.
fn vendor_label(vendor_id u32) string {
	return match vendor_id {
		0x10de { 'NVIDIA' }
		0x1002 { 'AMD' }
		0x8086 { 'Intel' }
		0x10005 { 'Mesa' }
		0x5143 { 'Qualcomm' }
		0x13b5 { 'ARM' }
		else { '0x${vendor_id:x}' }
	}
}

// device_type_label keeps startup output short and consistent.
fn device_type_label(kind vulkan.PhysicalDeviceType) string {
	return match kind {
		.discrete_gpu { 'discrete' }
		.integrated_gpu { 'integrated' }
		.virtual_gpu { 'virtual' }
		.cpu { 'cpu' }
		else { 'other' }
	}
}

// memory_summary reports total and device-local memory in MiB. It is called once after selection.
fn memory_summary(physical vulkan.PhysicalDevice) string {
	mut properties := vulkan.PhysicalDeviceMemoryProperties{}
	vulkan.get_physical_device_memory_properties(physical, &properties)
	mut total := u64(0)
	mut local := u64(0)
	for i in 0 .. properties.memory_heap_count {
		heap := properties.memory_heaps[i]
		total += u64(heap.size)
		if heap.flags & vulkan.memory_property_device_local_bit != 0 {
			local += u64(heap.size)
		}
	}
	return '${f64(local) / 1048576.0:.0f} MiB device-local · ${f64(total) / 1048576.0:.0f} MiB total'
}

// create_instance creates the Vulkan instance and enables debug utilities when available. It is the
// first step for both windowed and headless devices.
fn create_instance(app_name string, extensions []string) !vulkan.Instance {
	mut enabled := extensions.clone()
	if has_instance_extension('VK_EXT_debug_utils') && 'VK_EXT_debug_utils' !in enabled {
		enabled << 'VK_EXT_debug_utils'
	}
	debug_log('Vulkan instance · app "${app_name}" · API 1.3 · extensions ${if enabled.len == 0 {
		'none'
	} else {
		enabled.join(', ')
	}}')
	debug_log('instance extensions: ${enabled} · debug utils ${has_instance_extension('VK_EXT_debug_utils')}')
	mut extension_ptrs := []&char{cap: enabled.len}
	for extension in enabled {
		extension_ptrs << vulkan.cstr(extension)
	}
	mut app := vulkan.ApplicationInfo{
		s_type:             .application_info
		p_application_name: vulkan.cstr(app_name)
		api_version:        vulkan.api_version_1_3
	}
	mut ci := vulkan.InstanceCreateInfo{
		s_type:                  .instance_create_info
		p_application_info:      &app
		enabled_extension_count: u32(enabled.len)
	}
	if enabled.len > 0 {
		ci.pp_enabled_extension_names = unsafe { &extension_ptrs[0] }
	}
	mut instance := vulkan.null_instance()
	mut result := vulkan.create_instance(&ci, unsafe { nil }, &instance)
	if result != .success {
		// Older loaders can reject a 1.3 instance; retry at 1.1 and let device selection choose
		// dynamic rendering or the classic render-pass path from the physical device features.
		app.api_version = vulkan.api_version_1_1
		result = vulkan.create_instance(&ci, unsafe { nil }, &instance)
	}
	if result != .success {
		return error('vkCreateInstance failed: ${result} (no Vulkan driver, or a surface extension is missing)')
	}
	return instance
}

// device_score ranks a physical device by class and 2D image limit. Device selection uses it to prefer
// a discrete GPU while still accepting integrated or software devices.
fn device_score(properties vulkan.PhysicalDeviceProperties) int {
	mut score := match properties.device_type {
		.discrete_gpu { 1000 }
		.integrated_gpu { 600 }
		.virtual_gpu { 300 }
		.cpu { 100 }
		else { 0 }
	}
	// Prefer devices with a larger 2D image limit when the device class ties.
	score += int(properties.limits.max_image_dimension_2d / 1024)
	return score
}

// Without a surface (headless rendering) no present support is needed and VK_KHR_swapchain is not
// enabled. Devices are scored so a discrete GPU wins over an integrated one, with the first usable
// queue family on the winning device selected.
fn create_vulkan_device(instance vulkan.Instance, surface vulkan.SurfaceKHR) !GpuDevice {
	mut count := u32(0)
	if vulkan.enumerate_physical_devices(instance, &count, unsafe { nil }) != .success || count == 0 {
		debug_log('no Vulkan physical devices')
		return error('no Vulkan physical devices')
	}
	mut devices := []vulkan.PhysicalDevice{len: int(count), init: vulkan.PhysicalDevice(unsafe {
		nil
	})}
	vulkan.enumerate_physical_devices(instance, &count, unsafe { &devices[0] })
	debug_log('${count} physical device(s) found')

	mut chosen := vulkan.PhysicalDevice(unsafe { nil })
	mut family := u32(0)
	mut timestamp_bits := u32(0)
	mut best_score := -1
	for di in 0 .. int(count) {
		device := devices[di]
		mut device_properties := vulkan.PhysicalDeviceProperties{}
		vulkan.get_physical_device_properties(device, &device_properties)
		debug_log('candidate ${device_label(device_properties.vendor_id, unsafe {
			cstring_to_vstring(&device_properties.device_name[0])
		})} · ${device_type_label(device_properties.device_type)} · score ${device_score(device_properties)} · Vulkan ${vulkan_version(device_properties.api_version)}')
		mut family_count := u32(0)
		vulkan.get_physical_device_queue_family_properties(device, &family_count, unsafe { nil })
		if family_count == 0 {
			continue
		}
		mut families := []vulkan.QueueFamilyProperties{len: int(family_count)}
		vulkan.get_physical_device_queue_family_properties(device, &family_count, unsafe {
			&families[0]
		})
		for fi in 0 .. int(family_count) {
			if families[fi].queue_flags & vulkan.queue_graphics_bit == 0 {
				continue
			}
			if surface != vulkan.SurfaceKHR(0) {
				mut supported := u32(0)
				if vulkan.get_physical_device_surface_support_khr(device, u32(fi), surface,
					&supported) != .success {
					continue
				}
				if supported == 0 {
					continue
				}
			}
			score := device_score(device_properties)
			if score > best_score {
				chosen = device
				family = u32(fi)
				timestamp_bits = families[fi].timestamp_valid_bits
				best_score = score
			}
		}
	}
	if best_score < 0 {
		debug_log('no graphics + present queue family for this surface')
		return error('no graphics + present queue family for this surface')
	}

	mut chosen_properties := vulkan.PhysicalDeviceProperties{}
	vulkan.get_physical_device_properties(chosen, &chosen_properties)
	mut available := vulkan.PhysicalDeviceFeatures{}
	vulkan.get_physical_device_features(chosen, &available)
	mut available13 := vulkan.PhysicalDeviceVulkan13Features{
		s_type: .physical_device_vulkan_1_3_features
	}
	mut available12 := vulkan.PhysicalDeviceVulkan12Features{
		s_type: .physical_device_vulkan_1_2_features
	}
	has_vulkan12 := chosen_properties.api_version >= vulkan.api_version_1_2
	has_vulkan13 := chosen_properties.api_version >= vulkan.api_version_1_3
	if has_vulkan12 {
		if has_vulkan13 {
			available12.p_next = unsafe { voidptr(&available13) }
		}
		mut queried := vulkan.PhysicalDeviceFeatures2{
			s_type: .physical_device_features_2
			p_next: unsafe { voidptr(&available12) }
		}
		vulkan.get_physical_device_features2(chosen, &queried)
	}
	mut use_dynamic_rendering := has_vulkan13
		&& available13.dynamic_rendering == vulkan.vk_true
	$if neomys_force_classic ? {
		use_dynamic_rendering = false
	}
	mut enabled := vulkan.PhysicalDeviceFeatures{}
	if available.multi_draw_indirect == vulkan.vk_true {
		enabled.multi_draw_indirect = vulkan.vk_true
	}
	if available.texture_compression_bc == vulkan.vk_true {
		enabled.texture_compression_bc = vulkan.vk_true
	}
	mut enabled13 := vulkan.PhysicalDeviceVulkan13Features{
		s_type:            .physical_device_vulkan_1_3_features
		dynamic_rendering: if use_dynamic_rendering { vulkan.vk_true } else { u32(0) }
	}
	mut enabled12 := vulkan.PhysicalDeviceVulkan12Features{
		s_type: .physical_device_vulkan_1_2_features
		p_next: unsafe { voidptr(&enabled13) }
	}
	if use_dynamic_rendering && available12.draw_indirect_count == vulkan.vk_true {
		enabled12.draw_indirect_count = vulkan.vk_true
	}
	mut priority := f32(1.0)
	mut queue_ci := vulkan.DeviceQueueCreateInfo{
		s_type:             .device_queue_create_info
		queue_family_index: family
		queue_count:        1
		p_queue_priorities: &priority
	}
	mut ci := vulkan.DeviceCreateInfo{
		s_type:                  .device_create_info
		queue_create_info_count: 1
		p_queue_create_infos:    &queue_ci
		p_enabled_features:      &enabled
	}
	// Vulkan 1.3 uses dynamic rendering and chains the Vulkan 1.2/1.3 feature structs. Older
	// devices take the classic render-pass fallback and must not receive feature chains they do not
	// support.
	if use_dynamic_rendering {
		ci.p_next = unsafe { voidptr(&enabled12) }
	}
	// Keep the extension name pointer alive until after create_device; a block-scoped local would
	// leave ci.pp_enabled_extension_names dangling, which breaks under optimized builds.
	swapchain_extension := vulkan.cstr('VK_KHR_swapchain')
	if surface != vulkan.SurfaceKHR(0) {
		ci.enabled_extension_count = 1
		ci.pp_enabled_extension_names = &swapchain_extension
	}
	mut handle := vulkan.null_device()
	if vulkan.create_device(chosen, &ci, unsafe { nil }, &handle) != .success {
		debug_log('vkCreateDevice failed')
		return error('vkCreateDevice failed')
	}
	mut queue := vulkan.Queue(unsafe { nil })
	vulkan.get_device_queue(handle, family, 0, &queue)
	mut properties := vulkan.PhysicalDeviceProperties{}
	vulkan.get_physical_device_properties(chosen, &properties)
	chosen_name := unsafe { cstring_to_vstring(&properties.device_name[0]) }
	debug_log('${device_label(properties.vendor_id, chosen_name)} · ${device_type_label(properties.device_type)} · Vulkan ${vulkan_version(properties.api_version)} · driver ${driver_version_label(properties.driver_version)} · queue ${family}')
	debug_log('memory · ${memory_summary(chosen)} · timestamps ${timestamp_bits} bits')
	debug_log('selected score ${best_score} · timestamps ${timestamp_bits} bits · ${memory_summary(chosen)}')
	cache_path := pipeline_cache_path(chosen_name, properties.driver_version, properties.device_id)
	cache_data := os.read_bytes(cache_path) or { []u8{} }
	debug_log('pipeline cache · ${f64(cache_data.len) / 1024.0:.1f} KiB loaded · ${cache_path}')
	mut cache_ci := vulkan.PipelineCacheCreateInfo{
		s_type:            .pipeline_cache_create_info
		initial_data_size: u32(cache_data.len)
	}
	if cache_data.len > 0 {
		cache_ci.p_initial_data = cache_data.data
	}
	mut pipeline_cache := vulkan.PipelineCache(0)
	if vulkan.create_pipeline_cache(handle, &cache_ci, unsafe { nil }, &pipeline_cache) !=
		.success {
		pipeline_cache = vulkan.PipelineCache(0)
		debug_log('vkCreatePipelineCache failed; continuing without a cache')
	} else {
		debug_log('pipeline cache created')
	}
	debug_utils := has_instance_extension('VK_EXT_debug_utils')
	debug_log('features · dynamic rendering ${use_dynamic_rendering} · classic render passes ${!use_dynamic_rendering} · indirect count ${enabled12.draw_indirect_count == vulkan.vk_true} · multi-draw ${enabled.multi_draw_indirect == vulkan.vk_true} · BC ${enabled.texture_compression_bc == vulkan.vk_true} · debug utils ${debug_utils}')
	mut messenger := vulkan.DebugUtilsMessengerEXT(0)
	sink := &ValidationSink{}
	if debug_utils {
		messenger_ci := vulkan.DebugUtilsMessengerCreateInfoEXT{
			s_type:            .debug_utils_messenger_create_info_ext
			message_severity:  vulkan.debug_utils_message_severity_warning_bit_ext |
				vulkan.debug_utils_message_severity_error_bit_ext
			message_type:      vulkan.debug_utils_message_type_general_bit_ext |
				vulkan.debug_utils_message_type_validation_bit_ext |
				vulkan.debug_utils_message_type_performance_bit_ext
			pfn_user_callback: validation_callback
			p_user_data:       voidptr(sink)
		}
		create_proc := voidptr(vulkan.get_instance_proc_addr(instance,
			vulkan.cstr('vkCreateDebugUtilsMessengerEXT')))
		if create_proc != unsafe { nil } {
			create := unsafe { DebugMessengerCreateFn(create_proc) }
			if create(instance, &messenger_ci, unsafe { nil }, &messenger) != .success {
				messenger = vulkan.DebugUtilsMessengerEXT(0)
			}
		}
	}
	return GpuDevice{
		instance:                  instance
		physical:                  chosen
		handle:                    handle
		queue:                     queue
		queue_family:              family
		timestamp_valid_bits:      timestamp_bits
		timestamp_period:          properties.limits.timestamp_period
		multi_draw_indirect:       enabled.multi_draw_indirect == vulkan.vk_true
		draw_indirect_count:       enabled12.draw_indirect_count == vulkan.vk_true
		dynamic_rendering:         use_dynamic_rendering
		max_bound_descriptor_sets: properties.limits.max_bound_descriptor_sets
		texture_compression_bc:    available.texture_compression_bc == vulkan.vk_true
		classic:                   &ClassicRenderState{
			device: handle
		}
		debug_utils:               debug_utils && messenger != vulkan.DebugUtilsMessengerEXT(0)
		debug_messenger:           messenger
		validation_sink:           voidptr(sink)
		memory_tracker:            voidptr(new_device_memory_tracker())
		debug_create_proc:         voidptr(vulkan.get_instance_proc_addr(instance,
			vulkan.cstr('vkCreateDebugUtilsMessengerEXT')))
		debug_destroy_proc:        voidptr(vulkan.get_instance_proc_addr(instance,
			vulkan.cstr('vkDestroyDebugUtilsMessengerEXT')))
		debug_begin_proc:          voidptr(vulkan.get_instance_proc_addr(instance,
			vulkan.cstr('vkCmdBeginDebugUtilsLabelEXT')))
		debug_end_proc:            voidptr(vulkan.get_instance_proc_addr(instance,
			vulkan.cstr('vkCmdEndDebugUtilsLabelEXT')))
		pipeline_cache:            pipeline_cache
		pipeline_cache_path:       cache_path
		pipeline_cache_bytes:      u64(cache_data.len)
	}
}

// wait_idle blocks until every queue operation finishes. Teardown and readback paths use it before
// freeing or reading resources.
fn (d &GpuDevice) wait_idle() ! {
	if vulkan.device_wait_idle(d.handle) != .success {
		return error('vkDeviceWaitIdle failed')
	}
}

// find_memory_type picks the first memory type that supports every property flag in `properties`.
fn (d &GpuDevice) find_memory_type(type_bits u32, properties u32) !u32 {
	mut memory_properties := vulkan.PhysicalDeviceMemoryProperties{}
	vulkan.get_physical_device_memory_properties(d.physical, &memory_properties)
	for i in 0 .. memory_properties.memory_type_count {
		if type_bits & (u32(1) << i) == 0 {
			continue
		}
		if memory_properties.memory_types[int(i)].property_flags & properties == properties {
			return i
		}
	}
	return error('no memory type for flags 0x${properties:x}')
}

// Allocates and binds memory for an image. The caller owns the memory and frees it with
// free_memory when the image is destroyed.
fn (d &GpuDevice) allocate_image_memory(requirements vulkan.MemoryRequirements, memory_type u32,
	image vulkan.Image) !vulkan.DeviceMemory {
	memory := d.allocate_memory(requirements.size, memory_type)!
	if vulkan.bind_image_memory(d.handle, image, memory, 0) != .success {
		d.free_memory(memory)
		return error('vkBindImageMemory failed')
	}
	return memory
}

// create_host_buffer allocates a mapped host-visible buffer without a renderer allocator. It is used
// by standalone device paths and by headless helpers.
fn (d &GpuDevice) create_host_buffer(size u64, usage u32) !Buffer {
	return d.create_host_buffer_with_allocator(unsafe { nil }, size, usage)
}

// Picks the memory type for a host buffer. Readbacks prefer cached host memory, which the CPU reads
// an order of magnitude faster than write-combined memory; devices without it fall back to plain
// coherent memory, so both allocation paths share this one decision.
fn (d &GpuDevice) find_host_memory_type(type_bits u32, cached bool) !u32 {
	wanted := vulkan.memory_property_host_visible_bit | vulkan.memory_property_host_coherent_bit
	if cached {
		memory_type := d.find_memory_type(type_bits, wanted |
			vulkan.memory_property_host_cached_bit) or { u32(0xffffffff) }
		if memory_type != u32(0xffffffff) {
			return memory_type
		}
	}
	return d.find_memory_type(type_bits, wanted)
}

// A host buffer the GPU writes and the CPU then reads (a target colour, a screenshot, a GPU solve).
// Cached host memory reads an order of magnitude faster than the write-combined memory a CPU-written
// staging buffer wants, so ask for it and fall back to plain coherent memory when the device has no
// cached host type.
fn (d &GpuDevice) create_readback_buffer(size u64, usage u32) !Buffer {
	return d.create_readback_buffer_with_allocator(unsafe { nil }, size, usage)
}

// create_readback_buffer_with_allocator allocates cached host memory through the supplied allocator,
// or directly on the device when no allocator is given. Readbacks use it for fast CPU access.
fn (d &GpuDevice) create_readback_buffer_with_allocator(allocator voidptr, size u64,
	usage u32) !Buffer {
	if allocator != unsafe { nil } {
		heap_allocator := unsafe { &BufferAllocator(allocator) }
		mut buffer := heap_allocator.create_cached(d, size, usage)!
		buffer.allocator = allocator
		return buffer
	}
	return d.create_host_buffer_direct(size, usage, true)
}

// create_host_buffer_with_allocator suballocates a host-visible buffer from a renderer allocator, or
// falls back to a direct allocation. Upload staging uses it to reuse memory across transfers.
fn (d &GpuDevice) create_host_buffer_with_allocator(allocator voidptr, size u64, usage u32) !Buffer {
	if allocator != unsafe { nil } {
		heap_allocator := unsafe { &BufferAllocator(allocator) }
		mut buffer := heap_allocator.create(d, size, usage, true)!
		buffer.allocator = allocator
		return buffer
	}
	return d.create_host_buffer_direct(size, usage, false)
}

// create_host_buffer_direct creates, allocates and maps one host-visible buffer without a
// suballocator. The cached flag selects cached host memory for CPU reads.
fn (d &GpuDevice) create_host_buffer_direct(size u64, usage u32, cached bool) !Buffer {
	ci := vulkan.BufferCreateInfo{
		s_type:       .buffer_create_info
		size:         size
		usage:        usage
		sharing_mode: .exclusive
	}
	mut handle := vulkan.Buffer(0)
	if vulkan.create_buffer(d.handle, &ci, unsafe { nil }, &handle) != .success {
		return error('vkCreateBuffer failed')
	}
	mut requirements := vulkan.MemoryRequirements{}
	vulkan.get_buffer_memory_requirements(d.handle, handle, &requirements)
	memory_type := d.find_host_memory_type(requirements.memory_type_bits, cached) or {
		vulkan.destroy_buffer(d.handle, handle, unsafe { nil })
		return err
	}
	mut memory := d.allocate_memory(requirements.size, memory_type) or {
		vulkan.destroy_buffer(d.handle, handle, unsafe { nil })
		return error('vkAllocateMemory failed')
	}
	if vulkan.bind_buffer_memory(d.handle, handle, memory, 0) != .success {
		d.free_memory(memory)
		vulkan.destroy_buffer(d.handle, handle, unsafe { nil })
		return error('vkBindBufferMemory failed')
	}
	mut mapped := voidptr(unsafe { nil })
	if vulkan.map_memory(d.handle, memory, 0, size, 0, unsafe { voidptr(&mapped) }) != .success {
		d.free_memory(memory)
		vulkan.destroy_buffer(d.handle, handle, unsafe { nil })
		return error('vkMapMemory failed')
	}
	return Buffer{
		handle: handle
		memory: memory
		mapped: mapped
	}
}

// A GPU-local buffer for data that is uploaded once (meshes, storage buffers). It is not mapped; use
// upload_buffer to fill it from a host-visible staging copy.
fn (d &GpuDevice) create_device_buffer(size u64, usage u32) !Buffer {
	return d.create_device_buffer_with_allocator(unsafe { nil }, size, usage)
}

// create_device_buffer_with_allocator suballocates a GPU-local buffer from the supplied allocator,
// or creates it directly. Meshes and storage buffers use it for resident data.
fn (d &GpuDevice) create_device_buffer_with_allocator(allocator voidptr, size u64,
	usage u32) !Buffer {
	if allocator != unsafe { nil } {
		heap_allocator := unsafe { &BufferAllocator(allocator) }
		mut buffer := heap_allocator.create(d, size, usage, false)!
		buffer.allocator = allocator
		return buffer
	}
	return d.create_device_buffer_direct(size, usage)
}

// create_device_buffer_direct creates one unmapped GPU-local buffer outside the suballocator. It is
// the fallback for callers that do not share a renderer allocator.
fn (d &GpuDevice) create_device_buffer_direct(size u64, usage u32) !Buffer {
	ci := vulkan.BufferCreateInfo{
		s_type:       .buffer_create_info
		size:         size
		usage:        usage
		sharing_mode: .exclusive
	}
	mut handle := vulkan.Buffer(0)
	if vulkan.create_buffer(d.handle, &ci, unsafe { nil }, &handle) != .success {
		return error('vkCreateBuffer (device) failed')
	}
	mut requirements := vulkan.MemoryRequirements{}
	vulkan.get_buffer_memory_requirements(d.handle, handle, &requirements)
	memory_type := d.find_memory_type(requirements.memory_type_bits,
		vulkan.memory_property_device_local_bit) or {
		vulkan.destroy_buffer(d.handle, handle, unsafe { nil })
		return err
	}
	mut memory := d.allocate_memory(requirements.size, memory_type) or {
		vulkan.destroy_buffer(d.handle, handle, unsafe { nil })
		return error('vkAllocateMemory (device) failed')
	}
	if vulkan.bind_buffer_memory(d.handle, handle, memory, 0) != .success {
		d.free_memory(memory)
		vulkan.destroy_buffer(d.handle, handle, unsafe { nil })
		return error('vkBindBufferMemory (device) failed')
	}
	return Buffer{
		handle: handle
		memory: memory
		mapped: unsafe { nil }
	}
}

// Retires a buffer that a frame may still reference; reap_retired_buffers releases it later.
fn (mut d GpuDevice) defer_buffer(mut buffer Buffer) {
	if buffer.handle != vulkan.Buffer(0) || buffer.allocation_id != 0 {
		d.retired_buffers << buffer
	}
	buffer = Buffer{}
}

// reap_retired_buffers destroys every buffer in the retirement queue. Call it only after the GPU work
// that could reference those buffers has completed.
fn (mut d GpuDevice) reap_retired_buffers() {
	for mut buffer in d.retired_buffers {
		buffer.destroy(d)
	}
	d.retired_buffers.clear()
}

// flush_deferred_buffers waits for the device and releases retired buffers. It is the blocking
// cleanup path used before teardown or an explicit memory trim.
fn (mut d GpuDevice) flush_deferred_buffers() ! {
	if d.retired_buffers.len == 0 {
		return
	}
	d.wait_idle()!
	d.reap_retired_buffers()
}

// clear_classic_framebuffers drops cached framebuffers after a device idle wait. Render passes stay
// cached for reuse.
fn (d &GpuDevice) clear_classic_framebuffers() {
	if d.classic != unsafe { nil } {
		mut classic := unsafe { d.classic }
		classic.clear_framebuffers()
	}
}

// destroy writes the pipeline cache, releases debug state and destroys the device and instance. It is
// called once after every renderer that borrows this device has been destroyed.
fn (d &GpuDevice) destroy() {
	debug_log('destroy device')
	if d.classic != unsafe { nil } {
		mut classic := unsafe { d.classic }
		classic.destroy()
	}
	if d.pipeline_cache != vulkan.PipelineCache(0) {
		mut size := uint(0)
		if vulkan.get_pipeline_cache_data(d.handle, d.pipeline_cache, &size, unsafe { nil }) ==
			.success && size > 0 {
			mut data := []u8{len: int(size)}
			if vulkan.get_pipeline_cache_data(d.handle, d.pipeline_cache, &size, data.data) ==
				.success {
				// Write next to the target and rename, so a crash or a second renderer cannot leave a
				// half-written cache that the next process would load.
				tmp := '${d.pipeline_cache_path}.${os.getpid()}.tmp'
				os.write_file_array(tmp, data) or {
					debug_log('failed to write pipeline cache ${tmp}: ${err}')
				}
				mut published := true
				os.mv(tmp, d.pipeline_cache_path) or {
					published = false
					os.rm(tmp) or {}
					debug_log('failed to publish pipeline cache ${d.pipeline_cache_path}: ${err}')
				}
				if published {
					debug_log('wrote ${data.len} bytes to ${d.pipeline_cache_path}')
				}
			}
		}
		vulkan.destroy_pipeline_cache(d.handle, d.pipeline_cache, unsafe { nil })
	}
	if d.debug_messenger != vulkan.DebugUtilsMessengerEXT(0) && d.debug_destroy_proc != unsafe { nil } {
		destroy := unsafe { DebugMessengerDestroyFn(d.debug_destroy_proc) }
		destroy(d.instance, d.debug_messenger, unsafe { nil })
	}
	if d.validation_sink != unsafe { nil } {
		unsafe { free(d.validation_sink) }
	}
	if d.memory_tracker != unsafe { nil } {
		unsafe { free(d.memory_tracker) }
	}
	if d.handle != vulkan.null_device() {
		vulkan.destroy_device(d.handle, unsafe { nil })
	}
	if d.instance != vulkan.null_instance() {
		vulkan.destroy_instance(d.instance, unsafe { nil })
	}
}

// cache_component keeps a path component portable and readable. Device names contain spaces and
// punctuation, and an application executable can contain anything, so only ASCII letters, digits,
// '.', '-' and '_' survive; everything else becomes '_'.
fn cache_component(text string) string {
	mut out := []u8{cap: text.len}
	for b in text.bytes() {
		if (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
			|| b == 45 || b == 46 || b == 95 {
			out << b
		} else {
			out << u8(95)
		}
	}
	return out.bytestr()
}

// pipeline_cache_path keys the default cache by application, GPU and driver. A single shared file
// let two applications (or two GPUs) overwrite each other's cache; the environment variable remains
// an explicit override for CI and tools.
fn pipeline_cache_path(device_name string, driver_version u32, device_id u32) string {
	env := os.getenv('NEOMYS_PIPELINE_CACHE')
	if env.len > 0 {
		return env
	}
	mut app := cache_component(os.file_name(os.executable()))
	if app.len == 0 {
		app = 'neomys'
	}
	key := '${app}_${cache_component(device_name)}_${driver_version}_${device_id}'
	return os.join_path(os.temp_dir(), 'neomys_${key}.bin')
}

// has_instance_extension reports whether the loader exposes an instance extension. Instance creation
// uses it to enable debug utilities only on builds that provide them.
fn has_instance_extension(name string) bool {
	mut count := u32(0)
	if vulkan.enumerate_instance_extension_properties(unsafe { nil }, &count, unsafe { nil }) !=
		.success || count == 0 {
		return false
	}
	mut properties := []vulkan.ExtensionProperties{len: int(count)}
	if vulkan.enumerate_instance_extension_properties(unsafe { nil }, &count, unsafe {
		&properties[0]
	}) != .success {
		return false
	}
	for property in properties {
		if unsafe { cstring_to_vstring(&property.extension_name[0]) } == name {
			return true
		}
	}
	return false
}

// ---- pipelines and descriptors ----------------------------------------------------------------

// label_suffix names the pass in a creation failure so diagnostics still say which pipeline failed.
fn label_suffix(what string) string {
	return if what == '' { '' } else { ' (${what})' }
}

// create_shader_module compiles SPIR-V words; the caller destroys the module once the pipeline that
// uses it exists.
fn (d &GpuDevice) create_shader_module(words []u32) !vulkan.ShaderModule {
	ci := vulkan.ShaderModuleCreateInfo{
		s_type:    .shader_module_create_info
		code_size: uint(words.len * 4)
		p_code:    unsafe { &words[0] }
	}
	mut shader := vulkan.ShaderModule(0)
	if vulkan.create_shader_module(d.handle, &ci, unsafe { nil }, &shader) != .success {
		return error('vkCreateShaderModule failed')
	}
	return shader
}

// create_descriptor_set_layout creates a descriptor set layout and adds the pass name to failures.
// Pipeline and material code use it instead of calling Vulkan directly.
fn (d &GpuDevice) create_descriptor_set_layout(ci vulkan.DescriptorSetLayoutCreateInfo,
	what string) !vulkan.DescriptorSetLayout {
	mut layout := vulkan.DescriptorSetLayout(0)
	if vulkan.create_descriptor_set_layout(d.handle, &ci, unsafe { nil }, &layout) != .success {
		return error('vkCreateDescriptorSetLayout${label_suffix(what)} failed')
	}
	return layout
}

// create_descriptor_pool creates a descriptor pool with a labelled error on failure. Pools own the
// sets used by textures, materials and frame data.
fn (d &GpuDevice) create_descriptor_pool(ci vulkan.DescriptorPoolCreateInfo,
	what string) !vulkan.DescriptorPool {
	mut pool := vulkan.DescriptorPool(0)
	if vulkan.create_descriptor_pool(d.handle, &ci, unsafe { nil }, &pool) != .success {
		return error('vkCreateDescriptorPool${label_suffix(what)} failed')
	}
	return pool
}

// OwnedDescriptorSet is one descriptor set and the one-set pool that owns it. Destroy the pool to
// release both; callers must not free the set separately.
struct OwnedDescriptorSet {
mut:
	pool vulkan.DescriptorPool
	set  vulkan.DescriptorSet
}

// create_owned_descriptor_set creates a one-set pool sized by `sizes` and allocates one set from
// `layout`. On allocation failure it destroys the pool, so callers get no partial handle.
fn (d &GpuDevice) create_owned_descriptor_set(sizes []vulkan.DescriptorPoolSize,
	layout vulkan.DescriptorSetLayout, what string) !OwnedDescriptorSet {
	if sizes.len == 0 {
		return error('create_owned_descriptor_set needs at least one descriptor size')
	}
	ci := vulkan.DescriptorPoolCreateInfo{
		s_type:          .descriptor_pool_create_info
		flags:           vulkan.descriptor_pool_create_free_descriptor_set_bit
		max_sets:        1
		pool_size_count: u32(sizes.len)
		p_pool_sizes:    unsafe { &sizes[0] }
	}
	pool := d.create_descriptor_pool(ci, what)!
	set := d.allocate_descriptor_set(pool, layout, what) or {
		vulkan.destroy_descriptor_pool(d.handle, pool, unsafe { nil })
		return err
	}
	return OwnedDescriptorSet{
		pool: pool
		set:  set
	}
}

// allocate_descriptor_set allocates one set for `layout` from `pool`.
fn (d &GpuDevice) allocate_descriptor_set(pool vulkan.DescriptorPool,
	layout vulkan.DescriptorSetLayout, what string) !vulkan.DescriptorSet {
	allocate := vulkan.DescriptorSetAllocateInfo{
		s_type:               .descriptor_set_allocate_info
		descriptor_pool:      pool
		descriptor_set_count: 1
		p_set_layouts:        &layout
	}
	mut set := vulkan.DescriptorSet(0)
	if vulkan.allocate_descriptor_sets(d.handle, &allocate, &set) != .success {
		return error('vkAllocateDescriptorSets${label_suffix(what)} failed')
	}
	return set
}

// destroy_pipeline_layout releases a layout created by create_pipeline_layout; a zero handle is
// ignored.
fn (d &GpuDevice) destroy_pipeline_layout(layout vulkan.PipelineLayout) {
	if layout != vulkan.PipelineLayout(0) {
		vulkan.destroy_pipeline_layout(d.handle, layout, unsafe { nil })
	}
}

// create_pipeline_layout creates a layout the caller destroys through destroy_pipeline_layout (or
// Pipeline.destroy).
fn (d &GpuDevice) create_pipeline_layout(ci vulkan.PipelineLayoutCreateInfo,
	what string) !vulkan.PipelineLayout {
	mut layout := vulkan.PipelineLayout(0)
	res := vulkan.create_pipeline_layout(d.handle, &ci, unsafe { nil }, &layout)
	if res != .success {
		return error('vkCreatePipelineLayout${label_suffix(what)} failed')
	}
	return layout
}

// create_graphics_pipeline creates the pipeline layout and a dynamic-rendering graphics pipeline in
// one step. The pipeline is built with the device cache and VK_NULL_HANDLE render pass; `ci.layout`
// is filled from the layout, which is released again if pipeline creation fails. Both create-info
// structs are copied by value, so pointers inside them (p_next, p_stages, p_set_layouts) must stay
// valid for the duration of the call.
fn (d &GpuDevice) create_graphics_pipeline(layout_ci vulkan.PipelineLayoutCreateInfo,
	ci vulkan.GraphicsPipelineCreateInfo, what string) !Pipeline {
	layout := d.create_pipeline_layout(layout_ci, what)!
	mut info := ci
	info.layout = layout
	mut handle := vulkan.Pipeline(0)
	if vulkan.create_graphics_pipelines(d.handle, d.pipeline_cache, 1, &info, unsafe { nil },
		&handle) != .success {
		d.destroy_pipeline_layout(layout)
		return error('vkCreateGraphicsPipelines${label_suffix(what)} failed')
	}
	return Pipeline{
		handle: handle
		layout: layout
	}
}

// create_compute_pipeline is the compute counterpart of create_graphics_pipeline; the same
// create-info pointer lifetime applies.
fn (d &GpuDevice) create_compute_pipeline(layout_ci vulkan.PipelineLayoutCreateInfo,
	ci vulkan.ComputePipelineCreateInfo, what string) !Pipeline {
	layout := d.create_pipeline_layout(layout_ci, what)!
	mut info := ci
	info.layout = layout
	mut handle := vulkan.Pipeline(0)
	if vulkan.create_compute_pipelines(d.handle, d.pipeline_cache, 1, &info, unsafe { nil },
		&handle) != .success {
		d.destroy_pipeline_layout(layout)
		return error('vkCreateComputePipelines${label_suffix(what)} failed')
	}
	return Pipeline{
		handle: handle
		layout: layout
	}
}

// ---- queue submission and fences --------------------------------------------------------------

// gpu_wait_timeout_ns bounds every blocking GPU wait in the renderer: fence waits and swapchain
// image acquisition.
const gpu_wait_timeout_ns = u64(5_000_000_000)

// submit_result submits one command buffer and returns the raw Vulkan result. Callers that map
// device loss or out-of-memory specially use this form.
fn (d &GpuDevice) submit_result(cmd vulkan.CommandBuffer, fence vulkan.Fence) vulkan.Result {
	submit := vulkan.SubmitInfo{
		s_type:               .submit_info
		command_buffer_count: 1
		p_command_buffers:    &cmd
	}
	return vulkan.queue_submit(d.queue, 1, &submit, fence)
}

// submit submits one recorded command buffer; `fence` may be 0 and is signalled on completion.
fn (d &GpuDevice) submit(cmd vulkan.CommandBuffer, fence vulkan.Fence, what string) ! {
	if d.submit_result(cmd, fence) != .success {
		return error('vkQueueSubmit${label_suffix(what)} failed')
	}
}

// submit_present is the window-frame form: it waits for the acquired image and signals the
// swapchain's render-done semaphore. The raw result is returned because the caller handles device
// loss and out-of-date recovery.
fn (d &GpuDevice) submit_present(cmd vulkan.CommandBuffer, image_available vulkan.Semaphore,
	render_done vulkan.Semaphore, fence vulkan.Fence) vulkan.Result {
	wait_stage := vulkan.pipeline_stage_color_attachment_output_bit
	submit := vulkan.SubmitInfo{
		s_type:                 .submit_info
		wait_semaphore_count:   1
		p_wait_semaphores:      &image_available
		p_wait_dst_stage_mask:  &wait_stage
		command_buffer_count:   1
		p_command_buffers:      &cmd
		signal_semaphore_count: 1
		p_signal_semaphores:    &render_done
	}
	return vulkan.queue_submit(d.queue, 1, &submit, fence)
}

// submit_and_wait submits a one-shot command buffer and blocks until the queue is idle.
fn (d &GpuDevice) submit_and_wait(cmd vulkan.CommandBuffer, what string) ! {
	d.submit(cmd, vulkan.Fence(0), what)!
	d.wait_queue_idle(what)!
}

// wait_queue_idle blocks until the graphics queue has no pending work. One-shot uploads use it after
// submitting their command buffer.
fn (d &GpuDevice) wait_queue_idle(what string) ! {
	if vulkan.queue_wait_idle(d.queue) != .success {
		return error('vkQueueWaitIdle${label_suffix(what)} failed')
	}
}

// create_fence creates a fence, signalled or not, that destroy_fence releases.
fn (d &GpuDevice) create_fence(signaled bool, what string) !vulkan.Fence {
	ci := vulkan.FenceCreateInfo{
		s_type: .fence_create_info
		flags:  if signaled { vulkan.fence_create_signaled_bit } else { u32(0) }
	}
	mut fence := vulkan.Fence(0)
	if vulkan.create_fence(d.handle, &ci, unsafe { nil }, &fence) != .success {
		return error('vkCreateFence${label_suffix(what)} failed')
	}
	return fence
}

// destroy_fence releases a fence, ignoring a zero handle. Deferred cleanup uses it so a partially
// created frame can be torn down safely.
fn (d &GpuDevice) destroy_fence(fence vulkan.Fence) {
	if fence != vulkan.Fence(0) {
		vulkan.destroy_fence(d.handle, fence, unsafe { nil })
	}
}

// reset_fence puts a fence back into the unsignalled state before it is reused. Frame slots reset
// their fence each time they are submitted again.
fn (d &GpuDevice) reset_fence(fence vulkan.Fence) {
	mut f := fence
	vulkan.reset_fences(d.handle, 1, &f)
}

// wait_for_fence blocks until `fence` signals. A timeout leaves it unsignalled, so callers treat the
// error as fatal for the frame.
fn (d &GpuDevice) wait_for_fence(fence vulkan.Fence, what string) ! {
	mut f := fence
	if vulkan.wait_for_fences(d.handle, 1, &f, vulkan.vk_true, gpu_wait_timeout_ns) != .success {
		return error('vkWaitForFences${label_suffix(what)} failed')
	}
}

// fence_status returns the raw query result: .success when signalled, .not_ready while in flight.
fn (d &GpuDevice) fence_status(fence vulkan.Fence) vulkan.Result {
	return vulkan.get_fence_status(d.handle, fence)
}
