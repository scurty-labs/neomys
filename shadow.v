module neomys

import neomys.vulkan

// A sampleable depth map rendered from the light. render_shadow_map draws a cached lit mesh with
// instancing into it and makes it the active shadow source for subsequent lit draws.
pub struct ShadowMap {
pub:
	size u32
mut:
	image                 vulkan.Image
	memory                vulkan.DeviceMemory
	view                  vulkan.ImageView
	sampler               vulkan.Sampler
	pipeline              Pipeline
	pipeline_masked       Pipeline
	pipeline_sway         Pipeline
	descriptor            vulkan.DescriptorSet
	pool                  vulkan.DescriptorPool
	instances             Buffer
	instance_capacity     int
	pending_cmd           vulkan.CommandBuffer
	fence                 vulkan.Fence
	pending               bool
	light_view_projection Mat4
	resource_id           u64
	resource_generation   u64
	destroyed             bool
}

// Returns the shadow map's resource token for stale-handle checks.
fn (sm &ShadowMap) token() ResourceToken {
	return ResourceToken{
		id:         sm.resource_id
		generation: sm.resource_generation
	}
}

// Reports whether a shadow map is still live in this renderer. Draw paths use it to reject stale maps.
fn (r &Renderer) shadow_map_current(sm &ShadowMap) bool {
	return r.resources.valid(sm.token(), .shadow_map)
}

// view_shadow_descriptor resolves the shadow set a view samples. A map or atlas destroyed after the
// view named it fails the registry check, so the view falls back to the renderer's 1x1 default instead
// of binding a freed descriptor set.
fn (r &Renderer) view_shadow_descriptor(view &View) vulkan.DescriptorSet {
	if view.shadow_source.id == 0 {
		return r.default_shadow.descriptor
	}
	if r.resources.valid(view.shadow_source, view.shadow_kind) {
		return view.shadow_descriptor
	}
	return r.default_shadow.descriptor
}

// Creates the nearest-filtered, clamp-to-edge sampler that reads shadow depth without filtering
// across map edges.
fn create_shadow_sampler(device &GpuDevice) !vulkan.Sampler {
	ci := vulkan.SamplerCreateInfo{
		s_type:         .sampler_create_info
		mag_filter:     .nearest
		min_filter:     .nearest
		mipmap_mode:    .nearest
		address_mode_u: .clamp_to_edge
		address_mode_v: .clamp_to_edge
		address_mode_w: .clamp_to_edge
		max_anisotropy: 1.0
		max_lod:        0.0
		border_color:   .float_opaque_white
	}
	mut sampler := vulkan.Sampler(0)
	if vulkan.create_sampler(device.handle, &ci, unsafe { nil }, &sampler) != .success {
		return error('vkCreateSampler (shadow) failed')
	}
	return sampler
}

