module neomys

import neomys.vulkan

const frames_in_flight = 2

// The query pool starts with two timestamps for the whole frame (begin/end), followed by a pair per
// named GPU pass. Eight passes cover the renderer's scene, overlay and SSAO phases with room for a
// host pass; timestamps beyond the capacity are skipped rather than growing the pool per frame.
const gpu_pass_capacity = 8
const frame_query_count = 2 + gpu_pass_capacity * 2

// A batched frame (begin_frame .. end_frame) records several views into one command buffer. Every pass
// reads its uniforms and uploaded geometry when the command buffer executes, by which time later views
// have already written theirs, so each view needs its own scene uniform and its own region of the
// slot's upload buffers. frame_scene_capacity bounds how many views one batch can hold.
const frame_scene_capacity = 8

struct SceneSlot {
mut:
	buffer         Buffer
	tiles          Buffer
	tile_capacity  int
	lights         Buffer
	light_capacity int
	descriptor     vulkan.DescriptorSet
}

// GeometryCursor is how much of each upload buffer the views recorded so far in a frame use. A view's
// region starts at the cursor and the cursor advances by that view's counts, so an earlier pass keeps
// reading its own vertices after later views upload theirs.
struct GeometryCursor {
mut:
	vertices  int
	indices   int
	instances int
	sprites   int
	indirect  int
}

struct FrameSlot {
mut:
	cmd             vulkan.CommandBuffer
	image_available vulkan.Semaphore
	in_flight       vulkan.Fence
	vertex_buffer   Buffer
	index_buffer    Buffer
	instance_buffer Buffer
	sprite_buffer   Buffer
	indirect_buffer Buffer
	// One scene uniform per view recorded in this slot; active_scene names the view this copy belongs
	// to. A single-view frame always uses slot 0.
	scenes       []SceneSlot
	active_scene int
	// Region start (in elements) of this copy's view inside the upload buffers above.
	base_vertices  int
	base_indices   int
	base_instances int
	base_sprites   int
	base_indirect  int
	// Two timestamps (frame begin/end) plus one pair per named pass, when the device supports
	// timestamps; otherwise 0. The slot's recorder writes and reads the markers.
	query_pool vulkan.QueryPool
	// recorder owns this slot's frame scope and pass markers; see frame_recorder.v.
	recorder FrameRecorder
}

// GeometryCapacity is the element capacity of a frame's host-visible upload buffers. A renderer starts
// at initial_geometry_capacity() and doubles a buffer when a frame needs more, so vertices and
// instances stop being fixed ceilings; Renderer.limits() reports the current capacity.
struct GeometryCapacity {
mut:
	vertices  int
	indices   int
	instances int
}

// The capacity every renderer starts with: the historical fixed budgets, kept so a small scene never
// pays for a larger allocation than before.
fn initial_geometry_capacity() GeometryCapacity {
	return GeometryCapacity{
		vertices:  max_vertices
		indices:   max_indices
		instances: max_instances
	}
}

// The five host-visible buffers one frame uploads geometry through. Sprites and indirect commands are
// sized from the same instance count, so growing instances grows all three together.
struct FrameGeometry {
mut:
	vertex   Buffer
	index    Buffer
	instance Buffer
	sprite   Buffer
	indirect Buffer
}

// create_frame_geometry allocates a full, independent set of geometry buffers for one frame.
fn create_frame_geometry(device &GpuDevice, allocator voidptr, caps GeometryCapacity) !FrameGeometry {
	mut geometry := FrameGeometry{}
	mut ok := false
	defer {
		if !ok {
			geometry.destroy(device)
		}
	}
	geometry.vertex = device.create_host_buffer_with_allocator(allocator,
		u64(caps.vertices) * u64(sizeof(Vertex)), vulkan.buffer_usage_vertex_buffer_bit)!
	geometry.index = device.create_host_buffer_with_allocator(allocator,
		u64(caps.indices) * u64(sizeof(u32)), vulkan.buffer_usage_index_buffer_bit)!
	geometry.instance = device.create_host_buffer_with_allocator(allocator,
		u64(caps.instances) * u64(sizeof(Instance)), vulkan.buffer_usage_vertex_buffer_bit)!
	geometry.sprite = device.create_host_buffer_with_allocator(allocator,
		u64(caps.instances) * u64(sizeof(SpriteInstance)), vulkan.buffer_usage_vertex_buffer_bit)!
	geometry.indirect = device.create_host_buffer_with_allocator(allocator,
		u64(caps.instances) * u64(sizeof(IndirectCommand)), vulkan.buffer_usage_indirect_buffer_bit)!
	ok = true
	return geometry
}

