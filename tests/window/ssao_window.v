module main

import math
import neomys

// Regression coverage for the window SSAO path. It checks three things:
//   * a swapchain that cannot provide 4x MSAA still renders when SSAO is requested;
//   * the window pass darkens contact regions of a scene drawn straight into the swapchain;
//   * the darkening is contiguous, so a noisy per-pixel AO does not come back unnoticed.
// The scene is drawn twice with the same camera: once with intensity 0 (AO is a multiply by one, so
// it matches the plain scene) and once with intensity 0.9.

const width = 320
const height = 240

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	check_fallback()!
	check_ssao()!
	println('ok: window SSAO darkened pixels, stayed contiguous and fell back cleanly')
}

fn check_fallback() ! {
	mut window := neomys.create_window('neomys ssao fallback', 160, 120) or {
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
		sample_count: 1
		ssao:         true
	})!
	defer {
		renderer.destroy()
	}
	mut wview := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.1), 0.2, 0.3, 1.0]!
	})!
	if renderer.window_ssao_active() {
		return error('window SSAO is active on a single-sample swapchain')
	}
	// The nature scene calls these unconditionally, so a requested-but-unavailable pass must accept
	// them instead of failing the frame.
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    0.6
		bias:      0.02
		intensity: 0.9
	})!
	renderer.set_window_ssao_camera(0.6, 1.3, 0.1, 60.0)!
	renderer.request_capture()!
	if !renderer.begin_view(mut wview)! {
		return error('fallback renderer did not start a frame')
	}
	renderer.end_view(mut wview)!
	pixels := renderer.capture()!
	if pixels.len != 160 * 120 * 4 {
		return error('fallback capture returned ${pixels.len} bytes')
	}
}