// Creates a square single-sample depth map, its pipelines, sampler, descriptor, instance buffer and
// fence. Use the batch or single-mesh render call to fill it.
pub fn (mut r Renderer) create_shadow_map(size u32) !ShadowMap {
	if r.destroyed {
		return error('create_shadow_map called after destroy')
	}
	if size == 0 || size > 8192 {
		return error('shadow map size must be between 1 and 8192')
	}
	mut sm := ShadowMap{
		size: size
	}
	mut ok := false
	defer {
		if !ok {
			sm.destroy(r.device, r.descriptor_pool)
		}
	}
	image_ci := vulkan.ImageCreateInfo{
		s_type:         .image_create_info
		image_type:     .n2_d
		format:         r.depth_format
		extent:         vulkan.Extent3D{
			width:  size
			height: size
			depth:  1
		}
		mip_levels:     1
		array_layers:   1
		samples:        vulkan.sample_count_1_bit
		tiling:         .optimal
		usage:          vulkan.image_usage_depth_stencil_attachment_bit |
			vulkan.image_usage_sampled_bit
		sharing_mode:   .exclusive
		initial_layout: .undefined
	}
	if vulkan.create_image(r.device.handle, &image_ci, unsafe { nil }, &sm.image) != .success {
		return error('vkCreateImage (shadow) failed')
	}
	mut requirements := vulkan.MemoryRequirements{}
	vulkan.get_image_memory_requirements(r.device.handle, sm.image, &requirements)
	memory_type := r.device.find_memory_type(requirements.memory_type_bits,
		vulkan.memory_property_device_local_bit)!
	sm.memory = r.device.allocate_image_memory(requirements, memory_type, sm.image)!
	view_ci := vulkan.ImageViewCreateInfo{
		s_type:            .image_view_create_info
		image:             sm.image
		view_type:         .n2_d
		format:            r.depth_format
		subresource_range: vulkan.ImageSubresourceRange{
			aspect_mask: vulkan.image_aspect_depth_bit
			level_count: 1
			layer_count: 1
		}
	}
	if vulkan.create_image_view(r.device.handle, &view_ci, unsafe { nil }, &sm.view) != .success {
		return error('vkCreateImageView (shadow) failed')
	}
	sm.sampler = create_shadow_sampler(r.device)!
	descriptor := create_texture_descriptor(r.device, r.descriptor_layout, sm.sampler, sm.view)!
	sm.descriptor = descriptor.set
	sm.pool = descriptor.pool
	sm.pipeline = create_shadow_pipeline(r.device, r.depth_format, true)!
	sm.pipeline_masked = create_masked_shadow_pipeline(r.device, r.depth_format,
		r.descriptor_layout)!
	sm.pipeline_sway = create_sway_shadow_pipeline(r.device, r.depth_format, r.descriptor_layout)!
	sm.instances = r.create_host_buffer(u64(max_instances) * u64(sizeof(Instance)),
		vulkan.buffer_usage_vertex_buffer_bit)!
	sm.instance_capacity = max_instances
	sm.fence = r.device.create_fence(true, 'shadow')!
	sm.light_view_projection = mat4_identity()
	ok = true
	token := r.resources.register(.shadow_map)
	sm.resource_id = token.id
	sm.resource_generation = token.generation
	return sm
}

// One mesh and all of its instances for a batched shadow pass. The mesh handle is copied, not owned;
// it must outlive the call, exactly like a normal draw handle. Opaque and masked casters name a lit
// mesh (`mesh`); a sway caster names the lit wind path's plain-`Vertex` mesh (`sway`) instead.
pub struct ShadowCaster {
pub:
	mesh      LitMeshHandle
	instances []Instance
	// Masked casting: the caster is drawn through the alpha-tested, two-sided shadow pipeline, so the
	// texture's alpha channel carves the shadow instead of its full quads (leaf cards cast leaf
	// shapes) and both faces of a single-sided card write depth. `texture` must be a texture of the
	// renderer that owns the map and must stay alive until the submitted pass has executed (destroying
	// a texture waits for the device, so keeping it for the frame is enough); `cutoff` is the alpha
	// threshold the lit masked pipeline uses for the same material (0 keeps every texel, so the card
	// casts as a two-sided solid). Leave `masked` false for opaque geometry.
	masked  bool
	texture ?&Texture
	cutoff  f32
	// Swaying foliage: the lit pass draws these parts through a vertex-swaying custom pipeline, so the
	// shadow has to replay the same bend or it lags the leaves. `sway` is that pipeline's mesh (plain
	// Vertex format, from the same upload); `mesh` is then unused and may stay zero. The instance's
	// last transform row must carry the wind globals the lit shader expects (x = seconds, y = day), as
	// the lit instance data already does, and the caster must be `masked` because the sway pipeline is
	// the alpha-tested two-sided one. Those instances cannot be shared with an opaque caster of the same
	// model: an opaque caster reads the whole matrix, so the globals become its last row and project
	// through a corrupted w. Split such a model per part.
	sway ?MeshHandle
}

// Push constants shared with shadow_masked.vert/frag: the light matrix plus the per-caster alpha
// cutoff. The fragment shader reads the cutoff at offset 64, right after the matrix.
struct ShadowMaskedPush {
	view_projection Mat4
	cutoff          f32
}