// install copies this geometry set's buffers into a frame slot, replacing the slot's previous
// handles.
fn (g &FrameGeometry) install(mut frame FrameSlot) {
	frame.vertex_buffer = g.vertex
	frame.index_buffer = g.index
	frame.instance_buffer = g.instance
	frame.sprite_buffer = g.sprite
	frame.indirect_buffer = g.indirect
}

// destroy releases all five geometry buffers owned by this set.
fn (g &FrameGeometry) destroy(device &GpuDevice) {
	g.vertex.destroy(device)
	g.index.destroy(device)
	g.instance.destroy(device)
	g.sprite.destroy(device)
	g.indirect.destroy(device)
}

// geometry_buffer_bytes reports the size of each geometry buffer at a capacity. The device's maximum
// single allocation applies per buffer, so geometry_buffer_max_bytes is the number a growth check needs.
fn geometry_buffer_bytes(caps GeometryCapacity) (u64, u64, u64, u64, u64) {
	return u64(caps.vertices) * u64(sizeof(Vertex)), u64(caps.indices) * u64(sizeof(u32)), u64(caps.instances) * u64(sizeof(Instance)), u64(caps.instances) * u64(sizeof(SpriteInstance)), u64(caps.instances) * u64(sizeof(IndirectCommand))
}

// geometry_buffer_max_bytes returns the largest single buffer a capacity needs, which is the number
// growth checks compare against the device budget.
fn geometry_buffer_max_bytes(caps GeometryCapacity) u64 {
	vertex, index, instance, sprite, indirect := geometry_buffer_bytes(caps)
	mut largest := vertex
	if index > largest {
		largest = index
	}
	if instance > largest {
		largest = instance
	}
	if sprite > largest {
		largest = sprite
	}
	if indirect > largest {
		largest = indirect
	}
	return largest
}

// device_memory_budget_bytes is the total size of the device's memory heaps. The Vulkan binding does
// not expose maxMemoryAllocationSize, so this stands in as the ceiling: a single frame buffer larger
// than all device memory cannot be allocated. Growth refuses to ask for more, so a runaway frame
// reports a limit instead of an opaque allocation failure.
fn device_memory_budget_bytes(device &GpuDevice) u64 {
	mut properties := vulkan.PhysicalDeviceMemoryProperties{}
	vulkan.get_physical_device_memory_properties(device.physical, &properties)
	mut total := u64(0)
	for i in 0 .. properties.memory_heap_count {
		total += properties.memory_heaps[i].size
	}
	return total
}

// create_command_pool creates the reset-capable graphics command pool used by frame slots.
fn create_command_pool(device &GpuDevice) !vulkan.CommandPool {
	ci := vulkan.CommandPoolCreateInfo{
		s_type:             .command_pool_create_info
		flags:              vulkan.command_pool_create_reset_command_buffer_bit
		queue_family_index: device.queue_family
	}
	mut pool := vulkan.CommandPool(0)
	if vulkan.create_command_pool(device.handle, &ci, unsafe { nil }, &pool) != .success {
		return error('vkCreateCommandPool failed')
	}
	return pool
}

