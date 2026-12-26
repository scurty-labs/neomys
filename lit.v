module neomys

import neomys.vulkan

// 2D light tiles: 128 px cells. Tiles and per-tile light lists grow without a fixed count: a
// directional light enters every cell, and every local light whose range reaches a cell is listed.
pub const light_tile_px = 128

// Initial scene storage capacities, in lights and packed 4-float tiles. Both buffers grow on demand.
const initial_light_capacity = 16
const initial_light_tile_words = 64

// Each light occupies five vec4 slots in the scene light storage buffer: position, direction,
// colour, parameters and shadow tile.
fn scene_light_buffer_bytes(capacity int) u64 {
	return u64(capacity) * u64(5 * 4 * 4)
}

// A light tile buffer word is one vec4; the shader reads a flat vec4 array.
fn light_tile_buffer_bytes(words int) u64 {
	return u64(words) * u64(4 * 4)
}

// Lit geometry: the unlit Vertex plus a normal. Kept as a separate layout so the existing unlit
// pipelines, golden image and vertex literals stay untouched.
pub struct LitVertex {
pub mut:
	pos    [3]f32
	color  [4]f32
	uv     [2]f32
	normal [3]f32
}

// LitMesh is CPU-side lit geometry: vertices with normals and indices, ready for upload_lit_mesh.
pub struct LitMesh {
pub:
	vertices []LitVertex
	indices  []u32
}

// Per-frame lighting uniforms: the legacy first-light fields, the sun shadow matrix and the light
// count. The typed lights live in the per-view SceneLights storage buffer. camera_position and
// scene_params (.x alpha cutoff, .y/.z fog, .w screen AO active) drive distance fog, the alpha
// cutoff and the IBL AO gate. A view owns one; it is written only through the `View` setters and
// copied with `View.use_scene`.
struct SceneData {
mut:
	light_dir             [4]f32
	light_color           [4]f32
	ambient               [4]f32
	light_view_projection Mat4
	camera_position       [4]f32
	fog_color             [4]f32
	// x = alpha cutoff, y = fog density, z = fog start distance, w = screen-space AO active.
	scene_params [4]f32
	// x = depth bias, y = world-space normal offset, z = shadow darkness, w = active atlas cascades.
	shadow_params [4]f32
	// Typed lights live in the per-view SceneLights storage buffer; light_count.x is the list length.
	// light_count.z is the effective intensity of the single directional light used by the lean PBR
	// shader; it is 0 when the view does not take that path. y and w are reserved.
	light_count [4]f32
	// Camera basis for the procedural sky pass: right/up already include the projection spread,
	// forward is unit length. Colours are linear RGBA values.
	sky_right   [4]f32
	sky_up      [4]f32
	sky_forward [4]f32
	sky_zenith  [4]f32
	sky_horizon [4]f32
	sky_ground  [4]f32
	// x = sun glow, y = star amount, z = night amount, w = cloud amount.
	sky_params [4]f32
	// x = intensity, y = rotation radians, z = max prefiltered LOD, w = enabled.
	environment_params [4]f32
	// RGB SH9 irradiance coefficients; xyz used, w unused.
	irradiance_sh [9][4]f32
	// Cascaded-shadow data. shadow_params.w is the active cascade count. Each shadow tile stores
	// atlas offset.xy and scale.xy; the SceneLights buffer stores each light's tile start, face
	// count and enabled flag.
	cascade_splits  [4]f32
	shadow_matrices [16]Mat4
	shadow_tiles    [16][4]f32
	// Unit camera forward for cascade selection by view depth; w is unused.
	camera_forward [4]f32
	// x = shadow edge softness 0..1, y = strength of the light-colored shadow floor 0..1.
	shadow_style [4]f32
	// x = EV100 exposure, y = direct-LDR PBR flag (1 when the window PBR shader tonemaps its output).
	// Appended after the fields shared by all scene shaders so existing blocks stay compatible.
	output_params [4]f32
	// x = indirect-only GI debug flag, y = GI strength, z/w unused.
	gi_params [4]f32
}

// LightTiles is the per-view tiled light list in a storage buffer. Its flat vec4 layout is:
//   data[0] = (tile px, columns, rows, on)
//   data[1 + tile] = (first packed word, count, 0, 0)
//   data[first packed word + k / 4] packs four light indices per vec4.
// Both the tile count and the per-tile lists grow without a fixed cap.

