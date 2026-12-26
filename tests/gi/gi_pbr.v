module main

import neomys

// Headless PBR GI checks: descriptor set 4 sampling, indirect-only debug output, per-view binding,
// strength scaling, lean/instanced/masked/blend pipeline variants, fallback after volume destroy and
// handle validation.

fn expect(ok bool, what string) {
	if !ok {
		panic(what)
	}
}

fn expect_error(failed bool, what string) ! {
	if !failed {
		return error('expected an error: ${what}')
	}
}

fn gi_desc() neomys.GiVolumeDesc {
	return neomys.GiVolumeDesc{
		bounds_min: [f32(-0.2), -0.2, -0.2]!
		bounds_max: [f32(0.2), 0.2, 0.2]!
		grid_x:     1
		grid_y:     1
		grid_z:     1
	}
}

// A red emissive wall at z = 1 facing the probe at the origin. A white quad at z = 0 with normal
// +Z gets red indirect light from the probe map, with no direct light, environment or emission.
fn red_wall() []neomys.GiTriangle {
	zero := [f32(0.0), 0.0, 0.0]!
	red := [f32(1.0), 0.0, 0.0]!
	return [
		neomys.GiTriangle{
			a:        [f32(-2.0), -2.0, 1.0]!
			b:        [f32(2.0), -2.0, 1.0]!
			c:        [f32(2.0), 2.0, 1.0]!
			albedo:   zero
			emission: red
		},
		neomys.GiTriangle{
			a:        [f32(-2.0), -2.0, 1.0]!
			b:        [f32(2.0), 2.0, 1.0]!
			c:        [f32(-2.0), 2.0, 1.0]!
			albedo:   zero
			emission: red
		},
	]
}

