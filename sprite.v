module neomys

import neomys.vulkan

// One sprite: a pixel-space model matrix, a tint and a UV rectangle (u0, v0, u1, v1).
pub struct SpriteInstance {
pub mut:
	transform Mat4
	tint      [4]f32
	uv        [4]f32
}

// A fragment-only shader for sprite draws. The built-in sprite vertex shader supplies v_color
// (vertex colour times the instance tint), v_uv and the pixel-space transform. The fragment must
// sample set 0 binding 0, write location 0, and follow the sprite blend contract: multiply and screen
// expect premultiplied colour. A shader that declares a push block with the projection first can read
// the material params at offset 64 (threshold, edge width, two reserved values). Pipelines are built
// for each target on first use, so one material works in the overlay and in the HDR scene.
pub struct SpriteMaterial {
mut:
	id u64
}

// SpriteMaterialParams is the small per-material push block. threshold and edge_width are free for
// effects such as a dissolve; the remaining two floats are reserved. edge_width defaults to 0.05.
// The values are sent at push offset 64, after the projection matrix.
pub struct SpriteMaterialParams {
pub mut:
	threshold  f32
	edge_width f32 = 0.05
}

struct SpriteMaterialRecord {
mut:
	fragment_words []u32
	params         [4]f32
}

// SpriteMaterialPush is the full sprite push block for a custom material: the normal projection
// matrix, then the material params. Keep the fragment shader block at this same layout.
struct SpriteMaterialPush {
	projection Mat4
	params     [4]f32
}

struct SpriteDraw {
	vertex_buffer  vulkan.Buffer
	index_buffer   vulkan.Buffer
	index_count    u32
	first_instance u32
	instance_count u32
	descriptor     vulkan.DescriptorSet
	blend          BlendMode = .alpha
	material_id    u64
}

// Draws a cached quad once per sprite in one instanced call. The quad is expected in a unit square
// around the origin with UV 0..1; each instance's transform maps it into pixels.
// Sprites drawn with this land in the LDR overlay, after the resolve: HUD,
// reticles, text decoration. They are recorded in the same pass as the 2D batch.
pub fn (mut r Renderer) draw_sprites(texture &Texture, quad &MeshHandle,
	instances []SpriteInstance) ! {
	r.push_sprite_draw(texture, quad, instances, false, .alpha, 0)!
}

// draw_sprites with an explicit blend mode. Use .additive for sparks and light, .multiply for soft
// shadows and decals, and .screen for soft light. One call is one instanced draw; consecutive calls
// with the same blend share a pipeline bind.
pub fn (mut r Renderer) draw_sprites_blend(texture &Texture, quad &MeshHandle,
	instances []SpriteInstance, blend BlendMode) ! {
	r.push_sprite_draw(texture, quad, instances, false, blend, 0)!
}

// Sprites drawn with this are recorded in the HDR scene pass, before the
// resolve, so post processing (bloom, radial smear, shockwave) sees them. Use it
// for anything meant to be light: fireballs, sparks, engine glow, tracers.
//
// The sprite ortho matrix maps pixel coordinates to clip space, which does not
// depend on the pass, so these land on exactly the same pixels as overlay
// sprites would. The difference is that the resolve applies exposure and the
// ACES curve to them, like every other lit thing in the frame.
pub fn (mut r Renderer) draw_sprites_scene(texture &Texture, quad &MeshHandle,
	instances []SpriteInstance) ! {
	r.push_sprite_draw(texture, quad, instances, true, .alpha, 0)!
}

// draw_sprites_scene with an explicit blend mode. The sprites land in the HDR scene pass, so post
// processing sees them; the blend mode works the same as in the overlay.
pub fn (mut r Renderer) draw_sprites_scene_blend(texture &Texture, quad &MeshHandle,
	instances []SpriteInstance, blend BlendMode) ! {
	r.push_sprite_draw(texture, quad, instances, true, blend, 0)!
}

// Draws sprites with a custom fragment shader. The shader gets the same tint, UV and texture as the
// built-in sprite material, so it can add effects such as a dissolve or outline. Use .alpha for
// straight output; .multiply and .screen require premultiplied output from the custom shader.
pub fn (mut r Renderer) draw_sprites_material(texture &Texture, quad &MeshHandle,
	instances []SpriteInstance, material &SpriteMaterial, blend BlendMode) ! {
	if material.id == 0 {
		return error('draw_sprites: sprite material is not initialized')
	}
	r.push_sprite_draw(texture, quad, instances, false, blend, material.id)!
}

// draw_sprites_material in the HDR scene pass, so post processing sees the material sprites.
pub fn (mut r Renderer) draw_sprites_scene_material(texture &Texture, quad &MeshHandle,
	instances []SpriteInstance, material &SpriteMaterial, blend BlendMode) ! {
	if material.id == 0 {
		return error('draw_sprites: sprite material is not initialized')
	}
	r.push_sprite_draw(texture, quad, instances, true, blend, material.id)!
}