// The warm directional light every new view starts with. Keep it in sync with the legacy fields in
// default_scene_data so the CPU light list and the sky sun agree.
fn default_directional_light() Light {
	mut light := directional_light([f32(-0.4), -1.0, -0.35]!, [f32(1.0), 0.96, 0.88]!, 1.0)
	light.casts_shadow = true
	return light
}

// Returns the scene block a new view starts from: one warm directional light, ambient light, sky
// colours and zeroed shadow and environment arrays.
fn default_scene_data() SceneData {
	default_light := default_directional_light()
	mut data := SceneData{}
	data.light_dir = [default_light.direction[0], default_light.direction[1],
		default_light.direction[2], 0.0]!
	data.light_color = [default_light.color[0], default_light.color[1], default_light.color[2],
		1.0]!
	data.ambient = [f32(0.12), 0.14, 0.2, 1.0]!
	data.light_view_projection = mat4_identity()
	data.shadow_params = [f32(0.00002), 0.06, 0.7, 0.0]!
	data.shadow_style = [f32(0.0), 0.0, 0, 0]!
	data.light_count = [f32(1), 0, 0, 0]!
	data.sky_right = [f32(1.0), 0, 0, 0]!
	data.sky_up = [f32(0), 1.0, 0, 0]!
	data.sky_forward = [f32(0), 0, -1.0, 0]!
	data.sky_zenith = [f32(0.20), 0.42, 0.80, 1.0]!
	data.sky_horizon = [f32(0.66), 0.75, 0.80, 1.0]!
	data.sky_ground = [f32(0.30), 0.35, 0.29, 1.0]!
	data.sky_params = [f32(0.7), 0.0, 0.0, 0.6]!
	data.environment_params = [f32(0), 0, 0, 0]!
	data.gi_params = [f32(0), 1.0, 0, 0]!
	for i in 0 .. 16 {
		data.shadow_tiles[i] = [f32(0), 0, 0, 0]!
	}
	return data
}

// LitMeshHandle is an uploaded lit mesh on the GPU. Draw it with draw_lit_handle and release it
// with destroy_lit_mesh before the renderer is destroyed.
pub struct LitMeshHandle {
pub:
	index_count  u32
	vertex_count u32
mut:
	vertex_buffer       Buffer
	index_buffer        Buffer
	resource_id         u64
	resource_generation u64
	destroyed           bool
}

// Returns the mesh handle's resource token, which ties it to the renderer that created it.
fn (h &LitMeshHandle) token() ResourceToken {
	return ResourceToken{
		id:         h.resource_id
		generation: h.resource_generation
	}
}

// Reports whether a lit mesh handle is still live in this renderer's registry. Draw and destroy paths
// use it to reject stale handles.
fn (r &Renderer) lit_mesh_current(handle &LitMeshHandle) bool {
	return r.resources.valid(handle.token(), .lit_mesh)
}

struct LitPush {
	view_projection Mat4
	model           Mat4
}

struct LitDraw {
	vertex_buffer   vulkan.Buffer
	index_buffer    vulkan.Buffer
	index_count     u32
	view_projection Mat4
	model           Mat4
	descriptor      vulkan.DescriptorSet
}

struct LitInstancedDraw {
	vertex_buffer   vulkan.Buffer
	index_buffer    vulkan.Buffer
	index_count     u32
	first_instance  u32
	instance_count  u32
	view_projection Mat4
	descriptor      vulkan.DescriptorSet
}

// Creates set 0's layout: binding 0 is the per-frame SceneData uniform buffer (vertex, fragment and
// compute), binding 1 is the per-view LightTiles storage buffer, binding 2 is the AO sampler and
// binding 3 is the per-view SceneLights storage buffer (both fragment only).
fn create_scene_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	bindings := [
		vulkan.DescriptorSetLayoutBinding{
			binding:          0
			descriptor_type:  .uniform_buffer
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_vertex_bit | vulkan.shader_stage_fragment_bit |
				vulkan.shader_stage_compute_bit
		},
		vulkan.DescriptorSetLayoutBinding{
			binding:          1
			descriptor_type:  .storage_buffer
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_fragment_bit
		},
		vulkan.DescriptorSetLayoutBinding{
			binding:          2
			descriptor_type:  .combined_image_sampler
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_fragment_bit
		},
		vulkan.DescriptorSetLayoutBinding{
			binding:          3
			descriptor_type:  .storage_buffer
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_fragment_bit
		},
	]
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: u32(bindings.len)
		p_bindings:    &bindings[0]
	}
	return device.create_descriptor_set_layout(ci, 'scene')
}

