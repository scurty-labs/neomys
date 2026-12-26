module neomys

import neomys.vulkan

struct Pipeline {
mut:
	handle vulkan.Pipeline
	layout vulkan.PipelineLayout
}

// PipelineTarget is the attachment contract for a graphics pipeline. pass is a PassIdentity used
// only for target/window compatibility checks. On devices with dynamic rendering the pipeline is
// created with VK_NULL_HANDLE and VkPipelineRenderingCreateInfo; on Vulkan 1.1 devices it is created
// for the classic render pass that matches the same attachment formats, sample count and layouts.
struct PipelineTarget {
	pass           PassIdentity
	color_format   vulkan.Format
	resolve_format vulkan.Format
	depth_format   vulkan.Format
	samples        u32
	depth_layout   vulkan.ImageLayout
}

// pipeline_target groups the pass identity and attachment formats needed to build a graphics pipeline.
// It keeps pipeline creation consistent across the renderer.
fn pipeline_target(pass PassIdentity, color_format vulkan.Format, depth_format vulkan.Format,
	samples u32) PipelineTarget {
	resolve_format := if samples > 1 && color_format != .undefined {
		color_format
	} else {
		vulkan.Format.undefined
	}
	depth_layout := if depth_format == .undefined {
		vulkan.ImageLayout.undefined
	} else {
		vulkan.ImageLayout.depth_stencil_attachment_optimal
	}
	return PipelineTarget{
		pass:           pass
		color_format:   color_format
		resolve_format: resolve_format
		depth_format:   depth_format
		samples:        samples
		depth_layout:   depth_layout
	}
}

// classic_render_pass_key maps a pipeline target to the render pass signature the pipeline must be
// compatible with. Load/store ops and initial/final layouts do not affect render-pass compatibility,
// so the default clear/load flags are enough for pipeline creation.
fn (target PipelineTarget) classic_render_pass_key() ClassicRenderPassKey {
	samples := if target.samples == 0 { vulkan.sample_count_1_bit } else { target.samples }
	has_color := target.color_format != .undefined
	has_depth := target.depth_format != .undefined
	depth_layout := if target.depth_layout != .undefined {
		target.depth_layout
	} else if has_depth {
		vulkan.ImageLayout.depth_stencil_attachment_optimal
	} else {
		vulkan.ImageLayout.undefined
	}
	return ClassicRenderPassKey{
		color_format:   target.color_format
		resolve_format: target.resolve_format
		depth_format:   target.depth_format
		samples:        samples
		color_layout:   if has_color {
			vulkan.ImageLayout.color_attachment_optimal
		} else {
			vulkan.ImageLayout.undefined
		}
		depth_layout:   depth_layout
		load_color:     false
		load_depth:     false
	}
}

// render_pass returns the classic render pass a pipeline is created against, or zero when the
// device uses dynamic rendering.
fn (target PipelineTarget) render_pass(device &GpuDevice) !vulkan.RenderPass {
	if device.dynamic_rendering || device.classic == unsafe { nil } {
		return vulkan.RenderPass(0)
	}
	mut classic := unsafe { device.classic }
	key := target.classic_render_pass_key()
	return classic.render_pass_for(key)!
}

// masked_depth_target is the attachment contract of the PBR masked depth prepass: it draws into the
// multisampled scene colour with writes disabled, keeps depth, writes no resolve image and uses the
// depth-only attachment layout.
fn (target PipelineTarget) masked_depth_target() PipelineTarget {
	return PipelineTarget{
		pass:           target.pass
		color_format:   target.color_format
		resolve_format: .undefined
		depth_format:   target.depth_format
		samples:        target.samples
		depth_layout:   .depth_stencil_attachment_optimal
	}
}

// rendering_info builds the VkPipelineRenderingCreateInfo for this target, including colour/depth
// formats and sample count.
fn (target PipelineTarget) rendering_info() vulkan.PipelineRenderingCreateInfo {
	return vulkan.PipelineRenderingCreateInfo{
		s_type:                     .pipeline_rendering_create_info
		color_attachment_count:     if target.color_format == .undefined { 0 } else { 1 }
		p_color_attachment_formats: if target.color_format == .undefined {
			unsafe { nil }
		} else {
			&target.color_format
		}
		depth_attachment_format:    target.depth_format
		stencil_attachment_format:  .undefined
	}
}

// PipelineKind names a pipeline family. The blend mode is part of the cache key, not the kind, so
// the 2D batch, transparent 3D and sprites build one pipeline per mode from the same family.
pub enum PipelineKind {
	two_d
	three_d
	transparent
	instanced
	lit
	lit_instanced
	// Alpha-tested variants: same shader, but no back-face culling for leaf cards and flowers.
	lit_masked
	lit_instanced_masked
	sprites
	// SDF glows: additive, no culling, no vertex buffer. `glow` draws world-space billboards in the
	// scene pass, `glow_2d` draws pixel-space ones in the overlay (or scene) pass.
	glow
	glow_2d
	// SDF text: the 2D batch vertex layout and texture binding, with a fragment shader that turns a
	// signed-distance field into sharp antialiased coverage at runtime scale.
	sdf_text
}

