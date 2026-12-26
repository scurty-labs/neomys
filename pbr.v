module neomys

import os
import time
import neomys.vulkan

// PBR geometry: position, colour, UV0, normal and UV1. Tangents are derived in the fragment shader
// from world-position and normal-map UV derivatives, so no per-vertex tangent is stored. Kept
// separate from LitVertex so the lit path, golden images and shadow pipeline keep their 48-byte
// vertex stride.
pub struct PbrVertex {
pub mut:
	pos    [3]f32
	color  [4]f32
	uv     [2]f32
	normal [3]f32
	uv1    [2]f32 // TEXCOORD_1; maps can select it with MaterialDesc.*_transform.uv_set
}

// PbrMesh is CPU-side PBR geometry: vertices with normals and UVs plus triangle indices, ready
// for upload_pbr_mesh.
pub struct PbrMesh {
pub mut:
	vertices []PbrVertex
	indices  []u32
}

// PbrMeshHandle is an uploaded PBR mesh: vertex and index counts plus the GPU buffers. Draw it with
// draw_pbr_handle and release it with destroy_pbr_mesh.
pub struct PbrMeshHandle {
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

// token builds the registry token for this PBR mesh. Draw and destroy paths use it to reject stale
// handles before binding freed vertex or index buffers.
fn (h &PbrMeshHandle) token() ResourceToken {
	return ResourceToken{
		id:         h.resource_id
		generation: h.resource_generation
	}
}

// pbr_lean_shader_id is the internal pipeline-cache key for the lean standard shader variant.
// Resource ids are monotonic small integers, so the top bit cannot collide with a custom shader.
const pbr_lean_shader_id = u64(1) << 63

// pbr_mobile_shader_id is the internal pipeline-cache key for the mobile PBR shader variant.
const pbr_mobile_shader_id = u64(1) << 62

struct PbrPush {
	view_projection Mat4
	model           Mat4
}

struct PbrDraw {
	vertex_buffer   vulkan.Buffer
	index_buffer    vulkan.Buffer
	index_count     u32
	view_projection Mat4
	model           Mat4
	descriptor      vulkan.DescriptorSet
	pipeline        Pipeline
	double_sided    bool
	// lean marks a standard material that qualifies for the lean shader. The pipeline is picked at
	// record time from the final scene light state, after end_view writes the scene buffer.
	lean bool
	// mobile marks a standard material that qualifies for the mobile shader variant.
	mobile bool
mut:
	// camera_distance_sq is filled in when the frame is recorded: blended draws are sorted far to near
	// from the scene camera to each model origin. It is only meaningful for blended draws.
	camera_distance_sq f32
}

// One PBR instanced call: shared geometry and material, a VP pushed once and a
// range of the frame's Instance buffer. Models live in the instance rows.
struct PbrInstancedDraw {
	vertex_buffer   vulkan.Buffer
	index_buffer    vulkan.Buffer
	index_count     u32
	view_projection Mat4
	descriptor      vulkan.DescriptorSet
	pipeline        Pipeline
	double_sided    bool
	first_instance  u32
	instance_count  u32
}

// One cache entry per shader. Resource ids are monotonic, so the id alone is a stable key; mask is a
// variant inside the entry. Id 0 is the standard shader.
struct PbrShaderPipelines {
mut:
	opaque        Pipeline
	opaque_double Pipeline
	opaque_front  Pipeline
	masked        Pipeline
	blend         Pipeline
	blend_front   Pipeline
	// masked_depth is the masked fragment shader with colour writes disabled. The depth prepass
	// uses it so alpha-tested and custom-discard materials write the same depth as the scene pass.
	masked_depth Pipeline
}

// Converts legacy geometry into a PBR mesh. Normals, colours and UVs are preserved. Tangents are
// derived per pixel in the fragment shader, so no CPU tangent pass is needed.
pub fn pbr_mesh_from_lit(mesh LitMesh) PbrMesh {
	mut vertices := []PbrVertex{cap: mesh.vertices.len}
	for vertex in mesh.vertices {
		vertices << PbrVertex{
			pos:    vertex.pos
			color:  vertex.color
			uv:     vertex.uv
			normal: vertex.normal
		}
	}
	return PbrMesh{
		vertices: vertices
		indices:  mesh.indices.clone()
	}
}

// Kept as a source-compatible no-op. PBR shading derives the tangent basis per pixel from world
// position and normal-map UV derivatives, so geometry no longer carries or generates tangents.
pub fn generate_tangents(mut mesh PbrMesh) {
	_ = mesh
}

// upload_pbr_mesh validates a PBR mesh, uploads its vertices and indices once, and returns a handle.
// Use it at asset setup; every later draw reuses the resident GPU buffers.
pub fn (mut r Renderer) upload_pbr_mesh(mesh PbrMesh) !PbrMeshHandle {
	if r.destroyed {
		return error('upload_pbr_mesh called after destroy')
	}
	if mesh.vertices.len == 0 || mesh.indices.len == 0 {
		return error('upload_pbr_mesh needs vertices and indices')
	}
	if mesh.indices.len % 3 != 0 {
		return error('PBR mesh index count is not a multiple of 3')
	}
	for index in mesh.indices {
		if int(index) >= mesh.vertices.len {
			return error('PBR mesh index ${index} is outside ${mesh.vertices.len} vertices')
		}
	}
	vertex_size := u64(mesh.vertices.len) * u64(sizeof(PbrVertex))
	index_size := u64(mesh.indices.len) * u64(sizeof(u32))
	mut vertex_buffer := r.create_device_buffer(vertex_size,
		vulkan.buffer_usage_vertex_buffer_bit | vulkan.buffer_usage_transfer_dst_bit)!
	upload_buffer(r.device, r.command_pool, mut r.staging, vertex_buffer, mesh.vertices.data,
		vertex_size) or {
		vertex_buffer.destroy(r.device)
		return err
	}
	mut index_buffer := r.create_device_buffer(index_size,
		vulkan.buffer_usage_index_buffer_bit | vulkan.buffer_usage_transfer_dst_bit) or {
		vertex_buffer.destroy(r.device)
		return err
	}
	upload_buffer(r.device, r.command_pool, mut r.staging, index_buffer, mesh.indices.data,
		index_size) or {
		vertex_buffer.destroy(r.device)
		index_buffer.destroy(r.device)
		return err
	}
	mut handle := PbrMeshHandle{
		index_count:   u32(mesh.indices.len)
		vertex_count:  u32(mesh.vertices.len)
		vertex_buffer: vertex_buffer
		index_buffer:  index_buffer
	}
	token := r.resources.register(.pbr_mesh)
	handle.resource_id = token.id
	handle.resource_generation = token.generation
	return handle
}

// destroy_pbr_mesh retires a PBR mesh after its last submitted draw. The buffers go through the
// deferred queue, so an in-flight frame can finish reading them.
pub fn (mut r Renderer) destroy_pbr_mesh(mut handle PbrMeshHandle) ! {
	if r.destroyed || handle.destroyed {
		return
	}
	r.check_not_recording('destroy_pbr_mesh')!
	if !r.resources.valid(handle.token(), .pbr_mesh) {
		return error('destroy_pbr_mesh: mesh handle is stale')
	}
	r.defer_buffer(mut handle.vertex_buffer)
	r.defer_buffer(mut handle.index_buffer)
	r.resources.release(handle.token(), .pbr_mesh)
	handle.destroyed = true
}

// Draws PBR geometry into the active colour pass: an offscreen target, or the internal HDR scene
// pass when RendererOptions.pbr is enabled. Legacy window mode still rejects it.
pub fn (mut r Renderer) draw_pbr_handle(handle &PbrMeshHandle, model Mat4,
	view_projection Mat4, material &Material) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_pbr_handle called outside a frame')
	}
	if !r.target_active && !r.options.pbr {
		return error('draw_pbr_handle needs an offscreen target or PBR window frame')
	}
	if !r.pbr_pass.valid() || r.active_custom_pass != r.pbr_pass {
		return error('draw_pbr_handle needs the colour/scene pass, not a post pass')
	}
	if handle.destroyed {
		return error('draw_pbr_handle: mesh handle was destroyed')
	}
	if !r.resources.valid(handle.token(), .pbr_mesh) {
		return error('draw_pbr_handle: mesh handle is stale')
	}
	if material.destroyed {
		return error('draw_pbr_handle: material was destroyed')
	}
	if !r.resources.valid(material.token(), .material) {
		return error('draw_pbr_handle: material handle is stale')
	}
	if r.options.pbr_ldr && !r.target_active && material.desc.shader != none {
		return error('draw_pbr_handle: pbr_ldr does not support custom material shaders')
	}
	r.ensure_pbr_pipelines_for_draw()!
	masked := material.desc.alpha_mode == .mask
	blend := material.desc.alpha_mode == .blend || material.desc.transmission > 0
	double_sided := material.desc.double_sided
	mut lean := false
	mut mobile := false
	mut pipeline := Pipeline{}
	if shader := material.desc.shader {
		pipeline = r.ensure_pbr_shader_pipeline(&shader, masked, blend, double_sided,
			material.desc.front_face_cull)!
	} else {
		mobile = r.options.mobile && pbr_material_uses_lean_shader(&material.desc)
		lean = pbr_material_uses_lean_shader(&material.desc)
		if double_sided && !masked && !blend {
			pipeline = r.ensure_pbr_double_pipeline()!
		} else {
			pipeline = r.pbr_pipeline(0, masked, blend, false) or {
				return error('draw_pbr_handle: PBR pipelines are not ready')
			}
		}
	}
	draw := PbrDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		index_count:     handle.index_count
		view_projection: view_projection
		model:           model
		descriptor:      material.descriptor
		pipeline:        pipeline
		double_sided:    double_sided
		lean:            lean
		mobile:          mobile
	}
	if blend {
		r.pbr_blend_draws << draw
	} else if masked {
		r.pbr_masked_draws << draw
	} else {
		r.pbr_draws << draw
	}
}