// create_scene_slot allocates one view's scene uniform, tile storage and light storage buffers and
// its descriptor set. It cleans up on failure; the descriptor pool stays owned by the Device.
fn create_scene_slot(device &GpuDevice, allocator voidptr, descriptor_pool vulkan.DescriptorPool,
	scene_layout vulkan.DescriptorSetLayout) !SceneSlot {
	scene_buffer := device.create_host_buffer_with_allocator(allocator, u64(sizeof(SceneData)),
		vulkan.buffer_usage_uniform_buffer_bit)!
	tiles_buffer := device.create_host_buffer_with_allocator(allocator,
		light_tile_buffer_bytes(initial_light_tile_words),
		vulkan.buffer_usage_storage_buffer_bit) or {
		scene_buffer.destroy(device)
		return err
	}
	lights_buffer := device.create_host_buffer_with_allocator(allocator,
		scene_light_buffer_bytes(initial_light_capacity),
		vulkan.buffer_usage_storage_buffer_bit) or {
		scene_buffer.destroy(device)
		tiles_buffer.destroy(device)
		return err
	}
	zero_tiles := [f32(0), 0, 0, 0]!
	if tiles_buffer.mapped != unsafe { nil } {
		unsafe {
			vmemcpy(tiles_buffer.mapped, &zero_tiles[0], int(light_tile_buffer_bytes(initial_light_tile_words)))
		}
	}
	descriptor := create_scene_descriptor(device, descriptor_pool, scene_layout,
		scene_buffer.handle, tiles_buffer.handle, initial_light_tile_words, lights_buffer.handle,
		initial_light_capacity) or {
		scene_buffer.destroy(device)
		tiles_buffer.destroy(device)
		lights_buffer.destroy(device)
		return err
	}
	return SceneSlot{
		buffer:         scene_buffer
		tiles:          tiles_buffer
		tile_capacity:  initial_light_tile_words
		lights:         lights_buffer
		light_capacity: initial_light_capacity
		descriptor:     descriptor
	}
}

// create_frames allocates the command buffers, fences, scene buffers and geometry for each frame in
// flight. It cleans up partially created slots on failure.
fn create_frames(device &GpuDevice, pool vulkan.CommandPool, count int,
	scene_layout vulkan.DescriptorSetLayout, descriptor_pool vulkan.DescriptorPool,
	allocator voidptr) ![]FrameSlot {
	mut frames := []FrameSlot{cap: count}
	mut ok := false
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         pool
		level:                .primary
		command_buffer_count: u32(count)
	}
	mut commands := []vulkan.CommandBuffer{len: count, init: vulkan.CommandBuffer(0)}
	defer {
		if !ok {
			// destroy_frames releases the slots appended so far. Free the command buffers that were
			// allocated for later slots but never reached a FrameSlot.
			destroy_frames(device, frames, descriptor_pool, pool)
			for i in frames.len .. count {
				if commands[i] != vulkan.CommandBuffer(0) {
					mut cmd := commands[i]
					vulkan.free_command_buffers(device.handle, pool, 1, &cmd)
				}
			}
		}
	}
	if vulkan.allocate_command_buffers(device.handle, &allocate, &commands[0]) != .success {
		return error('vkAllocateCommandBuffers failed')
	}
	semaphore_ci := vulkan.SemaphoreCreateInfo{
		s_type: .semaphore_create_info
	}
	caps := initial_geometry_capacity()
	for i in 0 .. count {
		frame := FrameSlot{
			cmd:             commands[i]
			vertex_buffer:   Buffer{
				mapped: unsafe { nil }
			}
			index_buffer:    Buffer{
				mapped: unsafe { nil }
			}
			instance_buffer: Buffer{
				mapped: unsafe { nil }
			}
			sprite_buffer:   Buffer{
				mapped: unsafe { nil }
			}
			indirect_buffer: Buffer{
				mapped: unsafe { nil }
			}
		}
		frames << frame
		index := frames.len - 1
		if vulkan.create_semaphore(device.handle, &semaphore_ci, unsafe { nil }, unsafe {
			&frames[index].image_available
		}) != .success {
			return error('vkCreateSemaphore failed')
		}
		frames[index].in_flight = device.create_fence(true, '')!
		frames[index].recorder.classic = device.classic
		frames[index].recorder.classic_enabled = !device.dynamic_rendering
		geometry := create_frame_geometry(device, allocator, caps)!
		mut slot := frames[index]
		geometry.install(mut slot)
		frames[index] = slot
		// Every slot starts with the uniform a single-view frame uses; a batch grows the list in
		// next_scene_slot as it records more views.
		frames[index].scenes << create_scene_slot(device, allocator, descriptor_pool,
			scene_layout)!
		if device.timestamp_valid_bits > 0 {
			query_ci := vulkan.QueryPoolCreateInfo{
				s_type:      .query_pool_create_info
				query_type:  .timestamp
				query_count: frame_query_count
			}
			if vulkan.create_query_pool(device.handle, &query_ci, unsafe { nil },
				&frames[index].query_pool) != .success {
				frames[index].query_pool = vulkan.QueryPool(0)
			}
		}
	}
	ok = true
	return frames
}