fn quad_mesh() neomys.PbrMesh {
	mut mesh := neomys.PbrMesh{
		vertices: [
			neomys.PbrVertex{
				pos:    [f32(-1.0), -1.0, 0.0]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.PbrVertex{
				pos:    [f32(1.0), -1.0, 0.0]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.PbrVertex{
				pos:    [f32(1.0), 1.0, 0.0]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.PbrVertex{
				pos:    [f32(-1.0), 1.0, 0.0]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
	neomys.generate_tangents(mut mesh)
	return mesh
}

fn view_projection() neomys.Mat4 {
	camera := neomys.Camera{
		eye:    [f32(0.0), 0.0, 2.0]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	return neomys.mat4_mul(camera.projection(1.0), camera.view())
}

fn shade(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	material neomys.Material) ![]u8 {
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection(), material)!
	renderer.end_view(mut view)!
	return renderer.tonemap_pixels(view, 0.0)
}

fn assert_red(pixels []u8, what string) {
	center := (16 * 32 + 16) * 4
	red := int(pixels[center])
	green := int(pixels[center + 1])
	blue := int(pixels[center + 2])
	expect(red > 40, '${what}: center must be red, got ${red},${green},${blue}')
	expect(green < 8 && blue < 8, '${what}: red bounce must stay red, got ${red},${green},${blue}')
}

fn assert_black(pixels []u8, what string) {
	center := (16 * 32 + 16) * 4
	red := int(pixels[center])
	green := int(pixels[center + 1])
	blue := int(pixels[center + 2])
	expect(red < 8 && green < 8 && blue < 8,
		'${what}: center must stay black, got ${red},${green},${blue}')
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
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
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	camera := neomys.Camera{
		eye:    [f32(0.0), 0.0, 2.0]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	view.set_camera_position(camera.eye)
	view.set_light([f32(0.0), 0.0, -1.0]!, [f32(0.0), 0.0, 0.0]!)!
	mut mesh := renderer.upload_pbr_mesh(quad_mesh())!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(1.0), 1.0, 1.0, 1.0]!
		metallic:   0.0
		roughness:  1.0
	})!
	defer {
		renderer.destroy_material(mut material) or {}
	}

	// Baseline: no GI volume bound, so descriptor set 4 is the zero fallback and the dark scene
	// stays black. Creating and updating a volume without binding it must not change this.
	baseline := shade(mut renderer, mut view, mesh, material)!
	assert_black(baseline, 'PBR with GI off')
	mut gi := renderer.create_gi_volume(red_wall(), gi_desc())!
	expect(renderer.update_gi_volume(mut gi, []neomys.Light{}, 0)! == 1,
		'GI volume update must evaluate its single probe')
	unbound := shade(mut renderer, mut view, mesh, material)!
	for i in 0 .. baseline.len {
		expect(unbound[i] == baseline[i], 'a live but unbound GI volume must not change pixels')
	}

	// Binding the volume adds the red bounce to normal PBR shading.
	renderer.set_gi_volume(mut view, &gi)!
	lit := shade(mut renderer, mut view, mesh, material)!
	assert_red(lit, 'PBR diffuse GI term')

	// Indirect-only debug output shows the same bounce while direct light is present.
	view.set_light([f32(0.0), 0.0, -1.0]!, [f32(0.5), 0.5, 0.5]!)!
	view.set_gi_debug(true)
	debug_lit := shade(mut renderer, mut view, mesh, material)!
	assert_red(debug_lit, 'GI debug output')
	for channel in 0 .. 3 {
		center := (16 * 32 + 16) * 4
		diff := int(debug_lit[center + channel]) - int(lit[center + channel])
		expect(diff <= 2 && diff >= -2,
			'GI debug must match the GI-only bounce in this dark scene (channel ${channel})')
	}
	view.set_light([f32(0.0), 0.0, -1.0]!, [f32(0.0), 0.0, 0.0]!)!

	// The binding is per-view: a second view without set_gi_volume keeps the zero fallback even
	// with debug on, and binding then clearing the volume toggles the GI output for that view.
	mut plain_view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	plain_view.set_camera_position(camera.eye)
	plain_view.set_light([f32(0.0), 0.0, -1.0]!, [f32(0.0), 0.0, 0.0]!)!
	plain_view.set_gi_debug(true)
	assert_black(shade(mut renderer, mut plain_view, mesh, material)!,
		'per-view fallback without set_gi_volume')
	renderer.set_gi_volume(mut plain_view, &gi)!
	assert_red(shade(mut renderer, mut plain_view, mesh, material)!, 'per-view GI binding')
	renderer.clear_gi_volume(mut plain_view)
	assert_black(shade(mut renderer, mut plain_view, mesh, material)!, 'clear_gi_volume')

	// Strength scales the indirect term; zero disables it, and invalid values are rejected.
	view.set_gi_debug(true)
	view.set_gi_strength(0.0)!
	assert_black(shade(mut renderer, mut view, mesh, material)!, 'GI strength 0')
	view.set_gi_strength(1.0)!
	assert_red(shade(mut renderer, mut view, mesh, material)!, 'GI strength restored')
	mut bad_strength := false
	view.set_gi_strength(-1.0) or { bad_strength = true }
	expect_error(bad_strength, 'negative GI strength')!
	view.set_gi_strength(1.0)!

	// Lean shader variant (one shadowless directional light) samples GI set 4 too.
	mut lean_light := neomys.directional_light([f32(0.0), 0.0, -1.0]!, [f32(0.0), 0.0, 0.0]!, 1.0)
	lean_light.casts_shadow = false
	view.set_lights([lean_light])!
	assert_red(shade(mut renderer, mut view, mesh, material)!, 'PBR lean GI path')
	view.set_light([f32(0.0), 0.0, -1.0]!, [f32(0.0), 0.0, 0.0]!)!

	// Instanced, masked and blended standard pipelines all bind GI set 4.
	renderer.begin_view(mut view)!
	renderer.draw_pbr_instanced_handle(mesh, view_projection(), material, [
		neomys.Instance{
			transform: neomys.mat4_identity()
			tint:      [f32(1.0), 1.0, 1.0, 1.0]!
		},
	])!
	renderer.end_view(mut view)!
	assert_red(renderer.tonemap_pixels(view, 0.0), 'PBR instanced GI path')

	mut masked_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(1.0), 1.0, 1.0, 1.0]!
		metallic:   0.0
		roughness:  1.0
		alpha_mode: .mask
	})!
	assert_red(shade(mut renderer, mut view, mesh, masked_material)!, 'PBR masked GI path')
	renderer.destroy_material(mut masked_material)!

	mut blend_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(1.0), 1.0, 1.0, 1.0]!
		metallic:   0.0
		roughness:  1.0
		alpha_mode: .blend
	})!
	assert_red(shade(mut renderer, mut view, mesh, blend_material)!, 'PBR blend GI path')
	renderer.destroy_material(mut blend_material)!

	// Foreign handles are rejected by another renderer and stay valid for their owner.
	mut other := neomys.create_headless_renderer()!
	mut other_target := other.create_render_target(4, 4)!
	mut other_view := other.create_target_view(other_target, neomys.ViewDesc{})!
	mut foreign := gi
	mut rejected := false
	other.set_gi_volume(mut other_view, &gi) or { rejected = true }
	expect_error(rejected, 'another renderer rejecting set_gi_volume')!
	rejected = false
	other.destroy_gi_volume(mut foreign) or { rejected = true }
	expect_error(rejected, 'another renderer rejecting destroy_gi_volume')!
	assert_red(shade(mut renderer, mut view, mesh, material)!, 'volume still valid after foreign reject')
	other.destroy_render_target(mut other_target)!
	other.destroy()

	// Destroying the bound volume makes the view fall back to the zero set, and a stale handle
	// copy can no longer be bound.
	gi_copy := gi
	renderer.destroy_gi_volume(mut gi)!
	renderer.destroy_gi_volume(mut gi)!
	assert_black(shade(mut renderer, mut view, mesh, material)!,
		'a view that outlives its GI volume falls back to zero')
	rejected = false
	renderer.set_gi_volume(mut view, &gi_copy) or { rejected = true }
	expect_error(rejected, 'binding a stale GI volume copy')!
	rejected = false
	renderer.set_gi_volume(mut view, &gi) or { rejected = true }
	expect_error(rejected, 'binding a destroyed GI volume')!

	// Renderer destruction releases live volumes; later destroy on the stale handle fails.
	mut owner := neomys.create_headless_renderer()!
	mut owner_target := owner.create_render_target(4, 4)!
	mut owner_volume := owner.create_gi_volume(red_wall(), gi_desc())!
	owner.destroy_render_target(mut owner_target)!
	owner.destroy()
	rejected = false
	owner.destroy_gi_volume(mut owner_volume) or { rejected = true }
	expect_error(rejected, 'destroy_gi_volume after renderer destroy')!

	println('ok: PBR samples GI set 4 with blend, strength, debug, per-view fallback and all variants')
}