// Draws one shared PBR mesh with an instance range. The instance rows carry each
// model, so the vertex shader needs only the view-projection push constant. This
// is the batched path for repeated bodies (lasers, debris) that share a mesh and
// material. Opaque, blended and transmissive standard materials are supported;
// blended batches are recorded after opaque geometry in instance-row order, so
// sort the rows far to near when they overlap. Instanced masked variants and
// custom shaders use the per-draw path; an opaque double-sided material uses the
// lazy cull-none instanced variant.
pub fn (mut r Renderer) draw_pbr_instanced_handle(handle &PbrMeshHandle,
	view_projection Mat4, material &Material, instances []Instance) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('draw_pbr_instanced_handle called outside a frame')
	}
	if !r.target_active && !r.options.pbr {
		return error('draw_pbr_instanced_handle needs an offscreen target or PBR window frame')
	}
	if !r.pbr_pass.valid() || r.active_custom_pass != r.pbr_pass {
		return error('draw_pbr_instanced_handle needs the colour/scene pass, not a post pass')
	}
	if handle.destroyed {
		return error('draw_pbr_instanced_handle: mesh handle was destroyed')
	}
	if !r.resources.valid(handle.token(), .pbr_mesh) {
		return error('draw_pbr_instanced_handle: mesh handle is stale')
	}
	if material.destroyed {
		return error('draw_pbr_instanced_handle: material was destroyed')
	}
	if !r.resources.valid(material.token(), .material) {
		return error('draw_pbr_instanced_handle: material handle is stale')
	}
	if material.desc.shader != none {
		return error('draw_pbr_instanced_handle: custom material shaders need the per-draw path')
	}
	if material.desc.alpha_mode == .mask {
		return error('draw_pbr_instanced_handle: masked materials need the per-draw path')
	}
	blend := material.desc.alpha_mode == .blend || material.desc.transmission > 0
	r.ensure_pbr_pipelines_for_draw()!
	pipeline := if blend {
		r.ensure_pbr_instanced_blend_pipeline()!
	} else if material.desc.double_sided {
		r.ensure_pbr_instanced_double_pipeline()!
	} else {
		r.pbr_instanced_pipeline
	}
	if pipeline.handle == vulkan.Pipeline(0) {
		return error('draw_pbr_instanced_handle: instanced PBR pipeline is not ready')
	}
	if instances.len == 0 {
		return error('draw_pbr_instanced_handle needs at least one instance')
	}
	// The rows go into the frame's shared instance buffer, which prepare_frame_draws grows on demand,
	// so the initial 4,096 rows are a starting capacity rather than a ceiling.
	first_instance := u32(r.instances.len)
	for instance in instances {
		r.instances << instance
	}
	r.frame_stats.uploaded_bytes += instances.len * int(sizeof(Instance))
	draw := PbrInstancedDraw{
		vertex_buffer:   handle.vertex_buffer.handle
		index_buffer:    handle.index_buffer.handle
		index_count:     handle.index_count
		view_projection: view_projection
		descriptor:      material.descriptor
		pipeline:        pipeline
		double_sided:    material.desc.double_sided
		first_instance:  first_instance
		instance_count:  u32(instances.len)
	}
	if blend {
		r.pbr_instanced_blend_draws << draw
	} else {
		r.pbr_instanced_draws << draw
	}
}

// create_embedded_shader_module copies embedded SPIR-V bytes into a shader module.
fn create_embedded_shader_module(device &GpuDevice, data voidptr, len int) !vulkan.ShaderModule {
	mut words := []u32{len: len / 4}
	unsafe {
		vmemcpy(words.data, data, len)
	}
	return device.create_shader_module(words)
}

// create_pbr_vertex_module loads the embedded non-instanced PBR vertex shader. The renderer creates
// it once and shares it across every PBR pipeline.
fn create_pbr_vertex_module(device &GpuDevice) !vulkan.ShaderModule {
	vert_file := $embed_file('shaders/desktop/pbr.vert.spv')
	return create_embedded_shader_module(device, voidptr(vert_file.data()), vert_file.len)
}

// create_pbr_instanced_vertex_module loads the embedded instanced PBR vertex shader. It reads model
// matrices from the instance buffer instead of per-draw push constants.
fn create_pbr_instanced_vertex_module(device &GpuDevice) !vulkan.ShaderModule {
	vert_file := $embed_file('shaders/desktop/pbr_instanced.vert.spv')
	return create_embedded_shader_module(device, voidptr(vert_file.data()), vert_file.len)
}

// pbr_supports_gi reports whether the PBR pipelines can include the GI descriptor set. The
// fragment shader binds GI as set 4, which needs a device limit of at least five descriptor sets.
// Devices with the Vulkan minimum of four use the no-GI shader variants and a four-set layout.
fn (device &GpuDevice) pbr_supports_gi() bool {
	$if neomys_force_four_sets ? {
		return false
	}
	return device.max_bound_descriptor_sets >= 5
}

// create_lean_pbr_fragment loads the specialized PBR fragment shader variant for common standard
// materials and the single shadowless directional light path.
fn create_lean_pbr_fragment(device &GpuDevice) !vulkan.ShaderModule {
	frag_file := $embed_file('shaders/desktop/pbr_lean.frag.spv')
	return create_embedded_shader_module(device, voidptr(frag_file.data()), frag_file.len)
}

// create_lean_pbr_no_gi_fragment loads the lean variant without the GI descriptor set.
fn create_lean_pbr_no_gi_fragment(device &GpuDevice) !vulkan.ShaderModule {
	frag_file := $embed_file('shaders/desktop/pbr_lean_no_gi.frag.spv')
	return create_embedded_shader_module(device, voidptr(frag_file.data()), frag_file.len)
}

// create_mobile_pbr_fragment loads the specialized mobile PBR fragment shader variant.
fn create_mobile_pbr_fragment(device &GpuDevice) !vulkan.ShaderModule {
	frag_file := $embed_file('shaders/mobile/pbr_mobile.frag.spv')
	return create_embedded_shader_module(device, voidptr(frag_file.data()), frag_file.len)
}

// create_mobile_pbr_no_gi_fragment loads the mobile variant without the GI descriptor set.
fn create_mobile_pbr_no_gi_fragment(device &GpuDevice) !vulkan.ShaderModule {
	frag_file := $embed_file('shaders/mobile/pbr_mobile_no_gi.frag.spv')
	return create_embedded_shader_module(device, voidptr(frag_file.data()), frag_file.len)
}

// create_mobile_pbr_opaque_fragment loads the mobile variant with no alpha discard and early
// fragment tests, used by opaque standard draws so hidden pixels fail the depth test first.
fn create_mobile_pbr_opaque_fragment(device &GpuDevice) !vulkan.ShaderModule {
	frag_file := $embed_file('shaders/mobile/pbr_mobile_opaque.frag.spv')
	return create_embedded_shader_module(device, voidptr(frag_file.data()), frag_file.len)
}

// create_mobile_pbr_opaque_no_gi_fragment loads the opaque mobile variant without the GI set.
fn create_mobile_pbr_opaque_no_gi_fragment(device &GpuDevice) !vulkan.ShaderModule {
	frag_file := $embed_file('shaders/mobile/pbr_mobile_opaque_no_gi.frag.spv')
	return create_embedded_shader_module(device, voidptr(frag_file.data()), frag_file.len)
}

// create_pbr_depth_fragment loads the empty fragment stage used by the PBR depth prepass. The
// pipeline has no colour attachment, so the module only satisfies the graphics-pipeline contract.
fn create_pbr_depth_fragment(device &GpuDevice) !vulkan.ShaderModule {
	frag_file := $embed_file('shaders/desktop/depth_only.frag.spv')
	return create_embedded_shader_module(device, voidptr(frag_file.data()), frag_file.len)
}

// create_default_pbr_fragment loads the standard metallic-roughness fragment shader. Materials that
// do not name a custom shader use this module.
fn create_default_pbr_fragment(device &GpuDevice) !vulkan.ShaderModule {
	frag_file := $embed_file('shaders/desktop/pbr.frag.spv')
	return create_embedded_shader_module(device, voidptr(frag_file.data()), frag_file.len)
}

// create_default_pbr_no_gi_fragment loads the standard fragment shader without the GI descriptor set.
fn create_default_pbr_no_gi_fragment(device &GpuDevice) !vulkan.ShaderModule {
	frag_file := $embed_file('shaders/desktop/pbr_no_gi.frag.spv')
	return create_embedded_shader_module(device, voidptr(frag_file.data()), frag_file.len)
}

// ensure_pbr_modules creates the shared vertex and default fragment modules on first use. Keeping
// them renderer-owned avoids recompiling the same SPIR-V for every material.
fn (mut r Renderer) ensure_pbr_modules() ! {
	if r.pbr_vertex_module == vulkan.ShaderModule(0) {
		r.pbr_vertex_module = create_pbr_vertex_module(r.device)!
	}
	if r.pbr_default_fragment_module == vulkan.ShaderModule(0) {
		if r.device.pbr_supports_gi() {
			r.pbr_default_fragment_module = create_default_pbr_fragment(r.device)!
		} else {
			r.pbr_default_fragment_module = create_default_pbr_no_gi_fragment(r.device)!
		}
	}
	if r.pbr_lean_fragment_module == vulkan.ShaderModule(0) {
		if r.device.pbr_supports_gi() {
			r.pbr_lean_fragment_module = create_lean_pbr_fragment(r.device)!
		} else {
			r.pbr_lean_fragment_module = create_lean_pbr_no_gi_fragment(r.device)!
		}
	}
	if r.options.mobile && r.pbr_mobile_fragment_module == vulkan.ShaderModule(0) {
		if r.device.pbr_supports_gi() {
			r.pbr_mobile_fragment_module = create_mobile_pbr_fragment(r.device)!
			r.pbr_mobile_opaque_fragment_module = create_mobile_pbr_opaque_fragment(r.device)!
		} else {
			r.pbr_mobile_fragment_module = create_mobile_pbr_no_gi_fragment(r.device)!
			r.pbr_mobile_opaque_fragment_module = create_mobile_pbr_opaque_no_gi_fragment(r.device)!
		}
	}
	if r.pbr_instanced_vertex_module == vulkan.ShaderModule(0) {
		r.pbr_instanced_vertex_module = create_pbr_instanced_vertex_module(r.device)!
	}
	if r.pbr_depth_fragment_module == vulkan.ShaderModule(0) {
		r.pbr_depth_fragment_module = create_pbr_depth_fragment(r.device)!
	}
}