fn check_ssao() ! {
	mut window := neomys.create_window('neomys window ssao', width, height)!
	defer {
		window.destroy()
	}
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		sample_count: 4
		ssao:         true
	})!
	defer {
		renderer.destroy()
	}
	// The sample count is checked against the shader's kernel before it is stored.
	mut bad_samples := ''
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:  0.6
		bias:    0.02
		samples: 0
	}) or { bad_samples = err.str() }
	if !bad_samples.contains('samples between 1 and 32') {
		return error('out-of-range AO samples are rejected: "${bad_samples}"')
	}
	// NaN fails every comparison, so it has to be rejected here, before it reaches the shader kernel.
	mut bad_radius := ''
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius: f32(math.sqrt(-1.0))
		bias:   0.02
	}) or { bad_radius = err.str() }
	if !bad_radius.contains('positive radius') {
		return error('NaN AO radius is rejected: "${bad_radius}"')
	}
	if !renderer.window_ssao_active() {
		println('note: 4x MSAA unavailable, window SSAO path not exercised')
		return
	}
	// The default pass is half resolution.
	default_ao_w, default_ao_h := renderer.window_ssao_ao_size()
	if default_ao_w != width / 2 || default_ao_h != height / 2 {
		return error('default AO image is ${default_ao_w}x${default_ao_h}, expected ${width / 2}x${height / 2}')
	}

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

	mut wview := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.55), 0.68, 0.82, 1.0]!
	})!
	wview.set_ambient([f32(0.24), 0.26, 0.3]!)
	wview.set_lights([neomys.directional_light([f32(-0.5), -0.8, -0.35]!, [
		f32(1.0),
		0.95,
		0.85,
	]!, 1.0)])!
	wview.set_alpha_cutoff(0)!
	wview.set_fog([f32(0.0), 0.0, 0.0]!, 0.0, 0.0)!

	eye := [f32(3.2), 2.8, 4.2]!
	target_point := [f32(0.0), 0.55, 0.0]!
	fov := f32(math.radians(50))
	aspect := f32(width) / f32(height)
	projection := neomys.mat4_perspective(fov, aspect, 0.1, 60.0)
	view := neomys.mat4_look_at(eye, target_point, [f32(0.0), 1.0, 0.0]!)
	vp := neomys.mat4_mul(projection, view)
	tan_half := f32(math.tan(f64(fov) * 0.5))
	clear := [f32(0.55), 0.68, 0.82, 1.0]!

	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    0.6
		bias:      0.02
		intensity: 0.0
	})!
	renderer.set_window_ssao_camera(tan_half, aspect, 0.1, 60.0)!
	baseline := draw_scene(mut renderer, mut wview, floor, cube, white, vp, clear)!

	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    0.6
		bias:      0.02
		intensity: 0.9
	})!
	ssao := draw_scene(mut renderer, mut wview, floor, cube, white, vp, clear)!

	mut dark := []bool{len: width * height}
	mut darker := 0
	mut unchanged := 0
	mut total_before := u64(0)
	mut total_after := u64(0)
	for i in 0 .. width * height {
		index := i * 4
		before := int(baseline[index]) + int(baseline[index + 1]) + int(baseline[index + 2])
		after := int(ssao[index]) + int(ssao[index + 1]) + int(ssao[index + 2])
		total_before += u64(before)
		total_after += u64(after)
		if after < before - 6 {
			dark[i] = true
			darker++
		}
		if after > before - 3 {
			unchanged++
		}
	}
	if darker < 200 {
		return error('window SSAO darkened only ${darker} pixels')
	}
	if unchanged * 3 < width * height {
		return error('window SSAO darkened too much of the image: ${unchanged} unchanged')
	}
	if total_after >= total_before {
		return error('window SSAO did not reduce total brightness')
	}

	// A noisy AO pass darkens isolated pixels; a filtered one darkens contiguous contact regions.
	mut isolated := 0
	for y in 1 .. height - 1 {
		for x in 1 .. width - 1 {
			i := y * width + x
			if !dark[i] {
				continue
			}
			if !dark[i - 1] && !dark[i + 1] && !dark[i - width] && !dark[i + width] {
				isolated++
			}
		}
	}
	if isolated * 10 > darker {
		return error('window SSAO looks grainy: ${isolated} of ${darker} darkened pixels are isolated')
	}

	// HD mode: full-resolution AO with the 32-sample kernel. Switching resolution rebuilds the AO images
	// and the composite sets, so this covers that path too; the denser pass must still darken the same
	// contact regions, with the same contiguous structure as the half-resolution default.
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:          0.6
		bias:            0.02
		intensity:       0.9
		samples:         32
		full_resolution: true
	})!
	hd_ao_w, hd_ao_h := renderer.window_ssao_ao_size()
	if hd_ao_w != width || hd_ao_h != height {
		return error('HD AO image is ${hd_ao_w}x${hd_ao_h}, expected ${width}x${height}')
	}
	hd := draw_scene(mut renderer, mut wview, floor, cube, white, vp, clear)!
	hd_dark, hd_isolated := darkening(baseline, hd)
	if hd_dark < 200 {
		return error('HD window SSAO darkened only ${hd_dark} pixels')
	}
	if hd_isolated * 10 > hd_dark {
		return error('HD window SSAO looks grainy: ${hd_isolated} of ${hd_dark} darkened pixels are isolated')
	}

	// And back to half resolution, so the rebuild path is exercised in both directions.
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    0.6
		bias:      0.02
		intensity: 0.9
	})!
	back := draw_scene(mut renderer, mut wview, floor, cube, white, vp, clear)!
	back_dark, _ := darkening(baseline, back)
	if back_dark < 200 {
		return error('window SSAO after the HD round trip darkened only ${back_dark} pixels')
	}
	back_ao_w, back_ao_h := renderer.window_ssao_ao_size()
	if back_ao_w != width / 2 || back_ao_h != height / 2 {
		return error('AO image after the round trip is ${back_ao_w}x${back_ao_h}, expected half size')
	}

	// A swapchain recreation keeps the chosen quality and rebuilds the AO images at the swapchain's
	// actual extent. The surface may clamp the requested size, so compare against the frame that was
	// really captured instead of the size that was asked for.
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:          0.6
		bias:            0.02
		intensity:       0.9
		samples:         32
		full_resolution: true
	})!
	renderer.resize(240, 160)!
	resized := draw_scene(mut renderer, mut wview, floor, cube, white, vp, clear)!
	resized_w, resized_h := renderer.window_ssao_ao_size()
	if int(resized_w) * int(resized_h) * 4 != resized.len {
		return error('AO image ${resized_w}x${resized_h} does not cover the resized ${resized.len / 4} px frame')
	}
	if resized_w < width || resized_h < height {
		return error('swapchain recreation dropped the HD AO: ${resized_w}x${resized_h}')
	}
}

// Counts pixels the AO pass darkened and how many of those sit alone, using the same thresholds as the
// half-resolution check above.
fn darkening(before []u8, after []u8) (int, int) {
	mut dark := []bool{len: width * height}
	mut darker := 0
	for i in 0 .. width * height {
		index := i * 4
		b := int(before[index]) + int(before[index + 1]) + int(before[index + 2])
		a := int(after[index]) + int(after[index + 1]) + int(after[index + 2])
		if a < b - 6 {
			dark[i] = true
			darker++
		}
	}
	mut isolated := 0
	for y in 1 .. height - 1 {
		for x in 1 .. width - 1 {
			i := y * width + x
			if !dark[i] {
				continue
			}
			if !dark[i - 1] && !dark[i + 1] && !dark[i - width] && !dark[i + width] {
				isolated++
			}
		}
	}
	return darker, isolated
}

fn draw_scene(mut renderer neomys.Renderer, mut view neomys.View, floor neomys.LitMeshHandle,
	cube neomys.LitMeshHandle, white neomys.Texture, vp neomys.Mat4, clear [4]f32) ![]u8 {
	view.clear = clear
	renderer.request_capture()!
	if !renderer.begin_view(mut view)! {
		return error('no frame was started')
	}
	renderer.draw_lit_handle_textured(floor, neomys.mat4_identity(), vp, white)!
	renderer.draw_lit_handle_textured(cube, neomys.mat4_translate(0, 0.5, 0), vp, white)!
	renderer.end_view(mut view)!
	return renderer.capture()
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
