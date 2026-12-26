module neomys

import math
import neomys.vulkan

// Global illumination (GI) probe volume. A static triangle scene is packed into a CPU-built BVH
// and storage buffers. Each probe in a 3D grid traces 64 fixed rays: one ray for every texel of an
// 8x8 octahedral direction map. A hit adds one diffuse bounce from the direct lights (with a shadow
// ray) plus the hit triangle's emission. A second compute pass integrates those rays into
// directional irradiance per probe and records mean hit distance and variance.
//
// The PBR fragment shader samples this data through descriptor set 4: it blends the eight probes
// around a surface with trilinear and distance weights and adds a diffuse indirect term. This
// module owns the geometry, probe buffers, set 4 descriptors, compute passes, reset and readback
// paths. Probe data is device-local and read back only by blocking calls for tests and diagnostics.

// Width and height of one probe's octahedral direction map.
pub const gi_map_size = 8

// Number of texels and rays in one probe's direction map.
pub const gi_probe_texels = 64

// Maximum number of lights a GI update can push to the trace shader.
pub const gi_max_lights = 2

// Maximum number of probes in one volume. A probe allocates one ray record and one map texel per
// direction in both the ray and map buffers.
const gi_max_probes = 65536

// Triangle count per BVH leaf.
const gi_bvh_leaf_size = 4

// One scene triangle for a GI volume. Triangles are two-sided. albedo is the diffuse albedo used
// for the one diffuse bounce; emission is the radiance the triangle sends out without lighting.
pub struct GiTriangle {
pub mut:
	a        [3]f32
	b        [3]f32
	c        [3]f32
	albedo   [3]f32
	emission [3]f32
}

// GiVolumeDesc describes a GI probe volume: the world-space box the grid spans and the probe
// counts along each axis. max_distance limits ray travel; 0 chooses twice the diagonal of the box
// around the probe volume and all scene triangles, so an inset probe grid still reaches every
// wall. The probe grid is centered in cells: probe (x, y, z) sits at bounds_min + (index + 0.5) *
// cell size.
pub struct GiVolumeDesc {
pub mut:
	bounds_min   [3]f32
	bounds_max   [3]f32
	grid_x       u32 = 8
	grid_y       u32 = 4
	grid_z       u32 = 6
	max_distance f32
}

// GiVolume is a renderer-owned GI volume handle. It is safe to copy within the renderer that
// created it; destroy it with destroy_gi_volume for deterministic cleanup. Renderer destruction
// also releases a live volume, after which the handle is stale. The fields are a snapshot for
// diagnostics; calls look the volume up by id so copied handles stay valid until destroyed.
pub struct GiVolume {
pub:
	id             u64
	triangle_count u32
	node_count     u32
	probe_count    u32
	grid_x         u32
	grid_y         u32
	grid_z         u32
	bounds_min     [3]f32
	bounds_max     [3]f32
	max_distance   f32
mut:
	owner     u64
	destroyed bool
}

// GiProbe is one probe's readback: the 8x8 octahedral irradiance map and its distance statistics.
// irradiance is indexed [texel_y * 8 + texel_x][rgb]. valid is false before the probe has been
// evaluated and after reset_gi_volume; mean_distance and variance cover the 64 traced rays.
pub struct GiProbe {
pub mut:
	irradiance    [64][3]f32
	mean_distance f32
	variance      f32
	valid         bool
}

// Push constants shared with gi_common.glsl. Eight vec4-sized slots keep the block at 128 bytes,
// the smallest push-constant size Vulkan guarantees.
struct GiPush {
mut:
	grid_min              [4]f32    // xyz = bounds_min, w = max_distance
	grid_spacing          [4]f32    // xyz = cell size
	grid_dims             [4]u32    // xyz = grid size
	params                [4]u32    // x = first probe, y = probe count, z = light count, w = physical mask
	light_pos_range       [2][4]f32 // xyz = position (direction when w <= 0), w = range
	light_color_intensity [2][4]f32 // rgb = color, w = effective intensity
}

// Uniform block in PBR descriptor set 4 binding 0. It maps world positions to the probe grid;
// grid_dims.w is 1 for a real volume and 0 for the zero fallback that keeps GI off.
struct GiPbrParams {
mut:
	grid_min     [4]f32 // xyz = bounds_min, w = max trace distance
	grid_spacing [4]f32 // xyz = cell size, w unused
	grid_dims    [4]u32 // xyz = probe grid size, w = enabled flag
}

struct GiRange {
	first u32
	count u32
}

struct GiBvhNode {
mut:
	min   [3]f32
	max   [3]f32
	left  int // internal: left child; leaf: -(first + 1)
	right int // internal: right child; leaf: triangle count
}

struct GiTriInfo {
	centroid [3]f32
	min      [3]f32
	max      [3]f32
}

// One renderer-owned GI volume. Keeping Vulkan handles and the rolling update cursor here means
// copied GiVolume values all address the same GPU state.
struct GiVolumeResource {
mut:
	triangles          Buffer
	nodes              Buffer
	rays               Buffer
	probe_maps         Buffer
	probe_meta         Buffer
	set_layout         vulkan.DescriptorSetLayout
	trace_layout       vulkan.PipelineLayout
	integrate_layout   vulkan.PipelineLayout
	trace_pipeline     vulkan.Pipeline
	integrate_pipeline vulkan.Pipeline
	trace_pool         vulkan.DescriptorPool
	trace_set          vulkan.DescriptorSet
	integrate_pool     vulkan.DescriptorPool
	integrate_set      vulkan.DescriptorSet
	// PBR set 4: grid parameters and read-only probe storage for this volume.
	pbr_params Buffer
	pbr_pool   vulkan.DescriptorPool
	pbr_set    vulkan.DescriptorSet
	cursor     u32
	destroyed  bool
}