// pbr_pipeline looks up a cached pipeline for a shader and variant. It returns none until the first
// draw for that shader has built the pipeline.
fn (r &Renderer) pbr_pipeline(shader_id u64, masked bool, blend bool, double_sided bool) ?Pipeline {
	entry := r.pbr_pipelines[shader_id] or { return none }
	pipeline := if blend {
		entry.blend
	} else if masked {
		entry.masked
	} else if double_sided {
		entry.opaque_double
	} else {
		entry.opaque
	}
	if pipeline.handle == vulkan.Pipeline(0) {
		return none
	}
	return pipeline
}

// One pass's cached PBR pipelines. Pipelines are built for the target's formats and sample count, on
// the first PBR draw in that pass, and the cache is keyed by pass identity, so alternating views
// between two live targets reuses the earlier target's pipelines instead of destroying and rebuilding
// the standard single-sided variants on every switch (about 0.5 ms per view on split_view). The
// double-sided variants are built lazily and destroyed with the set. A pass that only
// draws legacy or 2D geometry therefore owns no set at all. The set whose pass is recording is
// mirrored into Renderer.pbr_pipelines/pbr_instanced_pipeline; both are the same map, so a custom
// shader pipeline created for the active pass lands in its set.
struct PbrPipelineSet {
mut:
	pipelines        map[u64]PbrShaderPipelines
	instanced        Pipeline
	instanced_double Pipeline
	instanced_blend  Pipeline
	// Depth-only variants for the current-frame AO prepass. They share the PBR vertex shaders and
	// push constants but have no colour attachment and no descriptor sets.
	depth                  Pipeline
	depth_double           Pipeline
	depth_instanced        Pipeline
	depth_instanced_double Pipeline
}

// activate_pbr_pass records the pass being recorded as the one PBR draws belong to. It creates
// nothing: the first PBR draw builds the set, so beginning a view is never a pipeline-compile point.
// pbr_pipelines keeps aliasing the last activated set until then; every reader goes through
// ensure_pbr_pipelines_for_draw first, so a stale alias is never bound.
fn (mut r Renderer) activate_pbr_pass(target PipelineTarget) {
	r.pbr_target = target
	r.pbr_pass = target.pass
	r.pbr_samples = target.samples
	if set := r.pbr_pipeline_sets[u64(target.pass)] {
		r.pbr_pipelines = set.pipelines
		r.pbr_instanced_pipeline = set.instanced
		r.pbr_instanced_double_pipeline = set.instanced_double
		r.pbr_instanced_blend_pipeline = set.instanced_blend
	}
}

// ensure_pbr_pipelines_for_draw makes the active pass's standard pipelines available to a draw. A
// pass that already built them pays one map lookup per draw batch.
fn (mut r Renderer) ensure_pbr_pipelines_for_draw() ! {
	if !r.pbr_pass.valid() {
		return error('PBR draw needs an active colour pass')
	}
	r.ensure_pbr_pipelines(r.pbr_target)!
}

// ensure_pbr_pipelines builds the standard PBR variants for a target pass when they are not cached
// yet: opaque, masked, blend, instanced, and the single-sided and cull-none depth-only variants the
// window AO prepass needs. It
// activates the pass's set so later draws reuse the same pipelines.
fn (mut r Renderer) ensure_pbr_pipelines(target PipelineTarget) ! {
	key := u64(target.pass)
	// The depth variants are only used by the window HDR AO prepass. Offscreen targets and windows
	// without SSAO skip them, so a depth-pipeline failure cannot break ordinary PBR rendering.
	needs_depth := r.options.hdr && r.ssao_window.active && target.pass == r.world_pass
	if set := r.pbr_pipeline_sets[key] {
		standard := set.pipelines[0] or { PbrShaderPipelines{} }
		depth_ready := !needs_depth || (standard.masked_depth.handle != vulkan.Pipeline(0)
			&& set.depth.handle != vulkan.Pipeline(0)
			&& set.depth_double.handle != vulkan.Pipeline(0)
			&& set.depth_instanced.handle != vulkan.Pipeline(0)
			&& set.depth_instanced_double.handle != vulkan.Pipeline(0))
		if standard.opaque.handle != vulkan.Pipeline(0)
			&& standard.masked.handle != vulkan.Pipeline(0)
			&& set.instanced.handle != vulkan.Pipeline(0) && depth_ready {
			r.activate_pbr_pipeline_set(set, target)
			return
		}
	}
	r.ensure_pbr_modules()!
	// Instanced standard draws always use the built-in fragment shader, so the mobile profile picks
	// the mobile module here instead of swapping at record time.
	instanced_fragment := if r.options.mobile {
		r.pbr_mobile_fragment_module
	} else {
		r.pbr_default_fragment_module
	}
	opaque := create_pbr_pipeline(r.device, target, r.pbr_material_layout,
		r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout, false, false, false,
		r.pbr_vertex_module, r.pbr_default_fragment_module, 'main', false, true)!
	masked := create_pbr_pipeline(r.device, target, r.pbr_material_layout,
		r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout, true, false, false,
		r.pbr_vertex_module, r.pbr_default_fragment_module, 'main', false, true) or {
		opaque.destroy(r.device)
		return err
	}
	mut masked_depth := Pipeline{}
	if needs_depth {
		masked_depth = create_pbr_pipeline(r.device, target.masked_depth_target(), r.pbr_material_layout,
			r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout, true, false, false,
			r.pbr_vertex_module, r.pbr_default_fragment_module, 'main', false, false) or {
			opaque.destroy(r.device)
			masked.destroy(r.device)
			return err
		}
	}
	blend := create_pbr_pipeline(r.device, target, r.pbr_material_layout,
		r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout, false, true, false,
		r.pbr_vertex_module, r.pbr_default_fragment_module, 'main', false, true) or {
		opaque.destroy(r.device)
		masked.destroy(r.device)
		masked_depth.destroy(r.device)
		return err
	}
	instanced := create_pbr_pipeline(r.device, target, r.pbr_material_layout,
		r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout, false, false, false,
		r.pbr_instanced_vertex_module, instanced_fragment, 'main', true, true) or {
		opaque.destroy(r.device)
		masked.destroy(r.device)
		masked_depth.destroy(r.device)
		blend.destroy(r.device)
		return err
	}
	mut depth := Pipeline{}
	mut depth_double := Pipeline{}
	mut depth_instanced := Pipeline{}
	mut depth_instanced_double := Pipeline{}
	if needs_depth {
		depth_target := pipeline_target(target.pass, .undefined, target.depth_format,
			target.samples)
		depth = create_pbr_depth_pipeline(r.device, depth_target, r.pbr_vertex_module,
			r.pbr_depth_fragment_module, false, false) or {
			opaque.destroy(r.device)
			masked.destroy(r.device)
			masked_depth.destroy(r.device)
			blend.destroy(r.device)
			instanced.destroy(r.device)
			return err
		}
		depth_double = create_pbr_depth_pipeline(r.device, depth_target,
			r.pbr_vertex_module, r.pbr_depth_fragment_module, false, true) or {
			opaque.destroy(r.device)
			masked.destroy(r.device)
			masked_depth.destroy(r.device)
			blend.destroy(r.device)
			instanced.destroy(r.device)
			depth.destroy(r.device)
			return err
		}
		depth_instanced = create_pbr_depth_pipeline(r.device, depth_target,
			r.pbr_instanced_vertex_module, r.pbr_depth_fragment_module, true, false) or {
			opaque.destroy(r.device)
			masked.destroy(r.device)
			masked_depth.destroy(r.device)
			blend.destroy(r.device)
			instanced.destroy(r.device)
			depth.destroy(r.device)
			depth_double.destroy(r.device)
			return err
		}
		depth_instanced_double = create_pbr_depth_pipeline(r.device, depth_target,
			r.pbr_instanced_vertex_module, r.pbr_depth_fragment_module, true, true) or {
			opaque.destroy(r.device)
			masked.destroy(r.device)
			masked_depth.destroy(r.device)
			blend.destroy(r.device)
			instanced.destroy(r.device)
			depth.destroy(r.device)
			depth_double.destroy(r.device)
			depth_instanced.destroy(r.device)
			return err
		}
	}
	mut set := PbrPipelineSet{
		pipelines:              map[u64]PbrShaderPipelines{}
		instanced:              instanced
		depth:                  depth
		depth_double:           depth_double
		depth_instanced:        depth_instanced
		depth_instanced_double: depth_instanced_double
	}
	set.pipelines[0] = PbrShaderPipelines{
		opaque:       opaque
		masked:       masked
		blend:        blend
		masked_depth: masked_depth
	}
	r.pbr_pipeline_sets[key] = set
	r.activate_pbr_pipeline_set(set, target)
}

