module main

import math
import os
import neomys
import neomys.font as nfont

// Deterministic visual gallery. Every scene is rendered headlessly into a 160x120 target and compared
// with a checked-in PPM. Run with NEOMYS_VISUAL_UPDATE=1 after an intentional rendering change.
const width = 160
const height = 120
const max_channel_difference = 16

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	scenes := [
		'text',
		'textures',
		'msaa',
		'instancing',
		'sprites',
		'render_target',
		'compute',
		'custom',
	]
	for scene in scenes {
		pixels := render_scene(scene)!
		path := os.join_path(os.dir(@FILE), '..', 'golden', 'visual', '${scene}.ppm')
		output_dir := os.getenv('NEOMYS_VISUAL_OUTPUT')
		if output_dir != '' {
			os.mkdir_all(output_dir)!
			write_ppm(os.join_path(output_dir, '${scene}.ppm'), pixels, width, height)!
		}
		if os.getenv('NEOMYS_VISUAL_UPDATE') == '1' {
			write_ppm(path, pixels, width, height)!
			println('updated ${path}')
			continue
		}
		compare(path, pixels)!
		println('ok: ${scene}')
	}
}

fn render_scene(scene string) ![]u8 {
	match scene {
		'text' {
			mut renderer := neomys.create_headless_renderer()!
			defer { renderer.destroy() }
			mut font := nfont.create_bitmap_font(mut renderer)!
			defer { renderer.destroy_texture(mut font.texture) or {} }
			mut target := renderer.create_render_target(width, height)!
			defer { renderer.destroy_render_target(mut target) or {} }
			mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
			tview.clear = [f32(0.03), 0.04, 0.07, 1.0]!
			renderer.begin_view(mut tview)!
			font.draw_text(mut renderer, 8, 12, 3.0, 'NEOMYS', [f32(0.95), 0.78, 0.3, 1.0])!
			font.draw_text(mut renderer, 8, 60, 2.0, 'text 0123', [f32(0.5), 0.9, 1.0, 1.0])!
			renderer.end_view(mut tview)!
			return tview.pixels()
		}
		'textures' {
			mut renderer := neomys.create_headless_renderer()!
			defer { renderer.destroy() }
			mut target := renderer.create_render_target(width, height)!
			defer { renderer.destroy_render_target(mut target) or {} }
			mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
			mut checker := renderer.create_texture_with_options(4, 4, checker_rgba(), neomys.TextureOptions{
				filter: .nearest
			})!
			defer { renderer.destroy_texture(mut checker) or {} }
			tview.clear = [f32(0.02), 0.02, 0.03, 1.0]!
			renderer.begin_view(mut tview)!
			renderer.set_texture(checker)!
			renderer.draw_rect(0, 0, 80, 120, [f32(1), 1, 1, 1]!)!
			renderer.draw_rect(80, 0, 80, 120, [f32(0.65), 0.8, 1, 1]!)!
			renderer.end_view(mut tview)!
			return tview.pixels()
		}
		'msaa' {
			mut renderer := neomys.create_headless_renderer_with_options(neomys.RendererOptions{
				sample_count: 4
			})!
			defer { renderer.destroy() }
			mut target := renderer.create_render_target_samples(width, height, 4)!
			defer { renderer.destroy_render_target(mut target) or {} }
			mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
			projection := neomys.mat4_perspective(f32(math.radians(55)), f32(width) / f32(height),
				0.1, 100.0)
			view := neomys.mat4_look_at([f32(2.0), 1.8, 3.8]!, [f32(0.0), 0.0, 0.0]!,
				[f32(0.0), 1.0, 0.0]!)
			model := neomys.mat4_mul(neomys.mat4_rotate_y(0.6), neomys.mat4_rotate_x(0.35))
			tview.clear = [f32(0.03), 0.05, 0.09, 1.0]!
			renderer.begin_view(mut tview)!
			renderer.draw_mesh(neomys.cube_mesh(), neomys.mat4_mul(projection,
				neomys.mat4_mul(view, model)))!
			renderer.end_view(mut tview)!
			return tview.pixels()
		}
		'instancing' {
			mut renderer := neomys.create_headless_renderer()!
			defer { renderer.destroy() }
			mut target := renderer.create_render_target(width, height)!
			defer { renderer.destroy_render_target(mut target) or {} }
			mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
			mut quad := renderer.upload_mesh(unit_quad())!
			defer { renderer.destroy_mesh(mut quad) or {} }
			tview.clear = [f32(0.02), 0.02, 0.03, 1.0]!
			renderer.begin_view(mut tview)!
			renderer.draw_mesh_instanced_handle(quad, neomys.mat4_identity(), [
				neomys.Instance{
					transform: neomys.mat4_mul(neomys.mat4_translate(-0.45, 0.1, 0.0),
						neomys.mat4_scale(0.55, 0.55, 1.0))
					tint:      [f32(0.95), 0.25, 0.25, 1.0]!
				},
				neomys.Instance{
					transform: neomys.mat4_mul(neomys.mat4_translate(0.45, -0.1, 0.0),
						neomys.mat4_scale(0.55, 0.55, 1.0))
					tint:      [f32(0.25), 0.9, 0.45, 1.0]!
				},
			])!
			renderer.end_view(mut tview)!
			return tview.pixels()
		}
		'sprites' {
			mut renderer := neomys.create_headless_renderer()!
			defer { renderer.destroy() }
			mut target := renderer.create_render_target(width, height)!
			defer { renderer.destroy_render_target(mut target) or {} }
			mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
			mut checker := renderer.create_texture_with_options(2, 2, [
				u8(240),
				240,
				240,
				255,
				u8(30),
				80,
				180,
				255,
				u8(30),
				80,
				180,
				255,
				u8(240),
				240,
				240,
				255,
			], neomys.TextureOptions{
				filter: .nearest
			})!
			defer { renderer.destroy_texture(mut checker) or {} }
			mut quad := renderer.upload_mesh(centered_quad())!
			defer { renderer.destroy_mesh(mut quad) or {} }
			tview.clear = [f32(0.03), 0.03, 0.04, 1.0]!
			renderer.begin_view(mut tview)!
			renderer.draw_sprites(checker, quad, [
				neomys.SpriteInstance{
					transform: neomys.mat4_mul(neomys.mat4_translate(45, 45, 0),
						neomys.mat4_scale(48, 48, 1))
					tint:      [f32(1.0), 0.65, 0.4, 1.0]!
					uv:        [f32(0.0), 0.0, 1.0, 1.0]!
				},
				neomys.SpriteInstance{
					transform: neomys.mat4_mul(neomys.mat4_translate(110, 78, 0),
						neomys.mat4_scale(64, 48, 1))
					tint:      [f32(0.55), 0.9, 1.0, 1.0]!
					uv:        [f32(0.0), 0.0, 1.0, 1.0]!
				},
			])!
			renderer.end_view(mut tview)!
			return tview.pixels()
		}
		'render_target' {
			mut renderer := neomys.create_headless_renderer()!
			defer { renderer.destroy() }
			mut inner := renderer.create_render_target(80, 60)!
			defer { renderer.destroy_render_target(mut inner) or {} }
			mut iview := renderer.create_target_view(inner, neomys.ViewDesc{})!
			iview.clear = [f32(0.05), 0.08, 0.12, 1.0]!
			renderer.begin_view(mut iview)!
			renderer.draw_rect(8, 8, 24, 18, [f32(0.95), 0.25, 0.2, 1.0])!
			renderer.draw_rect(42, 30, 26, 20, [f32(0.3), 0.85, 0.4, 1.0])!
			renderer.end_view(mut iview)!
			mut target := renderer.create_render_target(width, height)!
			defer { renderer.destroy_render_target(mut target) or {} }
			mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
			tview.clear = [f32(0.01), 0.01, 0.02, 1.0]!
			renderer.begin_view(mut tview)!
			renderer.set_texture(inner.texture)!
			renderer.draw_rect(0, 0, 160, 120, [f32(1), 1, 1, 1])!
			renderer.end_view(mut tview)!
			return tview.pixels()
		}
		'custom' {
			mut renderer := neomys.create_headless_renderer()!
			defer { renderer.destroy() }
			mut target := renderer.create_render_target(width, height)!
			defer { renderer.destroy_render_target(mut target) or {} }
			mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
			vert_file := $embed_file('../../shaders/desktop/custom.vert.spv')
			frag_file := $embed_file('../../shaders/desktop/custom.frag.spv')
			mut vert_words := []u32{len: vert_file.len / 4}
			mut frag_words := []u32{len: frag_file.len / 4}
			unsafe {
				vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
				vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
			}
			mut pipeline := renderer.create_custom_pipeline_for_target(target, vert_words,
				frag_words, neomys.CustomPipelineOptions{})!
			defer { renderer.destroy_custom_pipeline(mut pipeline) or {} }
			mut triangle := renderer.upload_mesh(neomys.Mesh{
				vertices: [
					neomys.Vertex{
						pos:   [f32(-0.8), -0.8, 0.0]!
						color: [f32(1.0), 0.2, 0.2, 1.0]!
						uv:    [f32(0), 0]!
					},
					neomys.Vertex{
						pos:   [f32(0.8), -0.8, 0.0]!
						color: [f32(0.2), 1.0, 0.3, 1.0]!
						uv:    [f32(1), 0]!
					},
					neomys.Vertex{
						pos:   [f32(0.0), 0.8, 0.0]!
						color: [f32(0.3), 0.4, 1.0, 1.0]!
						uv:    [f32(0.5), 1]!
					},
				]
				indices:  [u32(0), 1, 2]
			})!
			defer { renderer.destroy_mesh(mut triangle) or {} }
			tview.clear = [f32(0.02), 0.02, 0.03, 1.0]!
			renderer.begin_view(mut tview)!
			renderer.draw_custom_handle(triangle, neomys.mat4_identity(), pipeline)!
			renderer.end_view(mut tview)!
			return tview.pixels()
		}
		'compute' {
			mut renderer := neomys.create_headless_renderer()!
			defer { renderer.destroy() }
			mut cube := renderer.upload_mesh(neomys.cube_mesh())!
			defer { renderer.destroy_mesh(mut cube) or {} }
			mut pipeline := renderer.create_compute_pipeline()!
			defer { renderer.destroy_compute_pipeline(mut pipeline) or {} }
			mut particles := renderer.create_compute_buffer(64)!
			defer { renderer.destroy_compute_buffer(mut particles) or {} }
			mut target := renderer.create_render_target(width, height)!
			defer { renderer.destroy_render_target(mut target) or {} }
			mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
			renderer.dispatch_particles(pipeline, particles, 0.25)!
			projection := neomys.mat4_perspective(f32(math.radians(55)), f32(width) / f32(height),
				0.1, 100.0)
			view := neomys.mat4_look_at([f32(0.0), 3.2, 5.2]!, [f32(0.0), 0.0, 0.0]!,
				[f32(0.0), 1.0, 0.0]!)
			tview.clear = [f32(0.01), 0.014, 0.028, 1.0]!
			renderer.begin_view(mut tview)!
			renderer.draw_mesh_instanced_gpu(cube, neomys.mat4_mul(projection, view), particles, 64)!
			renderer.end_view(mut tview)!
			return tview.pixels()
		}
		else {
			return error('unknown visual scene ${scene}')
		}
	}
}

