module main

import math
import neomys

// HDR without PBR: the legacy lit scene renders into the HDR target, the AO pass runs after the
// scene, and the tonemap multiplies the AO image. This covers the tonemap AO path with a test. The
// AO-on frame is the second frame, so the old previous-depth path would still be white here; the
// current-frame path darkens the contact region on that frame.
const width = 320
const height = 240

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

fn plane() neomys.LitMesh {
	white := [f32(0.62), 0.64, 0.60, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-8.0), 0.0, -8.0]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(-8.0), 0.0, 8.0]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(8.0), 0.0, 8.0]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(8.0), 0.0, -8.0]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn draw_scene(mut renderer neomys.Renderer, mut view neomys.View, floor neomys.LitMeshHandle,
	cube neomys.LitMeshHandle, white neomys.Texture, vp neomys.Mat4, clear [4]f32) ![]u8 {
	view.clear = clear
	renderer.request_capture()!
	if !renderer.begin_view(mut view)! {
		return error('HDR tonemap SSAO frame did not start')
	}
	renderer.draw_lit_handle_textured(floor, neomys.mat4_identity(), vp, white)!
	renderer.draw_lit_handle_textured(cube, neomys.mat4_translate(0, 0.5, 0), vp, white)!
	renderer.end_view(mut view)!
	return renderer.capture()!
}

fn run() ! {
	mut window := neomys.create_window('neomys ssao hdr tonemap', width, height) or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			return
		}
		return err
	}
	defer {
		window.destroy()
	}
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		hdr:          true
		pbr:          false
		sample_count: 4
		ssao:         true
	})!
	defer {
		renderer.destroy()
	}
	expect(renderer.window_ssao_active(), 'HDR without PBR runs SSAO')!
	expect(renderer.window_samples() == 4, 'HDR SSAO needs the 4x scene target')!
	ao_w, ao_h := renderer.window_ssao_ao_size()
	expect(ao_w == width / 2 && ao_h == height / 2, 'HDR AO is half resolution by default')!

	mut view := renderer.create_window_view(neomys.ViewDesc{})!
	mut floor := renderer.upload_lit_mesh(plane())!
	defer {
		renderer.destroy_lit_mesh(mut floor) or {}
	}
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut cube) or {}
	}
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	view.set_ambient([f32(0.24), 0.26, 0.3]!)
	view.set_lights([neomys.directional_light([f32(-0.5), -0.8, -0.35]!, [
		f32(1.0),
		0.95,
		0.85,
	]!, 1.0)])!
	view.set_alpha_cutoff(0)!
	view.set_fog([f32(0.0), 0.0, 0.0]!, 0.0, 0.0)!

	eye := [f32(3.2), 2.8, 4.2]!
	target_point := [f32(0.0), 0.55, 0.0]!
	fov := f32(math.radians(50))
	aspect := f32(width) / f32(height)
	projection := neomys.mat4_perspective(fov, aspect, 0.1, 60.0)
	view_matrix := neomys.mat4_look_at(eye, target_point, [f32(0.0), 1.0, 0.0]!)
	vp := neomys.mat4_mul(projection, view_matrix)
	tan_half := f32(math.tan(f64(fov) * 0.5))
	clear := [f32(0.55), 0.68, 0.82, 1.0]!

	// Intensity 0 writes white into the AO image, so this frame is the unoccluded baseline.
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    0.6
		bias:      0.02
		intensity: 0.0
	})!
	renderer.set_window_ssao_camera(tan_half, aspect, 0.1, 60.0)!
	baseline := draw_scene(mut renderer, mut view, floor, cube, white, vp, clear)!
	expect(baseline.len == width * height * 4, 'HDR tonemap baseline is RGBA8')!

	// The next frame is the first AO-on frame. The old previous-depth path would read the other
	// frame slot's empty depth and leave this frame unoccluded; the current-frame path darkens it.
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    0.6
		bias:      0.02
		intensity: 0.9
	})!
	ssao := draw_scene(mut renderer, mut view, floor, cube, white, vp, clear)!
	expect(ssao.len == baseline.len, 'HDR tonemap AO capture has the same size')!

	mut darker := 0
	mut sum_before := i64(0)
	mut sum_after := i64(0)
	for i := 0; i < baseline.len; i += 4 {
		before := int(baseline[i]) + int(baseline[i + 1]) + int(baseline[i + 2])
		after := int(ssao[i]) + int(ssao[i + 1]) + int(ssao[i + 2])
		sum_before += before
		sum_after += after
		if after < before - 6 {
			darker++
		}
	}
	expect(darker > 200, 'HDR tonemap SSAO darkens the contact region: ${darker} pixels')!
	expect(sum_after < sum_before, 'HDR tonemap SSAO lowers frame brightness: ${sum_after} vs ${sum_before}')!
	println('ok: HDR tonemap SSAO darkened ${darker} pixels on the first AO frame')
}