// activate_pbr_pipeline_set makes one cached set the pipelines draws bind. pbr_pipelines aliases the
// set's map, so a shader pipeline created while this pass records stays in the set and is found again
// when the app returns to this pass.
fn (mut r Renderer) activate_pbr_pipeline_set(set PbrPipelineSet, target PipelineTarget) {
	r.pbr_pipelines = set.pipelines
	r.pbr_instanced_pipeline = set.instanced
	r.pbr_instanced_double_pipeline = set.instanced_double
	r.pbr_instanced_blend_pipeline = set.instanced_blend
	r.pbr_target = target
	r.pbr_pass = target.pass
	r.pbr_samples = target.samples
}

// pbr_texture_transform_is_identity reports whether a material map keeps the raw TEXCOORD value.
fn pbr_texture_transform_is_identity(transform TextureTransform) bool {
	return transform.offset[0] == 0 && transform.offset[1] == 0 && transform.scale[0] == 1
		&& transform.scale[1] == 1 && transform.rotation == 0
}

// pbr_material_uses_lean_shader reports whether the standard PBR material can use the lean shader
// variant: no clearcoat, no effective occlusion map, and identity UV transforms.
fn pbr_material_uses_lean_shader(desc &MaterialDesc) bool {
	if desc.clearcoat != 0 {
		return false
	}
	if desc.occlusion_map != none && desc.occlusion_strength != 0 {
		return false
	}
	return pbr_texture_transform_is_identity(desc.base_color_transform)
		&& pbr_texture_transform_is_identity(desc.metal_rough_transform)
		&& pbr_texture_transform_is_identity(desc.normal_transform)
		&& pbr_texture_transform_is_identity(desc.emissive_transform)
}

// ensure_pbr_lean_pipeline builds or returns the cached lean variant for the active pass. It mirrors
// the custom-shader variant selection and lazily creates the masked depth variant when the HDR AO
// prepass needs it.
fn (mut r Renderer) ensure_pbr_lean_pipeline(masked bool, blend bool, double_sided bool) !Pipeline {
	if !r.pbr_target.pass.valid() || r.pbr_samples == 0 {
		return error('draw_pbr_handle: PBR pass is not active')
	}
	r.ensure_pbr_pipelines(r.pbr_target)!
	// Mirror the general path: only opaque double-sided draws get cull-none. Masked and blended
	// draws keep the cull-back variants that the standard pipeline set always uses.
	cull_none := double_sided && !masked && !blend
	mut entry := r.pbr_pipelines[pbr_lean_shader_id] or { PbrShaderPipelines{} }
	existing := if blend {
		entry.blend
	} else if masked {
		entry.masked
	} else if cull_none {
		entry.opaque_double
	} else {
		entry.opaque
	}
	needs_masked_depth := masked && r.options.hdr && r.ssao_window.active
		&& r.pbr_target.pass == r.world_pass
	if existing.handle != vulkan.Pipeline(0)
		&& (!needs_masked_depth || entry.masked_depth.handle != vulkan.Pipeline(0)) {
		return existing
	}
	r.ensure_pbr_modules()!
	mut pipeline := existing
	if pipeline.handle == vulkan.Pipeline(0) {
		pipeline = create_pbr_pipeline(r.device, r.pbr_target, r.pbr_material_layout,
			r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout, masked, blend,
			cull_none, r.pbr_vertex_module, r.pbr_lean_fragment_module, 'main', false,
			true)!
	}
	if needs_masked_depth && entry.masked_depth.handle == vulkan.Pipeline(0) {
		entry.masked_depth = create_pbr_pipeline(r.device, r.pbr_target.masked_depth_target(),
			r.pbr_material_layout, r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout,
			true, false, false, r.pbr_vertex_module, r.pbr_lean_fragment_module, 'main',
			false, false) or {
			if existing.handle == vulkan.Pipeline(0) {
				pipeline.destroy(r.device)
			}
			return err
		}
	}
	if blend {
		entry.blend = pipeline
	} else if masked {
		entry.masked = pipeline
	} else if cull_none {
		entry.opaque_double = pipeline
	} else {
		entry.opaque = pipeline
	}
	r.pbr_pipelines[pbr_lean_shader_id] = entry
	return pipeline
}

// ensure_pbr_mobile_pipeline builds or returns the cached mobile-shader variant for the active
// pass. Only standard materials with identity UV transforms and no clearcoat qualify. On mobile
// closed model shells keep back-face culling even when the source material is double-sided: the
// Blender exports mark every material double-sided, and culling halves the shaded hull and station
// ring pixels on the phone GPU without changing the visible silhouette.
fn (mut r Renderer) ensure_pbr_mobile_pipeline(masked bool, blend bool, _double_sided bool) !Pipeline {
	if !r.pbr_target.pass.valid() || r.pbr_samples == 0 {
		return error('draw_pbr_handle: PBR pass is not active')
	}
	r.ensure_pbr_pipelines(r.pbr_target)!
	cull_none := false
	mut entry := r.pbr_pipelines[pbr_mobile_shader_id] or { PbrShaderPipelines{} }
	existing := if blend {
		entry.blend
	} else if masked {
		entry.masked
	} else if cull_none {
		entry.opaque_double
	} else {
		entry.opaque
	}
	if existing.handle != vulkan.Pipeline(0) {
		return existing
	}
	r.ensure_pbr_modules()!
	fragment := if !masked && !blend
		&& r.pbr_mobile_opaque_fragment_module != vulkan.ShaderModule(0) {
		r.pbr_mobile_opaque_fragment_module
	} else {
		r.pbr_mobile_fragment_module
	}
	pipeline := create_pbr_pipeline(r.device, r.pbr_target, r.pbr_material_layout,
		r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout, masked, blend,
		cull_none, r.pbr_vertex_module, fragment, 'main', false, true)!
	if blend {
		entry.blend = pipeline
	} else if masked {
		entry.masked = pipeline
	} else if cull_none {
		entry.opaque_double = pipeline
	} else {
		entry.opaque = pipeline
	}
	r.pbr_pipelines[pbr_mobile_shader_id] = entry
	return pipeline
}

// ensure_pbr_double_pipeline lazily builds the cull-none variant for an opaque double-sided standard
// material. Few scenes need it, so the normal standard set stays at three visible pipelines.
fn (mut r Renderer) ensure_pbr_double_pipeline() !Pipeline {
	if !r.pbr_target.pass.valid() || r.pbr_samples == 0 {
		return error('create_material_shader pipeline: PBR pass is not active')
	}
	r.ensure_pbr_pipelines(r.pbr_target)!
	mut entry := r.pbr_pipelines[0] or { PbrShaderPipelines{} }
	if entry.opaque_double.handle != vulkan.Pipeline(0) {
		return entry.opaque_double
	}
	r.ensure_pbr_modules()!
	entry.opaque_double = create_pbr_pipeline(r.device, r.pbr_target, r.pbr_material_layout,
		r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout, false, false, true,
		r.pbr_vertex_module, r.pbr_default_fragment_module, 'main', false, true)!
	r.pbr_pipelines[0] = entry
	return entry.opaque_double
}

// ensure_pbr_instanced_double_pipeline lazily builds the cull-none instanced variant for an opaque
// double-sided material. Most instanced scenes use the single-sided pipeline, so this is built only
// when such a draw appears in the active pass.
fn (mut r Renderer) ensure_pbr_instanced_double_pipeline() !Pipeline {
	if !r.pbr_target.pass.valid() || r.pbr_samples == 0 {
		return error('draw_pbr_instanced_handle: PBR pass is not active')
	}
	if r.pbr_instanced_double_pipeline.handle != vulkan.Pipeline(0) {
		return r.pbr_instanced_double_pipeline
	}
	mut set := r.pbr_pipeline_sets[u64(r.pbr_target.pass)] or {
		PbrPipelineSet{}
	}
	if set.instanced_double.handle == vulkan.Pipeline(0) {
		r.ensure_pbr_modules()!
		instanced_fragment := if r.options.mobile {
			r.pbr_mobile_fragment_module
		} else {
			r.pbr_default_fragment_module
		}
		set.instanced_double = create_pbr_pipeline(r.device, r.pbr_target,
			r.pbr_material_layout, r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout,
			false, false, true, r.pbr_instanced_vertex_module,
			instanced_fragment, 'main', true, true)!
		r.pbr_pipeline_sets[u64(r.pbr_target.pass)] = set
	}
	r.pbr_instanced_double_pipeline = set.instanced_double
	return set.instanced_double
}

// ensure_pbr_instanced_blend_pipeline lazily builds the alpha-blended instanced variant for standard
// blended or transmissive materials. It shares the instanced vertex shader with the opaque variants
// and uses the default fragment shader with blending on and depth writes off.
fn (mut r Renderer) ensure_pbr_instanced_blend_pipeline() !Pipeline {
	if !r.pbr_target.pass.valid() || r.pbr_samples == 0 {
		return error('draw_pbr_instanced_handle: PBR pass is not active')
	}
	if r.pbr_instanced_blend_pipeline.handle != vulkan.Pipeline(0) {
		return r.pbr_instanced_blend_pipeline
	}
	mut set := r.pbr_pipeline_sets[u64(r.pbr_target.pass)] or {
		PbrPipelineSet{}
	}
	if set.instanced_blend.handle == vulkan.Pipeline(0) {
		r.ensure_pbr_modules()!
		instanced_fragment := if r.options.mobile {
			r.pbr_mobile_fragment_module
		} else {
			r.pbr_default_fragment_module
		}
		set.instanced_blend = create_pbr_pipeline(r.device, r.pbr_target,
			r.pbr_material_layout, r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout,
			false, true, false, r.pbr_instanced_vertex_module,
			instanced_fragment, 'main', true, true)!
		r.pbr_pipeline_sets[u64(r.pbr_target.pass)] = set
	}
	r.pbr_instanced_blend_pipeline = set.instanced_blend
	return set.instanced_blend
}

