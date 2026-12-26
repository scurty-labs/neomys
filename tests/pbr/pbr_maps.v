module main

import neomys

// Phase 4: material maps reach the standard PBR shader. The quad comes from the OBJ/MTL path so the
// draw also exercises parsed PBR factors, LitMesh conversion and derivative tangents.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn expect(ok bool, what string) ! {
	if !ok {
		return error(what)
	}
}

fn abs_diff(a u8, b u8) int {
	difference := int(a) - int(b)
	return if difference < 0 { -difference } else { difference }
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target_with_options(32, 32, neomys.RenderTargetOptions{
		color_format: .rgba16_sfloat
	})!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	obj := 'v -1 -1 0
v 1 -1 0
v 1 1 0
v -1 1 0
vt 0 0
vt 1 0
vt 1 1
vt 0 1
vn 0 0 1
usemtl Quad
f 1/1/1 2/2/1 3/3/1
f 1/1/1 3/3/1 4/4/1
'
	mtl := 'newmtl Quad
Kd 0.8 0.2 0.1 1
Pr 1
Pm 0
map_Kd white.png
norm normal.png
map_Pr orm.png
map_Ao ao.png
map_Ke emit.png
'
	model := neomys.parse_obj_model(obj, mtl)!
	part := model.parts[0]
	expect(part.desc.base_color == [f32(0.8), 0.2, 0.1, 1]!, 'MTL base colour reaches MaterialDesc')!
	expect(part.desc.normal_map == 'normal.png' && part.desc.metal_rough_map == 'orm.png'
		&& part.desc.occlusion_map == 'ao.png' && part.desc.emissive_map == 'emit.png',
		'MTL map names are preserved')!
	mut mesh := renderer.upload_pbr_mesh(part.pbr_mesh())!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}

	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	mut blue := renderer.create_texture(1, 1, [u8(0), 0, 255, 255])!
	mut flat_normal := renderer.create_texture(1, 1, [u8(128), 128, 255, 255])!
	mut tilted_normal := renderer.create_texture(1, 1, [u8(0), 128, 255, 255])!
	mut rough_orm := renderer.create_texture(1, 1, [u8(255), 255, 0, 255])!
	mut metal_orm := renderer.create_texture(1, 1, [u8(255), 0, 255, 255])!
	mut black := renderer.create_texture(1, 1, [u8(0), 0, 0, 255])!
	mut black_occlusion := renderer.create_texture(1, 1, [u8(0), 0, 0, 255])!
	mut emissive_blue := renderer.create_texture(1, 1, [u8(0), 0, 255, 255])!
	mut gradient := renderer.create_texture(2, 1, [u8(255), 0, 0, 255, 0, 0, 255, 255])!
	defer {
		renderer.destroy_texture(mut gradient) or {}
		renderer.destroy_texture(mut emissive_blue) or {}
		renderer.destroy_texture(mut black_occlusion) or {}
		renderer.destroy_texture(mut black) or {}
		renderer.destroy_texture(mut metal_orm) or {}
		renderer.destroy_texture(mut rough_orm) or {}
		renderer.destroy_texture(mut tilted_normal) or {}
		renderer.destroy_texture(mut flat_normal) or {}
		renderer.destroy_texture(mut blue) or {}
		renderer.destroy_texture(mut white) or {}
	}

	camera := neomys.Camera{
		eye:    [f32(0), 0, 2]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	view.set_camera_position(camera.eye)
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!

	colors := part.desc.base_color
	flat := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      colors
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: rough_orm.handle()
		occlusion_map:   white.handle()
		emissive_map:    black.handle()
	})!
	center := (16 * 32 + 16) * 4
	expect(int(flat[center]) > 40, 'mapped quad is lit at the centre')!

	// Normal mapping: a tilted tangent-space normal receives less light than the flat one.
	tilted := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      colors
		base_color_map:  white.handle()
		normal_map:      tilted_normal.handle()
		metal_rough_map: rough_orm.handle()
		occlusion_map:   white.handle()
		emissive_map:    black.handle()
	})!
	expect(int(flat[center]) - int(tilted[center]) > 4, 'normal map changes the shaded normal')!

	// Clearcoat: a smooth dielectric coat adds a sharp specular highlight over the rough base.
	clearcoated := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:          colors
		base_color_map:      white.handle()
		normal_map:          flat_normal.handle()
		metal_rough_map:     rough_orm.handle()
		occlusion_map:       white.handle()
		emissive_map:        black.handle()
		clearcoat:           1.0
		clearcoat_roughness: 0.04
	})!
	expect(int(clearcoated[center]) > int(flat[center]) + 10,
		'clearcoat adds a specular highlight')!
	clearcoat_masked := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:          colors
		base_color_map:      white.handle()
		normal_map:          flat_normal.handle()
		metal_rough_map:     rough_orm.handle()
		occlusion_map:       white.handle()
		emissive_map:        black.handle()
		clearcoat:           1.0
		clearcoat_roughness: 0.04
		clearcoat_map:       black.handle()
	})!
	expect(abs_diff(clearcoat_masked[center], flat[center]) <= 2,
		'clearcoat map masks the clearcoat factor')!

	// ORM: B drives metallic. Metallic 1 removes the diffuse lobe, so the pixel changes.
	metal := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      colors
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: metal_orm.handle()
		occlusion_map:   white.handle()
		emissive_map:    black.handle()
		metallic:        1.0
		roughness:       1.0
	})!
	expect(abs_diff(metal[center], flat[center]) > 4
		|| abs_diff(metal[center + 1], flat[center + 1]) > 4,
		'ORM map changes metallic response')!

	// Occlusion is a multiplier on diffuse light; a black map visibly darkens the quad.
	occluded := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      colors
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: rough_orm.handle()
		occlusion_map:   black_occlusion.handle()
		emissive_map:    black.handle()
	})!
	expect(int(occluded[center]) < int(flat[center]) * 8 / 10, 'occlusion map darkens diffuse light')!

	// Emissive: a black base plus a blue emissive map outputs blue.
	emissive := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      [f32(0), 0, 0, 1]!
		emissive:        [f32(0), 0, 1]!
		emissive_map:    emissive_blue.handle()
		metal_rough_map: rough_orm.handle()
	})!
	expect(int(emissive[center + 2]) > 40, 'emissive map contributes blue')!

	// Base colour map is sampled, not ignored in favour of the factor.
	blue_base := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      [f32(1), 1, 1, 1]!
		base_color_map:  blue.handle()
		metal_rough_map: rough_orm.handle()
	})!
	expect(int(blue_base[center + 2]) > int(blue_base[center]) * 2,
		'base colour map tints the diffuse')!

	// Missing maps use the renderer's neutral maps.
	neutral := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color: colors
	})!
	explicit_neutral := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      colors
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: rough_orm.handle()
		occlusion_map:   white.handle()
		emissive_map:    black.handle()
	})!
	for channel in 0 .. 4 {
		expect(abs_diff(neutral[center + channel], explicit_neutral[center + channel]) <= 2,
			'missing maps match neutral defaults')!
	}

	// A shadowless single directional light selects the lean standard shader. Its output must match
	// the general shader, which sampled the default white shadow map for the same light.
	mut lean_light := neomys.directional_light([f32(0), 0, -1]!, [f32(1), 1, 1]!, 1.0)
	lean_light.casts_shadow = false
	view.set_lights([lean_light])!
	fast := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      colors
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: rough_orm.handle()
		occlusion_map:   white.handle()
		emissive_map:    black.handle()
	})!
	for channel in 0 .. 4 {
		expect(abs_diff(fast[center + channel], flat[center + channel]) <= 1,
			'lean shader matches general PBR output')!
	}
	// Clearcoat and an occlusion map keep the general shader even under a fast light.
	fast_clearcoat := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:          colors
		base_color_map:      white.handle()
		normal_map:          flat_normal.handle()
		metal_rough_map:     rough_orm.handle()
		occlusion_map:       white.handle()
		emissive_map:        black.handle()
		clearcoat:           1.0
		clearcoat_roughness: 0.04
	})!
	expect(int(fast_clearcoat[center]) > int(fast[center]) + 10,
		'clearcoat keeps the general shader under a fast light')!
	fast_occluded := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      colors
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: rough_orm.handle()
		occlusion_map:   black_occlusion.handle()
		emissive_map:    black.handle()
	})!
	expect(int(fast_occluded[center]) < int(fast[center]) * 8 / 10,
		'occlusion keeps the general shader under a fast light')!

	// Emissive and fog stay active in the lean shader and must match the general output.
	fast_emissive := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      [f32(0), 0, 0, 1]!
		emissive:        [f32(0), 0, 1]!
		emissive_map:    emissive_blue.handle()
		metal_rough_map: rough_orm.handle()
	})!
	expect(abs_diff(fast_emissive[center + 2], emissive[center + 2]) <= 1,
		'lean shader keeps emissive map output')!
	view.set_fog([f32(0.2), 0.05, 0.05]!, 0.5, 0.0)!
	fast_fog := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      colors
		base_color_map:  white.handle()
		metal_rough_map: rough_orm.handle()
	})!
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!
	general_fog := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      colors
		base_color_map:  white.handle()
		metal_rough_map: rough_orm.handle()
	})!
	view.set_fog([f32(0), 0, 0]!, 0.0, 0.0)!
	for channel in 0 .. 4 {
		expect(abs_diff(fast_fog[center + channel], general_fog[center + channel]) <= 1,
			'lean shader keeps fog output')!
	}

	// The lean shader honors uv_set and falls back to the general shader for non-identity UV
	// transforms.
	mut uv_mesh := renderer.upload_pbr_mesh(uv_quad())!
	defer {
		renderer.destroy_pbr_mesh(mut uv_mesh) or {}
	}
	uv1_desc := neomys.MaterialDesc{
		base_color:           [f32(1), 1, 1, 1]!
		base_color_map:       gradient.handle()
		base_color_transform: neomys.TextureTransform{
			uv_set: 1
			scale:  [f32(1), 1]!
		}
	}
	view.set_lights([lean_light])!
	lean_uv1 := shade(mut renderer, mut view, uv_mesh, uv1_desc)!
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!
	general_uv1 := shade(mut renderer, mut view, uv_mesh, uv1_desc)!
	side := (16 * 32 + 25) * 4
	for channel in 0 .. 4 {
		expect(abs_diff(lean_uv1[side + channel], general_uv1[side + channel]) <= 1,
			'lean uv_set 1 matches general output')!
	}
	expect(int(lean_uv1[side]) > int(lean_uv1[side + 2]),
		'lean shader samples TEXCOORD_1 when uv_set is 1')!
	transformed_desc := neomys.MaterialDesc{
		base_color:           [f32(1), 1, 1, 1]!
		base_color_map:       gradient.handle()
		base_color_transform: neomys.TextureTransform{
			offset: [f32(0.5), 0]!
			scale:  [f32(0.5), 1]!
		}
	}
	view.set_lights([lean_light])!
	lean_transformed := shade(mut renderer, mut view, uv_mesh, transformed_desc)!
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!
	general_transformed := shade(mut renderer, mut view, uv_mesh, transformed_desc)!
	left := (16 * 32 + 8) * 4
	for channel in 0 .. 4 {
		expect(abs_diff(lean_transformed[left + channel], general_transformed[left + channel]) <= 1,
			'transformed UV material falls back to general shader')!
	}
	expect(int(lean_transformed[left + 2]) > int(lean_transformed[left]),
		'transformed UV offset changes the sampled texel')!

	// A light change made while the view is open must use the pipeline that matches the final
	// scene written at end_view.
	view.set_lights([lean_light])!
	mut mid_material := renderer.create_material(neomys.MaterialDesc{
		base_color: colors
	})!
	defer {
		renderer.destroy_material(mut mid_material) or {}
	}
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection(), mid_material)!
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!
	renderer.end_view(mut view)!
	mid_pixels := renderer.tonemap_pixels(view, 0.0)
	expect(int(mid_pixels[center]) > 20, 'light changes before end_view match the final scene')!

	// Masked and blended double-sided materials keep the general path's cull-back variants.
	mut back_mesh := part.pbr_mesh()
	back_mesh.indices = [u32(0), 2, 1, 0, 3, 2]
	mut back := renderer.upload_pbr_mesh(back_mesh)!
	defer {
		renderer.destroy_pbr_mesh(mut back) or {}
	}
	mask_desc := neomys.MaterialDesc{
		base_color:   colors
		alpha_mode:   .mask
		double_sided: true
	}
	view.set_lights([lean_light])!
	masked_front := shade(mut renderer, mut view, mesh, mask_desc)!
	expect(int(masked_front[center]) > 40, 'masked double-sided front face renders')!
	masked_back := shade(mut renderer, mut view, back, mask_desc)!
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!
	general_masked_back := shade(mut renderer, mut view, back, mask_desc)!
	for channel in 0 .. 4 {
		expect(abs_diff(masked_back[center + channel], general_masked_back[center + channel]) <= 1,
			'double-sided masked back-face culling matches general shader')!
	}
	expect(masked_back[center] < 20, 'double-sided masked back face stays culled')!
	blend_desc := neomys.MaterialDesc{
		base_color:   colors
		alpha_mode:   .blend
		double_sided: true
	}
	view.set_lights([lean_light])!
	blended_front := shade(mut renderer, mut view, mesh, blend_desc)!
	expect(int(blended_front[center]) > 20, 'blended double-sided front face renders')!
	blended_back := shade(mut renderer, mut view, back, blend_desc)!
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!
	general_blended_back := shade(mut renderer, mut view, back, blend_desc)!
	for channel in 0 .. 4 {
		expect(abs_diff(blended_back[center + channel], general_blended_back[center + channel]) <= 1,
			'double-sided blended back-face culling matches general shader')!
	}
	expect(blended_back[center] < 20, 'double-sided blended back face stays culled')!
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!

	// Non-uniform scale: the inverse-transpose normal must darken this slanted plane when the
	// light moves to +X. Scaling the normal with mat3(model) would make it brighter than identity.
	view.set_light([f32(-1), 0, 0]!, [f32(1), 1, 1]!)!
	mut plane := renderer.upload_pbr_mesh(normal_plane())!
	defer {
		renderer.destroy_pbr_mesh(mut plane) or {}
	}
	plane_material := neomys.MaterialDesc{
		base_color: [f32(1), 1, 1, 1]!
		metallic:   0.0
		roughness:  1.0
	}
	identity := shade_model(mut renderer, mut view, plane, plane_material, neomys.mat4_identity())!
	scaled := shade_model(mut renderer, mut view, plane, plane_material, neomys.mat4_scale(2.0, 1.0,
		0.5))!
	expect(int(scaled[center]) < int(identity[center]) * 8 / 10,
		'non-uniform scale uses the inverse-transpose normal')!

	// Shared OBJ parts can reuse one material without creating duplicate descriptor sets or locks.
	mut cache := neomys.MaterialCache{}
	cache.get_or_create(mut renderer, 'quad/white', neomys.MaterialDesc{
		base_color:     colors
		base_color_map: white.handle()
	})!
	cache.get_or_create(mut renderer, 'quad/white', neomys.MaterialDesc{
		base_color:     colors
		base_color_map: white.handle()
	})!
	expect(cache.materials.len == 1, 'material cache reuses an identical key')!
	mut locked := false
	renderer.destroy_texture(mut white) or { locked = true }
	expect(locked, 'a cached material keeps its texture alive')!
	cache.destroy(mut renderer)!
	expect(cache.materials.len == 0, 'material cache destroy releases every entry')!

	println('ok: PBR base, ORM, normal, occlusion and emissive maps')
}

