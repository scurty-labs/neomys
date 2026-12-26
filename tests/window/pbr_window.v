module main

import neomys

// Phase 2: RendererOptions.pbr renders a PBR quad into the internal RGBA16F scene target, tonemaps
// it into the UNORM swapchain and composites 2D overlay draws over it. A resize rebuilds the scene
// target and both passes without losing the ability to draw.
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

fn quad() neomys.PbrMesh {
	return neomys.PbrMesh{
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
}

fn run() ! {
	mut headless := neomys.create_headless_renderer()!
	expect(headless.window_samples() == 1, 'headless renderer reports one window sample')!
	headless.destroy()
	mut window := neomys.create_window('neomys pbr window', 160, 120) or {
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
	defer {
		renderer.destroy()
		window.destroy()
	}
	expect(renderer.window_ssao_active(), 'PBR window mode uses the HDR SSAO path')!
	expect(renderer.window_samples() == 4, 'PBR window honours 4x MSAA on its HDR scene target')!
	mut view := renderer.create_window_view(neomys.ViewDesc{})!

	mut mesh := renderer.upload_pbr_mesh(quad())!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.9), 0.5, 0.2, 1]!
		metallic:   0.0
		roughness:  0.6
	})!
	defer {
		renderer.destroy_material(mut material) or {}
	}
	material_file := $embed_file('../../shaders/desktop/material_procedural.frag.spv')
	mut material_words := []u32{len: material_file.len / 4}
	unsafe {
		vmemcpy(material_words.data, voidptr(material_file.data()), material_file.len)
	}
	mut custom_shader := renderer.create_material_shader(material_words,
		neomys.MaterialShaderOptions{})!
	defer {
		renderer.destroy_material_shader(mut custom_shader) or {}
	}
	mut procedural := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.2), 0.9, 0.1, 1]!
		shader:     custom_shader
	})!
	defer {
		renderer.destroy_material(mut procedural) or {}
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
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!

	// Custom world pipelines are built for the internal scene pass, not the swapchain pass.
	vert_file := $embed_file('../../shaders/desktop/custom.vert.spv')
	frag_file := $embed_file('../../shaders/desktop/custom.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	mut custom := renderer.create_custom_pipeline(vert_words, frag_words,
		neomys.CustomPipelineOptions{})!
	mut triangle := renderer.upload_mesh(neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-0.75), -0.75, 0.0]!
				color: [f32(1.0), 0.15, 0.15, 1.0]!
				uv:    [f32(0), 0]!
			},
			neomys.Vertex{
				pos:   [f32(0.75), -0.75, 0.0]!
				color: [f32(0.15), 1.0, 0.2, 1.0]!
				uv:    [f32(1), 0]!
			},
			neomys.Vertex{
				pos:   [f32(0.0), 0.75, 0.0]!
				color: [f32(0.2), 0.3, 1.0, 1.0]!
				uv:    [f32(0.5), 1]!
			},
		]
		indices:  [u32(0), 1, 2]
	})!
	defer {
		renderer.destroy_custom_pipeline(mut custom) or {}
		renderer.destroy_mesh(mut triangle) or {}
	}
	renderer.request_capture()!
	start_frame(mut renderer, mut view, [f32(0.0), 0.0, 0.0, 1.0]!, 'custom world frame')!
	renderer.draw_custom_handle(triangle, neomys.mat4_identity(), custom)!
	renderer.end_view(mut view)!
	custom_pixels := renderer.capture()!
	custom_center := (60 * 160 + 80) * 4
	expect(int(custom_pixels[custom_center]) + int(custom_pixels[custom_center + 1]) +
		int(custom_pixels[custom_center + 2]) > 20, 'custom world pipeline renders in the scene pass')!
	// The resize recreates the scene pass, so retire the pass-bound pipeline first.
	renderer.destroy_custom_pipeline(mut custom)!
	custom = neomys.CustomPipeline{}

	// A sky-only frame exercises the world-pass condition without any mesh draw.
	sky := draw_sky_frame(mut renderer, mut view)!
	sky_center := (60 * 160 + 80) * 4
	expect(int(sky[sky_center]) + int(sky[sky_center + 1]) + int(sky[sky_center + 2]) > 20,
		'sky-only PBR frame renders the world pass')!

	pixels := draw_scene(mut renderer, mut view, mesh, view_projection, material, 160, 120, 0.0)!
	expect(pixels.len == 160 * 120 * 4, 'PBR window capture is RGBA8')!
	center := (60 * 160 + 80) * 4
	expect(int(pixels[center]) > 40, 'PBR quad is lit through the tonemap')!
	expect(int(pixels[center]) > int(pixels[center + 2]), 'tonemap preserves the warm base colour')!
	// The overlay pass draws after the tonemap, so UI stays unexposed and untonemapped.
	bottom_right := (115 * 160 + 156) * 4
	expect(int(pixels[bottom_right + 1]) > 200 && int(pixels[bottom_right]) < 40,
		'2D overlay is drawn over the tonemapped scene')!
	darker := draw_scene(mut renderer, mut view, mesh, view_projection, material, 160, 120, 2.0)!
	expect(int(darker[center]) < int(pixels[center]), 'exposure darkens the HDR scene')!
	expect(darker[bottom_right..bottom_right + 4] == pixels[bottom_right..bottom_right + 4],
		'2D overlay is unchanged by scene exposure')!
	renderer.set_exposure(0.0)

	window.resize(96, 72)
	renderer.resize(96, 72)!
	resized := draw_scene(mut renderer, mut view, mesh, view_projection, procedural, int(renderer.width),
		int(renderer.height), 0.0)!
	expect(resized.len == int(renderer.width) * int(renderer.height) * 4,
		'capture follows the resized PBR scene')!
	resized_center := (int(renderer.height) / 2 * int(renderer.width) + int(renderer.width) / 2) * 4
	expect(int(resized[resized_center + 1]) > 40,
		'custom material shader rebuilds for the resized scene pass')!
	println('ok: PBR window renders HDR, tonemaps, overlays and survives resize')
}