// ensure_pbr_shader_pipeline builds or returns the cached pipeline for a custom material shader. The
// pipeline belongs to the active pass, so the same shader can have one variant per live target.
fn (mut r Renderer) ensure_pbr_shader_pipeline(shader &MaterialShader, masked bool,
	blend bool, double_sided bool, front_face_cull bool) !Pipeline {
	if shader.destroyed || !r.resources.valid(shader.token(), .material_shader) {
		return error('create_material_shader pipeline: material shader is stale')
	}
	if !r.pbr_target.pass.valid() || r.pbr_samples == 0 {
		return error('create_material_shader pipeline: PBR pass is not active')
	}
	// The custom pipeline lives in the pass's set, which must exist (and be registered) first:
	// inserting into an unreserved map would leave the entry outside every cached set.
	r.ensure_pbr_pipelines(r.pbr_target)!
	mut entry := r.pbr_pipelines[shader.resource_id] or { PbrShaderPipelines{} }
	existing := if front_face_cull {
		if blend {
			entry.blend_front
		} else {
			entry.opaque_front
		}
	} else if blend {
		entry.blend
	} else if masked {
		entry.masked
	} else if double_sided {
		entry.opaque_double
	} else {
		entry.opaque
	}
	needs_masked_depth := !front_face_cull && masked && r.options.hdr && r.ssao_window.active
		&& r.pbr_target.pass == r.world_pass
	if existing.handle != vulkan.Pipeline(0)
		&& (!needs_masked_depth || entry.masked_depth.handle != vulkan.Pipeline(0)) {
		return existing
	}
	r.ensure_pbr_modules()!
	mut pipeline := existing
	if pipeline.handle == vulkan.Pipeline(0) {
		pipeline = create_pbr_pipeline_impl(r.device, r.pbr_target, r.pbr_material_layout,
			r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout, masked, blend,
			double_sided && !front_face_cull, front_face_cull, r.pbr_vertex_module, shader.module,
			shader.entry_point, false, true)!
	}
	if needs_masked_depth && entry.masked_depth.handle == vulkan.Pipeline(0) {
		entry.masked_depth = create_pbr_pipeline(r.device, r.pbr_target.masked_depth_target(),
			r.pbr_material_layout, r.scene_layout, r.descriptor_layout, r.environment_layout, r.gi_layout,
			true, false, false, r.pbr_vertex_module, shader.module, shader.entry_point, false,
			false) or {
			if existing.handle == vulkan.Pipeline(0) {
				pipeline.destroy(r.device)
			}
			return err
		}
	}
	if front_face_cull {
		if blend {
			entry.blend_front = pipeline
		} else {
			entry.opaque_front = pipeline
		}
	} else if blend {
		entry.blend = pipeline
	} else if masked {
		entry.masked = pipeline
	} else if double_sided {
		entry.opaque_double = pipeline
	} else {
		entry.opaque = pipeline
	}
	r.pbr_pipelines[shader.resource_id] = entry
	return pipeline
}

// Every cached target pass owns its own copy of each custom shader pipeline, because a pipeline is
// only usable with a matching pass. Dropping a shader therefore removes it from every set.
fn (mut r Renderer) destroy_pbr_shader_pipelines(shader &MaterialShader) {
	for key in r.pbr_pipeline_sets.keys() {
		mut set := r.pbr_pipeline_sets[key]
		if shader.resource_id !in set.pipelines {
			continue
		}
		mut entry := set.pipelines[shader.resource_id] or { PbrShaderPipelines{} }
		entry.opaque.destroy(r.device)
		entry.opaque_double.destroy(r.device)
		entry.opaque_front.destroy(r.device)
		entry.masked.destroy(r.device)
		entry.blend.destroy(r.device)
		entry.blend_front.destroy(r.device)
		entry.masked_depth.destroy(r.device)
		set.pipelines.delete(shader.resource_id)
	}
}

// destroy_pbr_pipeline_set releases every pipeline in one pass set, including the instanced variants.
// It is called when a target or swapchain pass identity is retired.
fn (mut r Renderer) destroy_pbr_pipeline_set(mut set PbrPipelineSet) {
	for _, entry in set.pipelines {
		mut pipelines := entry
		pipelines.opaque.destroy(r.device)
		pipelines.opaque_double.destroy(r.device)
		pipelines.opaque_front.destroy(r.device)
		pipelines.masked.destroy(r.device)
		pipelines.blend.destroy(r.device)
		pipelines.blend_front.destroy(r.device)
		pipelines.masked_depth.destroy(r.device)
	}
	set.pipelines.clear()
	set.instanced.destroy(r.device)
	set.instanced = Pipeline{}
	set.instanced_double.destroy(r.device)
	set.instanced_double = Pipeline{}
	set.instanced_blend.destroy(r.device)
	set.instanced_blend = Pipeline{}
	set.depth.destroy(r.device)
	set.depth = Pipeline{}
	set.depth_double.destroy(r.device)
	set.depth_double = Pipeline{}
	set.depth_instanced.destroy(r.device)
	set.depth_instanced = Pipeline{}
	set.depth_instanced_double.destroy(r.device)
	set.depth_instanced_double = Pipeline{}
}

// Drops the cached pipelines of one pass. A target or swapchain generation that goes away releases
// its own set; pipelines cached for other live targets stay warm.
fn (mut r Renderer) destroy_pbr_pipelines_for(pass PassIdentity) {
	key := u64(pass)
	if key !in r.pbr_pipeline_sets {
		return
	}
	mut set := r.pbr_pipeline_sets[key]
	r.destroy_pbr_pipeline_set(mut set)
	r.pbr_pipeline_sets.delete(key)
	if r.pbr_pass == pass {
		r.pbr_pipelines.clear()
		r.pbr_instanced_pipeline = Pipeline{}
		r.pbr_instanced_double_pipeline = Pipeline{}
		r.pbr_instanced_blend_pipeline = Pipeline{}
		r.pbr_pass = PassIdentity(0)
		r.pbr_target = PipelineTarget{}
		r.pbr_samples = 0
	}
}

// destroy_pbr_pipelines releases every cached PBR pipeline and resets the active pass state. Renderer
// teardown uses it after the GPU is idle.
fn (mut r Renderer) destroy_pbr_pipelines() {
	for key in r.pbr_pipeline_sets.keys() {
		mut set := r.pbr_pipeline_sets[key]
		r.destroy_pbr_pipeline_set(mut set)
	}
	r.pbr_pipeline_sets.clear()
	r.pbr_pipelines.clear()
	r.pbr_instanced_pipeline = Pipeline{}
	r.pbr_instanced_double_pipeline = Pipeline{}
	r.pbr_instanced_blend_pipeline = Pipeline{}
	r.pbr_pass = PassIdentity(0)
	r.pbr_target = PipelineTarget{}
	r.pbr_samples = 0
}

// Number of cached visible shader pipelines across every pass set: standard opaque/masked/blend
// plus custom-shader variants. The separate instanced pipelines and the depth-only prepass variants
// are not in this cache and are not counted. Only passes that drew PBR have a set, so this also
// proves that beginning a view creates nothing.
// Diagnostics and tests use it to prove the cache is bounded by drawing passes and shaders rather
// than by materials, draws or view switches.
pub fn (r &Renderer) pbr_pipeline_count() int {
	mut count := 0
	for _, set in r.pbr_pipeline_sets {
		for _, entry in set.pipelines {
			if entry.opaque.handle != vulkan.Pipeline(0) {
				count++
			}
			if entry.opaque_double.handle != vulkan.Pipeline(0) {
				count++
			}
			if entry.masked.handle != vulkan.Pipeline(0) {
				count++
			}
			if entry.blend.handle != vulkan.Pipeline(0) {
				count++
			}
		}
	}
	return count
}

// Number of PBR instanced body groups recorded for the frame. The game uses
// this in --drawstats to prove the four-body budget rather than trusting it.
pub fn (r &Renderer) pbr_instanced_draw_count() int {
	return r.pbr_instanced_draws.len + r.pbr_instanced_blend_draws.len
}

// record_pbr_draws records opaque, masked or blended PBR draws, binding shared sets once per change.
// It returns the number of indices submitted for frame statistics.
fn (mut r Renderer) record_pbr_draws(cmd vulkan.CommandBuffer, draws []PbrDraw,
	scene vulkan.DescriptorSet, shadow vulkan.DescriptorSet, environment vulkan.DescriptorSet,
	gi vulkan.DescriptorSet, masked bool, blend bool) int {
	profile := os.getenv('NEOMYS_PBR_PROFILE') != ''
	mut bound_pipeline := vulkan.Pipeline(0)
	mut bound_vertex := vulkan.Buffer(0)
	mut bound_index := vulkan.Buffer(0)
	mut bound_material := vulkan.DescriptorSet(0)
	mut index_count := 0
	for draw in draws {
		// Resolve the lean variant here, after end_view wrote the final scene light state, so the
		// pipeline always matches the lights the fragment shader will read.
		pipeline := if draw.mobile {
			r.ensure_pbr_mobile_pipeline(masked, blend, draw.double_sided) or { draw.pipeline }
		} else if draw.lean && r.pbr_fast_light {
			r.ensure_pbr_lean_pipeline(masked, blend, draw.double_sided) or { draw.pipeline }
		} else {
			draw.pipeline
		}
		if pipeline.handle != bound_pipeline {
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
			sets := [scene, shadow, environment, gi]
			set_count := u32(if r.device.pbr_supports_gi() { 4 } else { 3 })
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 1, set_count,
				unsafe { &sets[0] }, 0, unsafe { nil })
			bound_pipeline = pipeline.handle
		}
		if draw.vertex_buffer != bound_vertex {
			mut vertex := draw.vertex_buffer
			offset := u64(0)
			vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex, &offset)
			bound_vertex = draw.vertex_buffer
		}
		if draw.index_buffer != bound_index {
			vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
			bound_index = draw.index_buffer
		}
		if draw.descriptor != bound_material {
			bind_started := if profile { time.now() } else { time.Time{} }
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 0, 1,
				&draw.descriptor, 0, unsafe { nil })
			if profile {
				r.frame_stats.pbr_material_bind_ns += u64(time.since(bind_started).nanoseconds())
			}
			bound_material = draw.descriptor
		}
		draw_started := if profile { time.now() } else { time.Time{} }
		push := PbrPush{
			view_projection: draw.view_projection
			model:           draw.model
		}
		vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_vertex_bit, 0,
			u32(sizeof(PbrPush)), unsafe { voidptr(&push) })
		vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, 0, 0, 0)
		if profile {
			r.frame_stats.pbr_draw_record_ns += u64(time.since(draw_started).nanoseconds())
		}
		index_count += int(draw.index_count)
	}
	return index_count
}