// PipelineAttribute is one reflected vertex attribute: its shader location, vertex binding, format
// name and byte offset.
pub struct PipelineAttribute {
pub:
	location u32
	binding  u32
	format   string
	offset   u32
}

// PipelineReflection is the binding contract a built-in pipeline was created with. It is useful for
// tooling and for checking shader/layout drift without exposing Vulkan handles.
pub struct PipelineReflection {
pub:
	kind                PipelineKind
	vertex_bindings     int
	vertex_attributes   []PipelineAttribute
	descriptor_sets     int
	push_constant_bytes u32
}

// attribute is a small helper that builds one reflected vertex attribute description.
fn attribute(location u32, binding u32, format string, offset u32) PipelineAttribute {
	return PipelineAttribute{
		location: location
		binding:  binding
		format:   format
		offset:   offset
	}
}

// pipeline_reflection returns the vertex layout and descriptor contract for a built-in pipeline kind.
// Tooling and tests use it to detect shader/layout drift.
fn pipeline_reflection(kind PipelineKind) PipelineReflection {
	if kind == .glow || kind == .glow_2d {
		// A glow reads its instance data from binding 0 (the shared sprite-instance buffer, one
		// instance rate) and generates the quad from gl_VertexIndex, so there is no vertex binding.
		mut attributes := []PipelineAttribute{cap: 6}
		for row in 0 .. 4 {
			attributes << attribute(u32(row), 0, 'vec4', u32(row * 16))
		}
		attributes << attribute(4, 0, 'vec4', 64)
		attributes << attribute(5, 0, 'vec4', 80)
		return PipelineReflection{
			kind:                kind
			vertex_bindings:     1
			vertex_attributes:   attributes
			descriptor_sets:     1
			push_constant_bytes: u32(sizeof(Mat4))
		}
	}
	mut attributes := [
		attribute(0, 0, 'vec3', 0),
		attribute(1, 0, 'vec4', 12),
		attribute(2, 0, 'vec2', 28),
	]
	if kind == .lit || kind == .lit_instanced || kind == .lit_masked
		|| kind == .lit_instanced_masked {
		attributes << attribute(3, 0, 'vec3', 36)
	}
	sprite_kind := kind == .sprites
	mut bindings := 1
	if kind == .instanced || sprite_kind || kind == .lit_instanced
		|| kind == .lit_instanced_masked {
		bindings = 2
		base := if kind == .lit_instanced || kind == .lit_instanced_masked {
			u32(4)
		} else {
			u32(3)
		}
		for row in 0 .. 4 {
			attributes << attribute(base + u32(row), 1, 'vec4', u32(row * 16))
		}
		attributes << attribute(base + 4, 1, 'vec4', 64)
		if sprite_kind {
			attributes << attribute(8, 1, 'vec4', 80)
		}
	}
	push_bytes := if kind == .lit {
		u32(sizeof(Mat4) * 2)
	} else {
		u32(sizeof(Mat4))
	}
	descriptor_sets := if kind == .lit || kind == .lit_instanced || kind == .lit_masked
		|| kind == .lit_instanced_masked {
		3
	} else {
		1
	}
	return PipelineReflection{
		kind:                kind
		vertex_bindings:     bindings
		vertex_attributes:   attributes
		descriptor_sets:     descriptor_sets
		push_constant_bytes: push_bytes
	}
}

// One entry per kind and blend for a target format/sample contract. Renderers and targets cache them
// here, so creation and destruction happen in one place instead of per-field cleanup chains.
struct PipelineCache {
mut:
	entries map[int]Pipeline
	// Custom sprite-material pipelines are built on first use and freed with the target cache.
	sprite_material_entries map[string]Pipeline
	// The attachment contract custom sprite pipelines must match.
	target PipelineTarget
	// Mobile profile selects the cheaper mobile shader variants where they exist.
	mobile bool
}

// blend_modes is the set every blend-capable family precompiles.
const blend_modes = [BlendMode.alpha, BlendMode.additive, BlendMode.multiply, BlendMode.screen]

// pipeline_key combines a kind and a blend into the cache key. The fixed stride keeps a new blend
// mode from aliasing the next kind.
fn pipeline_key(kind PipelineKind, blend BlendMode) int {
	return int(kind) << 8 | int(blend)
}