// Stable owner token for GI handles, matching the environment handle contract.
fn gi_volume_owner(r &Renderer) u64 {
	return u64(voidptr(r))
}

// Rejects malformed descriptions before any GPU allocation: finite bounds with positive extent,
// non-zero grid axes, a bounded total probe count and a finite non-negative max_distance.
fn validate_gi_volume_desc(desc GiVolumeDesc) ! {
	if !finite_vec3(desc.bounds_min) || !finite_vec3(desc.bounds_max) {
		return error('GI volume bounds must be finite')
	}
	for axis in 0 .. 3 {
		if desc.bounds_max[axis] <= desc.bounds_min[axis] {
			return error('GI volume bounds need max > min on every axis')
		}
		if !finite(desc.bounds_max[axis] - desc.bounds_min[axis]) {
			return error('GI volume bounds are too large')
		}
	}
	if desc.grid_x == 0 || desc.grid_y == 0 || desc.grid_z == 0 {
		return error('GI volume grid axes must be at least 1')
	}
	limit := u64(gi_max_probes)
	if u64(desc.grid_x) > limit || u64(desc.grid_y) > limit || u64(desc.grid_z) > limit {
		return error('GI volume has more than ${gi_max_probes} probes')
	}
	if u64(desc.grid_x) * u64(desc.grid_y) > limit / u64(desc.grid_z) {
		return error('GI volume has more than ${gi_max_probes} probes')
	}
	if !finite(desc.max_distance) || desc.max_distance < 0 {
		return error('GI volume max_distance must be finite and non-negative')
	}
}

// Rejects non-finite triangle data and negative albedo or emission channels, which would poison
// every probe evaluation that touches the triangle.
fn validate_gi_triangles(triangles []GiTriangle) ! {
	if triangles.len == 0 {
		return error('create_gi_volume needs at least one triangle')
	}
	for i, tri in triangles {
		if !finite_vec3(tri.a) || !finite_vec3(tri.b) || !finite_vec3(tri.c) {
			return error('create_gi_volume: triangle ${i} has a non-finite position')
		}
		if !finite_vec3(tri.albedo) || !finite_vec3(tri.emission) {
			return error('create_gi_volume: triangle ${i} has a non-finite material value')
		}
		for channel in tri.albedo {
			if channel < 0 {
				return error('create_gi_volume: triangle ${i} has a negative albedo channel')
			}
		}
		for channel in tri.emission {
			if channel < 0 {
				return error('create_gi_volume: triangle ${i} has a negative emission channel')
			}
		}
	}
}

// Resolves a probe volume's distance limit: an explicit value or twice the diagonal of the box
// around both the probe volume and all scene triangles. Using the scene extent keeps an inset
// probe grid able to reach every wall instead of clipping at its own small box.
fn gi_max_distance(desc GiVolumeDesc, triangles []GiTriangle) f32 {
	if desc.max_distance > 0 {
		return desc.max_distance
	}
	mut mn := desc.bounds_min
	mut mx := desc.bounds_max
	for tri in triangles {
		for point in [tri.a, tri.b, tri.c] {
			for axis in 0 .. 3 {
				if point[axis] < mn[axis] {
					mn[axis] = point[axis]
				}
				if point[axis] > mx[axis] {
					mx[axis] = point[axis]
				}
			}
		}
	}
	dx := f64(mx[0]) - f64(mn[0])
	dy := f64(mx[1]) - f64(mn[1])
	dz := f64(mx[2]) - f64(mn[2])
	return f32(2.0 * math.sqrt(dx * dx + dy * dy + dz * dz))
}

// Builds the PBR set 4 parameters for one volume.
fn gi_pbr_params(volume &GiVolume, spacing_x f32, spacing_y f32, spacing_z f32) GiPbrParams {
	return GiPbrParams{
		grid_min:     [volume.bounds_min[0], volume.bounds_min[1], volume.bounds_min[2],
			volume.max_distance]!
		grid_spacing: [spacing_x, spacing_y, spacing_z, 0.0]!
		grid_dims:    [volume.grid_x, volume.grid_y, volume.grid_z, 1]!
	}
}

// Computes triangle bounds and centroid for the BVH builder.
fn gi_tri_info(tri GiTriangle) GiTriInfo {
	return GiTriInfo{
		centroid: [(tri.a[0] + tri.b[0] + tri.c[0]) / 3.0, (tri.a[1] + tri.b[1] + tri.c[1]) / 3.0,
			(tri.a[2] + tri.b[2] + tri.c[2]) / 3.0]!
		min:      [math.min(tri.a[0], math.min(tri.b[0], tri.c[0])), math.min(tri.a[1], math.min(tri.b[1],
			tri.c[1])), math.min(tri.a[2], math.min(tri.b[2], tri.c[2]))]!
		max:      [math.max(tri.a[0], math.max(tri.b[0], tri.c[0])), math.max(tri.a[1], math.max(tri.b[1],
			tri.c[1])), math.max(tri.a[2], math.max(tri.b[2], tri.c[2]))]!
	}
}

// In-place quicksort of triangle order indices by centroid along one axis.
fn gi_bvh_sort(mut order []int, infos []GiTriInfo, axis int, lo int, hi int) {
	if lo >= hi {
		return
	}
	pivot := infos[order[(lo + hi) / 2]].centroid[axis]
	mut i := lo
	mut j := hi
	for i <= j {
		for i <= hi && infos[order[i]].centroid[axis] < pivot {
			i++
		}
		for j >= lo && infos[order[j]].centroid[axis] > pivot {
			j--
		}
		if i <= j {
			order[i], order[j] = order[j], order[i]
			i++
			j--
		}
	}
	if lo < j {
		gi_bvh_sort(mut order, infos, axis, lo, j)
	}
	if i < hi {
		gi_bvh_sort(mut order, infos, axis, i, hi)
	}
}