// Writes the tiles storage buffer into binding 1 of a scene descriptor.
fn write_scene_tiles(device &GpuDevice, descriptor vulkan.DescriptorSet,
	buffer vulkan.Buffer, words int) {
	info := vulkan.DescriptorBufferInfo{
		buffer: buffer
		offset: 0
		range:  light_tile_buffer_bytes(words)
	}
	write := vulkan.WriteDescriptorSet{
		s_type:           .write_descriptor_set
		dst_set:          descriptor
		dst_binding:      1
		descriptor_count: 1
		descriptor_type:  .storage_buffer
		p_buffer_info:    &info
	}
	vulkan.update_descriptor_sets(device.handle, 1, &write, 0, unsafe { nil })
}

// Writes the per-light storage buffer into binding 3 of a scene descriptor.
fn write_scene_lights(device &GpuDevice, descriptor vulkan.DescriptorSet,
	buffer vulkan.Buffer, capacity int) {
	info := vulkan.DescriptorBufferInfo{
		buffer: buffer
		offset: 0
		range:  scene_light_buffer_bytes(capacity)
	}
	write := vulkan.WriteDescriptorSet{
		s_type:           .write_descriptor_set
		dst_set:          descriptor
		dst_binding:      3
		descriptor_count: 1
		descriptor_type:  .storage_buffer
		p_buffer_info:    &info
	}
	vulkan.update_descriptor_sets(device.handle, 1, &write, 0, unsafe { nil })
}

// Allocates and writes the set 0 descriptor: binding 0 is the SceneData buffer, binding 1 the
// LightTiles storage buffer and binding 3 the SceneLights storage buffer. Binding 2 is written by
// write_scene_ao once the frame attachments exist.
fn create_scene_descriptor(device &GpuDevice, pool vulkan.DescriptorPool,
	layout vulkan.DescriptorSetLayout, buffer vulkan.Buffer, tiles vulkan.Buffer,
	tile_words int, lights vulkan.Buffer, light_capacity int) !vulkan.DescriptorSet {
	descriptor := device.allocate_descriptor_set(pool, layout, 'scene')!
	scene_info := vulkan.DescriptorBufferInfo{
		buffer: buffer
		offset: 0
		range:  u64(sizeof(SceneData))
	}
	tiles_info := vulkan.DescriptorBufferInfo{
		buffer: tiles
		offset: 0
		range:  light_tile_buffer_bytes(tile_words)
	}
	lights_info := vulkan.DescriptorBufferInfo{
		buffer: lights
		offset: 0
		range:  scene_light_buffer_bytes(light_capacity)
	}
	writes := [
		vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          descriptor
			dst_binding:      0
			descriptor_count: 1
			descriptor_type:  .uniform_buffer
			p_buffer_info:    &scene_info
		},
		vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          descriptor
			dst_binding:      1
			descriptor_count: 1
			descriptor_type:  .storage_buffer
			p_buffer_info:    &tiles_info
		},
		vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          descriptor
			dst_binding:      3
			descriptor_count: 1
			descriptor_type:  .storage_buffer
			p_buffer_info:    &lights_info
		},
	]
	vulkan.update_descriptor_sets(device.handle, 3, &writes[0], 0, unsafe { nil })
	return descriptor
}

// write_scene_ao points the scene set's binding 2 at the screen-space AO image. The PBR shader
// samples it for the IBL term; other pipelines do not declare the binding.
fn write_scene_ao(device &GpuDevice, descriptor vulkan.DescriptorSet, texture &Texture) {
	info := vulkan.DescriptorImageInfo{
		sampler:      texture.sampler
		image_view:   texture.view
		image_layout: .shader_read_only_optimal
	}
	write := vulkan.WriteDescriptorSet{
		s_type:           .write_descriptor_set
		dst_set:          descriptor
		dst_binding:      2
		descriptor_count: 1
		descriptor_type:  .combined_image_sampler
		p_image_info:     &info
	}
	vulkan.update_descriptor_sets(device.handle, 1, &write, 0, unsafe { nil })
}