fn unit_quad() neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{ pos: [f32(-1), -1, 0]!, color: [f32(1), 1, 1, 1]!, uv: [f32(0), 0]! },
			neomys.Vertex{ pos: [f32(-1), 1, 0]!, color: [f32(1), 1, 1, 1]!, uv: [f32(0), 1]! },
			neomys.Vertex{ pos: [f32(1), 1, 0]!, color: [f32(1), 1, 1, 1]!, uv: [f32(1), 1]! },
			neomys.Vertex{ pos: [f32(1), -1, 0]!, color: [f32(1), 1, 1, 1]!, uv: [f32(1), 0]! },
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn centered_quad() neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-0.5), -0.5, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(0), 0]!
			},
			neomys.Vertex{ pos: [f32(0.5), -0.5, 0]!, color: [f32(1), 1, 1, 1]!, uv: [f32(1), 0]! },
			neomys.Vertex{ pos: [f32(0.5), 0.5, 0]!, color: [f32(1), 1, 1, 1]!, uv: [f32(1), 1]! },
			neomys.Vertex{ pos: [f32(-0.5), 0.5, 0]!, color: [f32(1), 1, 1, 1]!, uv: [f32(0), 1]! },
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn checker_rgba() []u8 {
	mut data := []u8{cap: 4 * 4 * 4}
	for y in 0 .. 4 {
		for x in 0 .. 4 {
			if (x + y) % 2 == 0 {
				data << [u8(230), 80, 40, 255]
			} else {
				data << [u8(40), 130, 210, 255]
			}
		}
	}
	return data
}

