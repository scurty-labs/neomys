module main

import neomys

// RendererOptions.pbr_ldr renders PBR directly into the LDR swapchain without the RGBA16F scene
// target or tonemap pass. Its scene, clear colour, overlay, exposure and resize behaviour must match
// the HDR path, and incompatible option combinations must fail cleanly.
fn main() {
	run() or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			exit(0)
		}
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

fn render(ldr bool, ev100 f32, clear [4]f32, resize_to u32) ![]u8 {
	mut window := neomys.create_window('neomys pbr ldr window', 160, 120)!
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		pbr:     true
		pbr_ldr: ldr
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: clear
	})!
	if ldr {
		expect(view.pass_names() == ['scene'], 'direct-LDR window view has only the scene pass')!
	} else {
		expect(view.pass_names().len == 3, 'HDR PBR window view keeps AO, scene and overlay passes')!
	}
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
	renderer.set_exposure(ev100)
	renderer.request_capture()!
	for _ in 0 .. 3 {
		if renderer.begin_view(mut view)! {
			break
		}
	}
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection, material)!
	renderer.draw_rect(f32(renderer.width - 8), f32(renderer.height - 8), 8, 8, [
		f32(0),
		1,
		0,
		1,
	]!)!
	renderer.end_view(mut view)!
	pixels := renderer.capture()!
	if resize_to == 0 {
		return pixels
	}
	window.resize(resize_to, resize_to * 3 / 4)
	renderer.resize(resize_to, resize_to * 3 / 4)!
	renderer.request_capture()!
	for _ in 0 .. 3 {
		if renderer.begin_view(mut view)! {
			break
		}
	}
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection, material)!
	renderer.draw_rect(f32(renderer.width - 8), f32(renderer.height - 8), 8, 8, [
		f32(0),
		1,
		0,
		1,
	]!)!
	renderer.end_view(mut view)!
	return renderer.capture()!
}

fn run() ! {
	mut rejected := false
	neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		pbr_ldr: true
	}) or { rejected = true }
	expect(rejected, 'pbr_ldr requires pbr: true')!

	rejected = false
	neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		pbr:     true
		pbr_ldr: true
		hdr:     true
	}) or { rejected = true }
	expect(rejected, 'pbr_ldr rejects hdr: true')!

	rejected = false
	neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		pbr:     true
		pbr_ldr: true
		ssao:    true
	}) or { rejected = true }
	expect(rejected, 'pbr_ldr rejects ssao: true')!

	clear := [f32(0.5), 0.25, 0.1, 1.0]!
	hdr := render(true, 0.0, clear, 0)!
	ldr := render(false, 0.0, clear, 0)!
	clear_index := (4 * 160 + 4) * 4
	center := (60 * 160 + 80) * 4
	for sample in ['clear', 'scene'] {
		offset := if sample == 'clear' { clear_index } else { center }
		for channel in 0 .. 3 {
			mut difference := int(hdr[offset + channel]) - int(ldr[offset + channel])
			if difference < 0 {
				difference = -difference
			}
			expect(difference <= 2, 'direct-LDR ${sample} differs from HDR by ${difference}')!
		}
	}
	expect(int(ldr[center]) > 40 && int(ldr[center]) > int(ldr[center + 2]),
		'direct-LDR scene has the warm material colour')!
	overlay := (115 * 160 + 156) * 4
	expect(int(ldr[overlay + 1]) > 200 && int(ldr[overlay]) < 40,
		'direct-LDR 2D overlay stays untonemapped')!

	darker := render(false, 2.0, clear, 0)!
	expect(int(darker[center]) < int(ldr[center]), 'direct-LDR exposure darkens the scene')!

	resized := render(false, 0.0, clear, 96)!
	expect(resized.len == 96 * 72 * 4, 'direct-LDR capture follows resize')!
	resized_center := (36 * 96 + 48) * 4
	expect(int(resized[resized_center]) > 40, 'direct-LDR renders after resize')!
	println('ok: direct-LDR PBR matches HDR clear, scene, exposure, overlay and resize')
}