// fetch returns the cached pipeline for a kind and blend, or builds it on first use. It keeps
// pipeline creation and reflection in one place, and a cache hit avoids a costly compile.
fn (mut c PipelineCache) fetch(device &GpuDevice, target PipelineTarget,
	texture_layout vulkan.DescriptorSetLayout, scene_layout vulkan.DescriptorSetLayout,
	kind PipelineKind, blend BlendMode) !Pipeline {
	if !pipeline_has_blends(kind) && blend != .alpha {
		return error('pipeline kind ${kind} has no blend modes')
	}
	key := pipeline_key(kind, blend)
	if pipeline := c.entries[key] {
		debug_log('cache hit kind=${kind} blend=${blend}')
		return pipeline
	}
	debug_log('creating pipeline kind=${kind} blend=${blend} samples=${target.samples}')
	pipeline := match kind {
		.two_d {
			create_batch_pipeline(device, target, false, false, texture_layout, blend)!
		}
		.three_d {
			create_batch_pipeline(device, target, true, false, texture_layout, .alpha)!
		}
		.transparent {
			create_batch_pipeline(device, target, true, true, texture_layout, blend)!
		}
		.instanced {
			create_instanced_pipeline(device, target, texture_layout)!
		}
		.lit {
			create_lit_pipeline(device, target, false, false, texture_layout, scene_layout,
				texture_layout)!
		}
		.lit_instanced {
			create_lit_pipeline(device, target, true, false, texture_layout, scene_layout,
				texture_layout)!
		}
		.lit_masked {
			create_lit_pipeline(device, target, false, true, texture_layout, scene_layout,
				texture_layout)!
		}
		.lit_instanced_masked {
			create_lit_pipeline(device, target, true, true, texture_layout, scene_layout,
				texture_layout)!
		}
		.sprites {
			create_sprite_pipeline(device, target, texture_layout, blend)!
		}
		.glow {
			create_glow_pipeline(device, target, true, texture_layout, c.mobile)!
		}
		.glow_2d {
			create_glow_pipeline(device, target, false, texture_layout, c.mobile)!
		}
		.sdf_text {
			create_sdf_text_pipeline(device, target, texture_layout)!
		}
	}
	c.entries[key] = pipeline
	debug_log('created pipeline kind=${kind} blend=${blend} handle=${pipeline.handle}')
	return pipeline
}

// get returns the cached pipeline for a kind and blend, or a zero Pipeline when it has not been
// built.
fn (c &PipelineCache) get(kind PipelineKind, blend BlendMode) Pipeline {
	return c.entries[pipeline_key(kind, blend)] or { Pipeline{} }
}

// fetch_sprite_material returns the custom sprite pipeline for one material and blend, building it
// on first use. The cache belongs to a target, so the pipeline matches that target's colour format
// and sample count. A custom fragment uses the sprite vertex ABI: v_color (tint), v_uv, and set 0
// binding 0 for the texture. For multiply and screen, the shader must output premultiplied colour.
fn (mut c PipelineCache) fetch_sprite_material(device &GpuDevice,
	texture_layout vulkan.DescriptorSetLayout, blend BlendMode, material_id u64,
	fragment_words []u32) !Pipeline {
	key := '${material_id}:${int(blend)}'
	if pipeline := c.sprite_material_entries[key] {
		return pipeline
	}
	if fragment_words.len == 0 {
		return error('sprite material has no fragment shader')
	}
	debug_log('creating sprite material=${material_id} blend=${blend} samples=${c.target.samples}')
	pipeline := create_pipeline_with_fragment(device, c.target, false, false, true, true, blend,
		texture_layout, fragment_words, false)!
	c.sprite_material_entries[key] = pipeline
	return pipeline
}

// world_pipeline_kinds is the scene pipeline set. Blend modes are built from these kinds, so a new
// kind is added here once.
fn world_pipeline_kinds() []PipelineKind {
	return [PipelineKind.three_d, .transparent, .instanced, .lit, .lit_instanced, .lit_masked,
		.lit_instanced_masked, .sprites, .glow, .glow_2d]
}

// legacy_world_pipeline_kinds adds the 2D batch and SDF text for the non-PBR window path.
fn legacy_world_pipeline_kinds() []PipelineKind {
	mut kinds := [PipelineKind.two_d, .sdf_text]
	kinds << world_pipeline_kinds()
	return kinds
}

// overlay_pipeline_kinds is the HDR overlay set: 2D batch, SDF text, sprites and 2D glows.
fn overlay_pipeline_kinds() []PipelineKind {
	return [PipelineKind.two_d, .sdf_text, .sprites, .glow_2d]
}

// pipeline_has_blends reports whether a family builds one pipeline per blend mode.
fn pipeline_has_blends(kind PipelineKind) bool {
	return kind == .two_d || kind == .transparent || kind == .sprites
}