// begin_view returns false when it had to recreate the swapchain (a window resize can land after the
// surface extent was queried) or when no image was ready. That frame is skipped, so retry it rather
// than failing the whole test.
fn start_frame(mut renderer neomys.Renderer, mut view neomys.View, clear [4]f32, label string) ! {
	view.clear = clear
	for _ in 0 .. 3 {
		if renderer.begin_view(mut view)! {
			return
		}
	}
	return error('${label} did not start after 3 attempts')
}

fn draw_scene(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	view_projection neomys.Mat4, material neomys.Material, width int, height int, ev100 f32) ![]u8 {
	renderer.set_exposure(ev100)
	renderer.request_capture()!
	start_frame(mut renderer, mut view, [f32(0.0), 0.0, 0.0, 1.0]!, 'PBR window frame')!
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection, material)!
	renderer.draw_rect(f32(width - 8), f32(height - 8), 8, 8, [f32(0), 1, 0, 1]!)!
	renderer.end_view(mut view)!
	return renderer.capture()!
}

fn draw_sky_frame(mut renderer neomys.Renderer, mut view neomys.View) ![]u8 {
	view.set_sky_camera([f32(0), 0, -1]!, [f32(0), 1, 0]!, 0.6, 4.0 / 3.0)
	view.set_sky_colors([f32(0.1), 0.35, 0.8]!, [f32(0.7), 0.65, 0.5]!, [f32(0.1), 0.1, 0.1]!)
	view.set_sky_params(0.0, 0.0, 0.0, 0.0)
	renderer.set_exposure(0.0)
	renderer.request_capture()!
	start_frame(mut renderer, mut view, [f32(0.0), 0.0, 0.0, 1.0]!, 'sky-only PBR frame')!
	renderer.draw_sky()!
	renderer.end_view(mut view)!
	return renderer.capture()!
}