// Builds one node and its subtree. The node is appended before the children so the root is 0.
// Leaves reference ranges of `order`, which becomes the sorted triangle buffer order.
fn gi_bvh_build(mut nodes []GiBvhNode, mut order []int, infos []GiTriInfo, start int, count int) int {
	mut mn := infos[order[start]].min
	mut mx := infos[order[start]].max
	for i in start + 1 .. start + count {
		info := infos[order[i]]
		for axis in 0 .. 3 {
			if info.min[axis] < mn[axis] {
				mn[axis] = info.min[axis]
			}
			if info.max[axis] > mx[axis] {
				mx[axis] = info.max[axis]
			}
		}
	}
	node_index := nodes.len
	nodes << GiBvhNode{
		min: mn
		max: mx
	}
	if count <= gi_bvh_leaf_size {
		nodes[node_index] = GiBvhNode{
			min:   mn
			max:   mx
			left:  -(start + 1)
			right: count
		}
		return node_index
	}
	mut cmn := infos[order[start]].centroid
	mut cmx := cmn
	for i in start + 1 .. start + count {
		centroid := infos[order[i]].centroid
		for axis in 0 .. 3 {
			if centroid[axis] < cmn[axis] {
				cmn[axis] = centroid[axis]
			}
			if centroid[axis] > cmx[axis] {
				cmx[axis] = centroid[axis]
			}
		}
	}
	mut axis := 0
	mut extent := cmx[0] - cmn[0]
	for candidate in 1 .. 3 {
		if cmx[candidate] - cmn[candidate] > extent {
			extent = cmx[candidate] - cmn[candidate]
			axis = candidate
		}
	}
	gi_bvh_sort(mut order, infos, axis, start, start + count - 1)
	mid := start + count / 2
	left := gi_bvh_build(mut nodes, mut order, infos, start, mid - start)
	right := gi_bvh_build(mut nodes, mut order, infos, mid, start + count - mid)
	nodes[node_index].left = left
	nodes[node_index].right = right
	return node_index
}

// Builds the CPU BVH and returns the nodes plus the triangles reordered to match leaf ranges.
fn build_gi_bvh(triangles []GiTriangle) ([]GiBvhNode, []GiTriangle) {
	n := triangles.len
	mut infos := []GiTriInfo{len: n}
	for i, tri in triangles {
		infos[i] = gi_tri_info(tri)
	}
	mut order := []int{len: n}
	for i in 0 .. n {
		order[i] = i
	}
	mut nodes := []GiBvhNode{}
	gi_bvh_build(mut nodes, mut order, infos, 0, n)
	mut sorted := []GiTriangle{len: n}
	for i in 0 .. n {
		sorted[i] = triangles[order[i]]
	}
	return nodes, sorted
}

// Writes one little-endian float. The CPU packing helpers avoid depending on struct padding.
fn gi_write_f32(mut bytes []u8, offset int, value f32) {
	bits := math.f32_bits(value)
	bytes[offset] = u8(bits & 0xff)
	bytes[offset + 1] = u8((bits >> 8) & 0xff)
	bytes[offset + 2] = u8((bits >> 16) & 0xff)
	bytes[offset + 3] = u8((bits >> 24) & 0xff)
}

// Reads one little-endian float written by gi_write_f32 or the GPU.
fn gi_read_f32(bytes []u8, offset int) f32 {
	bits := u32(bytes[offset]) | (u32(bytes[offset + 1]) << 8) | (u32(bytes[offset + 2]) << 16) | (u32(bytes[offset + 3]) << 24)
	return math.f32_from_bits(bits)
}

// Packs triangles into five vec4 records each: a, b, c, albedo, emission.
fn pack_gi_triangles(triangles []GiTriangle) []u8 {
	mut bytes := []u8{len: triangles.len * 80}
	for i, tri in triangles {
		base := i * 80
		for axis in 0 .. 3 {
			gi_write_f32(mut bytes, base + axis * 4, tri.a[axis])
			gi_write_f32(mut bytes, base + 16 + axis * 4, tri.b[axis])
			gi_write_f32(mut bytes, base + 32 + axis * 4, tri.c[axis])
			gi_write_f32(mut bytes, base + 48 + axis * 4, tri.albedo[axis])
			gi_write_f32(mut bytes, base + 64 + axis * 4, tri.emission[axis])
		}
	}
	return bytes
}

// Packs BVH nodes into two vec4 records each: (min, left), (max, right).
fn pack_gi_nodes(nodes []GiBvhNode) []u8 {
	mut bytes := []u8{len: nodes.len * 32}
	for i, node in nodes {
		base := i * 32
		for axis in 0 .. 3 {
			gi_write_f32(mut bytes, base + axis * 4, node.min[axis])
			gi_write_f32(mut bytes, base + 16 + axis * 4, node.max[axis])
		}
		gi_write_f32(mut bytes, base + 12, f32(node.left))
		gi_write_f32(mut bytes, base + 28, f32(node.right))
	}
	return bytes
}

// Builds the three-binding storage-buffer layout shared by the trace and integrate pipelines.
fn create_gi_set_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	mut bindings := []vulkan.DescriptorSetLayoutBinding{cap: 3}
	for slot in 0 .. 3 {
		bindings << vulkan.DescriptorSetLayoutBinding{
			binding:          u32(slot)
			descriptor_type:  .storage_buffer
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_compute_bit
		}
	}
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: u32(bindings.len)
		p_bindings:    unsafe { &bindings[0] }
	}
	return device.create_descriptor_set_layout(ci, 'gi')
}

