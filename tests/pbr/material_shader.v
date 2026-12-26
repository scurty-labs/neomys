module main

import neomys

// Phase 3: a custom fragment shader uses the fixed PBR material ABI and vertex interface, its
// pipeline is cached by shader rather than by material, and destroying the target invalidates the
// pass-bound pipelines so the next target rebuilds them.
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

fn custom_fragment() []u32 {
	file := $embed_file('../../shaders/desktop/material_procedural.frag.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	return words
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

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut shader := renderer.create_material_shader(custom_fragment(),
		neomys.MaterialShaderOptions{})!
	mut shader_alive := true
	defer {
		if shader_alive {
			renderer.destroy_material_shader(mut shader) or {}
		}
	}
	mut target := renderer.create_render_target_with_options(32, 32,
		neomys.RenderTargetOptions{
			color_format: .rgba16_sfloat
		})!
	mut target_alive := true
	defer {
		if target_alive {
			renderer.destroy_render_target(mut target) or {}
		}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	mut mesh := renderer.upload_pbr_mesh(quad())!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.2), 0.9, 0.1, 1]!
		shader:     shader
	})!
	mut standard := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.9), 0.1, 0.1, 1]!
	})!
	view.set_camera_position([f32(0), 0, 2]!)
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!

	pixels := draw(mut renderer, mut view, mesh, material)!
	center := (16 * 32 + 16) * 4
	expect(int(pixels[center + 1]) > 40, 'custom material shader emits green')!
	expect(int(pixels[center + 1]) > int(pixels[center]) * 2,
		'custom shader overrides the standard PBR response')!
	expect(renderer.pbr_pipeline_count() == 4,
		'one custom-shader pipeline reuses the three standard variants')!

	// A second material with the same shader must reuse the cached pipeline.
	mut second := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.2), 0.9, 0.1, 1]!
		shader:     shader
	})!
	draw(mut renderer, mut view, mesh, second)!
	expect(renderer.pbr_pipeline_count() == 4, 'a second material does not add a pipeline')!
	renderer.destroy_material(mut second)!

	// A distinct shader token gets its own pipeline, and a masked material gets the mask variant.
	mut second_shader := renderer.create_material_shader(custom_fragment(),
		neomys.MaterialShaderOptions{})!
	mut second_shader_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.2), 0.9, 0.1, 1]!
		shader:     second_shader
	})!
	draw(mut renderer, mut view, mesh, second_shader_material)!
	expect(renderer.pbr_pipeline_count() == 5, 'a second shader gets a separate pipeline')!
	mut masked := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.2), 0.9, 0.1, 1]!
		alpha_mode: .mask
		shader:     shader
	})!
	draw(mut renderer, mut view, mesh, masked)!
	expect(renderer.pbr_pipeline_count() == 6, 'masked custom materials get their own variant')!

	// Standard and custom pipelines can be interleaved in one frame. Draw them side by side so both
	// the pipeline switch and the shared scene/shadow sets are exercised.
	mixed := draw_pair(mut renderer, mut view, mesh, standard, neomys.mat4_translate(-0.5, 0, 0),
		material, neomys.mat4_translate(0.5, 0, 0))!
	left := (16 * 32 + 4) * 4
	right := (16 * 32 + 28) * 4
	expect(int(mixed[left]) > int(mixed[left + 1]) * 2, 'standard pipeline draws beside a custom one')!
	expect(int(mixed[right + 1]) > int(mixed[right]) * 2, 'custom pipeline draws beside a standard one')!

	// Destroying a shader still referenced by a material is rejected.
	mut rejected := false
	renderer.destroy_material_shader(mut shader) or { rejected = true }
	expect_error(rejected, 'destroying a shader referenced by a material')!

	renderer.destroy_material(mut second_shader_material)!
	renderer.destroy_material_shader(mut second_shader)!
	renderer.destroy_material(mut masked)!

	// A new target pass invalidates the cached pipelines; the next draw rebuilds them.
	renderer.destroy_render_target(mut target)!
	target_alive = false
	target = renderer.create_render_target_with_options(24, 24, neomys.RenderTargetOptions{
		color_format: .rgba16_sfloat
	})!
	target_alive = true
	// The scene outlives the target: copy it into the view for the new pass instead of repeating
	// the setters.
	old_view := view
	view = renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	view.use_scene(old_view)
	rebuilt := draw(mut renderer, mut view, mesh, material)!
	rebuilt_center := (12 * 24 + 12) * 4
	expect(int(rebuilt[rebuilt_center + 1]) > 40, 'custom shader survives render-pass replacement')!
	expect(renderer.pbr_pipeline_count() == 4, 'pipeline cache stays bounded after replacement')!

	renderer.destroy_material(mut standard)!
	renderer.destroy_material(mut material)!
	renderer.destroy_material_shader(mut shader)!
	shader_alive = false
	expect(renderer.pbr_pipeline_count() == 3, 'destroying a custom shader drops its pipelines')!

	rejected = false
	renderer.create_material(neomys.MaterialDesc{ shader: shader }) or { rejected = true }
	expect_error(rejected, 'creating a material from a destroyed shader')!

	renderer.destroy_render_target(mut target)!
	target_alive = false
	renderer.destroy_pbr_mesh(mut mesh)!
	println('ok: custom material shader, pipeline cache bounds and pass rebuild')
}

fn draw(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	material neomys.Material) ![]u8 {
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection(), material)!
	renderer.end_view(mut view)!
	return renderer.tonemap_pixels(view, 0.0)
}

fn draw_pair(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.PbrMeshHandle,
	first neomys.Material, first_model neomys.Mat4, second neomys.Material,
	second_model neomys.Mat4) ![]u8 {
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(mesh, first_model, view_projection(), first)!
	renderer.draw_pbr_handle(mesh, second_model, view_projection(), second)!
	renderer.end_view(mut view)!
	return renderer.tonemap_pixels(view, 0.0)
}
