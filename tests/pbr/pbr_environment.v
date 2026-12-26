module main

import neomys
import os

// Phase 5: a generated white environment lights a white diffuse quad through SH9 irradiance and the
// split-sum specular path. The environment is created once, not per frame.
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
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	mut flat_normal := renderer.create_texture(1, 1, [u8(128), 128, 255, 255])!
	defer {
		renderer.destroy_texture(mut flat_normal) or {}
	}
	mut rough_orm := renderer.create_texture(1, 1, [u8(255), 255, 0, 255])!
	defer {
		renderer.destroy_texture(mut rough_orm) or {}
	}
	mut metal_orm := renderer.create_texture(1, 1, [u8(255), 128, 255, 255])!
	defer {
		renderer.destroy_texture(mut metal_orm) or {}
	}
	mut black := renderer.create_texture(1, 1, [u8(0), 0, 0, 255])!
	defer {
		renderer.destroy_texture(mut black) or {}
	}

	// A white furnace: uniform white sky, no direct light and no sun disc.
	view.set_sky_colors([f32(1), 1, 1]!, [f32(1), 1, 1]!, [f32(1), 1, 1]!)
	view.set_sky_params(0, 0, 0, 0)
	view.set_light([f32(0), 0, -1]!, [f32(0), 0, 0]!)!
	camera := neomys.Camera{
		eye:    [f32(0), 0, 2]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	view.set_camera_position(camera.eye)
	mut mesh := renderer.upload_pbr_mesh(quad())!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}

	mut environment := renderer.create_environment_from_sky(view, neomys.EnvironmentSettings{
		width:     32
		height:    16
		intensity: 1.0
	})!
	defer {
		renderer.destroy_environment(mut environment) or {}
	}
	renderer.set_environment(mut view, &environment)!
	expect(environment.max_lod == 5, '32x16 environment has the full six-level mip chain')!
	material := neomys.MaterialDesc{
		base_color:      [f32(1), 1, 1, 1]!
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: rough_orm.handle()
		occlusion_map:   white.handle()
		emissive_map:    black.handle()
		metallic:        0.0
		roughness:       1.0
	}
	furnace := shade(mut renderer, mut view, mesh, material)!
	center := (16 * 32 + 16) * 4
	expect(int(furnace[center]) > 150, 'white furnace lights a white diffuse quad')!
	expect(int(furnace[center]) < 256, 'white furnace stays in range')!

	// The lean shader variant keeps the IBL path and matches the general output.
	lean_material := neomys.MaterialDesc{
		base_color:      [f32(1), 1, 1, 1]!
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: rough_orm.handle()
		emissive_map:    black.handle()
		metallic:        0.0
		roughness:       1.0
	}
	general_ibl := shade(mut renderer, mut view, mesh, lean_material)!
	mut lean_light := neomys.directional_light([f32(0), 0, -1]!, [f32(0), 0, 0]!, 1.0)
	lean_light.casts_shadow = false
	view.set_lights([lean_light])!
	lean_ibl := shade(mut renderer, mut view, mesh, lean_material)!
	for channel in 0 .. 4 {
		difference := int(lean_ibl[center + channel]) - int(general_ibl[center + channel])
		expect(difference <= 1 && difference >= -1, 'lean shader keeps IBL output')!
	}
	view.set_light([f32(0), 0, -1]!, [f32(0), 0, 0]!)!

	// The BRDF LUT and prefiltered specular path: a smooth metal reflects the white furnace.
	metal := shade(mut renderer, mut view, mesh, neomys.MaterialDesc{
		base_color:      [f32(1), 1, 1, 1]!
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: metal_orm.handle()
		occlusion_map:   white.handle()
		emissive_map:    black.handle()
		metallic:        1.0
		roughness:       0.3
	})!
	expect(int(metal[center]) > 40, 'prefiltered specular and BRDF LUT light smooth metal')!

	// The environment binding is per-view: a view that never called set_environment keeps the black
	// fallback even while another view samples the furnace.
	mut plain_view := renderer.create_target_view(target, neomys.ViewDesc{})!
	plain_view.set_light([f32(0), 0, -1]!, [f32(0), 0, 0]!)!
	plain_view.set_camera_position(camera.eye)
	plain := shade(mut renderer, mut plain_view, mesh, material)!
	expect(int(plain[center]) < 8, 'a view without set_environment keeps the black fallback')!

	// Halving the environment intensity visibly darkens the result.
	mut dim := renderer.create_environment_from_sky(view, neomys.EnvironmentSettings{
		width:     16
		height:    8
		intensity: 0.5
	})!
	defer {
		renderer.destroy_environment(mut dim) or {}
	}
	renderer.set_environment(mut view, &dim)!
	dimmed := shade(mut renderer, mut view, mesh, material)!
	expect(int(dimmed[center]) < int(furnace[center]) * 9 / 10,
		'environment intensity scales the IBL contribution')!

	renderer.clear_environment(mut view)
	dark := shade(mut renderer, mut view, mesh, material)!
	expect(int(dark[center]) < 8, 'clear_environment removes indirect light')!

	// A Radiance HDR file goes through the same GPU prefilter and SH9 path. The fixture is an 8x4
	// RGBE image whose right half is linear (4.0, 0.5, 0.25) and whose left half is black, in the
	// old uncompressed scanline form. The RLE fixture below encodes the same pixels.
	hdr_lit := [u8(128), 16, 8, 131]!
	hdr_dark := [u8(0), 0, 0, 0]!
	hdr_path := os.join_path(os.temp_dir(), 'neomys_pbr_env_${os.getpid()}.hdr')
	mut hdr := '#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 4 +X 8\n'.bytes()
	for _ in 0 .. 4 {
		for x in 0 .. 8 {
			pixel := if x < 4 { hdr_dark } else { hdr_lit }
			for value in pixel {
				hdr << value
			}
		}
	}
	os.write_file_array(hdr_path, hdr)!
	defer {
		os.rm(hdr_path) or {}
	}
	mut hdr_environment := renderer.load_environment_hdr(hdr_path, neomys.EnvironmentSettings{
		width:  16
		height: 8
	})!
	defer {
		renderer.destroy_environment(mut hdr_environment) or {}
	}
	expect(hdr_environment.max_lod == 4, 'HDR environment has a complete mip chain')!
	renderer.set_environment(mut view, &hdr_environment)!
	hdr_shaded := shade(mut renderer, mut view, mesh, material)!
	expect(int(hdr_shaded[center]) > 100, 'HDR environment contributes diffuse IBL')!

	// The same pixels in new-style RLE scanlines exercise the decoder's run path. Each channel
	// plane is two runs: four dark texels followed by four lit texels.
	rle_path := os.join_path(os.temp_dir(), 'neomys_pbr_env_rle_${os.getpid()}.hdr')
	mut rle := '#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 4 +X 8\n'.bytes()
	for _ in 0 .. 4 {
		rle << u8(2)
		rle << u8(2)
		rle << u8(0)
		rle << u8(8)
		for c in 0 .. 4 {
			rle << u8(132)
			rle << hdr_dark[c]
			rle << u8(132)
			rle << hdr_lit[c]
		}
	}
	os.write_file_array(rle_path, rle)!
	defer {
		os.rm(rle_path) or {}
	}
	mut rle_environment := renderer.load_environment_hdr(rle_path, neomys.EnvironmentSettings{
		width:  16
		height: 8
	})!
	defer {
		renderer.destroy_environment(mut rle_environment) or {}
	}
	renderer.set_environment(mut view, &rle_environment)!
	rle_shaded := shade(mut renderer, mut view, mesh, material)!
	expect(int(rle_shaded[center]) > 100, 'RLE HDR environment decodes and lights PBR')!
	// Raw and RLE scanlines must decode to the same radiance. Comparing the SH9 coefficients from
	// the GPU base mip catches a channel-plane or scanline-order mixup that a uniform fixture
	// cannot see.
	for i in 0 .. 9 {
		for c in 0 .. 3 {
			delta := hdr_environment.irradiance[i][c] - rle_environment.irradiance[i][c]
			expect(delta < 0.01 && delta > -0.01, 'RLE HDR matches raw scanlines (${i}.${c})')!
		}
	}
	renderer.destroy_environment(mut rle_environment)!
	renderer.destroy_environment(mut hdr_environment)!

	// `view` still names the destroyed environment; the next frame binds the black fallback instead
	// of a freed descriptor set.
	after_destroy := shade(mut renderer, mut view, mesh, material)!
	expect(int(after_destroy[center]) < 8,
		'a view that outlives its environment falls back to black')!

	// A non-uniform image verifies both RGB decoding and scanline orientation. Only the top-right
	// quadrant is orange; a quad tilted so its center reflection lands at u=0.611, v=0.292 must
	// return orange. A vertical or horizontal orientation error would sample a black quadrant.
	nonuniform_path := os.join_path(os.temp_dir(), 'neomys_pbr_env_orientation_${os.getpid()}.hdr')
	mut nonuniform := '#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 8 +X 8\n'.bytes()
	for y in 0 .. 8 {
		for x in 0 .. 8 {
			if x >= 4 && y < 4 {
				// Linear (4.0, 0.5, 0.25).
				nonuniform << u8(128)
				nonuniform << u8(16)
				nonuniform << u8(8)
				nonuniform << u8(131)
			} else {
				nonuniform << u8(0)
				nonuniform << u8(0)
				nonuniform << u8(0)
				nonuniform << u8(0)
			}
		}
	}
	os.write_file_array(nonuniform_path, nonuniform)!
	defer {
		os.rm(nonuniform_path) or {}
	}
	mut orientation_environment := renderer.load_environment_hdr(nonuniform_path,
		neomys.EnvironmentSettings{
			width:     64
			height:    32
			intensity: 0.1
		})!
	defer {
		renderer.destroy_environment(mut orientation_environment) or {}
	}
	renderer.set_environment(mut view, &orientation_environment)!
	mut tilted := renderer.upload_pbr_mesh(tilted_quad())!
	defer {
		renderer.destroy_pbr_mesh(mut tilted) or {}
	}
	oriented := shade(mut renderer, mut view, tilted, neomys.MaterialDesc{
		base_color:      [f32(1), 1, 1, 1]!
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: metal_orm.handle()
		occlusion_map:   white.handle()
		emissive_map:    black.handle()
		metallic:        1.0
		roughness:       0.05
	})!
	red := int(oriented[center])
	green := int(oriented[center + 1])
	blue := int(oriented[center + 2])
	expect(red > 40, 'non-uniform HDR keeps the decoded RGB channels')!
	expect(green > 10 && blue > 5, 'non-uniform HDR keeps the decoded green and blue channels')!
	expect(green < red / 2 && blue < red / 2, 'HDR orientation samples the top-right quadrant')!
	renderer.destroy_environment(mut orientation_environment)!

	// A radiance above the half-float maximum must clamp instead of becoming infinity. The SH9
	// coefficients are public and come from the GPU base-mip readback, so they expose the decoded
	// value directly without adding a decoder API just for tests.
	huge_path := os.join_path(os.temp_dir(), 'neomys_pbr_env_huge_${os.getpid()}.hdr')
	mut huge := '#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 8 +X 8\n'.bytes()
	for _ in 0 .. 8 * 8 {
		huge << u8(255)
		huge << u8(255)
		huge << u8(255)
		huge << u8(255)
	}
	os.write_file_array(huge_path, huge)!
	defer {
		os.rm(huge_path) or {}
	}
	mut huge_environment := renderer.load_environment_hdr(huge_path, neomys.EnvironmentSettings{
		width:  8
		height: 4
	})!
	defer {
		renderer.destroy_environment(mut huge_environment) or {}
	}
	expect(huge_environment.irradiance[0][0] > 1000,
		'HDR radiance above the half range still contributes')!
	expect(huge_environment.irradiance[0][0] < 1_000_000,
		'HDR radiance clamps to the half-float range')!
	renderer.destroy_environment(mut huge_environment)!

	// Handler copies stay safe: destroying the original releases the renderer-owned resource, and a
	// copy can no longer be bound. A second destroy of the same handle is a no-op.
	environment_copy := environment
	renderer.destroy_environment(mut environment)!
	renderer.destroy_environment(mut environment)!
	mut stale_copy_rejected := false
	renderer.set_environment(mut view, &environment_copy) or { stale_copy_rejected = true }
	expect(stale_copy_rejected, 'a copied environment handle is stale after the resource is destroyed')!

	// The renderer owns environment textures. Destroying it with a live handle must release them, and
	// a later destroy on that stale handle must fail instead of touching a destroyed device or pool.
	mut owner := neomys.create_headless_renderer()!
	mut owner_target := owner.create_render_target(4, 4)!
	mut owner_view := owner.create_target_view(owner_target, neomys.ViewDesc{})!
	mut live := owner.create_environment_from_sky(owner_view, neomys.EnvironmentSettings{
		width:  8
		height: 4
	})!
	mut foreign_rejected := false
	renderer.set_environment(mut view, &live) or { foreign_rejected = true }
	expect(foreign_rejected, 'an environment handle is rejected by another renderer')!
	owner.destroy_render_target(mut owner_target)!
	owner.destroy()
	mut rejected := false
	owner.destroy_environment(mut live) or { rejected = true }
	expect(rejected, 'destroy_environment rejects a handle after renderer destroy')!

	println('ok: generated environment, SH9 irradiance and BRDF LUT light PBR')
}