// Creates one compute pipeline for a GI pass with the shared set layout and GiPush block.
fn create_gi_pipeline(device &GpuDevice, set_layout vulkan.DescriptorSetLayout, words []u32,
	what string) !(vulkan.Pipeline, vulkan.PipelineLayout) {
	module := device.create_shader_module(words)!
	defer {
		vulkan.destroy_shader_module(device.handle, module, unsafe { nil })
	}
	stage := vulkan.PipelineShaderStageCreateInfo{
		s_type:  .pipeline_shader_stage_create_info
		stage:   vulkan.shader_stage_compute_bit
		module_: module
		p_name:  vulkan.cstr('main')
	}
	push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_compute_bit
		offset:      0
		size:        u32(sizeof(GiPush))
	}
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          1
		p_set_layouts:             &set_layout
		push_constant_range_count: 1
		p_push_constant_ranges:    &push_range
	}
	ci := vulkan.ComputePipelineCreateInfo{
		s_type: .compute_pipeline_create_info
		stage:  stage
	}
	pipeline := device.create_compute_pipeline(layout_ci, ci, what)!
	return pipeline.handle, pipeline.layout
}

// Builds PBR descriptor set 4's layout: GI grid parameters and read-only probe storage.
fn create_gi_pbr_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	bindings := [
		vulkan.DescriptorSetLayoutBinding{
			binding:          0
			descriptor_type:  .uniform_buffer
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_fragment_bit
		},
		vulkan.DescriptorSetLayoutBinding{
			binding:          1
			descriptor_type:  .storage_buffer
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_fragment_bit
		},
		vulkan.DescriptorSetLayoutBinding{
			binding:          2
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
	return device.create_descriptor_set_layout(ci, 'gi pbr')
}

// Writes one GI PBR descriptor set: binding 0 parameters, binding 1 probe maps, binding 2 probe
// metadata.
fn write_gi_pbr_descriptor(device &GpuDevice, set vulkan.DescriptorSet, params &Buffer,
	maps &Buffer, meta &Buffer) {
	mut infos := []vulkan.DescriptorBufferInfo{cap: 3}
	infos << vulkan.DescriptorBufferInfo{
		buffer: params.handle
		offset: 0
		range:  u64(sizeof(GiPbrParams))
	}
	infos << vulkan.DescriptorBufferInfo{
		buffer: maps.handle
		offset: 0
		range:  maps.size
	}
	infos << vulkan.DescriptorBufferInfo{
		buffer: meta.handle
		offset: 0
		range:  meta.size
	}
	mut writes := []vulkan.WriteDescriptorSet{cap: 3}
	for i in 0 .. 3 {
		writes << vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          set
			dst_binding:      u32(i)
			descriptor_count: 1
			descriptor_type:  if i == 0 { .uniform_buffer } else { .storage_buffer }
			p_buffer_info:    unsafe { &infos[i] }
		}
	}
	vulkan.update_descriptor_sets(device.handle, 3, unsafe { &writes[0] }, 0, unsafe { nil })
}

// Allocates one GI PBR descriptor set from a caller-provided pool (the zero fallback).
fn create_gi_pbr_descriptor(device &GpuDevice, pool vulkan.DescriptorPool,
	layout vulkan.DescriptorSetLayout, params &Buffer, maps &Buffer, meta &Buffer) !vulkan.DescriptorSet {
	descriptor := device.allocate_descriptor_set(pool, layout, 'gi pbr')!
	write_gi_pbr_descriptor(device, descriptor, params, maps, meta)
	return descriptor
}

// Allocates the renderer-wide zero fallback set 4. Its parameters have grid_dims.w = 0, so the
// PBR shader skips GI and old scenes keep the same pixels. The dummy storage buffers keep every
// descriptor in the set valid for validation layers.
fn (mut r Renderer) init_gi_pbr_fallback() ! {
	r.default_gi_params = r.create_host_buffer(u64(sizeof(GiPbrParams)),
		vulkan.buffer_usage_uniform_buffer_bit)!
	params := GiPbrParams{}
	unsafe {
		vmemcpy(r.default_gi_params.mapped, &params, int(sizeof(GiPbrParams)))
	}
	map_bytes := u64(gi_probe_texels) * 16
	r.default_gi_probe_maps = r.create_host_buffer(map_bytes,
		vulkan.buffer_usage_storage_buffer_bit)!
	map_zeros := []u8{len: int(map_bytes)}
	unsafe {
		vmemcpy(r.default_gi_probe_maps.mapped, map_zeros.data, int(map_bytes))
	}
	r.default_gi_probe_meta = r.create_host_buffer(16, vulkan.buffer_usage_storage_buffer_bit)!
	meta_zeros := [u8(0), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]!
	unsafe {
		vmemcpy(r.default_gi_probe_meta.mapped, &meta_zeros[0], 16)
	}
	r.default_gi_descriptor = create_gi_pbr_descriptor(r.device, r.descriptor_pool,
		r.gi_layout, &r.default_gi_params, &r.default_gi_probe_maps, &r.default_gi_probe_meta)!
}

