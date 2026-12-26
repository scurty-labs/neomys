module main

import neomys

// Shader light indexing past the old 96-light ceiling: a bright light at index 96 or later must
// change output pixels for both the lit and PBR shaders, with light tiling off and on.
const width = 96
const height = 96
const light_count = 101

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }

	// Legacy lit path: a clip-space quad with no ambient light.
	mut lit_target := renderer.create_render_target(width, height)!
	defer { renderer.destroy_render_target(mut lit_target) or {} }
	mut lit_view := renderer.create_target_view(lit_target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer { renderer.destroy_texture(mut white) or {} }
	mut lit_receiver := renderer.upload_lit_mesh(lit_quad())!
	defer { renderer.destroy_lit_mesh(mut lit_receiver) or {} }
	lit_view.set_ambient([f32(0.0), 0.0, 0.0]!)
	lit_view.set_alpha_cutoff(0.0)!
	lit_view.set_light_culling(false)

	mut lights := quiet_lights(light_count)
	lit_view.set_lights(lights)!
	baseline := render_lit(mut renderer, mut lit_view, lit_receiver, white)!
	if pixel_sum(pixel(baseline, width / 2, height / 2)) > 6 {
		return error('101 quiet lights must leave the lit receiver dark: ${pixel(baseline, width / 2, height / 2)}')
	}

	lights[96] = bright_light([f32(1.0), 0.0, 0.0]!)
	lit_view.set_lights(lights)!
	red := render_lit(mut renderer, mut lit_view, lit_receiver, white)!
	red_pixel := pixel(red, width / 2, height / 2)
	if red_pixel[0] < 40 || int(red_pixel[0]) <= int(red_pixel[1]) + 20 {
		return error('lit light at index 96 did not light the receiver red: ${red_pixel}')
	}

	lights[96] = quiet_light()
	lights[100] = bright_light([f32(0.0), 1.0, 0.0]!)
	lit_view.set_lights(lights)!
	full := render_lit(mut renderer, mut lit_view, lit_receiver, white)!
	full_pixel := pixel(full, width / 2, height / 2)
	if full_pixel[1] < 40 || int(full_pixel[1]) <= int(full_pixel[0]) + 20 {
		return error('lit light at index 100 did not light the receiver green: ${full_pixel}')
	}

	lit_view.set_light_culling(true)
	tiled := render_lit(mut renderer, mut lit_view, lit_receiver, white)!
	tiled_pixel := pixel(tiled, width / 2, height / 2)
	tiles, fullest, overflow := renderer.light_tile_stats()
	if tiles != 1 || fullest != light_count || overflow != 0 {
		return error('tiled light list was wrong: tiles=${tiles} fullest=${fullest} overflow=${overflow}')
	}
	if tiled_pixel[1] < 40 || int(tiled_pixel[1]) <= int(tiled_pixel[0]) + 20 {
		return error('tiled lit light at index 100 did not light the receiver green: ${tiled_pixel}')
	}
	lit_view.set_light_culling(false)

	// PBR path: a world-space quad viewed from z=3, with no environment light.
	mut pbr_target := renderer.create_render_target_with_options(width, height,
		neomys.RenderTargetOptions{
			color_format: .rgba16_sfloat
		})!
	defer { renderer.destroy_render_target(mut pbr_target) or {} }
	mut pbr_view := renderer.create_target_view(pbr_target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	mut pbr_receiver := renderer.upload_pbr_mesh(pbr_quad())!
	defer { renderer.destroy_pbr_mesh(mut pbr_receiver) or {} }
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(1.0), 1.0, 1.0, 1.0]!
		metallic:   0.0
		roughness:  1.0
	})!
	defer { renderer.destroy_material(mut material) or {} }
	camera := neomys.Camera{
		eye:    [f32(0.0), 0.0, 3.0]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	pbr_view.set_light_culling(false)
	pbr_view.set_camera_position(camera.eye)
	lights = quiet_lights(light_count)
	pbr_view.set_lights(lights)!
	pbr_baseline := render_pbr(mut renderer, mut pbr_view, pbr_receiver, material, camera)!
	if pixel_sum(pixel(pbr_baseline, width / 2, height / 2)) > 6 {
		return error('101 quiet lights must leave the PBR receiver dark: ${pixel(pbr_baseline, width / 2, height / 2)}')
	}

	lights[97] = bright_light([f32(1.0), 0.0, 0.0]!)
	pbr_view.set_lights(lights)!
	pbr_red := render_pbr(mut renderer, mut pbr_view, pbr_receiver, material, camera)!
	pbr_red_pixel := pixel(pbr_red, width / 2, height / 2)
	if pbr_red_pixel[0] < 40 || int(pbr_red_pixel[0]) <= int(pbr_red_pixel[1]) + 20 {
		return error('PBR light at index 97 did not light the receiver red: ${pbr_red_pixel}')
	}

	lights[97] = quiet_light()
	lights[100] = bright_light([f32(0.0), 0.0, 1.0]!)
	pbr_view.set_lights(lights)!
	pbr_blue := render_pbr(mut renderer, mut pbr_view, pbr_receiver, material, camera)!
	pbr_blue_pixel := pixel(pbr_blue, width / 2, height / 2)
	if pbr_blue_pixel[2] < 40 || int(pbr_blue_pixel[2]) <= int(pbr_blue_pixel[0]) + 20 {
		return error('PBR light at index 100 did not light the receiver blue: ${pbr_blue_pixel}')
	}

	println('ok: lights at indices 96, 97 and 100 contribute lit and PBR pixels with tiling off and on')
}