// precompile_pipelines builds every pipeline a pass needs. Blend-capable families get all four
// modes; the rest build their single pipeline.
fn precompile_pipelines(mut cache PipelineCache, device &GpuDevice, target PipelineTarget,
	texture_layout vulkan.DescriptorSetLayout, scene_layout vulkan.DescriptorSetLayout,
	kinds []PipelineKind) ! {
	cache.target = target
	for kind in kinds {
		if pipeline_has_blends(kind) {
			for blend in blend_modes {
				cache.fetch(device, target, texture_layout, scene_layout, kind, blend)!
			}
		} else {
			cache.fetch(device, target, texture_layout, scene_layout, kind, .alpha)!
		}
	}
}

// destroy releases every cached pipeline and clears the cache. The renderer calls it before replacing
// a pass or shutting down.
fn (mut c PipelineCache) destroy(device &GpuDevice) {
	debug_log('destroying ${c.entries.len + c.sprite_material_entries.len} cached pipeline(s)')
	for _, pipeline in c.entries {
		pipeline.destroy(device)
	}
	for _, pipeline in c.sprite_material_entries {
		pipeline.destroy(device)
	}
	c.entries.clear()
	c.sprite_material_entries.clear()
}

// The 2D and 3D pipelines share this shader and vertex layout. `scene` builds the 3D pipeline:
// depth-tested, back faces culled and no blending (opaque geometry). Otherwise the 2D overlay
// pipeline: no depth, no culling and alpha blending, so quads layer over the 3D scene.
// `transparent` keeps the 3D path but tests against opaque depth, writes no depth and blends, which is
// how alpha-blended 3D draws layer back to front without hiding each other.
fn create_batch_pipeline(device &GpuDevice, target PipelineTarget, scene bool, transparent bool,
	set_layout vulkan.DescriptorSetLayout, blend BlendMode) !Pipeline {
	return create_pipeline(device, target, scene, transparent, false, false, blend, set_layout)
}

// One mesh drawn many times: geometry stays in binding 0 while binding 1 carries a model matrix and
// tint per instance, so a whole grid is one draw_indexed call.
fn create_instanced_pipeline(device &GpuDevice, target PipelineTarget,
	set_layout vulkan.DescriptorSetLayout) !Pipeline {
	return create_pipeline(device, target, true, false, true, false, .alpha, set_layout)
}

// create_pipeline builds the batch vertex/fragment pipeline for 2D, 3D, transparent, instanced or
// sprite drawing. It selects the shader and fixed-function state from those flags.
fn create_pipeline(device &GpuDevice, target PipelineTarget, scene bool, transparent bool,
	instanced bool, sprite bool, blend BlendMode, set_layout vulkan.DescriptorSetLayout) !Pipeline {
	return create_pipeline_with_fragment(device, target, scene, transparent, instanced, sprite,
		blend, set_layout, []u32{}, false)
}

// create_sdf_text_pipeline builds the 2D batch pipeline with the SDF text fragment shader. It keeps
// the batch vertex layout, descriptor set and push constants, so SDF glyphs share the 2D batch and
// blend with rectangles and other quads in draw order.
fn create_sdf_text_pipeline(device &GpuDevice, target PipelineTarget,
	set_layout vulkan.DescriptorSetLayout) !Pipeline {
	return create_pipeline_with_fragment(device, target, false, false, false, false, .alpha,
		set_layout, []u32{}, true)
}