// Binds three whole buffers to bindings 0, 1 and 2 of one descriptor set.
fn write_gi_descriptor(device &GpuDevice, set vulkan.DescriptorSet, buffers [3]Buffer) {
	mut infos := []vulkan.DescriptorBufferInfo{cap: 3}
	mut writes := []vulkan.WriteDescriptorSet{cap: 3}
	for i in 0 .. 3 {
		infos << vulkan.DescriptorBufferInfo{
			buffer: buffers[i].handle
			offset: 0
			range:  buffers[i].size
		}
		writes << vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          set
			dst_binding:      u32(i)
			descriptor_count: 1
			descriptor_type:  .storage_buffer
			p_buffer_info:    unsafe { &infos[i] }
		}
	}
	vulkan.update_descriptor_sets(device.handle, 3, unsafe { &writes[0] }, 0, unsafe { nil })
}

// Zeroes the ray, probe map and probe meta buffers in one transfer submission and makes the
// cleared ranges visible to compute and transfer stages.
fn clear_gi_probe_buffers(r Renderer, volume &GiVolumeResource) ! {
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (GI reset) failed')
	}
	defer {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (GI reset) failed')
	}
	vulkan.cmd_fill_buffer(cmd, volume.rays.handle, 0, volume.rays.size, 0)
	vulkan.cmd_fill_buffer(cmd, volume.probe_maps.handle, 0, volume.probe_maps.size, 0)
	vulkan.cmd_fill_buffer(cmd, volume.probe_meta.handle, 0, volume.probe_meta.size, 0)
	buffers := [volume.rays, volume.probe_maps, volume.probe_meta]
	mut barriers := []vulkan.BufferMemoryBarrier{cap: 3}
	for i in 0 .. 3 {
		barriers << vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_transfer_write_bit
			dst_access_mask:        vulkan.access_shader_read_bit | vulkan.access_shader_write_bit |
				vulkan.access_transfer_read_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 buffers[i].handle
			offset:                 0
			size:                   buffers[i].size
		}
	}
	vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
		vulkan.pipeline_stage_compute_shader_bit | vulkan.pipeline_stage_vertex_shader_bit |
			vulkan.pipeline_stage_fragment_shader_bit | vulkan.pipeline_stage_transfer_bit,
		vulkan.DependencyFlags(0), 0, unsafe { nil }, 3, unsafe { &barriers[0] }, 0,
		unsafe { nil })
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (GI reset) failed')
	}
	r.device.submit_and_wait(cmd, 'GI reset')!
}

// Records trace then integrate for every probe range into one command buffer, submits it without
// waiting, and leaves the probe buffers visible to later compute, graphics and transfer reads.
fn submit_gi_update(mut r Renderer, volume &GiVolumeResource, base GiPush, ranges []GiRange) ! {
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (GI update) failed')
	}
	mut submitted := false
	defer {
		if !submitted {
			vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		}
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (GI update) failed')
	}
	for range in ranges {
		mut push := base
		push.params[0] = range.first
		push.params[1] = range.count

		vulkan.cmd_bind_pipeline(cmd, .compute, volume.trace_pipeline)
		trace_set := volume.trace_set
		vulkan.cmd_bind_descriptor_sets(cmd, .compute, volume.trace_layout, 0, 1, &trace_set, 0,
			unsafe { nil })
		vulkan.cmd_push_constants(cmd, volume.trace_layout, vulkan.shader_stage_compute_bit, 0,
			u32(sizeof(GiPush)), unsafe { voidptr(&push) })
		vulkan.cmd_dispatch(cmd, range.count, 1, 1)

		ray_barrier := vulkan.BufferMemoryBarrier{
			s_type:                 .buffer_memory_barrier
			src_access_mask:        vulkan.access_shader_write_bit
			dst_access_mask:        vulkan.access_shader_read_bit | vulkan.access_shader_write_bit
			src_queue_family_index: vulkan.queue_family_ignored
			dst_queue_family_index: vulkan.queue_family_ignored
			buffer:                 volume.rays.handle
			offset:                 0
			size:                   volume.rays.size
		}
		vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_compute_shader_bit,
			vulkan.pipeline_stage_compute_shader_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
			1, &ray_barrier, 0, unsafe { nil })

		vulkan.cmd_bind_pipeline(cmd, .compute, volume.integrate_pipeline)
		integrate_set := volume.integrate_set
		vulkan.cmd_bind_descriptor_sets(cmd, .compute, volume.integrate_layout, 0, 1,
			&integrate_set, 0, unsafe { nil })
		vulkan.cmd_push_constants(cmd, volume.integrate_layout, vulkan.shader_stage_compute_bit, 0,
			u32(sizeof(GiPush)), unsafe { voidptr(&push) })
		vulkan.cmd_dispatch(cmd, range.count, 1, 1)

		buffers := [volume.rays, volume.probe_maps, volume.probe_meta]
		mut barriers := []vulkan.BufferMemoryBarrier{cap: 3}
		for i in 0 .. 3 {
			barriers << vulkan.BufferMemoryBarrier{
				s_type:                 .buffer_memory_barrier
				src_access_mask:        vulkan.access_shader_write_bit
				dst_access_mask:        vulkan.access_shader_read_bit | vulkan.access_shader_write_bit |
					vulkan.access_transfer_read_bit
				src_queue_family_index: vulkan.queue_family_ignored
				dst_queue_family_index: vulkan.queue_family_ignored
				buffer:                 buffers[i].handle
				offset:                 0
				size:                   buffers[i].size
			}
		}
		vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_compute_shader_bit,
			vulkan.pipeline_stage_compute_shader_bit | vulkan.pipeline_stage_vertex_shader_bit |
				vulkan.pipeline_stage_fragment_shader_bit | vulkan.pipeline_stage_transfer_bit,
			vulkan.DependencyFlags(0), 0, unsafe { nil }, 3, unsafe { &barriers[0] }, 0,
			unsafe { nil })
	}
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (GI update) failed')
	}
	r.submit_pending(cmd)!
	submitted = true
}

