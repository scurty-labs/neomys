module main

import math
import neomys

// Window SSAO on the HDR/PBR path: a depth-only PBR prepass writes the current frame's 4x depth, the
// AO pass samples it, and the PBR shader multiplies the AO image into IBL only. Intensity 0 gives the
// unoccluded baseline. The tonemap gets a white image on this path.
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
			return error('HDR SSAO frame did not start')
		}
		renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection, material)!
		renderer.end_view(mut view)!
	}
	return renderer.capture()!
}

fn run() ! {
	mut window := neomys.create_window('neomys ssao hdr', 256, 192) or {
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
	expect(renderer.window_samples() == 4, 'HDR SSAO needs the 4x scene target')!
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
	view.set_light([f32(-0.4), -1.0, -0.6]!, [f32(1.0), 0.96, 0.88]!)!
	// Screen-space AO now darkens the IBL term, so the scene needs an environment to show it.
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
	renderer.set_window_ssao_camera(f32(math.tan(camera.fov_y * 0.5)), aspect, camera.near,
		camera.far)!

	on := draw(mut renderer, mut view, mesh, view_projection, material)!
	expect(on.len == 256 * 192 * 4, 'HDR SSAO capture is RGBA8')!

	// Intensity 0 writes 1.0 into the AO image, so the same scene and renderer give the baseline.
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    1.5
		bias:      0.03
		intensity: 0.0
		samples:   32
	})!
	off := draw(mut renderer, mut view, mesh, view_projection, material)!

	mut darker := 0
	mut sum_on := i64(0)
	mut sum_off := i64(0)
	for i := 0; i < on.len; i += 4 {
		lum_on := int(on[i]) + int(on[i + 1]) + int(on[i + 2])
		lum_off := int(off[i]) + int(off[i + 1]) + int(off[i + 2])
		sum_on += lum_on
		sum_off += lum_off
		if lum_on + 3 < lum_off {
			darker++
		}
	}
	expect(darker > 400, 'HDR SSAO darkens the crease: ${darker} darker pixels')!
	expect(sum_on < sum_off, 'HDR SSAO lowers the frame brightness: ${sum_on} vs ${sum_off}')!

	// A resize rebuilds the HDR AO images and the tonemap sets that point at them.
	window.resize(160, 120)
	renderer.resize(160, 120)!
	resized := draw(mut renderer, mut view, mesh, view_projection, material)!
	expect(resized.len == 160 * 120 * 4, 'HDR SSAO capture follows a resize')!
	println('ok: HDR SSAO darkened ${darker} pixels, ${ao_w}x${ao_h} AO image, resize ok')

	renderer.destroy_pbr_mesh(mut mesh) or {}
	renderer.destroy_material(mut material) or {}
	renderer.destroy_environment(mut environment) or {}
	renderer.destroy()
	window.destroy()

	// Without 4x MSAA the HDR path logs and runs without AO, like the legacy path.
	mut fallback_window := neomys.create_window('neomys ssao hdr fallback', 160, 120)!
	mut fallback := neomys.create_renderer_with_options(fallback_window, neomys.RendererOptions{
		sample_count: 1
		ssao:         true
		pbr:          true
	})!
	expect(!fallback.window_ssao_active(), 'HDR SSAO falls back without 4x MSAA')!
	mut fallback_view := fallback.create_window_view(neomys.ViewDesc{})!
	fallback.request_capture()!
	if !fallback.begin_view(mut fallback_view)! {
		return error('HDR SSAO fallback frame did not start')
	}
	fallback.end_view(mut fallback_view)!
	fallback_pixels := fallback.capture()!
	expect(fallback_pixels.len == 160 * 120 * 4, 'HDR SSAO fallback frame captures')!
	fallback.destroy()
	fallback_window.destroy()
	println('ok: HDR SSAO falls back without 4x MSAA')
}