// A masked or swaying caster needs a live texture; the shadow pass samples it with the same set-0
// layout the lit pass uses, so the descriptor is bound directly. A sway caster also needs a live mesh
// of its own (its `mesh` field is unused).
fn (r &Renderer) validate_masked_shadow_caster(caster &ShadowCaster) ! {
	if sway := caster.sway {
		if !caster.masked {
			return error('sway shadow caster must be masked')
		}
		if sway.destroyed {
			return error('sway shadow caster mesh was destroyed')
		}
		if !r.mesh_current(&sway) {
			return error('sway shadow caster mesh is stale')
		}
	}
	if !caster.masked {
		return
	}
	texture := caster.texture or {
		if caster.has_sway() {
			return error('sway shadow caster has no texture')
		}
		return error('masked shadow caster has no texture')
	}
	if texture.destroyed {
		return error('masked shadow caster texture was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('masked shadow caster texture handle is stale')
	}
	// NaN fails both comparisons, so it is rejected with out-of-range values rather than reaching the
	// fragment shader, where every comparison against it would discard.
	if !(caster.cutoff >= 0 && caster.cutoff <= 1) {
		return error('masked shadow caster cutoff must be between 0 and 1')
	}
}

// True when this caster's geometry comes from its sway mesh (plain `Vertex` upload) instead of its
// lit-format `mesh`. The dispatchers, validators and buffer selection all branch on this one rule.
pub fn (c ShadowCaster) has_sway() bool {
	return c.sway != none
}

// Records every caster into the shadow target currently bound by the caller. The solid and masked
// pipelines share their vertex layout, so only the pipeline and its push constants change per caster;
// each masked draw rebinds its texture and pushes its own cutoff.
enum ShadowDraw {
	solid
	masked
	sway
}

// Records all casters into the bound shadow target, switching between the solid, masked and sway
// pipelines only when the caster kind changes.
fn record_shadow_casters(cmd vulkan.CommandBuffer, solid &Pipeline, masked_pipeline &Pipeline,
	sway_pipeline &Pipeline, view_projection Mat4, casters []ShadowCaster) {
	mut bound := ShadowDraw.solid
	mut bound_any := false
	mut first_instance := u32(0)
	for caster in casters {
		if caster.instances.len == 0 {
			continue
		}
		kind := if caster.has_sway() {
			ShadowDraw.sway
		} else if caster.masked {
			ShadowDraw.masked
		} else {
			ShadowDraw.solid
		}
		mut vertex_buffer := caster.mesh.vertex_buffer.handle
		mut index_buffer := caster.mesh.index_buffer.handle
		mut index_count := caster.mesh.index_count
		if sway := caster.sway {
			vertex_buffer = sway.vertex_buffer.handle
			index_buffer = sway.index_buffer.handle
			index_count = sway.index_count
		}
		vertex_offset := u64(0)
		vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex_buffer, &vertex_offset)
		vulkan.cmd_bind_index_buffer(cmd, index_buffer, 0, .uint32)
		if !bound_any || kind != bound {
			match kind {
				.solid {
					vulkan.cmd_bind_pipeline(cmd, .graphics, solid.handle)
					// The solid matrix is identical for every caster in the pass, and a new pipeline
					// layout invalidates the previous push, so push it when the pipeline is bound.
					vp := view_projection
					vulkan.cmd_push_constants(cmd, solid.layout, vulkan.shader_stage_vertex_bit,
						0, u32(sizeof(Mat4)), unsafe { voidptr(&vp[0][0]) })
				}
				.masked {
					vulkan.cmd_bind_pipeline(cmd, .graphics, masked_pipeline.handle)
				}
				.sway {
					vulkan.cmd_bind_pipeline(cmd, .graphics, sway_pipeline.handle)
				}
			}
			bound = kind
			bound_any = true
		}
		if kind != .solid {
			layout := if kind == .sway { sway_pipeline.layout } else { masked_pipeline.layout }
			if texture := caster.texture {
				mut set := texture.descriptor
				vulkan.cmd_bind_descriptor_sets(cmd, .graphics, layout, 0, 1, &set, 0, unsafe {
					nil
				})
			}
			push := ShadowMaskedPush{
				view_projection: view_projection
				cutoff:          caster.cutoff
			}
			vulkan.cmd_push_constants(cmd, layout,
				vulkan.shader_stage_vertex_bit | vulkan.shader_stage_fragment_bit, 0,
				u32(sizeof(ShadowMaskedPush)), unsafe { voidptr(&push) })
		}
		vulkan.cmd_draw_indexed(cmd, index_count, u32(caster.instances.len), 0, 0, first_instance)
		first_instance += u32(caster.instances.len)
	}
}

// Waits only for an update that was submitted earlier. The wait normally returns immediately because
// the shadow pass ran while the previous frame was presented; it also lets the command buffer be
// recycled safely.
fn (mut r Renderer) reap_shadow_update(mut sm ShadowMap) ! {
	if !sm.pending {
		return
	}
	r.device.wait_for_fence(sm.fence, 'shadow update')!
	r.device.reset_fence(sm.fence)
	vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &sm.pending_cmd)
	sm.pending_cmd = vulkan.CommandBuffer(0)
	sm.pending = false
	return
}