// Creates a sprite material from a fragment shader. The shader is plain SPIR-V words and is compiled
// for a target the first time it is drawn there. Destroy the material outside a frame and after its
// last recorded draw. Pipelines stay cached with their target, so destroying the material does not
// wait for the GPU.
pub fn (mut r Renderer) create_sprite_material(fragment_words []u32) !SpriteMaterial {
	return r.create_sprite_material_with_params(fragment_words, SpriteMaterialParams{})
}

// create_sprite_material_with_params is create_sprite_material with initial push params. The default
// create call uses the SpriteMaterialParams defaults, so existing shaders and calls do not change.
pub fn (mut r Renderer) create_sprite_material_with_params(fragment_words []u32,
	params SpriteMaterialParams) !SpriteMaterial {
	r.check_owner_thread()
	if r.destroyed {
		return error('create_sprite_material called after destroy')
	}
	if r.lost {
		return error('create_sprite_material called after device loss')
	}
	r.check_not_recording('create_sprite_material')!
	if fragment_words.len < 5 || fragment_words[0] != u32(0x07230203) {
		return error('create_sprite_material: fragment is not a SPIR-V module')
	}
	if sizeof(SpriteMaterialPush) != 80 {
		return error('create_sprite_material: push block is not 80 bytes')
	}
	r.sprite_material_next++
	id := r.sprite_material_next
	r.sprite_materials[id] = SpriteMaterialRecord{
		fragment_words: fragment_words.clone()
		params:         [params.threshold, params.edge_width, 0, 0]!
	}
	return SpriteMaterial{
		id: id
	}
}

// set_sprite_material_params updates the push params of an existing material. Call it outside a frame;
// the next draw uses the new values and no pipeline is rebuilt.
pub fn (mut r Renderer) set_sprite_material_params(material &SpriteMaterial,
	params SpriteMaterialParams) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('set_sprite_material_params called after destroy')
	}
	r.check_not_recording('set_sprite_material_params')!
	if material.id == 0 {
		return error('set_sprite_material_params: sprite material is not initialized')
	}
	mut record := r.sprite_materials[material.id] or {
		return error('set_sprite_material_params: sprite material was destroyed')
	}
	record.params = [params.threshold, params.edge_width, 0, 0]!
	r.sprite_materials[material.id] = record
}

// Frees a sprite material. Draws already recorded in an open frame are not changed; the pipelines
// remain cached by their targets until those targets are destroyed.
pub fn (mut r Renderer) destroy_sprite_material(mut material SpriteMaterial) ! {
	r.check_owner_thread()
	if material.id == 0 {
		return
	}
	if r.destroyed {
		material.id = 0
		return
	}
	r.check_not_recording('destroy_sprite_material')!
	if material.id in r.sprite_materials {
		r.sprite_materials.delete(material.id)
	}
	material.id = 0
}

// Validates the texture and quad and appends a SpriteDraw to the scene or overlay list. This is the
// shared path behind draw_sprites and draw_sprites_scene.
fn (mut r Renderer) push_sprite_draw(texture &Texture, quad &MeshHandle,
	instances []SpriteInstance, scene bool, blend BlendMode, material_id u64) ! {
	if !r.frame_active {
		return error('draw_sprites called outside begin_view/end_view')
	}
	if texture.destroyed {
		return error('draw_sprites: texture was destroyed')
	}
	if quad.destroyed {
		return error('draw_sprites: quad mesh was destroyed')
	}
	if !r.resources.valid(texture.token(), .texture) {
		return error('draw_sprites: texture handle is stale')
	}
	if !r.mesh_current(quad) {
		return error('draw_sprites: quad mesh handle is stale')
	}
	if instances.len == 0 {
		return error('draw_sprites needs at least one instance')
	}
	if material_id != 0 && material_id !in r.sprite_materials {
		return error('draw_sprites: sprite material was destroyed')
	}
	first_instance := u32(r.sprite_instances.len)
	for instance in instances {
		r.sprite_instances << instance
	}
	r.frame_stats.uploaded_bytes += instances.len * int(sizeof(SpriteInstance))
	draw := SpriteDraw{
		vertex_buffer:  quad.vertex_buffer.handle
		index_buffer:   quad.index_buffer.handle
		index_count:    quad.index_count
		first_instance: first_instance
		instance_count: u32(instances.len)
		descriptor:     texture.descriptor
		blend:          blend
		material_id:    material_id
	}
	if scene {
		r.scene_sprite_draws << draw
	} else {
		r.sprite_draws << draw
	}
}
