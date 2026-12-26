module main

import math
import neomys

// Screen-space AO on the HDR/PBR window path must darken only the image-based light. The first
// scene is lit by the environment alone: AO on must darken the floor/wall crease. The second scene
// clears the environment and uses one sun: AO on must leave it unchanged, because the direct term
// does not sample the AO image.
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

fn draw(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	view_projection neomys.Mat4, material neomys.Material) ![]u8 {
	// The HDR PBR path records a current-frame depth prepass before AO, so every frame has AO. The
	// third frame is captured after the frame slots have warmed up.
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	for frame in 0 .. 3 {
		if frame == 2 {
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
			return error('SSAO IBL frame did not start')
		}
		renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection, material)!
		renderer.end_view(mut view)!
	}
	return renderer.capture()!
}

fn darker_count(on []u8, off []u8) int {
	mut darker := 0
	for i := 0; i < on.len; i += 4 {
		lum_on := int(on[i]) + int(on[i + 1]) + int(on[i + 2])
		lum_off := int(off[i]) + int(off[i + 1]) + int(off[i + 2])
		if lum_on + 3 < lum_off {
			darker++
		}
	}
	return darker
}

fn run() ! {
	// This part needs no display: the AO image is half the window unless full resolution is asked.
	half_w, half_h := neomys.window_ao_extent(1280, 720, false)
	full_w, full_h := neomys.window_ao_extent(1280, 720, true)
	expect(half_w == 640 && half_h == 360, 'default window AO is half resolution')!
	expect(full_w == 1280 && full_h == 720, 'full_resolution keeps the window size')!
	mut window := neomys.create_window('neomys ssao ibl', 256, 192) or {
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
	expect(renderer.window_ssao_active(), 'PBR window mode runs SSAO on the HDR scene')!
	ao_w, ao_h := renderer.window_ssao_ao_size()
	expect(ao_w == 128 && ao_h == 96, 'HDR SSAO runs at half resolution by default')!

	mut view := renderer.create_window_view(neomys.ViewDesc{})!
	mut mesh := renderer.upload_pbr_mesh(scene_mesh())!
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.55), 0.55, 0.55, 1]!
		metallic:   0.0
		roughness:  0.85
	})!
	camera := neomys.Camera{
		eye:    [f32(1.6), 0.8, 1.6]!
		target: [f32(0), 0.0, -3.0]!
		up:     [f32(0), 1, 0]!
		fov_y:  0.9
		near:   0.1
		far:    20.0
	}
	aspect := f32(256) / f32(192)
	view_projection := neomys.mat4_mul(camera.projection(aspect), camera.view())
	view.set_camera_position(camera.eye)
	renderer.set_window_ssao_camera(f32(math.tan(camera.fov_y * 0.5)), aspect, camera.near,
		camera.far)!

	// IBL only: no direct lights, one sky environment. AO must darken the crease.
	mut environment := renderer.create_environment_from_sky(view, neomys.EnvironmentSettings{
		intensity: 1.0
	})!
	renderer.set_environment(mut view, &environment)!
	view.set_lights([])!
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    1.5
		bias:      0.03
		intensity: 1.0
		samples:   32
	})!
	ibl_on := draw(mut renderer, mut view, mesh, view_projection, material)!
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    1.5
		bias:      0.03
		intensity: 0.0
		samples:   32
	})!
	ibl_off := draw(mut renderer, mut view, mesh, view_projection, material)!
	ibl_darker := darker_count(ibl_on, ibl_off)
	expect(ibl_darker > 300, 'AO must darken the IBL crease: ${ibl_darker} pixels')!

	// Direct only: clear the environment and light the scene with one sun. AO must not change it.
	renderer.clear_environment(mut view)
	view.set_lights([
		neomys.directional_light([f32(-0.4), -1.0, -0.6]!, [f32(1.0), 0.96, 0.88]!, 1.0),
	])!
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    1.5
		bias:      0.03
		intensity: 1.0
		samples:   32
	})!
	direct_on := draw(mut renderer, mut view, mesh, view_projection, material)!
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    1.5
		bias:      0.03
		intensity: 0.0
		samples:   32
	})!
	direct_off := draw(mut renderer, mut view, mesh, view_projection, material)!
	direct_darker := darker_count(direct_on, direct_off)
	expect(direct_darker < 20, 'AO must not darken direct light: ${direct_darker} pixels')!

	renderer.destroy_pbr_mesh(mut mesh) or {}
	renderer.destroy_material(mut material) or {}
	renderer.destroy_environment(mut environment) or {}
	renderer.destroy()
	window.destroy()
	println('ok: IBL AO darkened ${ibl_darker} pixels; direct light changed ${direct_darker}')

	// Without 4x MSAA the HDR path logs and runs without AO.
	mut fallback_window := neomys.create_window('neomys ssao ibl fallback', 160, 120)!
	mut fallback := neomys.create_renderer_with_options(fallback_window, neomys.RendererOptions{
		sample_count: 1
		ssao:         true
		pbr:          true
	})!
	expect(!fallback.window_ssao_active(), 'HDR SSAO falls back without 4x MSAA')!
	mut fallback_view := fallback.create_window_view(neomys.ViewDesc{})!
	fallback.request_capture()!
	if !fallback.begin_view(mut fallback_view)! {
		return error('SSAO IBL fallback frame did not start')
	}
	fallback.end_view(mut fallback_view)!
	fallback_pixels := fallback.capture()!
	expect(fallback_pixels.len == 160 * 120 * 4, 'SSAO IBL fallback frame captures')!
	fallback.destroy()
	fallback_window.destroy()
	println('ok: SSAO IBL falls back without 4x MSAA')
}