// create_pipeline_with_fragment is create_pipeline with an optional fragment shader. Only the sprite
// path accepts a custom fragment. The vertex shader and vertex input stay fixed; a custom fragment
// gets the 80-byte projection-plus-params push range.
fn create_pipeline_with_fragment(device &GpuDevice, target PipelineTarget, scene bool,
	transparent bool, instanced bool, sprite bool, blend BlendMode,
	set_layout vulkan.DescriptorSetLayout, fragment_override []u32, sdf_text bool) !Pipeline {
	if fragment_override.len > 0 && !sprite {
		return error('create_pipeline: a fragment override needs the sprite vertex path')
	}
	if sdf_text && (fragment_override.len > 0 || instanced || sprite || scene || transparent) {
		return error('create_pipeline: the SDF text pipeline uses the plain 2D batch path')
	}
	vert_file := if sprite {
		$embed_file('shaders/desktop/sprite.vert.spv')
	} else if instanced {
		$embed_file('shaders/desktop/batch_instanced.vert.spv')
	} else {
		$embed_file('shaders/desktop/batch.vert.spv')
	}
	mut frag_words := []u32{}
	if fragment_override.len > 0 {
		frag_words = fragment_override.clone()
	} else {
		// Multiply and screen blend the source against what is already in the frame. A transparent
		// texel must add and multiply nothing, so those pipelines emit premultiplied colour.
		frag_file := if sdf_text {
			$embed_file('shaders/desktop/batch_sdf.frag.spv')
		} else if blend_is_premultiplied(blend) {
			$embed_file('shaders/desktop/batch_premul.frag.spv')
		} else {
			$embed_file('shaders/desktop/batch.frag.spv')
		}
		frag_words = []u32{len: frag_file.len / 4}
		unsafe {
			vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
		}
	}
	mut vert_words := []u32{len: vert_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
	}
	vert := device.create_shader_module(vert_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, vert, unsafe { nil })
	}
	frag := device.create_shader_module(frag_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, frag, unsafe { nil })
	}

	stages := [
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_vertex_bit
			module_: vert
			p_name:  vulkan.cstr('main')
		},
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_fragment_bit
			module_: frag
			p_name:  vulkan.cstr('main')
		},
	]

	mut bindings := []vulkan.VertexInputBindingDescription{cap: 2}
	bindings << vulkan.VertexInputBindingDescription{
		binding:    0
		stride:     u32(sizeof(Vertex))
		input_rate: .vertex
	}
	mut attributes := []vulkan.VertexInputAttributeDescription{cap: 9}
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
	if instanced {
		bindings << vulkan.VertexInputBindingDescription{
			binding:    1
			stride:     if sprite { u32(sizeof(SpriteInstance)) } else { u32(sizeof(Instance)) }
			input_rate: .instance
		}
		for row in 0 .. 4 {
			attributes << vulkan.VertexInputAttributeDescription{
				location: u32(3 + row)
				binding:  1
				format:   .r32_g32_b32_a32_sfloat
				offset:   u32(row * 16)
			}
		}
		attributes << vulkan.VertexInputAttributeDescription{
			location: 7
			binding:  1
			format:   .r32_g32_b32_a32_sfloat
			offset:   64
		}
		if sprite {
			attributes << vulkan.VertexInputAttributeDescription{
				location: 8
				binding:  1
				format:   .r32_g32_b32_a32_sfloat
				offset:   80
			}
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
	// Meshes are wound counter-clockwise seen from outside. Vulkan's area sign is computed in
	// framebuffer coordinates (-1/2 sum of x_i*y_i+1 - x_i+1*y_i), so a y-flipping projection keeps
	// CCW data front-facing and COUNTER_CLOCKWISE is the matching front face; VK_FRONT_FACE_CLOCKWISE
	// would cull the visible half of a closed mesh. 2D quads keep culling off: their winding is
	// whatever the batch emits and they are always drawn on top.
	cull_mode := if scene { vulkan.cull_mode_back_bit } else { vulkan.cull_mode_none }
	raster := vulkan.PipelineRasterizationStateCreateInfo{
		s_type:       .pipeline_rasterization_state_create_info
		polygon_mode: .fill
		cull_mode:    cull_mode
		front_face:   .counter_clockwise
		line_width:   1.0
	}
	multisample := vulkan.PipelineMultisampleStateCreateInfo{
		s_type:                .pipeline_multisample_state_create_info
		rasterization_samples: target.samples
	}
	has_depth := target.depth_format != .undefined
	write_depth := scene && !transparent && has_depth
	depth_state := vulkan.PipelineDepthStencilStateCreateInfo{
		s_type:              .pipeline_depth_stencil_state_create_info
		depth_test_enable:   if scene && has_depth { vulkan.vk_true } else { 0 }
		depth_write_enable:  if write_depth { vulkan.vk_true } else { 0 }
		depth_compare_op:    if scene && has_depth {
			vulkan.CompareOp.less
		} else {
			vulkan.CompareOp.always
		}
		stencil_test_enable: 0
	}
	// Opaque 3D writes depth, so blending would mix against hidden fragments; alpha belongs to the 2D
	// overlay and the transparent 3D pass, which both blend normally.
	blending := !scene || transparent
	mut attachment := blend_state(blend)
	if !blending {
		attachment.blend_enable = 0
	}
	color_blend := vulkan.PipelineColorBlendStateCreateInfo{
		s_type:           .pipeline_color_blend_state_create_info
		attachment_count: 1
		p_attachments:    &attachment
	}
	dynamic_states := [vulkan.DynamicState.viewport, vulkan.DynamicState.scissor]
	dynamic := vulkan.PipelineDynamicStateCreateInfo{
		s_type:              .pipeline_dynamic_state_create_info
		dynamic_state_count: u32(dynamic_states.len)
		p_dynamic_states:    unsafe { &dynamic_states[0] }
	}

	custom_push := fragment_override.len > 0
	push_range := vulkan.PushConstantRange{
		stage_flags: if custom_push {
			vulkan.shader_stage_vertex_bit | vulkan.shader_stage_fragment_bit
		} else {
			vulkan.shader_stage_vertex_bit
		}
		offset:      0
		size:        if custom_push { u32(sizeof(SpriteMaterialPush)) } else { u32(sizeof(Mat4)) }
	}
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          1
		p_set_layouts:             &set_layout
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
	return device.create_graphics_pipeline(layout_ci, ci, '')!
}

// The SDF glow pipeline: an additive, unculled billboard that needs no vertex or index buffer and no
// texture. Its vertex stage generates the quad from gl_VertexIndex and reads the SpriteInstance
// stream from binding 0, where the four matrix rows carry the billboard (right and up scaled by the
// radius, then the centre), the tint carries color + intensity and the UV rectangle carries the
// style (falloff, softness, core, shape). `scene` keeps depth testing against the opaque scene for
// world-space glows; the 2D variant draws over the frame with no depth at all.
fn create_glow_pipeline(device &GpuDevice, target PipelineTarget, scene bool,
	texture_layout vulkan.DescriptorSetLayout, mobile bool) !Pipeline {
	vert_file := if scene {
		$embed_file('shaders/desktop/glow.vert.spv')
	} else {
		$embed_file('shaders/desktop/glow2d.vert.spv')
	}
	frag_file := if mobile {
		$embed_file('shaders/mobile/glow_mobile.frag.spv')
	} else {
		$embed_file('shaders/desktop/glow.frag.spv')
	}
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	vert := device.create_shader_module(vert_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, vert, unsafe { nil })
	}
	frag := device.create_shader_module(frag_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, frag, unsafe { nil })
	}
	stages := [
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_vertex_bit
			module_: vert
			p_name:  vulkan.cstr('main')
		},
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_fragment_bit
			module_: frag
			p_name:  vulkan.cstr('main')
		},
	]
	bindings := [vulkan.VertexInputBindingDescription{
		binding:    0
		stride:     u32(sizeof(SpriteInstance))
		input_rate: .instance
	}]
	mut attributes := []vulkan.VertexInputAttributeDescription{cap: 6}
	for row in 0 .. 4 {
		attributes << vulkan.VertexInputAttributeDescription{
			location: u32(row)
			binding:  0
			format:   .r32_g32_b32_a32_sfloat
			offset:   u32(row * 16)
		}
	}
	for extra in 0 .. 2 {
		attributes << vulkan.VertexInputAttributeDescription{
			location: u32(4 + extra)
			binding:  0
			format:   .r32_g32_b32_a32_sfloat
			offset:   u32(64 + extra * 16)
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
		cull_mode:    vulkan.cull_mode_none
		front_face:   .counter_clockwise
		line_width:   1.0
	}
	multisample := vulkan.PipelineMultisampleStateCreateInfo{
		s_type:                .pipeline_multisample_state_create_info
		rasterization_samples: target.samples
	}
	depth_state := vulkan.PipelineDepthStencilStateCreateInfo{
		s_type:              .pipeline_depth_stencil_state_create_info
		depth_test_enable:   if scene && target.depth_format != .undefined {
			vulkan.vk_true
		} else {
			0
		}
		depth_write_enable:  0
		depth_compare_op:    .less_or_equal
		stencil_test_enable: 0
	}
	// Additive and RGB-only: a glow adds light to whatever is already in the frame, so overlapping
	// glows accumulate and nothing behind one is replaced. The alpha channel is not written at all,
	// so a halo cannot change the frame's opacity either.
	blend_attachment := vulkan.PipelineColorBlendAttachmentState{
		blend_enable:           vulkan.vk_true
		src_color_blend_factor: .one
		dst_color_blend_factor: .one
		color_blend_op:         .add
		src_alpha_blend_factor: .one
		dst_alpha_blend_factor: .zero
		alpha_blend_op:         .add
		color_write_mask:       vulkan.color_component_r_bit | vulkan.color_component_g_bit |
			vulkan.color_component_b_bit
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
		size:        u32(sizeof(Mat4))
	}
	set_layouts := [texture_layout]
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          1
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
	return device.create_graphics_pipeline(layout_ci, ci, 'glow')!
}