fn write_ppm(path string, pixels []u8, w int, h int) ! {
	mut ppm := []u8{cap: 32 + w * h * 3}
	ppm << 'P6\n${w} ${h}\n255\n'.bytes()
	for i := 0; i < w * h; i++ {
		ppm << pixels[i * 4]
		ppm << pixels[i * 4 + 1]
		ppm << pixels[i * 4 + 2]
	}
	os.mkdir_all(os.dir(path))!
	os.write_file_array(path, ppm)!
}

fn compare(path string, pixels []u8) ! {
	content := os.read_file(path) or {
		return error('cannot read ${path} (run with NEOMYS_VISUAL_UPDATE=1 to create it): ${err}')
	}
	raw := content.bytes()
	header := 'P6\n${width} ${height}\n255\n'.bytes()
	if raw.len < header.len || raw[0..header.len] != header {
		return error('${path} is not a ${width}x${height} binary PPM')
	}
	mut bad := 0
	mut worst := 0
	for i in 0 .. width * height {
		mut d := channel_difference(pixels[i * 4], raw[header.len + i * 3])
		for channel in 1 .. 3 {
			e := channel_difference(pixels[i * 4 + channel], raw[header.len + i * 3 + channel])
			if e > d {
				d = e
			}
		}
		if d > max_channel_difference {
			bad++
			if d > worst {
				worst = d
			}
		}
	}
	allowed := (width * height) / 50
	if bad > allowed {
		return error('visual mismatch ${path}: ${bad} pixels beyond ${max_channel_difference} (allowed ${allowed}, worst ${worst})')
	}
}

fn channel_difference(a u8, b u8) int {
	d := int(a) - int(b)
	return if d < 0 { -d } else { d }
}
