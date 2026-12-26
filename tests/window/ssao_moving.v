module main

import math
import neomys

// Window SSAO on the HDR/PBR path must use the current frame's depth. The test renders a crease from
// camera A for several frames, moves to camera B, and captures the first B frame. It then renders B
// for several more frames and captures again. With current-frame AO the two B images match; with the
// old previous-frame AO the first B frame still carries A's occlusion and differs.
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

fn scene_mesh() neomys.PbrMesh {
	return neomys.PbrMesh{
		vertices: [
			// Floor, y = -1, normal up.
			neomys.PbrVertex{
				pos:    [f32(-3), -1, 3]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 0]!
				normal: [f32(0), 1, 0]!
			},
			neomys.PbrVertex{
				pos:    [f32(3), -1, 3]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 0]!
				normal: [f32(0), 1, 0]!
			},
			neomys.PbrVertex{
				pos:    [f32(3), -1, -3]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 1]!
				normal: [f32(0), 1, 0]!
			},
			neomys.PbrVertex{
				pos:    [f32(-3), -1, -3]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 1]!
				normal: [f32(0), 1, 0]!
			},
			// Wall, z = -3, normal toward the camera.
			neomys.PbrVertex{
				pos:    [f32(-3), -1, -3]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 0]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(3), -1, -3]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 0]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(3), 3, -3]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 1]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(-3), 3, -3]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 1]!
				normal: [f32(0), 0, 1]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]
	}
}

// A masked card in front of the wall exercises the masked depth prepass: its material uses the
// alpha-test pipeline, so the prepass must run the material fragment shader with colour writes off.
fn masked_card_mesh() neomys.PbrMesh {
	return neomys.PbrMesh{
		vertices: [
			neomys.PbrVertex{
				pos:    [f32(-0.6), -1, -2]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 0]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(0.6), -1, -2]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 0]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(0.6), 1.5, -2]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 1]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(-0.6), 1.5, -2]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 1]!
				normal: [f32(0), 0, 1]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn camera(eye [3]f32) neomys.Camera {
	return neomys.Camera{
		eye:    eye
		target: [f32(0), 0.0, -3.0]!
		up:     [f32(0), 1, 0]!
		fov_y:  0.9
		near:   0.1
		far:    20.0
	}
}

fn draw_frame(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	view_projection neomys.Mat4, material neomys.Material, card neomys.PbrMeshHandle,
	card_material neomys.Material, capture bool) ![]u8 {
	if capture {
		renderer.request_capture()!
	}
	mut started := false
	for _ in 0 .. 3 {
		if renderer.begin_view(mut view)! {
			started = true
			break
		}
	}
	if !started {
		return error('moving-camera SSAO frame did not start')
	}
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection, material)!
	renderer.draw_pbr_handle(card, neomys.mat4_identity(), view_projection, card_material)!
	renderer.end_view(mut view)!
	if capture {
		return renderer.capture()!
	}
	return []u8{}
}

fn run() ! {
	mut window := neomys.create_window('neomys ssao moving camera', 256, 192) or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			return
		}
		return err
	}
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		sample_count: 4
		ssao:         true
		pbr:          true
	})!
	expect(renderer.window_ssao_active(), 'moving-camera SSAO needs the HDR AO path')!

	mut view := renderer.create_window_view(neomys.ViewDesc{})!
	mut mesh := renderer.upload_pbr_mesh(scene_mesh())!
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.55), 0.55, 0.55, 1]!
		metallic:   0.0
		roughness:  0.85
	})!
	mut card := renderer.upload_pbr_mesh(masked_card_mesh())!
	mut card_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.8), 0.2, 0.2, 1]!
		metallic:   0.0
		roughness:  0.7
		alpha_mode: .mask
	})!
	aspect := f32(256) / f32(192)
	camera_a := camera([f32(1.6), 0.8, 1.6]!)
	camera_b := camera([f32(-1.6), 0.8, 1.6]!)
	view_a := neomys.mat4_mul(camera_a.projection(aspect), camera_a.view())
	view_b := neomys.mat4_mul(camera_b.projection(aspect), camera_b.view())
	view.set_light([f32(-0.4), -1.0, -0.6]!, [f32(1.0), 0.96, 0.88]!)!
	mut environment := renderer.create_environment_from_sky(view, neomys.EnvironmentSettings{
		intensity: 1.0
	})!
	renderer.set_environment(mut view, &environment)!
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    1.5
		bias:      0.03
		intensity: 1.0
		samples:   32
	})!
	renderer.set_window_ssao_camera(f32(math.tan(camera_a.fov_y * 0.5)), aspect, camera_a.near,
		camera_a.far)!

	// Fill both frame slots with camera A's depth.
	view.set_camera_position(camera_a.eye)
	for _ in 0 .. 3 {
		draw_frame(mut renderer, mut view, mesh, view_a, material, card, card_material, false)!
	}

	// Move to B and capture the first frame. A stale AO image would still hold A's occlusion.
	view.set_camera_position(camera_b.eye)
	single := draw_frame(mut renderer, mut view, mesh, view_b, material, card, card_material, true)!
	expect(single.len == 256 * 192 * 4, 'moving-camera capture is RGBA8')!

	// Three more B frames make the previous-frame AO path converge on B. The current-frame path
	// already matches this image on the first B frame.
	mut warm := []u8{}
	for frame in 0 .. 3 {
		warm = draw_frame(mut renderer, mut view, mesh, view_b, material, card, card_material,
			frame == 2)!
	}
	expect(warm.len == single.len, 'warm capture has the same size')!

	mut changed := 0
	mut max_delta := 0
	for i := 0; i < single.len; i += 4 {
		delta := math.abs(int(single[i]) - int(warm[i])) +
			math.abs(int(single[i + 1]) - int(warm[i + 1])) +
			math.abs(int(single[i + 2]) - int(warm[i + 2]))
		if delta > 12 {
			changed++
		}
		if delta > max_delta {
			max_delta = delta
		}
	}
	expect(changed < 40, 'first frame at the new camera matches the settled frame: ${changed} pixels changed, max ${max_delta}')!

	// The same B frame with AO disabled proves the comparison is not between two blank images.
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    1.5
		bias:      0.03
		intensity: 0.0
		samples:   32
	})!
	off := draw_frame(mut renderer, mut view, mesh, view_b, material, card, card_material, true)!
	mut darker := 0
	for i := 0; i < single.len; i += 4 {
		lum_on := int(single[i]) + int(single[i + 1]) + int(single[i + 2])
		lum_off := int(off[i]) + int(off[i + 1]) + int(off[i + 2])
		if lum_on + 3 < lum_off {
			darker++
		}
	}
	expect(darker > 400, 'moving-camera SSAO darkens the crease at B: ${darker} pixels')!
	println('ok: moving-camera SSAO matched the settled frame (${changed} pixels changed) and darkened ${darker} pixels')

	renderer.destroy_pbr_mesh(mut mesh) or {}
	renderer.destroy_pbr_mesh(mut card) or {}
	renderer.destroy_material(mut material) or {}
	renderer.destroy_material(mut card_material) or {}
	renderer.destroy_environment(mut environment) or {}
	renderer.destroy()
	window.destroy()
}