// Instanced 2D sprites reuse the batch fragment shader and the generic pipeline builder with the
// SpriteInstance vertex stream (matrix rows, tint and atlas UV rectangle).
fn create_sprite_pipeline(device &GpuDevice, target PipelineTarget,
	texture_layout vulkan.DescriptorSetLayout, blend BlendMode) !Pipeline {
	return create_pipeline(device, target, false, false, true, true, blend, texture_layout)
}

// Lit pipelines use the LitVertex layout (position, color, uv, normal) and two descriptor sets:
// set 0 is the albedo texture, set 1 the per-frame scene uniform buffer. The non-instanced variant
// pushes view-projection plus model (128 bytes); the instanced one pushes only view-projection.
fn create_lit_pipeline(device &GpuDevice, target PipelineTarget, instanced bool,
	masked bool, texture_layout vulkan.DescriptorSetLayout,
	scene_layout vulkan.DescriptorSetLayout, shadow_layout vulkan.DescriptorSetLayout) !Pipeline {
	vert_file := if instanced {
		$embed_file('shaders/desktop/lit_instanced.vert.spv')
	} else {
		$embed_file('shaders/desktop/lit.vert.spv')
	}
	frag_file := $embed_file('shaders/desktop/lit.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	vert := device.create_shader_module(vert_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, vert, unsafe { nil })
	}
	frag := device.create_shader_module(frag_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, frag, unsafe { nil })
	}
	stages := [
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_vertex_bit
			module_: vert
			p_name:  vulkan.cstr('main')
		},
		vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_fragment_bit
			module_: frag
			p_name:  vulkan.cstr('main')
		},
	]
	mut bindings := []vulkan.VertexInputBindingDescription{cap: 2}
	bindings << vulkan.VertexInputBindingDescription{
		binding:    0
		stride:     u32(sizeof(LitVertex))
		input_rate: .vertex
	}
	mut attributes := []vulkan.VertexInputAttributeDescription{cap: 9}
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
	if instanced {
		bindings << vulkan.VertexInputBindingDescription{
			binding:    1
			stride:     u32(sizeof(Instance))
			input_rate: .instance
		}
		for row in 0 .. 4 {
			attributes << vulkan.VertexInputAttributeDescription{
				location: u32(4 + row)
				binding:  1
				format:   .r32_g32_b32_a32_sfloat
				offset:   u32(row * 16)
			}
		}
		attributes << vulkan.VertexInputAttributeDescription{
			location: 8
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
		// Masked foliage uses cards that can face either way; the shader discards transparent
		// texels, so drawing both sides is correct and culling them would make half the leaves vanish.
		cull_mode:    if masked { vulkan.cull_mode_none } else { vulkan.cull_mode_back_bit }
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
		depth_write_enable:  if has_depth { vulkan.vk_true } else { 0 }
		depth_compare_op:    if has_depth { vulkan.CompareOp.less } else { vulkan.CompareOp.always }
		stencil_test_enable: 0
	}
	blend_attachment := vulkan.PipelineColorBlendAttachmentState{
		color_write_mask: vulkan.color_component_r_bit | vulkan.color_component_g_bit |
			vulkan.color_component_b_bit | vulkan.color_component_a_bit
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
		size:        if instanced { u32(sizeof(Mat4)) } else { u32(sizeof(Mat4) * 2) }
	}
	set_layouts := [texture_layout, scene_layout, shadow_layout]
	layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		set_layout_count:          u32(set_layouts.len)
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
	return device.create_graphics_pipeline(layout_ci, ci, 'lit')!
}