// Builds the push-constant block for one update. Light encoding matches the PBR shader: point
// lights carry position and range, directional lights carry a direction with a negative range, and
// physical (candela) lights get a bit in params.w so the inverse-square falloff matches PBR.
fn build_gi_push(volume &GiVolume, lights []Light) GiPush {
	mut push := GiPush{}
	push.grid_min = [volume.bounds_min[0], volume.bounds_min[1], volume.bounds_min[2],
		volume.max_distance]!
	spacing_x := (volume.bounds_max[0] - volume.bounds_min[0]) / f32(volume.grid_x)
	spacing_y := (volume.bounds_max[1] - volume.bounds_min[1]) / f32(volume.grid_y)
	spacing_z := (volume.bounds_max[2] - volume.bounds_min[2]) / f32(volume.grid_z)
	push.grid_spacing = [spacing_x, spacing_y, spacing_z, 0.0]!
	push.grid_dims = [volume.grid_x, volume.grid_y, volume.grid_z, 0]!
	mut physical_mask := u32(0)
	for i, light in lights {
		if light.kind == .directional {
			direction := normalize3(light.direction)
			push.light_pos_range[i] = [direction[0], direction[1], direction[2], -1.0]!
		} else {
			push.light_pos_range[i] = [light.position[0], light.position[1], light.position[2],
				light.range]!
			if light.units == .candela {
				if i == 0 {
					physical_mask |= 1
				} else {
					physical_mask |= 2
				}
			}
		}
		push.light_color_intensity[i] = [light.color[0], light.color[1], light.color[2],
			light_intensity(light)]!
	}
	push.params = [0, 0, u32(lights.len), physical_mask]!
	return push
}

// Validates a GI volume handle and returns its renderer-owned resource copy.
fn gi_volume_resource(r &Renderer, volume &GiVolume, what string) !GiVolumeResource {
	if volume.destroyed {
		return error('${what}: volume was destroyed')
	}
	if volume.owner != gi_volume_owner(r) {
		return error('${what}: volume belongs to another renderer')
	}
	resource := r.gi_volumes[volume.id] or {
		return error('${what}: unknown volume handle')
	}
	return resource
}

// Releases every GPU object owned by one GI volume. Safe to call twice and on a partial resource.
fn (mut g GiVolumeResource) destroy(device &GpuDevice) {
	if g.destroyed {
		return
	}
	if g.trace_pipeline != vulkan.Pipeline(0) {
		vulkan.destroy_pipeline(device.handle, g.trace_pipeline, unsafe { nil })
		g.trace_pipeline = vulkan.Pipeline(0)
	}
	if g.integrate_pipeline != vulkan.Pipeline(0) {
		vulkan.destroy_pipeline(device.handle, g.integrate_pipeline, unsafe { nil })
		g.integrate_pipeline = vulkan.Pipeline(0)
	}
	if g.trace_layout != vulkan.PipelineLayout(0) {
		device.destroy_pipeline_layout(g.trace_layout)
		g.trace_layout = vulkan.PipelineLayout(0)
	}
	if g.integrate_layout != vulkan.PipelineLayout(0) {
		device.destroy_pipeline_layout(g.integrate_layout)
		g.integrate_layout = vulkan.PipelineLayout(0)
	}
	if g.trace_pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(device.handle, g.trace_pool, unsafe { nil })
		g.trace_pool = vulkan.DescriptorPool(0)
		g.trace_set = vulkan.DescriptorSet(0)
	}
	if g.integrate_pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(device.handle, g.integrate_pool, unsafe { nil })
		g.integrate_pool = vulkan.DescriptorPool(0)
		g.integrate_set = vulkan.DescriptorSet(0)
	}
	if g.pbr_pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(device.handle, g.pbr_pool, unsafe { nil })
		g.pbr_pool = vulkan.DescriptorPool(0)
		g.pbr_set = vulkan.DescriptorSet(0)
	}
	if g.set_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(device.handle, g.set_layout, unsafe { nil })
		g.set_layout = vulkan.DescriptorSetLayout(0)
	}
	g.pbr_params.destroy(device)
	g.triangles.destroy(device)
	g.nodes.destroy(device)
	g.rays.destroy(device)
	g.probe_maps.destroy(device)
	g.probe_meta.destroy(device)
	g.destroyed = true
}