// Renders several mesh types into one shadow map with a single dynamic-rendering scope and one
// command buffer.
// This is the multi-model form of render_shadow_map: a whole forest can cast into one map without
// clearing it between models. The submission is not waited on; queue order makes the next frame sample
// the finished map, and the command buffer is reaped on the following update.
pub fn (mut r Renderer) render_shadow_map_batch(mut view View, mut sm ShadowMap, view_projection Mat4,
	casters []ShadowCaster) ! {
	if sm.destroyed {
		return error('render_shadow_map_batch: shadow map was destroyed')
	}
	if !r.shadow_map_current(sm) {
		return error('render_shadow_map_batch: shadow map handle is stale')
	}
	mut total := 0
	for caster in casters {
		// A sway caster's lit-format mesh is unused; its own mesh is checked by the validator.
		if !caster.has_sway() {
			if caster.mesh.destroyed {
				return error('render_shadow_map_batch: mesh handle was destroyed')
			}
			if !r.lit_mesh_current(&caster.mesh) {
				return error('render_shadow_map_batch: mesh handle is stale')
			}
		}
		r.validate_masked_shadow_caster(caster) or {
			return error('render_shadow_map_batch: ${err}')
		}
		total += caster.instances.len
	}
	if total == 0 {
		return error('render_shadow_map_batch needs at least one instance')
	}
	// Nothing has been mutated before this point: a rejected caster leaves the view's current shadow
	// source and the map's pending update untouched.
	r.reset_shadow_atlas_state(mut view)
	r.reap_shadow_update(mut sm)!
	r.ensure_shadow_map_instances(mut sm, total)!
	unsafe {
		mut dst := &Instance(sm.instances.mapped)
		mut slot := 0
		for caster in casters {
			for instance in caster.instances {
				dst[slot] = instance
				slot++
			}
		}
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (shadow batch) failed')
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		return error('vkBeginCommandBuffer (shadow batch) failed')
	}
	transition_for_depth_attachment(cmd, sm.image)
	classic_depth_pass := !r.device.dynamic_rendering && r.device.classic != unsafe { nil }
	if classic_depth_pass {
		mut classic := unsafe { r.device.classic }
		classic.begin_classic_depth_pass(cmd, sm.view, r.depth_format, vulkan.sample_count_1_bit,
			vulkan.Extent2D{
				width:  sm.size
				height: sm.size
			}, 1.0)!
	} else {
		cmd_begin_depth_rendering(cmd, sm.view, vulkan.Extent2D{
			width:  sm.size
			height: sm.size
		}, 1.0)
	}
	viewport := vulkan.Viewport{
		x:         0
		y:         0
		width:     f32(sm.size)
		height:    f32(sm.size)
		min_depth: 0.0
		max_depth: 1.0
	}
	scissor := vulkan.Rect2D{
		offset: vulkan.Offset2D{}
		extent: vulkan.Extent2D{
			width:  sm.size
			height: sm.size
		}
	}
	vulkan.cmd_set_viewport(cmd, 0, 1, &viewport)
	vulkan.cmd_set_scissor(cmd, 0, 1, &scissor)
	mut instance_buffer := sm.instances.handle
	instance_offset := u64(0)
	vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
	record_shadow_casters(cmd, &sm.pipeline, &sm.pipeline_masked, &sm.pipeline_sway,
		view_projection, casters)
	if classic_depth_pass {
		vulkan.cmd_end_render_pass(cmd)
	} else {
		cmd_end_dynamic_rendering(cmd)
	}
	transition_from_depth_attachment(cmd, sm.image)
	if vulkan.end_command_buffer(cmd) != .success {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		return error('vkEndCommandBuffer (shadow batch) failed')
	}
	r.device.reset_fence(sm.fence)
	r.device.submit(cmd, sm.fence, 'shadow batch') or {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		return err
	}
	sm.pending_cmd = cmd
	sm.pending = true
	sm.light_view_projection = view_projection
	view.scene.light_view_projection = view_projection
	view.shadow_source = sm.token()
	view.shadow_kind = .shadow_map
	view.shadow_descriptor = sm.descriptor
}