// scene_descriptor is the uniform set for the view this frame copy belongs to. Each view in a batch has
// its own, because the passes all read their SceneData when the command buffer executes.
fn (f &FrameSlot) scene_descriptor() vulkan.DescriptorSet {
	return f.scenes[f.active_scene].descriptor
}

// Region offsets bind the view's slice of a shared upload buffer, so the draw calls recorded for it can
// keep using offsets relative to the region.
fn (f &FrameSlot) vertex_byte_offset() u64 {
	return u64(f.base_vertices) * u64(sizeof(Vertex))
}

// index_byte_offset returns the byte offset of this frame's index region in the shared index buffer.
fn (f &FrameSlot) index_byte_offset() u64 {
	return u64(f.base_indices) * u64(sizeof(u32))
}

// instance_byte_offset returns the byte offset of this frame's instance region in the shared instance
// buffer.
fn (f &FrameSlot) instance_byte_offset() u64 {
	return u64(f.base_instances) * u64(sizeof(Instance))
}

// sprite_byte_offset returns the byte offset of this frame's sprite region in the shared sprite
// buffer.
fn (f &FrameSlot) sprite_byte_offset() u64 {
	return u64(f.base_sprites) * u64(sizeof(SpriteInstance))
}

// indirect_command_base returns the first indirect command index owned by this frame.
fn (f &FrameSlot) indirect_command_base() u32 {
	return u32(f.base_indirect)
}

// destroy_frames resets and frees each slot's command buffer, then releases its geometry, scene sets
// and fences. It tolerates a frame that was still recording.
fn destroy_frames(device &GpuDevice, frames []FrameSlot, descriptor_pool vulkan.DescriptorPool,
	command_pool vulkan.CommandPool) {
	for frame in frames {
		if frame.cmd != vulkan.CommandBuffer(0) && command_pool != vulkan.CommandPool(0) {
			// A renderer can be destroyed with a frame still recording. Reset the buffer before
			// returning it to the Device frame pool instead of freeing a recording buffer.
			vulkan.reset_command_buffer(frame.cmd, 0)
			mut cmd := frame.cmd
			vulkan.free_command_buffers(device.handle, command_pool, 1, &cmd)
		}
		frame.vertex_buffer.destroy(device)
		frame.index_buffer.destroy(device)
		frame.instance_buffer.destroy(device)
		frame.sprite_buffer.destroy(device)
		frame.indirect_buffer.destroy(device)
		for slot in frame.scenes {
			slot.buffer.destroy(device)
			slot.tiles.destroy(device)
			slot.lights.destroy(device)
			if slot.descriptor != vulkan.DescriptorSet(0) && descriptor_pool != 0 {
				mut descriptor := slot.descriptor
				vulkan.free_descriptor_sets(device.handle, descriptor_pool, 1, &descriptor)
			}
		}
		if frame.query_pool != vulkan.QueryPool(0) {
			vulkan.destroy_query_pool(device.handle, frame.query_pool, unsafe { nil })
		}
		if frame.image_available != vulkan.Semaphore(0) {
			vulkan.destroy_semaphore(device.handle, frame.image_available, unsafe { nil })
		}
		device.destroy_fence(frame.in_flight)
	}
}
