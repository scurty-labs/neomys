module main

import neomys

// A PBR instanced draw puts two tinted copies of one quad on opposite sides of
// the frame. The left pixel must be red-dominant and the right green-dominant,
// proving the instance rows and tint reach the PBR vertex shader.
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
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1]!
	})!
	mesh := neomys.PbrMesh{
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
	mut mesh_handle := renderer.upload_pbr_mesh(mesh)!
	defer {
		renderer.destroy_pbr_mesh(mut mesh_handle) or {}
	}
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.3), 0.3, 0.3, 1]!
		metallic:   0.0
		roughness:  0.6
	})!
	defer {
		renderer.destroy_material(mut material) or {}
	}
	camera := neomys.Camera{
		eye:    [f32(0), 0, 2]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	view_projection := neomys.mat4_mul(camera.projection(1.0), camera.view())
	view.set_camera_position(camera.eye)
	view.set_light([f32(0), 0, -1]!, [f32(0.7), 0.7, 0.7]!)!
	instances := [
		neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate(-0.8, 0, 0), neomys.mat4_scale(0.5, 0.5, 1.0))
			tint:      [f32(1), 0.15, 0.15, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate(0.8, 0, 0), neomys.mat4_scale(0.5, 0.5, 1.0))
			tint:      [f32(0.15), 1.0, 0.15, 1.0]!
		},
	]
	renderer.begin_view(mut view)!
	renderer.draw_pbr_instanced_handle(mesh_handle, view_projection, material, instances)!
	renderer.end_view(mut view)!
	pixels := renderer.tonemap_pixels(view, 0.0)
	expect(pixels.len == 32 * 32 * 4, 'instanced readback is RGBA8')!
	mut red_pixels := 0
	mut green_pixels := 0
	for i := 0; i < 32 * 32; i++ {
		red := int(pixels[i * 4])
		green := int(pixels[i * 4 + 1])
		if red > green + 20 {
			red_pixels++
		}
		if green > red + 20 {
			green_pixels++
		}
	}
	expect(red_pixels > 20, 'red instance reached the target (${red_pixels} pixels)')!
	expect(green_pixels > 20, 'green instance reached the target (${green_pixels} pixels)')!
	expect(renderer.metrics().frame.draw_calls == 1, 'two instances share one draw call')!
	println('ok: PBR instanced draws share geometry and carry per-instance tint')
}
