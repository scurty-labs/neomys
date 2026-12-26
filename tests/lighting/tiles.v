module main

import math
import neomys

// 2D light tiles: a 128 px view has one tile. The sun must be slot 0 and three nearby lamps must
// give a four-entry list, not the full light count. Culling on and off must match, a tile with more
// than eight lights must keep its full list without fallback, and a far lamp must not enter it.
const width = 128
const height = 128

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }
	mut target := renderer.create_render_target(width, height)!
	defer { renderer.destroy_render_target(mut target) or {} }
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer { renderer.destroy_texture(mut white) or {} }
	mut receiver := renderer.upload_lit_mesh(quad())!
	defer { renderer.destroy_lit_mesh(mut receiver) or {} }
	view.set_ambient([f32(0.0), 0.0, 0.0]!)
	view.set_alpha_cutoff(0.0)!

	sun := neomys.directional_light([f32(0.2), -0.2, -1.0]!, [f32(0.6), 0.6, 0.6]!, 1.0)
	near := [
		neomys.point_light([f32(-0.4), 0.0, 1.2]!, [f32(1.0), 0.3, 0.2]!, 3.0, 4.0),
		neomys.point_light([f32(0.0), 0.0, 1.2]!, [f32(0.2), 1.0, 0.3]!, 3.0, 4.0),
		neomys.point_light([f32(0.4), 0.0, 1.2]!, [f32(0.2), 0.3, 1.0]!, 3.0, 4.0),
	]
	mut lights := []neomys.Light{cap: 16}
	lights << sun
	lights << near
	view.set_lights(lights)!

	// All four lights reach the one tile, so its list equals the table here. The far-light case
	// below proves the list is shorter than the full table.
	view.set_light_culling(false)
	full := render(mut renderer, mut view, receiver, white)!
	view.set_light_culling(true)
	tiled := render(mut renderer, mut view, receiver, white)!
	mut tiles := 0
	mut fullest := 0
	mut overflow := 0
	tiles, fullest, overflow = renderer.light_tile_stats()
	if tiles != 1 || fullest != 4 || overflow != 0 {
		return error('expected one tile with four lights, got tiles=${tiles} fullest=${fullest} overflow=${overflow}')
	}
	if pixel(tiled, width / 2, height / 2)[0] < 20 {
		return error('culling lost the lights: centre=${pixel(tiled, width / 2, height / 2)}')
	}
	if mean_diff(full, tiled) > 2.0 {
		return error('culling changed the image: mean diff ${mean_diff(full, tiled):.2f}')
	}

	// Twelve local lights all reach the one tile: every one must stay in the list, without a
	// fixed per-tile cap or full-table fallback.
	mut crowded := []neomys.Light{cap: 16}
	crowded << sun
	for i in 0 .. 12 {
		x := -0.5 + f32(i) * 0.09
		crowded << neomys.point_light([x, 0.0, 1.2]!, [f32(0.2), 0.2, 0.2]!, 1.0, 4.0)
	}
	view.set_lights(crowded)!
	view.set_light_culling(false)
	crowded_full := render(mut renderer, mut view, receiver, white)!
	view.set_light_culling(true)
	crowded_tiled := render(mut renderer, mut view, receiver, white)!
	tiles, fullest, overflow = renderer.light_tile_stats()
	if tiles != 1 || fullest != 13 || overflow != 0 {
		return error('crowded tile list was clipped: tiles=${tiles} fullest=${fullest} overflow=${overflow}')
	}
	if mean_diff(crowded_full, crowded_tiled) > 2.0 {
		return error('overflow changed the image: mean diff ${mean_diff(crowded_full, crowded_tiled):.2f}')
	}

	// More than 96 lights all reach the one tile: the light list and the tile list both grow.
	mut many := []neomys.Light{cap: 101}
	many << sun
	for i in 0 .. 99 {
		x := -0.5 + f32(i) * 0.01
		many << neomys.point_light([x, 0.0, 1.2]!, [f32(0.2), 0.2, 0.2]!, 0.05, 4.0)
	}
	view.set_lights(many)!
	view.set_light_culling(false)
	many_full := render(mut renderer, mut view, receiver, white)!
	view.set_light_culling(true)
	many_tiled := render(mut renderer, mut view, receiver, white)!
	tiles, fullest, overflow = renderer.light_tile_stats()
	if tiles != 1 || fullest != 100 || overflow != 0 {
		return error('100 light list was clipped: tiles=${tiles} fullest=${fullest} overflow=${overflow}')
	}
	if mean_diff(many_full, many_tiled) > 2.0 {
		return error('many-light culling changed the image: mean diff ${mean_diff(many_full, many_tiled):.2f}')
	}
	limits := renderer.limits()
	if limits.max_lights < 100 {
		return error('limits reports ${limits.max_lights} lights after 100 lights were rendered')
	}

	// A 2176 px view needs 17x17 = 289 tiles, more than the old 256-tile ceiling.
	mut huge_target := renderer.create_render_target_with_options(2176, 2176,
		neomys.RenderTargetOptions{
			readback: false
		})!
	defer { renderer.destroy_render_target(mut huge_target) or {} }
	mut huge_view := renderer.create_target_view(huge_target, neomys.ViewDesc{
		clear:    [f32(0.0), 0.0, 0.0, 1.0]!
		readback: false
	})!
	huge_view.set_ambient([f32(0.0), 0.0, 0.0]!)
	huge_view.set_alpha_cutoff(0.0)!
	huge_view.set_lights([sun])!
	huge_view.set_light_culling(true)
	renderer.begin_view(mut huge_view)!
	renderer.draw_lit_handle_textured(receiver, neomys.mat4_identity(), neomys.mat4_identity(),
		white)!
	renderer.end_view(mut huge_view)!
	tiles, fullest, overflow = renderer.light_tile_stats()
	if tiles != 289 || fullest != 1 || overflow != 0 {
		return error('large view tiles were clipped: tiles=${tiles} fullest=${fullest} overflow=${overflow}')
	}

	// A lamp far outside the view must not enter the list.
	lights = []neomys.Light{cap: 16}
	lights << sun
	lights << near
	lights << neomys.point_light([f32(40.0), 0.0, 1.2]!, [f32(1.0), 0.0, 0.0]!, 1.0, 1.0)
	view.set_lights(lights)!
	view.set_light_culling(true)
	_ = render(mut renderer, mut view, receiver, white)!
	tiles, fullest, overflow = renderer.light_tile_stats()
	if tiles != 1 || fullest != 4 || overflow != 0 {
		return error('the far lamp entered the tile: tiles=${tiles} fullest=${fullest} overflow=${overflow}')
	}
	if fullest >= lights.len {
		return error('the tile list must be shorter than the full table: ${fullest} of ${lights.len}')
	}

	println('ok: 2D tiles grow past 96 lights and 256 tiles, list all nearby lights and ignore far lights')
}

fn render(mut renderer neomys.Renderer, mut view neomys.View, receiver &neomys.LitMeshHandle,
	texture &neomys.Texture) ![]u8 {
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle_textured(receiver, neomys.mat4_identity(), neomys.mat4_identity(),
		texture)!
	renderer.end_view(mut view)!
	return view.pixels()
}

fn mean_diff(a []u8, b []u8) f32 {
	if a.len != b.len || a.len == 0 {
		return 255.0
	}
	mut total := f64(0)
	mut count := 0
	for i in 0 .. a.len {
		if i % 4 == 3 {
			continue
		}
		total += math.abs(f64(a[i]) - f64(b[i]))
		count++
	}
	return f32(total / f64(count))
}

fn quad() neomys.LitMesh {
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

fn pixel(pixels []u8, x int, y int) [3]u8 {
	index := (y * width + x) * 4
	return [pixels[index], pixels[index + 1], pixels[index + 2]]!
}
