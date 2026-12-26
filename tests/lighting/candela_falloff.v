module main

import neomys

// Physical candela lights use inverse-square falloff with a range window. Two renders that should
// have the same illuminance must match: a light four times brighter at twice the distance gives the
// same pixel. Arbitrary-unit lights keep the legacy polynomial, checked with the same pairing and
// the intensity that the polynomial predicts.
const width = 64
const height = 64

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
	mut target := renderer.create_render_target_with_options(width, height,
		neomys.RenderTargetOptions{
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
	mut rough := renderer.create_texture(1, 1, [u8(255), 255, 0, 255])!
	defer {
		renderer.destroy_texture(mut rough) or {}
	}
	mut black := renderer.create_texture(1, 1, [u8(0), 0, 0, 255])!
	defer {
		renderer.destroy_texture(mut black) or {}
	}
	mut mesh := renderer.upload_pbr_mesh(quad())!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}
	view.set_sky_params(0, 0, 0, 0)
	view.set_ambient([f32(0.0), 0.0, 0.0]!)
	view.set_camera_position([f32(0.0), 0.0, 0.0]!)
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color:      [f32(1.0), 1.0, 1.0, 1.0]!
		base_color_map:  white.handle()
		normal_map:      flat_normal.handle()
		metal_rough_map: rough.handle()
		occlusion_map:   white.handle()
		emissive_map:    black.handle()
		metallic:        0.0
		roughness:       1.0
	})!
	defer {
		renderer.destroy_material(mut material) or {}
	}

	// Candela: 1000 cd at 2 m and 4000 cd at 4 m give the same illuminance. A plain 1000 cd at
	// 4 m must be visibly darker, so the pair cannot pass by a flat frame.
	near := shoot(mut renderer, mut view, mesh, material, point_candela(1000.0, 50.0), 2.0)!
	far := shoot(mut renderer, mut view, mesh, material, point_candela(4000.0, 50.0), 4.0)!
	plain_far := shoot(mut renderer, mut view, mesh, material, point_candela(1000.0, 50.0), 4.0)!
	expect(close_color(near, far), 'candela falloff does not scale as the inverse square')!
	expect(color_diff(near, plain_far) > 20, 'the inverse-square pair is too dim to test')!

	// Arbitrary units keep the legacy polynomial. With range 10 its value at 2 m is 2.5443 times
	// its value at 4 m, so a 2.5443 times brighter light at 4 m must match the 2 m render.
	poly_near := shoot(mut renderer, mut view, mesh, material, point_arbitrary(1.0, 10.0), 2.0)!
	poly_far := shoot(mut renderer, mut view, mesh, material, point_arbitrary(2.5443, 10.0), 4.0)!
	expect(close_color(poly_near, poly_far), 'arbitrary lights no longer use the polynomial falloff')!

	println('ok: candela lights use inverse-square falloff and arbitrary lights keep the polynomial')
}

fn point_candela(intensity f32, range f32) neomys.Light {
	mut light := neomys.point_light([f32(0.0), 0.0, 0.0]!, [f32(1.0), 1.0, 1.0]!, intensity, range)
	light.units = .candela
	return light
}

fn point_arbitrary(intensity f32, range f32) neomys.Light {
	return neomys.point_light([f32(0.0), 0.0, 0.0]!, [f32(1.0), 1.0, 1.0]!, intensity, range)
}

fn shoot(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	material neomys.Material, light neomys.Light, distance f32) ![]u8 {
	view.set_lights([light])!
	camera := neomys.Camera{
		eye:    [f32(0.0), 0.0, 0.0]!
		target: [f32(0.0), 0.0, -1.0]!
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  1.0
		near:   0.05
		far:    20.0
	}
	view_projection := neomys.mat4_mul(camera.projection(f32(width) / f32(height)),
		camera.view())
	view.set_camera_position(camera.eye)
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(mesh, neomys.mat4_translate(0.0, 0.0, -distance), view_projection,
		material)!
	renderer.end_view(mut view)!
	pixels := renderer.tonemap_pixels(view, 0.0)
	center := (height / 2 * width + width / 2) * 4
	return pixels[center..center + 4].clone()
}

fn close_color(a []u8, b []u8) bool {
	return color_diff(a, b) <= 2
}

fn color_diff(a []u8, b []u8) int {
	mut diff := 0
	for i in 0 .. 3 {
		d := if a[i] > b[i] { int(a[i]) - int(b[i]) } else { int(b[i]) - int(a[i]) }
		if d > diff {
			diff = d
		}
	}
	return diff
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
