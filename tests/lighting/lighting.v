module main

import math
import neomys

// Typed multi-light contract: point range falloff, spot cone falloff, per-light color on all three
// kinds (and coloured lights adding), legacy directional light compatibility and shadow-map
// alignment for an off-centre caster.
const width = 160
const height = 120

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
	mut receiver := renderer.upload_lit_mesh(quad(-1.0, 1.0, 0.0))!
	defer { renderer.destroy_lit_mesh(mut receiver) or {} }

	// A new view starts with the default warm directional sun, not stale light storage. After a
	// red-light view fills the frame slots, a fresh unconfigured view must render the same frame
	// again instead of inheriting the red light from the reused slot.
	default_frame := render(mut renderer, mut view, receiver, white)!
	default_pixel := pixel(default_frame, width / 2, height / 2)
	if default_pixel[0] < 60 || default_pixel[1] < 60 {
		return error('default view lost its warm directional light: ${default_pixel}')
	}
	view.set_lights([neomys.directional_light([f32(0.0), 0.0, -1.0]!, [f32(1.0), 0.0, 0.0]!,
		1.0)])!
	for _ in 0 .. 3 {
		_ = render(mut renderer, mut view, receiver, white)!
	}
	mut fresh_view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	fresh_frame := render(mut renderer, mut fresh_view, receiver, white)!
	fresh_pixel := pixel(fresh_frame, width / 2, height / 2)
	for channel in 0 .. 3 {
		if math.abs(int(default_pixel[channel]) - int(fresh_pixel[channel])) > 2 {
			return error('fresh view read stale lights: default=${default_pixel}, fresh=${fresh_pixel}')
		}
	}

	view.set_ambient([f32(0.0), 0.0, 0.0]!)
	view.set_alpha_cutoff(0.0)!
	view.set_shadow_options(0.00002, 0.02, 0.8)!

	// A point light at the centre front must illuminate the centre more than a corner.
	point := neomys.point_light([f32(0.0), 0.0, 1.2]!, [f32(1.0), 0.4, 0.2]!, 3.0, 4.0)
	view.set_lights([point])!
	center := render(mut renderer, mut view, receiver, white)!
	center_pixel := pixel(center, width / 2, height / 2)
	edge_pixel := pixel(center, 3, height / 2)
	if center_pixel[0] <= edge_pixel[0] + 12 {
		return error('point light did not fall off: centre=${center_pixel}, edge=${edge_pixel}')
	}
	if center_pixel[0] <= center_pixel[2] + 20 {
		return error('point light lost its color: ${center_pixel}')
	}

	// Colour is per light on every kind: a pure red, green and blue directional light must climb only
	// its own channel, and all three together must light all three channels (they add).
	view.set_lights([])!
	colors := [[f32(1.0), 0.0, 0.0]!, [f32(0.0), 1.0, 0.0]!, [f32(0.0), 0.0, 1.0]!]
	mut singles := [][3]u8{cap: 3}
	for channel in 0 .. 3 {
		view.set_lights([neomys.directional_light([f32(0.0), 0.0, -1.0]!, colors[channel],
			1.0)])!
		singles << pixel(render(mut renderer, mut view, receiver, white)!, width / 2, height / 2)
	}
	for channel in 0 .. 3 {
		if singles[channel][channel] < 60 {
			return error('directional light ${channel} did not tint its own channel: ${singles[channel]}')
		}
		for other in 0 .. 3 {
			if other != channel && singles[channel][other] > 6 {
				return error('directional light ${channel} leaked into channel ${other}: ${singles[channel]}')
			}
		}
	}
	view.set_lights([
		neomys.directional_light([f32(0.0), 0.0, -1.0]!, colors[0], 1.0),
		neomys.directional_light([f32(0.0), 0.0, -1.0]!, colors[1], 1.0),
		neomys.directional_light([f32(0.0), 0.0, -1.0]!, colors[2], 1.0),
	])!
	mixed_color := pixel(render(mut renderer, mut view, receiver, white)!, width / 2, height / 2)
	for channel in 0 .. 3 {
		if mixed_color[channel] < singles[channel][channel] - 2 {
			return error('coloured lights did not add: mixed=${mixed_color}, single=${singles[channel]}')
		}
	}
	// The local kinds take the same field.
	view.set_lights([neomys.point_light([f32(0.0), 0.0, 1.2]!, [f32(0.0), 1.0, 0.0]!, 3.0, 4.0)])!
	green_point := pixel(render(mut renderer, mut view, receiver, white)!, width / 2, height / 2)
	if green_point[1] < 60 || green_point[0] > 6 || green_point[2] > 6 {
		return error('point light lost its green tint: ${green_point}')
	}
	view.set_lights([neomys.spot_light([f32(0.0), 0.0, 1.5]!, [f32(0.0), 0.0, -1.0]!, [
		f32(1.0),
		0.0,
		0.0,
	]!, 4.0, 5.0, 16.0, 28.0)])!
	red_spot := pixel(render(mut renderer, mut view, receiver, white)!, width / 2, height / 2)
	if red_spot[0] < 60 || red_spot[1] > 6 || red_spot[2] > 6 {
		return error('spot light lost its red tint: ${red_spot}')
	}
	// A negative or NaN channel is a bug in the caller, not a subtractive light.
	mut bad_color := neomys.point_light([f32(0.0), 0.0, 1.2]!, [f32(1.0), 0.0, 0.0]!, 1.0, 4.0)
	bad_color.color = [f32(-0.5), 0.0, 0.0]!
	mut rejected := false
	view.set_lights([bad_color]) or { rejected = true }
	if !rejected {
		return error('negative light color was accepted')
	}
	bad_color.color = [f32(math.sqrt(-1.0)), 0.0, 0.0]!
	view.add_light(bad_color) or { rejected = true }
	if !rejected {
		return error('NaN light color was accepted')
	}

	// A downward spot at the centre must leave the corners in ambient darkness.
	spot := neomys.spot_light([f32(0.0), 0.0, 1.5]!, [f32(0.0), 0.0, -1.0]!, [
		f32(0.2),
		0.5,
		1.0,
	]!,
		4.0, 5.0, 16.0, 28.0)
	view.set_lights([spot])!
	spot_pixels := render(mut renderer, mut view, receiver, white)!
	if pixel(spot_pixels, width / 2, height / 2)[2] < 30 {
		return error('spot light did not illuminate its centre')
	}
	if pixel(spot_pixels, 3, 3)[2] > 12 {
		return error('spot light leaked outside its cone')
	}

	// Two directional lights sum; a single legacy set_light still works after set_lights.
	left := neomys.directional_light([f32(0.2), -0.1, -1.0]!, [f32(0.5), 0.1, 0.1]!, 1.0)
	right := neomys.directional_light([f32(-0.2), -0.1, -1.0]!, [f32(0.1), 0.4, 0.1]!, 1.0)
	view.set_lights([left])!
	left_pixels := render(mut renderer, mut view, receiver, white)!
	view.set_lights([left, right])!
	both := render(mut renderer, mut view, receiver, white)!
	if both[0] < 40 || both[1] < 40 {
		return error('two directional lights did not sum: ${pixel(both, width / 2, height / 2)}')
	}
	mut lux := neomys.directional_light([f32(0.2), -0.1, -1.0]!, [0.5, 0.1, 0.1]!,
		100000.0)
	lux.units = .lux
	view.set_lights([lux])!
	lux_pixels := render(mut renderer, mut view, receiver, white)!
	left_center := pixel(left_pixels, width / 2, height / 2)
	lux_center := pixel(lux_pixels, width / 2, height / 2)
	for channel in 0 .. 3 {
		difference := int(lux_center[channel]) - int(left_center[channel])
		if difference < -2 || difference > 2 {
			return error('lux calibration differs: arbitrary=${left_center}, lux=${lux_center}')
		}
	}
	// Candela lights are physical: 1000 cd at 1 m and 4000 cd at 2 m give the same illuminance. Unit
	// intensity is calibrated at 1 m, and a wide range keeps the window near one at both distances.
	mut candela_near := neomys.point_light([f32(0.0), 0.0, 1.0]!, [f32(1.0), 0.4, 0.2]!, 1000.0,
		50.0)
	candela_near.units = .candela
	view.set_lights([candela_near])!
	near_pixels := render(mut renderer, mut view, receiver, white)!
	mut candela_far := neomys.point_light([f32(0.0), 0.0, 2.0]!, [f32(1.0), 0.4, 0.2]!, 4000.0,
		50.0)
	candela_far.units = .candela
	view.set_lights([candela_far])!
	far_pixels := render(mut renderer, mut view, receiver, white)!
	near_pixel := pixel(near_pixels, width / 2, height / 2)
	far_pixel := pixel(far_pixels, width / 2, height / 2)
	for channel in 0 .. 3 {
		difference := int(far_pixel[channel]) - int(near_pixel[channel])
		if difference < -2 || difference > 2 {
			return error('candela falloff is not inverse-square: near=${near_pixel}, far=${far_pixel}')
		}
	}
	view.set_light([f32(0.0), 0.0, -1.0]!, [f32(1.0), 1.0, 1.0]!)!
	legacy := render(mut renderer, mut view, receiver, white)!
	if legacy[0] < 50 {
		return error('legacy set_light stopped lighting the receiver')
	}

	// A caster covering only the left half must darken the left receiver while leaving the right lit.
	view.set_ambient([f32(0.1), 0.1, 0.1]!)
	view.clear_lights()
	view.set_light([f32(0.0), 0.0, -1.0]!, [f32(1.0), 1.0, 1.0]!)!
	mut shadow_receiver := renderer.upload_lit_mesh(quad(-1.0, 1.0, 0.8))!
	defer { renderer.destroy_lit_mesh(mut shadow_receiver) or {} }
	mut caster := renderer.upload_lit_mesh(quad(-0.8, -0.1, 0.2))!
	defer { renderer.destroy_lit_mesh(mut caster) or {} }
	mut shadow := renderer.create_shadow_map(64)!
	defer { renderer.destroy_shadow_map(mut shadow) or {} }
	identity_instance := [neomys.Instance{
		transform: neomys.mat4_identity()
		tint:      [f32(1.0), 1.0, 1.0, 1.0]!
	}]
	renderer.render_shadow_map_batch(mut view, mut shadow, neomys.mat4_identity(), [
		neomys.ShadowCaster{
			mesh:      caster
			instances: identity_instance
		},
	])!
	shadowed := render(mut renderer, mut view, shadow_receiver, white)!
	left_shadow := pixel(shadowed, 32, height / 2)
	right_lit := pixel(shadowed, 128, height / 2)
	if left_shadow[0] > right_lit[0] - 20 {
		return error('shadow did not land on the caster side: left=${left_shadow}, right=${right_lit}')
	}

	println('ok: point falloff, spot cone, multi-light sum and aligned shadow')
}

fn render(mut renderer neomys.Renderer, mut view neomys.View, receiver &neomys.LitMeshHandle,
	texture &neomys.Texture) ![]u8 {
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle_textured(receiver, neomys.mat4_identity(), neomys.mat4_identity(),
		texture)!
	renderer.end_view(mut view)!
	return view.pixels()
}

fn quad(x0 f32, x1 f32, z f32) neomys.LitMesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [x0, -1.0, z]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [x0, 1.0, z]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [x1, 1.0, z]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [x1, -1.0, z]!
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