// record_pbr_instanced_draws records PBR bodies from the shared instance buffer. One pipeline bind
// covers every body group in the list, which keeps the game's four-body pass cheap.
fn (mut r Renderer) record_pbr_instanced_draws(cmd vulkan.CommandBuffer,
	draws []PbrInstancedDraw, instance_buffer vulkan.Buffer, instance_offset u64,
	scene vulkan.DescriptorSet, shadow vulkan.DescriptorSet, environment vulkan.DescriptorSet,
	gi vulkan.DescriptorSet) int {
	mut bound_pipeline := vulkan.Pipeline(0)
	mut bound_vertex := vulkan.Buffer(0)
	mut bound_index := vulkan.Buffer(0)
	mut bound_material := vulkan.DescriptorSet(0)
	mut index_count := 0
	mut instances := instance_buffer
	vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instances, &instance_offset)
	for draw in draws {
		if draw.pipeline.handle != bound_pipeline {
			vulkan.cmd_bind_pipeline(cmd, .graphics, draw.pipeline.handle)
			sets := [scene, shadow, environment, gi]
			set_count := u32(if r.device.pbr_supports_gi() { 4 } else { 3 })
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, draw.pipeline.layout, 1, set_count,
				unsafe { &sets[0] }, 0, unsafe { nil })
			bound_pipeline = draw.pipeline.handle
			bound_material = vulkan.DescriptorSet(0)
		}
		if draw.vertex_buffer != bound_vertex {
			mut vertex := draw.vertex_buffer
			offset := u64(0)
			vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex, &offset)
			bound_vertex = draw.vertex_buffer
		}
		if draw.index_buffer != bound_index {
			vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
			bound_index = draw.index_buffer
		}
		if draw.descriptor != bound_material {
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, draw.pipeline.layout, 0, 1,
				&draw.descriptor, 0, unsafe { nil })
			bound_material = draw.descriptor
		}
		vp := draw.view_projection
		vulkan.cmd_push_constants(cmd, draw.pipeline.layout, vulkan.shader_stage_vertex_bit, 0,
			u32(sizeof(Mat4)), unsafe { voidptr(&vp[0][0]) })
		vulkan.cmd_draw_indexed(cmd, draw.index_count, draw.instance_count, 0, 0, draw.first_instance)
		index_count += int(draw.index_count) * int(draw.instance_count)
	}
	return index_count
}

// PBR pipelines use PbrVertex (position, colour, UV, normal, UV1) and up to five descriptor sets
// (material, scene, shadow, environment, GI). Devices limited to four bound descriptor sets omit
// the GI set and use the no-GI fragment shader variants. The per-draw path pushes view-projection
// plus model (128 bytes); the instanced path pushes only view-projection (64 bytes) and reads each
// model from the instance buffer.
fn create_pbr_pipeline(device &GpuDevice, target PipelineTarget,
	material_layout vulkan.DescriptorSetLayout, scene_layout vulkan.DescriptorSetLayout,
	shadow_layout vulkan.DescriptorSetLayout, environment_layout vulkan.DescriptorSetLayout,
	gi_layout vulkan.DescriptorSetLayout, masked bool, blend bool, cull_none bool,
	vertex vulkan.ShaderModule,
	fragment vulkan.ShaderModule, fragment_entry string, instanced bool, color_write bool) !Pipeline {
	return create_pbr_pipeline_impl(device, target, material_layout, scene_layout, shadow_layout,
		environment_layout, gi_layout, masked, blend, cull_none, false, vertex, fragment,
		fragment_entry, instanced, color_write)
}

// create_pbr_pipeline_impl also selects front-face culling for mobile outline-glow shells.
fn create_pbr_pipeline_impl(device &GpuDevice, target PipelineTarget,
	material_layout vulkan.DescriptorSetLayout, scene_layout vulkan.DescriptorSetLayout,
	shadow_layout vulkan.DescriptorSetLayout, environment_layout vulkan.DescriptorSetLayout,
	gi_layout vulkan.DescriptorSetLayout, masked bool, blend bool, cull_none bool,
	cull_front bool, vertex vulkan.ShaderModule,
	fragment vulkan.ShaderModule, fragment_entry string, instanced bool, color_write bool) !Pipeline {
	stages := [
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_vertex_bit
			module_: vertex
			p_name:  vulkan.cstr('main')
		},
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_fragment_bit
			module_: fragment
			p_name:  vulkan.cstr(fragment_entry)
		},
	]
	mut bindings := []vulkan.VertexInputBindingDescription{cap: 2}
	bindings << vulkan.VertexInputBindingDescription{
		binding:    0
		stride:     u32(sizeof(PbrVertex))
		input_rate: .vertex
	}
	if instanced {
		bindings << vulkan.VertexInputBindingDescription{
			binding:    1
			stride:     u32(sizeof(Instance))
			input_rate: .instance
		}
	}
	mut attributes := []vulkan.VertexInputAttributeDescription{cap: 10}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 0
		binding:  0
		format:   .r32_g32_b32_sfloat
		offset:   0
	}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 1
		binding:  0
		format:   .r32_g32_b32_a32_sfloat
		offset:   12
	}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 2
		binding:  0
		format:   .r32_g32_sfloat
		offset:   28
	}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 3
		binding:  0
		format:   .r32_g32_b32_sfloat
		offset:   36
	}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 4
		binding:  0
		format:   .r32_g32_sfloat
		offset:   48
	}
	if instanced {
		for slot in 0 .. 4 {
			attributes << vulkan.VertexInputAttributeDescription{
				location: u32(5 + slot)
				binding:  1
				format:   .r32_g32_b32_a32_sfloat
				offset:   u32(slot * 16)
			}
		}
		attributes << vulkan.VertexInputAttributeDescription{
			location: 9
			binding:  1
			format:   .r32_g32_b32_a32_sfloat
			offset:   64
		}
	}
	vertex_input := vulkan.PipelineVertexInputStateCreateInfo{
		s_type:                             .pipeline_vertex_input_state_create_info
		vertex_binding_description_count:   u32(bindings.len)
		p_vertex_binding_descriptions:      unsafe { &bindings[0] }
		vertex_attribute_description_count: u32(attributes.len)
		p_vertex_attribute_descriptions:    unsafe { &attributes[0] }
	}
	input_assembly := vulkan.PipelineInputAssemblyStateCreateInfo{
		s_type:   .pipeline_input_assembly_state_create_info
		topology: .triangle_list
	}
	viewport_state := vulkan.PipelineViewportStateCreateInfo{
		s_type:         .pipeline_viewport_state_create_info
		viewport_count: 1
		scissor_count:  1
	}
	raster := vulkan.PipelineRasterizationStateCreateInfo{
		s_type:       .pipeline_rasterization_state_create_info
		polygon_mode: .fill
		cull_mode:    if cull_front {
			vulkan.cull_mode_front_bit
		} else if masked || blend || cull_none {
			vulkan.cull_mode_none
		} else {
			vulkan.cull_mode_back_bit
		}
		front_face:   .counter_clockwise
		line_width:   1.0
	}
	multisample := vulkan.PipelineMultisampleStateCreateInfo{
		s_type:                .pipeline_multisample_state_create_info
		rasterization_samples: target.samples
	}
	has_depth := target.depth_format != .undefined
	depth_state := vulkan.PipelineDepthStencilStateCreateInfo{
		s_type:              .pipeline_depth_stencil_state_create_info
		depth_test_enable:   if has_depth { vulkan.vk_true } else { 0 }
		depth_write_enable:  if has_depth && !blend { vulkan.vk_true } else { 0 }
		depth_compare_op:    if has_depth { vulkan.CompareOp.less } else { vulkan.CompareOp.always }
		stencil_test_enable: 0
	}
	blend_attachment := vulkan.PipelineColorBlendAttachmentState{
		blend_enable:           if blend { vulkan.vk_true } else { 0 }
		src_color_blend_factor: .src_alpha
		dst_color_blend_factor: .one_minus_src_alpha
		color_blend_op:         .add
		src_alpha_blend_factor: .one
		dst_alpha_blend_factor: .one_minus_src_alpha
		alpha_blend_op:         .add
		color_write_mask:       if color_write {
			vulkan.color_component_r_bit | vulkan.color_component_g_bit |
				vulkan.color_component_b_bit | vulkan.color_component_a_bit
		} else {
			vulkan.ColorComponentFlags(0)
		}
	}
	color_blend := vulkan.PipelineColorBlendStateCreateInfo{
		s_type:           .pipeline_color_blend_state_create_info
		attachment_count: 1
		p_attachments:    &blend_attachment
	}
	dynamic_states := [vulkan.DynamicState.viewport, vulkan.DynamicState.scissor]
	dynamic := vulkan.PipelineDynamicStateCreateInfo{
		s_type:              .pipeline_dynamic_state_create_info
		dynamic_state_count: u32(dynamic_states.len)
		p_dynamic_states:    unsafe { &dynamic_states[0] }
	}
	push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_vertex_bit
		offset:      0
		size:        u32(if instanced { sizeof(Mat4) } else { sizeof(PbrPush) })
	}
	set_layouts := [material_layout, scene_layout, shadow_layout, environment_layout, gi_layout]
	set_layout_count := if device.pbr_supports_gi() { u32(set_layouts.len) } else { u32(4) }
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          set_layout_count
		p_set_layouts:             unsafe { &set_layouts[0] }
		push_constant_range_count: 1
		p_push_constant_ranges:    &push_range
	}
	render_pass := target.render_pass(device)!
	mut rendering := target.rendering_info()
	ci := vulkan.GraphicsPipelineCreateInfo{
		s_type:                 .graphics_pipeline_create_info
		p_next:                 if render_pass == vulkan.RenderPass(0) {
			unsafe { voidptr(&rendering) }
		} else {
			unsafe { nil }
		}
		stage_count:            u32(stages.len)
		p_stages:               unsafe { &stages[0] }
		p_vertex_input_state:   &vertex_input
		p_input_assembly_state: &input_assembly
		p_viewport_state:       &viewport_state
		p_rasterization_state:  &raster
		p_multisample_state:    &multisample
		p_depth_stencil_state:  &depth_state
		p_color_blend_state:    &color_blend
		p_dynamic_state:        &dynamic
		render_pass:            render_pass
		subpass:                0
	}
	result := device.create_graphics_pipeline(layout_ci, ci, 'pbr')!
	return result
}