// Depth-only instanced pipeline for opaque shadow casters. The vertex layout consumes LitVertex
// positions plus the instance matrix rows, and `cull_back` selects between the single map's back-face
// culling and the atlas's two-sided pass, where mirrored light views also need the far faces to write
// depth. Like every other pipeline it is built for dynamic rendering, so shadow maps and atlases need
// no render-pass object.
fn create_shadow_pipeline(device &GpuDevice, depth_format vulkan.Format, cull_back bool) !Pipeline {
	return build_shadow_pipeline(device, depth_format, cull_back, false, false,
		vulkan.DescriptorSetLayout(0))
}

// Alpha-tested shadow pipeline for masked casters (leaf cards, grass, flowers). It adds the UV, samples
// the caster's texture in a fragment stage and discards alpha below the per-draw cutoff. Culling is off
// by construction: a leaf card is a single-sided quad, so a culled pass would drop whichever half of
// the canopy faces away from the light.
fn create_masked_shadow_pipeline(device &GpuDevice, depth_format vulkan.Format,
	texture_layout vulkan.DescriptorSetLayout) !Pipeline {
	return build_shadow_pipeline(device, depth_format, false, true, false, texture_layout)
}

// Swaying-foliage shadow pipeline: the masked fragment stage over a vertex stage that replays the lit
// wind path's height-weighted bend, so grass, flowers and plants cast the shadow of their current pose.
// Its vertex input is the plain Vertex the lit wind mesh uses; the bend globals ride in the instance's
// last row exactly as they do on the lit path.
fn create_sway_shadow_pipeline(device &GpuDevice, depth_format vulkan.Format,
	texture_layout vulkan.DescriptorSetLayout) !Pipeline {
	return build_shadow_pipeline(device, depth_format, false, true, true, texture_layout)
}

