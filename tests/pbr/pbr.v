module main

import neomys

// Phase 1: an offscreen RGBA16F target renders a metallic-roughness quad through the direct PBR
// pipeline, then reads it back through the explicit tonemap/sRGB helper.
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

fn expect_error(errored bool, what string) ! {
	if !errored {
		return error('${what} unexpectedly succeeded')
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

	expect(target.color_format == .rgba16_sfloat, 'target kept the requested HDR format')!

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
	mut pbr_mesh := renderer.upload_pbr_mesh(mesh)!
	defer {
		renderer.destroy_pbr_mesh(mut pbr_mesh) or {}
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

	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(pbr_mesh, neomys.mat4_identity(), view_projection, material)!
	renderer.end_view(mut view)!
	pixels := renderer.tonemap_pixels(view, 0.0)
	expect(pixels.len == 32 * 32 * 4, 'tonemapped readback is RGBA8')!
	center := (16 * 32 + 16) * 4
	expect(int(pixels[center]) > 40, 'PBR quad is lit at the centre')!
	expect(int(pixels[center]) > int(pixels[center + 2]), 'base color keeps its warm ratio')!

	// The light color multiplies the BRDF here, not only on the forward lit path: the same warm
	// surface under a blue-biased light must gain blue and lose its warm ratio.
	view.set_light([f32(0), 0, -1]!, [f32(0.08), 0.15, 3.0]!)!
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(pbr_mesh, neomys.mat4_identity(), view_projection, material)!
	renderer.end_view(mut view)!
	tinted := renderer.tonemap_pixels(view, 0.0)
	expect(int(tinted[center + 2]) > int(pixels[center + 2]) + 20,
		'a blue light must raise the blue channel of the PBR result: white=${pixels[center]}..${pixels[center + 2]}, blue=${tinted[center]}..${tinted[center + 2]}')!
	expect(int(tinted[center + 2]) > int(tinted[center]),
		'the blue light must out-tint the warm base color: ${tinted[center]}, ${tinted[center + 1]}, ${tinted[center + 2]}')!
	// The LDR view below copies this scene, so put the white light back and leave the rest untouched.
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!

	// The HDR view hands back raw RGBA16F bytes, not RGBA8: one pixel is eight bytes, and its end
	// cannot be repeated because the view is already closed.
	expect(view.pixels().len == 32 * 32 * 8, 'HDR view readback is RGBA16F, not RGBA8')!
	mut failed := false
	renderer.end_view(mut view) or { failed = true }
	expect_error(failed, 'ending a view that is already closed')!

	// PBR pipelines are bound to the target's pass identity. Destroy the HDR target, draw into a new
	// RGBA8 target, and make sure the renderer rebuilds rather than reusing the old pass state.
	mut ldr := renderer.create_render_target(16, 16)!
	defer {
		renderer.destroy_render_target(mut ldr) or {}
	}
	mut ldr_view := renderer.create_target_view(ldr, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1]!
	})!
	// The LDR target renders the same scene as the HDR one, so copy it instead of repeating the
	// setters. The copy happens before the HDR target is destroyed.
	ldr_view.use_scene(view)
	renderer.destroy_render_target(mut target)!
	renderer.begin_view(mut ldr_view)!
	renderer.draw_pbr_handle(pbr_mesh, neomys.mat4_identity(), view_projection, material)!
	renderer.end_view(mut ldr_view)!
	ldr_pixels := ldr_view.pixels()
	ldr_center := (8 * 16 + 8) * 4
	expect(int(ldr_pixels[ldr_center]) > 40, 'PBR redraws after its target pass is replaced')!
	mut ior_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.9), 0.5, 0.2, 1]!
		metallic:   0.0
		roughness:  0.6
		ior:        1.0
	})!
	defer {
		renderer.destroy_material(mut ior_material) or {}
	}
	renderer.begin_view(mut ldr_view)!
	renderer.draw_pbr_handle(pbr_mesh, neomys.mat4_identity(), view_projection, ior_material)!
	renderer.end_view(mut ldr_view)!
	ior_pixels := ldr_view.pixels()
	expect(int(ior_pixels[ldr_center]) != int(ldr_pixels[ldr_center]),
		'KHR_materials_ior changes the dielectric specular response')!
	renderer.destroy_render_target(mut ldr)!

	renderer.destroy_material(mut material)!
	renderer.destroy_pbr_mesh(mut pbr_mesh)!
	renderer.destroy_render_target(mut target)!
	println('ok: RGBA16F direct-PBR target renders and tonemaps')
}