// Creates a static triangle/BVH scene and a probe grid in the renderer. The CPU builds the BVH and
// uploads the triangle and node storage buffers; the probe, ray and metadata buffers start zeroed.
// This is a setup call: it waits for uploads and is rejected while a frame is open.
pub fn (mut r Renderer) create_gi_volume(triangles []GiTriangle, desc GiVolumeDesc) !GiVolume {
	r.check_owner_thread()
	if r.destroyed {
		return error('create_gi_volume called after destroy')
	}
	if !r.device.pbr_supports_gi() {
		return error('create_gi_volume: GI requires a device with at least 5 descriptor sets')
	}
	r.check_not_recording('create_gi_volume')!
	validate_gi_volume_desc(desc)!
	validate_gi_triangles(triangles)!
	probe_count := u32(desc.grid_x) * u32(desc.grid_y) * u32(desc.grid_z)
	max_distance := gi_max_distance(desc, triangles)
	if !finite(max_distance) || max_distance <= 0 {
		return error('GI volume max_distance must resolve to a finite positive value')
	}
	spacing_x := (desc.bounds_max[0] - desc.bounds_min[0]) / f32(desc.grid_x)
	spacing_y := (desc.bounds_max[1] - desc.bounds_min[1]) / f32(desc.grid_y)
	spacing_z := (desc.bounds_max[2] - desc.bounds_min[2]) / f32(desc.grid_z)
	if !finite(spacing_x) || spacing_x <= 0 || !finite(spacing_y) || spacing_y <= 0
		|| !finite(spacing_z) || spacing_z <= 0 {
		return error('GI volume cell size must be finite and positive')
	}
	nodes, sorted := build_gi_bvh(triangles)
	triangle_bytes := pack_gi_triangles(sorted)
	node_bytes := pack_gi_nodes(nodes)

	mut resource := GiVolumeResource{}
	mut ok := false
	defer {
		if !ok {
			resource.destroy(r.device)
		}
	}
	resource.set_layout = create_gi_set_layout(r.device)!

	trace_file := $embed_file('shaders/desktop/gi_trace.comp.spv')
	mut trace_words := []u32{len: trace_file.len / 4}
	unsafe {
		vmemcpy(trace_words.data, voidptr(trace_file.data()), trace_file.len)
	}
	trace_pipeline, trace_layout := create_gi_pipeline(r.device, resource.set_layout,
		trace_words, 'gi trace')!
	resource.trace_pipeline = trace_pipeline
	resource.trace_layout = trace_layout

	integrate_file := $embed_file('shaders/desktop/gi_integrate.comp.spv')
	mut integrate_words := []u32{len: integrate_file.len / 4}
	unsafe {
		vmemcpy(integrate_words.data, voidptr(integrate_file.data()), integrate_file.len)
	}
	integrate_pipeline, integrate_layout := create_gi_pipeline(r.device, resource.set_layout,
		integrate_words, 'gi integrate')!
	resource.integrate_pipeline = integrate_pipeline
	resource.integrate_layout = integrate_layout

	resource.triangles = r.create_storage_buffer(u64(triangle_bytes.len))!
	resource.nodes = r.create_storage_buffer(u64(node_bytes.len))!
	direction_bytes := u64(probe_count) * u64(gi_probe_texels) * 16
	resource.rays = r.create_storage_buffer(direction_bytes)!
	resource.probe_maps = r.create_storage_buffer(direction_bytes)!
	resource.probe_meta = r.create_storage_buffer(u64(probe_count) * 16)!

	sizes := [
		vulkan.DescriptorPoolSize{
			type_:            .storage_buffer
			descriptor_count: 3
		},
	]
	trace_owned := r.device.create_owned_descriptor_set(sizes, resource.set_layout, 'gi trace')!
	resource.trace_pool = trace_owned.pool
	resource.trace_set = trace_owned.set
	integrate_owned := r.device.create_owned_descriptor_set(sizes, resource.set_layout,
		'gi integrate')!
	resource.integrate_pool = integrate_owned.pool
	resource.integrate_set = integrate_owned.set
	write_gi_descriptor(r.device, resource.trace_set, [resource.triangles, resource.nodes,
		resource.rays]!)
	write_gi_descriptor(r.device, resource.integrate_set, [resource.rays, resource.probe_maps,
		resource.probe_meta]!)

	r.update_storage_buffer(&resource.triangles, triangle_bytes)!
	r.update_storage_buffer(&resource.nodes, node_bytes)!
	clear_gi_probe_buffers(r, &resource)!

	id := r.gi_volume_next_id + 1
	volume := GiVolume{
		id:             id
		owner:          gi_volume_owner(&r)
		triangle_count: u32(sorted.len)
		node_count:     u32(nodes.len)
		probe_count:    probe_count
		grid_x:         desc.grid_x
		grid_y:         desc.grid_y
		grid_z:         desc.grid_z
		bounds_min:     desc.bounds_min
		bounds_max:     desc.bounds_max
		max_distance:   max_distance
	}
	resource.pbr_params = r.create_host_buffer(u64(sizeof(GiPbrParams)),
		vulkan.buffer_usage_uniform_buffer_bit)!
	params := gi_pbr_params(&volume, spacing_x, spacing_y, spacing_z)
	unsafe {
		vmemcpy(resource.pbr_params.mapped, &params, int(sizeof(GiPbrParams)))
	}
	pbr_sizes := [
		vulkan.DescriptorPoolSize{
			type_:            .uniform_buffer
			descriptor_count: 1
		},
		vulkan.DescriptorPoolSize{
			type_:            .storage_buffer
			descriptor_count: 2
		},
	]
	pbr_owned := r.device.create_owned_descriptor_set(pbr_sizes, r.gi_layout, 'gi pbr')!
	resource.pbr_pool = pbr_owned.pool
	resource.pbr_set = pbr_owned.set
	write_gi_pbr_descriptor(r.device, resource.pbr_set, &resource.pbr_params,
		&resource.probe_maps, &resource.probe_meta)

	r.gi_volume_next_id++
	r.gi_volumes[id] = resource
	ok = true
	return volume
}

// Clears every probe map, metadata record and ray record, and resets the rolling update cursor so
// the next partial update starts at probe 0. This is a blocking transfer fill and is rejected while
// a frame is open.
pub fn (mut r Renderer) reset_gi_volume(mut volume GiVolume) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('reset_gi_volume called after destroy')
	}
	r.check_not_recording('reset_gi_volume')!
	mut resource := gi_volume_resource(&r, &volume, 'reset_gi_volume')!
	clear_gi_probe_buffers(r, &resource)!
	resource.cursor = 0
	r.gi_volumes[volume.id] = resource
}