fn normal_plane() neomys.PbrMesh {
	n := f32(0.70710678)
	mut mesh := neomys.PbrMesh{
		vertices: [
			neomys.PbrVertex{
				pos:    [f32(-1), -1, 1]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 0]!
				normal: [n, 0, n]!
			},
			neomys.PbrVertex{
				pos:    [f32(1), -1, -1]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 0]!
				normal: [n, 0, n]!
			},
			neomys.PbrVertex{
				pos:    [f32(1), 1, -1]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 1]!
				normal: [n, 0, n]!
			},
			neomys.PbrVertex{
				pos:    [f32(-1), 1, 1]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 1]!
				normal: [n, 0, n]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
	return mesh
}

fn uv_quad() neomys.PbrMesh {
	return neomys.PbrMesh{
		vertices: [
			neomys.PbrVertex{
				pos:    [f32(-1), -1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 0]!
				normal: [f32(0), 0, 1]!
				uv1:    [f32(1), 0]!
			},
			neomys.PbrVertex{
				pos:    [f32(1), -1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 0]!
				normal: [f32(0), 0, 1]!
				uv1:    [f32(0), 0]!
			},
			neomys.PbrVertex{
				pos:    [f32(1), 1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 1]!
				normal: [f32(0), 0, 1]!
				uv1:    [f32(0), 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(-1), 1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 1]!
				normal: [f32(0), 0, 1]!
				uv1:    [f32(1), 1]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn shade(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	desc neomys.MaterialDesc) ![]u8 {
	return shade_model(mut renderer, mut view, mesh, desc, neomys.mat4_identity())
}

fn shade_model(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	desc neomys.MaterialDesc, model neomys.Mat4) ![]u8 {
	mut material := renderer.create_material(desc)!
	defer {
		renderer.destroy_material(mut material) or {}
	}
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(mesh, model, view_projection(), material)!
	renderer.end_view(mut view)!
	return renderer.tonemap_pixels(view, 0.0)
}

fn view_projection() neomys.Mat4 {
	camera := neomys.Camera{
		eye:    [f32(0), 0, 2]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	return neomys.mat4_mul(camera.projection(1.0), camera.view())
}