// create_pbr_depth_pipeline builds the depth-only variant used by the current-frame AO prepass. It
// has no colour attachment and no descriptor sets: the PBR vertex shaders read only vertex/instance
// data and push constants, so the prepass can write depth without binding materials or lights.
fn create_pbr_depth_pipeline(device &GpuDevice, target PipelineTarget,
	vertex vulkan.ShaderModule, fragment vulkan.ShaderModule, instanced bool,
	cull_none bool) !Pipeline {
	if target.color_format != .undefined || target.depth_format == .undefined {
		return error('pbr depth pipeline needs a depth-only target')
	}
	stages := [
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_vertex_bit
			module_: vertex
			p_name:  vulkan.cstr('main')
		},
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_fragment_bit
			module_: fragment
			p_name:  vulkan.cstr('main')
		},
	]
	mut bindings := [vulkan.VertexInputBindingDescription{
		binding:    0
		stride:     u32(sizeof(PbrVertex))
		input_rate: .vertex
	}]
	if instanced {
		bindings << vulkan.VertexInputBindingDescription{
			binding:    1
			stride:     u32(sizeof(Instance))
			input_rate: .instance
		}
	}
	mut attributes := []vulkan.VertexInputAttributeDescription{cap: 10}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 0
		binding:  0
		format:   .r32_g32_b32_sfloat
		offset:   0
	}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 1
		binding:  0
		format:   .r32_g32_b32_a32_sfloat
		offset:   12
	}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 2
		binding:  0
		format:   .r32_g32_sfloat
		offset:   28
	}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 3
		binding:  0
		format:   .r32_g32_b32_sfloat
		offset:   36
	}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 4
		binding:  0
		format:   .r32_g32_sfloat
		offset:   48
	}
	if instanced {
		for slot in 0 .. 4 {
			attributes << vulkan.VertexInputAttributeDescription{
				location: u32(5 + slot)
				binding:  1
				format:   .r32_g32_b32_a32_sfloat
				offset:   u32(slot * 16)
			}
		}
		attributes << vulkan.VertexInputAttributeDescription{
			location: 9
			binding:  1
			format:   .r32_g32_b32_a32_sfloat
			offset:   64
		}
	}
	vertex_input := vulkan.PipelineVertexInputStateCreateInfo{
		s_type:                             .pipeline_vertex_input_state_create_info
		vertex_binding_description_count:   u32(bindings.len)
		p_vertex_binding_descriptions:      unsafe { &bindings[0] }
		vertex_attribute_description_count: u32(attributes.len)
		p_vertex_attribute_descriptions:    unsafe { &attributes[0] }
	}
	input_assembly := vulkan.PipelineInputAssemblyStateCreateInfo{
		s_type:   .pipeline_input_assembly_state_create_info
		topology: .triangle_list
	}
	viewport_state := vulkan.PipelineViewportStateCreateInfo{
		s_type:         .pipeline_viewport_state_create_info
		viewport_count: 1
		scissor_count:  1
	}
	raster := vulkan.PipelineRasterizationStateCreateInfo{
		s_type:       .pipeline_rasterization_state_create_info
		polygon_mode: .fill
		cull_mode:    if cull_none { vulkan.cull_mode_none } else { vulkan.cull_mode_back_bit }
		front_face:   .counter_clockwise
		line_width:   1.0
	}
	multisample := vulkan.PipelineMultisampleStateCreateInfo{
		s_type:                .pipeline_multisample_state_create_info
		rasterization_samples: target.samples
	}
	depth_state := vulkan.PipelineDepthStencilStateCreateInfo{
		s_type:              .pipeline_depth_stencil_state_create_info
		depth_test_enable:   vulkan.vk_true
		depth_write_enable:  vulkan.vk_true
		depth_compare_op:    .less
		stencil_test_enable: 0
	}
	color_blend := vulkan.PipelineColorBlendStateCreateInfo{
		s_type:           .pipeline_color_blend_state_create_info
		attachment_count: 0
	}
	dynamic_states := [vulkan.DynamicState.viewport, vulkan.DynamicState.scissor]
	dynamic := vulkan.PipelineDynamicStateCreateInfo{
		s_type:              .pipeline_dynamic_state_create_info
		dynamic_state_count: u32(dynamic_states.len)
		p_dynamic_states:    unsafe { &dynamic_states[0] }
	}
	push_range := vulkan.PushConstantRange{
		stage_flags: vulkan.shader_stage_vertex_bit
		offset:      0
		size:        u32(if instanced { sizeof(Mat4) } else { sizeof(PbrPush) })
	}
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          0
		push_constant_range_count: 1
		p_push_constant_ranges:    &push_range
	}
	render_pass := target.render_pass(device)!
	mut rendering := target.rendering_info()
	ci := vulkan.GraphicsPipelineCreateInfo{
		s_type:                 .graphics_pipeline_create_info
		p_next:                 if render_pass == vulkan.RenderPass(0) {
			unsafe { voidptr(&rendering) }
		} else {
			unsafe { nil }
		}
		stage_count:            u32(stages.len)
		p_stages:               unsafe { &stages[0] }
		p_vertex_input_state:   &vertex_input
		p_input_assembly_state: &input_assembly
		p_viewport_state:       &viewport_state
		p_rasterization_state:  &raster
		p_multisample_state:    &multisample
		p_depth_stencil_state:  &depth_state
		p_color_blend_state:    &color_blend
		p_dynamic_state:        &dynamic
		render_pass:            render_pass
		subpass:                0
	}
	return device.create_graphics_pipeline(layout_ci, ci, 'pbr depth')!
}

// record_pbr_depth_prepass writes the current frame's PBR depth before the AO pass. Opaque and
// instanced draws run in a depth-only scope; masked draws then run with their own fragment shader
// and colour writes disabled so alpha-tested and custom-discard materials keep their shape. Blended
// draws do not write depth and stay out of the prepass. Non-PBR world draws in a PBR window are not
// in this prepass, so AO around legacy geometry is absent. The prepass repeats the scene's PBR draws
// for depth and is not added to frame_stats; the scene pass counts the visible draws. The depth image
// is left shader-read for AO.
fn (mut r Renderer) record_pbr_depth_prepass(frame FrameSlot, view &View) ! {
	if !r.options.hdr || !r.options.pbr {
		return
	}
	cmd := r.frames[r.frame_index].recorder.cmd
	depth_image := r.window_scene.depth_images[r.frame_index]
	depth_view := r.window_scene.depth_views[r.frame_index]
	r.frames[r.frame_index].recorder.depth_to_attachment(depth_image)
	classic_depth_pass := !r.device.dynamic_rendering && r.device.classic != unsafe { nil }
	if classic_depth_pass {
		mut classic := unsafe { r.device.classic }
		classic.begin_classic_depth_pass(cmd, depth_view, r.swapchain.depth_format,
			r.window_scene.samples, r.swapchain.extent, 1.0)!
	} else {
		cmd_begin_depth_rendering(cmd, depth_view, r.swapchain.extent, 1.0)
	}
	viewport := vulkan.Viewport{
		width:     f32(r.swapchain.extent.width)
		height:    f32(r.swapchain.extent.height)
		min_depth: 0.0
		max_depth: 1.0
	}
	scissor := vulkan.Rect2D{
		extent: r.swapchain.extent
	}
	vulkan.cmd_set_viewport(cmd, 0, 1, &viewport)
	vulkan.cmd_set_scissor(cmd, 0, 1, &scissor)
	set := r.pbr_pipeline_sets[u64(r.world_pass)] or {
		if classic_depth_pass {
			vulkan.cmd_end_render_pass(cmd)
		} else {
			cmd_end_dynamic_rendering(cmd)
		}
		r.frames[r.frame_index].recorder.depth_to_sampled(depth_image, .depth_stencil_attachment_optimal)
		return
	}
	if set.depth.handle != vulkan.Pipeline(0) {
		mut bound_pipeline := vulkan.Pipeline(0)
		mut bound_vertex := vulkan.Buffer(0)
		mut bound_index := vulkan.Buffer(0)
		for draw in r.pbr_draws {
			pipeline := if draw.double_sided { set.depth_double } else { set.depth }
			if pipeline.handle == vulkan.Pipeline(0) {
				continue
			}
			if pipeline.handle != bound_pipeline {
				vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
				bound_pipeline = pipeline.handle
			}
			if draw.vertex_buffer != bound_vertex {
				mut vertex := draw.vertex_buffer
				offset := u64(0)
				vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex, &offset)
				bound_vertex = draw.vertex_buffer
			}
			if draw.index_buffer != bound_index {
				vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
				bound_index = draw.index_buffer
			}
			push := PbrPush{
				view_projection: draw.view_projection
				model:           draw.model
			}
			vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_vertex_bit, 0,
				u32(sizeof(PbrPush)), unsafe { voidptr(&push) })
			vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, 0, 0, 0)
		}
		if r.pbr_instanced_draws.len > 0 {
			mut instances := frame.instance_buffer.handle
			instance_offset := frame.instance_byte_offset()
			vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instances, &instance_offset)
			bound_pipeline = vulkan.Pipeline(0)
			bound_vertex = vulkan.Buffer(0)
			bound_index = vulkan.Buffer(0)
			for draw in r.pbr_instanced_draws {
				pipeline := if draw.double_sided {
					set.depth_instanced_double
				} else {
					set.depth_instanced
				}
				if pipeline.handle == vulkan.Pipeline(0) {
					continue
				}
				if pipeline.handle != bound_pipeline {
					vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
					bound_pipeline = pipeline.handle
				}
				if draw.vertex_buffer != bound_vertex {
					mut vertex := draw.vertex_buffer
					offset := u64(0)
					vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex, &offset)
					bound_vertex = draw.vertex_buffer
				}
				if draw.index_buffer != bound_index {
					vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
					bound_index = draw.index_buffer
				}
				vp := draw.view_projection
				vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_vertex_bit,
					0, u32(sizeof(Mat4)), unsafe { voidptr(&vp[0][0]) })
				vulkan.cmd_draw_indexed(cmd, draw.index_count, draw.instance_count, 0, 0, draw.first_instance)
			}
		}
	}
	if classic_depth_pass {
		vulkan.cmd_end_render_pass(cmd)
	} else {
		cmd_end_dynamic_rendering(cmd)
	}
	if r.pbr_masked_draws.len > 0 {
		r.record_pbr_masked_depth_prepass(frame, view)!
	}
	r.frames[r.frame_index].recorder.depth_to_sampled(depth_image, .depth_stencil_attachment_optimal)
}