fn tilted_quad() neomys.PbrMesh {
	// Normal (0.35, 0.35, 0.87) normalized. Its center reflection under the fixed camera is
	// (0.608, 0.608, 0.511), which maps to u=0.611, v=0.292 in an equirectangular image.
	normal := [f32(0.34967), 0.34967, 0.86917]!
	mut mesh := neomys.PbrMesh{
		vertices: [
			neomys.PbrVertex{
				pos:    [f32(-0.95668), -1.12425, 0.83716]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 0]!
				normal: normal
			},
			neomys.PbrVertex{
				pos:    [f32(1.26989), -1.12425, -0.05859]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 0]!
				normal: normal
			},
			neomys.PbrVertex{
				pos:    [f32(0.95668), 1.12425, -0.83716]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 1]!
				normal: normal
			},
			neomys.PbrVertex{
				pos:    [f32(-1.26989), 1.12425, 0.05859]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 1]!
				normal: normal
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
	neomys.generate_tangents(mut mesh)
	return mesh
}

fn quad() neomys.PbrMesh {
	mut mesh := neomys.PbrMesh{
		vertices: [
			neomys.PbrVertex{
				pos:    [f32(-1), -1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 0]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(1), -1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 0]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(1), 1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 1]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(-1), 1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 1]!
				normal: [f32(0), 0, 1]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
	neomys.generate_tangents(mut mesh)
	return mesh
}

fn shade(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	desc neomys.MaterialDesc) ![]u8 {
	mut material := renderer.create_material(desc)!
	defer {
		renderer.destroy_material(mut material) or {}
	}
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection(), material)!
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