fn quiet_light() neomys.Light {
	return neomys.point_light([f32(0.0), 0.0, 1.2]!, [f32(0.0), 0.0, 0.0]!, 0.0, 5.0)
}

fn bright_light(color [3]f32) neomys.Light {
	return neomys.point_light([f32(0.0), 0.0, 1.2]!, color, 4.0, 5.0)
}

fn quiet_lights(count int) []neomys.Light {
	mut lights := []neomys.Light{cap: count}
	for _ in 0 .. count {
		lights << quiet_light()
	}
	return lights
}

fn render_lit(mut renderer neomys.Renderer, mut view neomys.View, receiver &neomys.LitMeshHandle,
	texture &neomys.Texture) ![]u8 {
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle_textured(receiver, neomys.mat4_identity(), neomys.mat4_identity(),
		texture)!
	renderer.end_view(mut view)!
	return view.pixels()
}

fn render_pbr(mut renderer neomys.Renderer, mut view neomys.View, receiver &neomys.PbrMeshHandle,
	material &neomys.Material, camera neomys.Camera) ![]u8 {
	view_projection := neomys.mat4_mul(camera.projection(1.0), camera.view())
	view.set_camera_position(camera.eye)
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(receiver, neomys.mat4_identity(), view_projection, material)!
	renderer.end_view(mut view)!
	return renderer.tonemap_pixels(view, 0.0)
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	index := (y * width + x) * 4
	return [pixels[index], pixels[index + 1], pixels[index + 2]]!
}

fn pixel_sum(color [3]u8) int {
	return int(color[0]) + int(color[1]) + int(color[2])
}

fn lit_quad() neomys.LitMesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-1.0), -1.0, 0.0]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [f32(-1.0), 1.0, 0.0]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [f32(1.0), 1.0, 0.0]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [f32(1.0), -1.0, 0.0]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn pbr_quad() neomys.PbrMesh {
	return neomys.PbrMesh{
		vertices: [
			neomys.PbrVertex{
				pos:    [f32(-1.0), -1.0, 0.0]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.PbrVertex{
				pos:    [f32(1.0), -1.0, 0.0]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.PbrVertex{
				pos:    [f32(1.0), 1.0, 0.0]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.PbrVertex{
				pos:    [f32(-1.0), 1.0, 0.0]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}