// A 24-vertex cube with per-face normals and colours, counter-clockwise from outside.
pub fn cube_lit_mesh() LitMesh {
	corners := [
		[f32(-0.5), -0.5, -0.5]!,
		[f32(0.5), -0.5, -0.5]!,
		[f32(0.5), 0.5, -0.5]!,
		[f32(-0.5), 0.5, -0.5]!,
		[f32(-0.5), -0.5, 0.5]!,
		[f32(0.5), -0.5, 0.5]!,
		[f32(0.5), 0.5, 0.5]!,
		[f32(-0.5), 0.5, 0.5]!,
	]
	faces := [
		[0, 3, 2, 1]!,
		[4, 5, 6, 7]!,
		[4, 7, 3, 0]!,
		[1, 2, 6, 5]!,
		[4, 0, 1, 5]!,
		[3, 7, 6, 2]!,
	]
	normals := [
		[f32(0), 0, -1]!,
		[f32(0), 0, 1]!,
		[f32(-1), 0, 0]!,
		[f32(1), 0, 0]!,
		[f32(0), -1, 0]!,
		[f32(0), 1, 0]!,
	]
	mut vertices := []LitVertex{cap: 24}
	mut indices := []u32{cap: 36}
	for face, indices_in_face in faces {
		base := u32(face * 4)
		for corner_index, vertex_index in indices_in_face {
			uv_x := if corner_index == 1 || corner_index == 2 { f32(1) } else { f32(0) }
			uv_y := if corner_index >= 2 { f32(1) } else { f32(0) }
			vertices << LitVertex{
				pos:    corners[vertex_index]
				color:  cube_palette[face]
				uv:     [uv_x, uv_y]!
				normal: normals[face]
			}
		}
		indices << base
		indices << base + 1
		indices << base + 2
		indices << base
		indices << base + 2
		indices << base + 3
	}
	return LitMesh{
		vertices: vertices
		indices:  indices
	}
}

// Uploads vertices and indices into device-local buffers and returns a handle for repeated draws. It
// validates the counts and indices before allocating anything.
pub fn (mut r Renderer) upload_lit_mesh(mesh LitMesh) !LitMeshHandle {
	if r.destroyed {
		return error('upload_lit_mesh called after destroy')
	}
	if mesh.vertices.len == 0 || mesh.indices.len == 0 {
		return error('upload_lit_mesh needs vertices and indices')
	}
	if mesh.indices.len % 3 != 0 {
		return error('lit mesh index count is not a multiple of 3')
	}
	for index in mesh.indices {
		if int(index) >= mesh.vertices.len {
			return error('lit mesh index ${index} is outside ${mesh.vertices.len} vertices')
		}
	}
	vertex_size := u64(mesh.vertices.len) * u64(sizeof(LitVertex))
	index_size := u64(mesh.indices.len) * u64(sizeof(u32))
	mut vertex_buffer := r.create_device_buffer(vertex_size,
		vulkan.buffer_usage_vertex_buffer_bit | vulkan.buffer_usage_transfer_dst_bit)!
	upload_buffer(r.device, r.command_pool, mut r.staging, vertex_buffer, mesh.vertices.data,
		vertex_size) or {
		vertex_buffer.destroy(r.device)
		return err
	}
	mut index_buffer := r.create_device_buffer(index_size,
		vulkan.buffer_usage_index_buffer_bit | vulkan.buffer_usage_transfer_dst_bit)!
	upload_buffer(r.device, r.command_pool, mut r.staging, index_buffer, mesh.indices.data,
		index_size) or {
		vertex_buffer.destroy(r.device)
		index_buffer.destroy(r.device)
		return err
	}
	mut handle := LitMeshHandle{
		index_count:   u32(mesh.indices.len)
		vertex_count:  u32(mesh.vertices.len)
		vertex_buffer: vertex_buffer
		index_buffer:  index_buffer
	}
	token := r.resources.register(.lit_mesh)
	handle.resource_id = token.id
	handle.resource_generation = token.generation
	return handle
}

// Releases a lit mesh after the GPU is done with its buffers. The handle becomes destroyed and cannot
// be drawn again.
pub fn (mut r Renderer) destroy_lit_mesh(mut handle LitMeshHandle) ! {
	if r.destroyed || handle.destroyed {
		return
	}
	r.check_not_recording('destroy_lit_mesh')!
	if !r.lit_mesh_current(handle) {
		return error('destroy_lit_mesh: mesh handle is stale')
	}
	r.defer_buffer(mut handle.vertex_buffer)
	r.defer_buffer(mut handle.index_buffer)
	r.resources.release(handle.token(), .lit_mesh)
	handle.destroyed = true
}

// Queues a lit mesh draw with the white texture. Use it for vertex-coloured lit geometry; call it
// inside begin_view and end_view.
pub fn (mut r Renderer) draw_lit_handle(handle &LitMeshHandle, model Mat4,
	view_projection Mat4) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_lit_handle called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('draw_lit_handle: mesh handle was destroyed')
	}
	if !r.lit_mesh_current(handle) {
		return error('draw_lit_handle: mesh handle is stale')
	}
	r.lit_draws << LitDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		index_count:     handle.index_count
		view_projection: view_projection
		model:           model
		descriptor:      r.white.descriptor
	}
}