// Renders the mesh once per instance into the shadow depth map, then makes that map and its light
// matrix active for lit draws. Like the batch form it submits without waiting.
pub fn (mut r Renderer) render_shadow_map(mut view View, mut sm ShadowMap, view_projection Mat4,
	mesh &LitMeshHandle, instances []Instance) ! {
	if sm.destroyed {
		return error('render_shadow_map: shadow map was destroyed')
	}
	if !r.shadow_map_current(sm) {
		return error('render_shadow_map: shadow map handle is stale')
	}
	if mesh.destroyed {
		return error('render_shadow_map: mesh handle was destroyed')
	}
	if !r.lit_mesh_current(mesh) {
		return error('render_shadow_map: mesh handle is stale')
	}
	if instances.len == 0 {
		return error('render_shadow_map needs at least one instance')
	}
	// Validation is side-effect free; only a call that passed it touches the view or the map.
	r.reset_shadow_atlas_state(mut view)
	r.reap_shadow_update(mut sm)!
	r.ensure_shadow_map_instances(mut sm, instances.len)!
	unsafe {
		mut dst := &Instance(sm.instances.mapped)
		for i, instance in instances {
			dst[i] = instance
		}
	}
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         r.command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(r.device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (shadow) failed')
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		return error('vkBeginCommandBuffer (shadow) failed')
	}
	transition_for_depth_attachment(cmd, sm.image)
	classic_depth_pass := !r.device.dynamic_rendering && r.device.classic != unsafe { nil }
	if classic_depth_pass {
		mut classic := unsafe { r.device.classic }
		classic.begin_classic_depth_pass(cmd, sm.view, r.depth_format, vulkan.sample_count_1_bit,
			vulkan.Extent2D{
				width:  sm.size
				height: sm.size
			}, 1.0)!
	} else {
		cmd_begin_depth_rendering(cmd, sm.view, vulkan.Extent2D{
			width:  sm.size
			height: sm.size
		}, 1.0)
	}
	viewport := vulkan.Viewport{
		x:         0
		y:         0
		width:     f32(sm.size)
		height:    f32(sm.size)
		min_depth: 0.0
		max_depth: 1.0
	}
	scissor := vulkan.Rect2D{
		offset: vulkan.Offset2D{}
		extent: vulkan.Extent2D{
			width:  sm.size
			height: sm.size
		}
	}
	vulkan.cmd_set_viewport(cmd, 0, 1, &viewport)
	vulkan.cmd_set_scissor(cmd, 0, 1, &scissor)
	vulkan.cmd_bind_pipeline(cmd, .graphics, sm.pipeline.handle)
	mut vertex_buffer := mesh.vertex_buffer.handle
	vertex_offset := u64(0)
	vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &vertex_buffer, &vertex_offset)
	vulkan.cmd_bind_index_buffer(cmd, mesh.index_buffer.handle, 0, .uint32)
	mut instance_buffer := sm.instances.handle
	instance_offset := u64(0)
	vulkan.cmd_bind_vertex_buffers(cmd, 1, 1, &instance_buffer, &instance_offset)
	vp := view_projection
	vulkan.cmd_push_constants(cmd, sm.pipeline.layout, vulkan.shader_stage_vertex_bit, 0,
		u32(sizeof(Mat4)), unsafe { voidptr(&vp[0][0]) })
	vulkan.cmd_draw_indexed(cmd, mesh.index_count, u32(instances.len), 0, 0, 0)
	if classic_depth_pass {
		vulkan.cmd_end_render_pass(cmd)
	} else {
		cmd_end_dynamic_rendering(cmd)
	}
	transition_from_depth_attachment(cmd, sm.image)
	if vulkan.end_command_buffer(cmd) != .success {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		return error('vkEndCommandBuffer (shadow) failed')
	}
	r.device.reset_fence(sm.fence)
	r.device.submit(cmd, sm.fence, 'shadow') or {
		vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &cmd)
		return err
	}
	sm.pending_cmd = cmd
	sm.pending = true
	sm.light_view_projection = view_projection
	view.scene.light_view_projection = view_projection
	view.shadow_source = sm.token()
	view.shadow_kind = .shadow_map
	view.shadow_descriptor = sm.descriptor
}