// record_pbr_masked_depth_prepass draws alpha-tested and custom-discard PBR materials into the
// prepass depth. It uses the material's own fragment shader with colour writes disabled, so the
// alpha test matches the scene pass. The colour attachment is the scene image, which the scene pass
// clears again; the depth attachment is loaded so the opaque prepass depth stays.
fn (mut r Renderer) record_pbr_masked_depth_prepass(frame FrameSlot, view &View) ! {
	cmd := r.frames[r.frame_index].recorder.cmd
	scene_i := r.frame_index
	color_image := r.window_scene.images[scene_i]
	// The masked fragment shader samples the scene set, which includes the AO image. Make that
	// image shader-readable before the AO pass rewrites it; the transition discards old contents.
	r.frames[scene_i].recorder.color_to_sampled(r.ssao_window.ao_images[scene_i])
	transition_for_color_attachment(cmd, color_image, false)
	r.frames[scene_i].recorder.begin_pass(DynamicAttachments{
		color_view:    r.window_scene.views[scene_i]
		color_layout:  .color_attachment_optimal
		depth_view:    r.window_scene.depth_views[scene_i]
		depth_layout:  .depth_stencil_attachment_optimal
		color_format:  vulkan.Format.r16_g16_b16_a16_sfloat
		depth_format:  r.swapchain.depth_format
		color_samples: r.window_scene.samples
		depth_samples: r.window_scene.samples
		area:          vulkan.Rect2D{
			offset: vulkan.Offset2D{}
			extent: r.swapchain.extent
		}
		clear_color:   [f32(0.0), 0.0, 0.0, 1.0]!
		clear_depth:   1.0
		load_depth:    true
		has_depth:     true
	})!
	shadow_set := r.view_shadow_descriptor(view)
	environment_set := r.view_environment_descriptor(view)
	gi_set := r.view_gi_descriptor(view)
	scene_set := frame.scene_descriptor()
	mut bound_pipeline := vulkan.Pipeline(0)
	mut bound_vertex := vulkan.Buffer(0)
	mut bound_index := vulkan.Buffer(0)
	for draw in r.pbr_masked_draws {
		pipeline := r.pbr_masked_depth_pipeline(draw.pipeline)
		if pipeline.handle == vulkan.Pipeline(0) {
			continue
		}
		if pipeline.handle != bound_pipeline {
			vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
			sets := [scene_set, shadow_set, environment_set, gi_set]
			set_count := u32(if r.device.pbr_supports_gi() { 4 } else { 3 })
			vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 1, set_count,
				unsafe { &sets[0] }, 0, unsafe { nil })
			bound_pipeline = pipeline.handle
		}
		if draw.vertex_buffer != bound_vertex {
			mut vertex := draw.vertex_buffer
			offset := u64(0)
			vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex, &offset)
			bound_vertex = draw.vertex_buffer
		}
		if draw.index_buffer != bound_index {
			vulkan.cmd_bind_index_buffer(cmd, draw.index_buffer, 0, .uint32)
			bound_index = draw.index_buffer
		}
		vulkan.cmd_bind_descriptor_sets(cmd, .graphics, pipeline.layout, 0, 1, &draw.descriptor,
			0, unsafe { nil })
		push := PbrPush{
			view_projection: draw.view_projection
			model:           draw.model
		}
		vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_vertex_bit, 0,
			u32(sizeof(PbrPush)), unsafe { voidptr(&push) })
		vulkan.cmd_draw_indexed(cmd, draw.index_count, 1, 0, 0, 0)
	}
	r.frames[scene_i].recorder.end_pass()
}

// pbr_masked_depth_pipeline finds the colour-masked depth variant that belongs to a masked draw's
// visible pipeline. Custom shaders keep their own entry, so the lookup is by pipeline handle.
fn (r &Renderer) pbr_masked_depth_pipeline(pipeline Pipeline) Pipeline {
	set := r.pbr_pipeline_sets[u64(r.world_pass)] or { return Pipeline{} }
	for _, entry in set.pipelines {
		if entry.masked.handle == pipeline.handle {
			return entry.masked_depth
		}
	}
	return Pipeline{}
}

// create_pbr_material_layout builds set 0: one material uniform buffer and eight texture slots
// (five core maps plus three clearcoat maps). All PBR shaders share this ABI, including custom
// fragment shaders.
fn create_pbr_material_layout(device &GpuDevice) !vulkan.DescriptorSetLayout {
	mut bindings := []vulkan.DescriptorSetLayoutBinding{cap: 9}
	bindings << vulkan.DescriptorSetLayoutBinding{
		binding:          0
		descriptor_type:  .uniform_buffer
		descriptor_count: 1
		stage_flags:      vulkan.shader_stage_fragment_bit
	}
	for slot in 1 .. 9 {
		bindings << vulkan.DescriptorSetLayoutBinding{
			binding:          u32(slot)
			descriptor_type:  .combined_image_sampler
			descriptor_count: 1
			stage_flags:      vulkan.shader_stage_fragment_bit
		}
	}
	ci := vulkan.DescriptorSetLayoutCreateInfo{
		s_type:        .descriptor_set_layout_create_info
		binding_count: u32(bindings.len)
		p_bindings:    unsafe { &bindings[0] }
	}
	return device.create_descriptor_set_layout(ci, 'pbr material')
}

// create_pbr_material_descriptor allocates a material's one-set descriptor pool and writes its
// descriptor set. It binds the uniform buffer and the eight texture slots that the standard shader
// samples.
fn create_pbr_material_descriptor(device &GpuDevice, layout vulkan.DescriptorSetLayout,
	buffer vulkan.Buffer, views []vulkan.ImageView, samplers []vulkan.Sampler) !OwnedDescriptorSet {
	sizes := [
		vulkan.DescriptorPoolSize{
			type_:            .combined_image_sampler
			descriptor_count: 8
		},
		vulkan.DescriptorPoolSize{
			type_:            .uniform_buffer
			descriptor_count: 1
		},
	]
	owned := device.create_owned_descriptor_set(sizes, layout, 'material')!
	descriptor := owned.set
	buffer_info := vulkan.DescriptorBufferInfo{
		buffer: buffer
		range:  u64(sizeof(MaterialUniforms))
	}
	mut image_infos := []vulkan.DescriptorImageInfo{cap: 8}
	for i in 0 .. 8 {
		image_infos << vulkan.DescriptorImageInfo{
			sampler:      samplers[i]
			image_view:   views[i]
			image_layout: .shader_read_only_optimal
		}
	}
	mut writes := []vulkan.WriteDescriptorSet{cap: 9}
	writes << vulkan.WriteDescriptorSet{
		s_type:           .write_descriptor_set
		dst_set:          descriptor
		dst_binding:      0
		descriptor_count: 1
		descriptor_type:  .uniform_buffer
		p_buffer_info:    &buffer_info
	}
	for i in 0 .. 8 {
		writes << vulkan.WriteDescriptorSet{
			s_type:           .write_descriptor_set
			dst_set:          descriptor
			dst_binding:      u32(i + 1)
			descriptor_count: 1
			descriptor_type:  .combined_image_sampler
			p_image_info:     unsafe { &image_infos[i] }
		}
	}
	vulkan.update_descriptor_sets(device.handle, u32(writes.len), unsafe { &writes[0] }, 0, unsafe {
		nil
	})
	return owned
}