// Updates probes starting at the volume's rolling cursor. probe_count 0 updates all probes;
// a larger request is limited to the total probe count. Each updated probe traces its 64 fixed
// rays and integrates its 8x8 map; untouched probes keep their last values. Returns the number of
// probes updated. The dispatch is queued without blocking, so a following frame or readback sees
// the result in queue order. Supports point and directional lights (up to gi_max_lights).
pub fn (mut r Renderer) update_gi_volume(mut volume GiVolume, lights []Light, probe_count u32) !u32 {
	r.check_owner_thread()
	if r.destroyed {
		return error('update_gi_volume called after destroy')
	}
	if r.lost {
		return error('update_gi_volume called after device loss')
	}
	r.check_not_recording('update_gi_volume')!
	mut resource := gi_volume_resource(&r, &volume, 'update_gi_volume')!
	if lights.len > gi_max_lights {
		return error('update_gi_volume supports at most ${gi_max_lights} lights, got ${lights.len}')
	}
	for light in lights {
		validate_light(light)!
		if light.kind == .spot {
			return error('update_gi_volume does not support spot lights yet')
		}
	}
	total := volume.probe_count
	mut requested := if probe_count == 0 { total } else { probe_count }
	if requested > total {
		requested = total
	}
	start := resource.cursor
	first_count := if requested > total - start { total - start } else { requested }
	mut ranges := []GiRange{cap: 2}
	ranges << GiRange{
		first: start
		count: first_count
	}
	if first_count < requested {
		ranges << GiRange{
			first: u32(0)
			count: requested - first_count
		}
	}
	base := build_gi_push(&volume, lights)
	submit_gi_update(mut r, &resource, base, ranges)!
	resource.cursor = (start + requested) % total
	r.gi_volumes[volume.id] = resource
	return requested
}

// Reads back every probe's irradiance map, mean distance, variance and valid flag. This is a
// blocking staging read for tests and diagnostics; it is rejected while a frame is open. Probes
// that were reset and not updated yet are zero and invalid.
pub fn (mut r Renderer) read_gi_probes(volume &GiVolume) ![]GiProbe {
	r.check_owner_thread()
	if r.destroyed {
		return error('read_gi_probes called after destroy')
	}
	resource := gi_volume_resource(&r, volume, 'read_gi_probes')!
	map_bytes := r.read_buffer(&resource.probe_maps, resource.probe_maps.size)!
	meta_bytes := r.read_buffer(&resource.probe_meta, resource.probe_meta.size)!
	count := int(volume.probe_count)
	mut probes := []GiProbe{len: count}
	for probe in 0 .. count {
		meta_offset := probe * 16
		probes[probe].mean_distance = gi_read_f32(meta_bytes, meta_offset)
		probes[probe].variance = gi_read_f32(meta_bytes, meta_offset + 4)
		probe_base := probe * gi_probe_texels * 16
		for texel in 0 .. gi_probe_texels {
			offset := probe_base + texel * 16
			probes[probe].irradiance[texel][0] = gi_read_f32(map_bytes, offset)
			probes[probe].irradiance[texel][1] = gi_read_f32(map_bytes, offset + 4)
			probes[probe].irradiance[texel][2] = gi_read_f32(map_bytes, offset + 8)
			if texel == 0 {
				probes[probe].valid = gi_read_f32(map_bytes, offset + 12) > 0.5
			}
		}
	}
	return probes
}

// Destroys one GI volume after waiting for the GPU. A second destroy of the same handle is a
// no-op; a copied handle is stale after the original is destroyed and is rejected. Rejected while
// a frame is open or after renderer destruction.
pub fn (mut r Renderer) destroy_gi_volume(mut volume GiVolume) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('destroy_gi_volume called after renderer destroy')
	}
	if volume.owner != gi_volume_owner(&r) {
		return error('destroy_gi_volume: volume belongs to another renderer')
	}
	if volume.destroyed {
		return
	}
	r.check_not_recording('destroy_gi_volume')!
	mut resource := gi_volume_resource(&r, &volume, 'destroy_gi_volume')!
	r.device.wait_idle()!
	r.gi_volumes.delete(volume.id)
	resource.destroy(r.device)
	volume.destroyed = true
}

// Binds a GI volume for this view's PBR draws. The binding is per-view and persists across frames:
// another view keeps its own volume (or the zero fallback), and this view keeps the volume until
// clear_gi_volume or until the volume is destroyed. The descriptor set is resolved when the frame
// is recorded, so a view that still names a destroyed volume falls back to zero GI.
pub fn (mut r Renderer) set_gi_volume(mut view View, volume &GiVolume) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('set_gi_volume called after destroy')
	}
	if !r.device.pbr_supports_gi() {
		return error('set_gi_volume: GI requires a device with at least 5 descriptor sets')
	}
	if volume.destroyed || volume.id == 0 {
		return error('set_gi_volume: volume was destroyed')
	}
	if volume.owner != gi_volume_owner(&r) {
		return error('set_gi_volume: volume belongs to another renderer')
	}
	if volume.id !in r.gi_volumes {
		return error('set_gi_volume: unknown volume handle')
	}
	view.gi_volume_id = volume.id
}

// view_gi_descriptor resolves the GI set a view samples. The descriptor is looked up by id when
// the frame is recorded, so a destroyed volume falls back to the zero set instead of a freed set.
fn (r &Renderer) view_gi_descriptor(view &View) vulkan.DescriptorSet {
	if view.gi_volume_id == 0 {
		return r.default_gi_descriptor
	}
	resource := r.gi_volumes[view.gi_volume_id] or {
		return r.default_gi_descriptor
	}
	return resource.pbr_set
}

// Restores the zero fallback GI set for this view and disables the indirect-only debug output.
pub fn (mut r Renderer) clear_gi_volume(mut view View) {
	view.gi_volume_id = 0
	view.scene.gi_params[0] = 0.0
}
