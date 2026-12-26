module main

import neomys

// A target pass builds its PBR pipelines on the first PBR draw, keeps them for as long as the pass
// lives, and releases them when the target is destroyed. Two live targets therefore own one set each
// and alternating between them rebuilds nothing, while a pass that only draws 2D geometry owns none.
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

fn view_projection() neomys.Mat4 {
	camera := neomys.Camera{
		eye:    [f32(0), 0, 2]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	return neomys.mat4_mul(camera.projection(1.0), camera.view())
}

fn draw(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	material neomys.Material) ! {
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection(), material)!
	renderer.end_view(mut view)!
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut first := renderer.create_render_target(8, 8)!
	defer {
		renderer.destroy_render_target(mut first) or {}
	}
	mut second := renderer.create_render_target(8, 8)!
	defer {
		renderer.destroy_render_target(mut second) or {}
	}
	mut first_view := renderer.create_target_view(first, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1]!
	})!
	mut second_view := renderer.create_target_view(second, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1]!
	})!
	mut mesh := renderer.upload_pbr_mesh(quad())!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.3), 0.7, 0.4, 1]!
	})!
	defer {
		renderer.destroy_material(mut material) or {}
	}
	first_view.set_camera_position([f32(0), 0, 2]!)
	second_view.set_camera_position([f32(0), 0, 2]!)

	// A view that draws only 2D geometry never reaches the PBR path, so it builds nothing.
	renderer.begin_view(mut first_view)!
	renderer.draw_rect(0, 0, 4, 4, [f32(1.0), 1.0, 0.0, 1.0]!)!
	renderer.end_view(mut first_view)!
	expect(renderer.pbr_pipeline_count() == 0,
		'a view without PBR draws built ${renderer.pbr_pipeline_count()} pipelines')!

	draw(mut renderer, mut first_view, mesh, material)!
	expect(renderer.pbr_pipeline_count() == 3,
		'first PBR draw built ${renderer.pbr_pipeline_count()} pipelines, want 3')!
	draw(mut renderer, mut second_view, mesh, material)!
	expect(renderer.pbr_pipeline_count() == 6,
		'two drawing passes own ${renderer.pbr_pipeline_count()} pipelines, want 6')!
	draw(mut renderer, mut first_view, mesh, material)!
	expect(renderer.pbr_pipeline_count() == 6,
		'switching back rebuilt pipelines: ${renderer.pbr_pipeline_count()}, want 6')!

	renderer.destroy_render_target(mut first)!
	expect(renderer.pbr_pipeline_count() == 3,
		'destroying a target left ${renderer.pbr_pipeline_count()} pipelines, want 3')!
	renderer.destroy_render_target(mut second)!
	expect(renderer.pbr_pipeline_count() == 0,
		'pipeline cache ended at ${renderer.pbr_pipeline_count()}, want 0')!

	// A qualifying draw with one shadowless directional light adds the lean opaque variant to the
	// pass, reuses it, and releases it with the target.
	mut third := renderer.create_render_target(8, 8)!
	defer {
		renderer.destroy_render_target(mut third) or {}
	}
	mut third_view := renderer.create_target_view(third, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1]!
	})!
	mut lean_light := neomys.directional_light([f32(0), 0, -1]!, [f32(1), 1, 1]!, 1.0)
	lean_light.casts_shadow = false
	third_view.set_lights([lean_light])!
	third_view.set_camera_position([f32(0), 0, 2]!)
	draw(mut renderer, mut third_view, mesh, material)!
	expect(renderer.pbr_pipeline_count() == 4,
		'lean PBR draw built ${renderer.pbr_pipeline_count()} pipelines, want 4')!
	draw(mut renderer, mut third_view, mesh, material)!
	expect(renderer.pbr_pipeline_count() == 4,
		'repeated lean PBR draw rebuilt pipelines: ${renderer.pbr_pipeline_count()}, want 4')!
	renderer.destroy_render_target(mut third)!
	expect(renderer.pbr_pipeline_count() == 0,
		'lean pipeline cache ended at ${renderer.pbr_pipeline_count()}, want 0')!
	println('ok: PBR pipelines build on first draw, cache per pass and release with the target')
}