// Queues a lit mesh draw that samples one texture. Use it for a single textured lit mesh; it validates
// the texture and mesh handles.
pub fn (mut r Renderer) draw_lit_handle_textured(handle &LitMeshHandle, model Mat4,
	view_projection Mat4, texture &Texture) ! {
	r.check_owner_thread()
	if texture.destroyed {
		return error('draw_lit_handle_textured: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_lit_handle_textured: texture handle is stale')
	}
	if !r.frame_active {
		return error('draw_lit_handle_textured called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('draw_lit_handle_textured: mesh handle was destroyed')
	}
	if !r.lit_mesh_current(handle) {
		return error('draw_lit_handle_textured: mesh handle is stale')
	}
	r.lit_draws << LitDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		index_count:     handle.index_count
		view_projection: view_projection
		model:           model
		descriptor:      texture.descriptor
	}
}

// Shared validation and queueing for instanced lit draws. It appends the instances and selects the
// masked or normal draw list.
fn (mut r Renderer) add_lit_instances(handle &LitMeshHandle, view_projection Mat4,
	descriptor vulkan.DescriptorSet, instances []Instance, masked bool) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('instanced lit draw called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('instanced lit draw: mesh handle was destroyed')
	}
	if !r.lit_mesh_current(handle) {
		return error('instanced lit draw: mesh handle is stale')
	}
	if instances.len == 0 {
		return error('instanced lit draw needs at least one instance')
	}
	first_instance := u32(r.instances.len)
	for instance in instances {
		r.instances << instance
	}
	r.frame_stats.uploaded_bytes += instances.len * int(sizeof(Instance))
	draw := LitInstancedDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		index_count:     handle.index_count
		first_instance:  first_instance
		instance_count:  u32(instances.len)
		view_projection: view_projection
		descriptor:      descriptor
	}
	if masked {
		r.lit_instanced_masked_draws << draw
	} else {
		r.lit_instanced_draws << draw
	}
}

// Queues one instanced lit draw with the white texture. Use it for many copies of a lit mesh in one
// call.
pub fn (mut r Renderer) draw_lit_instanced_handle(handle &LitMeshHandle,
	view_projection Mat4, instances []Instance) ! {
	r.add_lit_instances(handle, view_projection, r.white.descriptor, instances, false)!
}

// Instanced lit draws need one texture for the whole batch; this variant binds it per draw instead
// of always using the white 1x1 texture.
pub fn (mut r Renderer) draw_lit_instanced_handle_textured(handle &LitMeshHandle,
	view_projection Mat4, texture &Texture, instances []Instance) ! {
	if texture.destroyed {
		return error('draw_lit_instanced_handle_textured: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_lit_instanced_handle_textured: texture handle is stale')
	}
	r.add_lit_instances(handle, view_projection, texture.descriptor, instances, false)!
}

// Alpha-tested instancing for foliage cards and flowers: the same lit shader with front-face
// culling disabled, because leaf planes are visible from both sides.
pub fn (mut r Renderer) draw_lit_instanced_handle_textured_masked(handle &LitMeshHandle,
	view_projection Mat4, texture &Texture, instances []Instance) ! {
	if texture.destroyed {
		return error('draw_lit_instanced_handle_textured_masked: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_lit_instanced_handle_textured_masked: texture handle is stale')
	}
	r.add_lit_instances(handle, view_projection, texture.descriptor, instances, true)!
}

// Single-mesh alpha-tested draw, e.g. a fern placed by itself. Uses the global alpha cutoff set by
// Renderer.set_alpha_cutoff and disables back-face culling.
pub fn (mut r Renderer) draw_lit_handle_textured_masked(handle &LitMeshHandle, model Mat4,
	view_projection Mat4, texture &Texture) ! {
	if texture.destroyed {
		return error('draw_lit_handle_textured_masked: texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_lit_handle_textured_masked: texture handle is stale')
	}
	if !r.frame_active {
		return error('draw_lit_handle_textured_masked called outside begin_view/end_view')
	}
	if handle.destroyed {
		return error('draw_lit_handle_textured_masked: mesh handle was destroyed')
	}
	if !r.lit_mesh_current(handle) {
		return error('draw_lit_handle_textured_masked: mesh handle is stale')
	}
	r.lit_masked_draws << LitDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		index_count:     handle.index_count
		view_projection: view_projection
		model:           model
		descriptor:      texture.descriptor
	}
}
