module main

import neomys

// Phase 6: blended PBR draws are recorded after opaque geometry and sorted far to near from the
// scene camera. Two overlapping translucent quads must composite the same way whichever order the
// caller queues them in, with the near quad on top.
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
	mut vertices := []neomys.PbrVertex{cap: 4}
	corners := [
		[f32(-0.9), -0.9]!,
		[f32(0.9), -0.9]!,
		[f32(0.9), 0.9]!,
		[f32(-0.9), 0.9]!,
	]
	uvs := [
		[f32(0), 0]!,
		[f32(1), 0]!,
		[f32(1), 1]!,
		[f32(0), 1]!,
	]
	for i, corner in corners {
		vertices << neomys.PbrVertex{
			pos:    [corner[0], corner[1], 0.0]!
			color:  [f32(1), 1, 1, 1]!
			uv:     uvs[i]
			normal: [f32(0), 0, 1]!
		}
	}
	return neomys.PbrMesh{
		vertices: vertices
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	w := 32
	h := 32
	mut target := renderer.create_render_target_with_options(u32(w), u32(h),
		neomys.RenderTargetOptions{
			color_format: .rgba16_sfloat
		})!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1]!
	})!
	camera := neomys.Camera{
		eye:    [f32(0), 0, 2]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	view_projection := neomys.mat4_mul(camera.projection(f32(w) / f32(h)), camera.view())
	view.set_camera_position(camera.eye)
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!

	mut near_mesh := renderer.upload_pbr_mesh(quad())!
	defer {
		renderer.destroy_pbr_mesh(mut near_mesh) or {}
	}
	mut far_mesh := renderer.upload_pbr_mesh(quad())!
	defer {
		renderer.destroy_pbr_mesh(mut far_mesh) or {}
	}
	near_model := neomys.mat4_translate(0.0, 0.0, 0.4)
	far_model := neomys.mat4_identity()
	mut near_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(1.0), 0.1, 0.1, 0.5]!
		metallic:   0.0
		roughness:  1.0
		alpha_mode: .blend
	})!
	defer {
		renderer.destroy_material(mut near_material) or {}
	}
	mut far_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.1), 0.1, 1.0, 0.5]!
		metallic:   0.0
		roughness:  1.0
		alpha_mode: .blend
	})!
	defer {
		renderer.destroy_material(mut far_material) or {}
	}

	// Queue the near quad first here; the recorder must still draw the far one first.
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(near_mesh, near_model, view_projection, near_material)!
	renderer.draw_pbr_handle(far_mesh, far_model, view_projection, far_material)!
	renderer.end_view(mut view)!
	near_first := renderer.tonemap_pixels(view, 0.0)

	// The opposite queue order must produce the same pixels.
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(far_mesh, far_model, view_projection, far_material)!
	renderer.draw_pbr_handle(near_mesh, near_model, view_projection, near_material)!
	renderer.end_view(mut view)!
	far_first := renderer.tonemap_pixels(view, 0.0)

	center := (h / 2 * w + w / 2) * 4
	expect(near_first == far_first,
		'blended draws composite identically whichever order they are queued in')!
	expect(int(near_first[center]) > int(near_first[center + 2]) + 20,
		'the near red quad composites over the far blue one')!
	expect(int(near_first[center]) > 20, 'the blended result is not empty')!
	println('ok: blended PBR draws sort far to near from the view camera')
}