// build_shadow_pipeline creates a depth-only pipeline for plain, masked or swaying shadow casters. It
// is shared by the single shadow map and the shadow atlas.
fn build_shadow_pipeline(device &GpuDevice, depth_format vulkan.Format, cull_back bool,
	masked bool, sway bool, texture_layout vulkan.DescriptorSetLayout) !Pipeline {
	// Both masked and swaying casters sample a texture and discard below the cutoff.
	textured := masked || sway
	vert_file := if sway {
		$embed_file('shaders/desktop/shadow_sway.vert.spv')
	} else if masked {
		$embed_file('shaders/desktop/shadow_masked.vert.spv')
	} else {
		$embed_file('shaders/desktop/shadow.vert.spv')
	}
	mut vert_words := []u32{len: vert_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
	}
	vert := device.create_shader_module(vert_words)!
	defer {
		vulkan.destroy_shader_module(device.handle, vert, unsafe { nil })
	}
	// The fragment module has to outlive pipeline creation, so it is owned by this function rather
	// than the branch that builds it.
	mut frag := vulkan.ShaderModule(0)
	defer {
		if frag != vulkan.ShaderModule(0) {
			vulkan.destroy_shader_module(device.handle, frag, unsafe { nil })
		}
	}
	mut stages := []vulkan.PipelineShaderStageCreateInfo{cap: 2}
	stages << vulkan.PipelineShaderStageCreateInfo{
		s_type:  .pipeline_shader_stage_create_info
		stage:   vulkan.shader_stage_vertex_bit
		module_: vert
		p_name:  vulkan.cstr('main')
	}
	if textured {
		frag_file := $embed_file('shaders/desktop/shadow_masked.frag.spv')
		mut frag_words := []u32{len: frag_file.len / 4}
		unsafe {
			vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
		}
		frag = device.create_shader_module(frag_words)!
		stages << vulkan.PipelineShaderStageCreateInfo{
			s_type:  .pipeline_shader_stage_create_info
			stage:   vulkan.shader_stage_fragment_bit
			module_: frag
			p_name:  vulkan.cstr('main')
		}
	}
	bindings := [
		vulkan.VertexInputBindingDescription{
			binding:    0
			// Sway casters are drawn from the mesh the lit wind path draws (plain Vertex); every other
			// caster uses the lit vertex format.
			stride:     u32(if sway { sizeof(Vertex) } else { sizeof(LitVertex) })
			input_rate: .vertex
		},
		vulkan.VertexInputBindingDescription{
			binding:    1
			stride:     u32(sizeof(Instance))
			input_rate: .instance
		},
	]
	mut attributes := []vulkan.VertexInputAttributeDescription{cap: 6}
	attributes << vulkan.VertexInputAttributeDescription{
		location: 0
		binding:  0
		format:   .r32_g32_b32_sfloat
		offset:   0
	}
	if textured {
		attributes << vulkan.VertexInputAttributeDescription{
			location: 2
			binding:  0
			format:   .r32_g32_sfloat
			offset:   28
		}
	}
	for row in 0 .. 4 {
		attributes << vulkan.VertexInputAttributeDescription{
			location: u32(4 + row)
			binding:  1
			format:   .r32_g32_b32_a32_sfloat
			offset:   u32(row * 16)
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
		s_type:                     .pipeline_rasterization_state_create_info
		polygon_mode:               .fill
		// Textured (masked and sway) pipelines are always two-sided; solid ones follow the caller.
		cull_mode:                  if cull_back && !textured {
			vulkan.cull_mode_back_bit
		} else {
			vulkan.cull_mode_none
		}
		front_face:                 .counter_clockwise
		line_width:                 1.0
		depth_bias_enable:          vulkan.vk_true
		depth_bias_constant_factor: 0.0
		depth_bias_slope_factor:    1.0
	}
	multisample := vulkan.PipelineMultisampleStateCreateInfo{
		s_type:                .pipeline_multisample_state_create_info
		rasterization_samples: vulkan.sample_count_1_bit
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
	mut push_range := vulkan.PushConstantRange{
		stage_flags: if textured {
			vulkan.shader_stage_vertex_bit | vulkan.shader_stage_fragment_bit
		} else {
			vulkan.shader_stage_vertex_bit
		}
		offset:      0
		size:        if textured { u32(sizeof(ShadowMaskedPush)) } else { u32(sizeof(Mat4)) }
	}
	texture_layouts := [texture_layout]
	mut layout_ci := vulkan.PipelineLayoutCreateInfo{
		s_type:                    .pipeline_layout_create_info
		push_constant_range_count: 1
		p_push_constant_ranges:    &push_range
	}
	if textured {
		layout_ci.set_layout_count = 1
		layout_ci.p_set_layouts = unsafe { &texture_layouts[0] }
	}
	shadow_target := PipelineTarget{
		color_format: .undefined
		depth_format: depth_format
		samples:      vulkan.sample_count_1_bit
	}
	render_pass := shadow_target.render_pass(device)!
	mut rendering := shadow_target.rendering_info()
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
	return device.create_graphics_pipeline(layout_ci, ci, 'shadow')!
}

// destroy releases the Vulkan pipeline and its layout. It ignores zero handles so an empty or
// already-destroyed pipeline is safe.
fn (p &Pipeline) destroy(device &GpuDevice) {
	if p.handle != vulkan.Pipeline(0) {
		vulkan.destroy_pipeline(device.handle, p.handle, unsafe { nil })
	}
	if p.layout != vulkan.PipelineLayout(0) {
		device.destroy_pipeline_layout(p.layout)
	}
}