// Makes an already-rendered shadow map this view's shadow source without rendering it again. The
// binding persists on this view across frames until it names another source.
pub fn (mut r Renderer) use_shadow_map(mut view View, sm &ShadowMap) ! {
	r.reset_shadow_atlas_state(mut view)
	if sm.destroyed {
		return error('use_shadow_map: shadow map was destroyed')
	}
	if !r.shadow_map_current(sm) {
		return error('use_shadow_map: shadow map handle is stale')
	}
	view.scene.light_view_projection = sm.light_view_projection
	view.shadow_source = sm.token()
	view.shadow_kind = .shadow_map
	view.shadow_descriptor = sm.descriptor
}

// Grows a shadow map's host instance buffer when a render needs more instances than it holds.
fn (mut r Renderer) ensure_shadow_map_instances(mut sm ShadowMap, needed int) ! {
	if needed <= sm.instance_capacity {
		return
	}
	next := grow_capacity(sm.instance_capacity, needed)
	mut replacement := r.create_host_buffer(u64(next) * u64(sizeof(Instance)),
		vulkan.buffer_usage_vertex_buffer_bit)!
	mut old := sm.instances
	r.defer_buffer(mut old)
	sm.instances = replacement
	sm.instance_capacity = next
}

// Waits for pending work and releases a shadow map and its Vulkan objects. Views that named it fall
// back to the default shadow source.
pub fn (mut r Renderer) destroy_shadow_map(mut sm ShadowMap) ! {
	r.reap_shadow_update(mut sm) or {}
	if r.destroyed || sm.destroyed {
		return
	}
	r.check_not_recording('destroy_shadow_map')!
	if !r.shadow_map_current(sm) {
		return error('destroy_shadow_map: shadow map handle is stale')
	}
	r.device.wait_idle()!
	r.device.clear_classic_framebuffers()
	sm.pipeline.destroy(r.device)
	sm.pipeline_masked.destroy(r.device)
	sm.pipeline_sway.destroy(r.device)
	if sm.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(r.device.handle, sm.pool, unsafe { nil })
		sm.pool = vulkan.DescriptorPool(0)
	}
	sm.descriptor = vulkan.DescriptorSet(0)
	if sm.sampler != vulkan.Sampler(0) {
		vulkan.destroy_sampler(r.device.handle, sm.sampler, unsafe { nil })
	}
	r.defer_buffer(mut sm.instances)
	if sm.fence != vulkan.Fence(0) {
		r.device.destroy_fence(sm.fence)
	}
	if sm.view != vulkan.ImageView(0) {
		vulkan.destroy_image_view(r.device.handle, sm.view, unsafe { nil })
	}
	if sm.image != vulkan.Image(0) {
		vulkan.destroy_image(r.device.handle, sm.image, unsafe { nil })
	}
	if sm.memory != vulkan.DeviceMemory(0) {
		r.device.free_memory(sm.memory)
	}
	r.resources.release(sm.token(), .shadow_map)
	sm.destroyed = true
}

// Releases the map's objects during creation failure or renderer teardown. It does not wait for a
// submitted update.
fn (mut sm ShadowMap) destroy(device &GpuDevice, descriptor_pool vulkan.DescriptorPool) {
	_ = descriptor_pool
	if sm.pending_cmd != vulkan.CommandBuffer(0) {
		// Creation failure cleanup only: a submitted command buffer is never in this path.
		sm.pending_cmd = vulkan.CommandBuffer(0)
	}
	if sm.fence != vulkan.Fence(0) {
		device.destroy_fence(sm.fence)
	}
	sm.pipeline.destroy(device)
	sm.pipeline_masked.destroy(device)
	sm.pipeline_sway.destroy(device)
	if sm.pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(device.handle, sm.pool, unsafe { nil })
		sm.pool = vulkan.DescriptorPool(0)
	}
	sm.descriptor = vulkan.DescriptorSet(0)
	if sm.sampler != vulkan.Sampler(0) {
		vulkan.destroy_sampler(device.handle, sm.sampler, unsafe { nil })
	}
	sm.instances.destroy(device)
	if sm.view != vulkan.ImageView(0) {
		vulkan.destroy_image_view(device.handle, sm.view, unsafe { nil })
	}
	if sm.image != vulkan.Image(0) {
		vulkan.destroy_image(device.handle, sm.image, unsafe { nil })
	}
	if sm.memory != vulkan.DeviceMemory(0) {
		device.free_memory(sm.memory)
	}
}
