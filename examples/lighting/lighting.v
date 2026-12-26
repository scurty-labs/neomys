module main

import math
import neomys
import neomys.font as nfont
import os
import time

// The single lighting tour: a shadowed directional sun, two point lights with different ranges and
// colours, a sweeping spot, a static rim spot, ambient fill, distance fog, the procedural sky and 4x
// window SSAO. Lit cubes and alpha-tested foliage show how typed lights, spot cones, shadow bias and
// the global alpha cutoff meet in the lit shader.
//
// The camera looks almost level so the horizon and sky are in frame, and the fog and SSAO are tuned
// to read clearly rather than just being enabled.
//
// Build: v -o lighting lighting.v
// Run:   ./lighting            (or ./lighting N for N frames)

const width = 1200
const height = 720
const shadow_size = u32(2048)
const pi = f32(math.pi)

// Entry point. Errors are printed and turned into a non-zero exit code.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Builds the lit scene and runs the animated render loop.
fn run() ! {
	// An optional frame count lets the test harness run a fixed number of frames.
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}

	mut window := neomys.create_sdl_window('neomys lighting', width, height)!
	defer {
		window.destroy()
	}
	// MSAA gives SSAO a smoother depth image. The renderer falls back to a supported sample
	// count, and SSAO is skipped when 4x MSAA or depth is unavailable.
	mut renderer := neomys.create_renderer_from_provider_with_options(&window, neomys.RendererOptions{
		sample_count: 4
		ssao:         true
	})!
	defer {
		renderer.destroy()
	}
	// One view keeps the camera, lights, fog, sky and clear colour for the whole run.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!

	// Upload static geometry once. Lit meshes carry a position, colour, UV and normal, so the
	// lit shader can apply the typed lights and shadows.
	// A large floor lets the fog carry the ground into the horizon instead of showing a plane edge.
	mut ground := renderer.upload_lit_mesh(plane_mesh(200.0))!
	defer {
		renderer.destroy_lit_mesh(mut ground) or {}
	}
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut cube) or {}
	}
	mut leaves := renderer.upload_lit_mesh(leaf_card_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut leaves) or {}
	}
	// A 1x1 white texture lets untextured geometry use the textured lit pipelines. The
	// result is the same as binding no texture, but the draw path stays uniform.
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	// Generated leaf mask. Mipmaps keep the alpha-tested cards stable when they are far away.
	mut leaf_texture := renderer.create_texture_with_options(128, 128,
		make_leaf_texture(128), neomys.TextureOptions{
			mipmaps: true
		})!
	defer {
		renderer.destroy_texture(mut leaf_texture) or {}
	}
	// The text atlas is a renderer texture, so the example destroys it with the other assets.
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}

	// Instance transforms are CPU data. The renderer uploads them into the frame's shared
	// instance buffer when the frame is recorded.
	cube_instances := build_cube_instances()
	leaf_instances := build_leaf_instances()

	// The alpha cutoff removes the transparent part of each leaf card. The shadow bias and
	// darkness keep the sun's depth map from producing acne or flat black shadows.
	frame_view.set_alpha_cutoff(0.42)!
	frame_view.set_shadow_options(0.00004, 0.08, 0.90)!
	// Wider radius and stronger intensity than the nature scene so the contact darkening around the
	// cubes is obvious at this camera distance.
	renderer.set_window_ssao(neomys.SsaoSettings{
		radius:    1.9
		bias:      0.015
		intensity: 1.7
	})!

	// Every light is a plain value. Directional lights have no position; point and spot
	// lights use the helper constructors below. Only the sun casts a shadow here.
	sun_direction := normalize3([f32(0.42), -1.0, -0.22]!)
	sun := neomys.Light{
		kind:         .directional
		direction:    sun_direction
		color:        [f32(0.80), 0.86, 1.0]!
		intensity:    1.18
		casts_shadow: true
	}
	warm_point := neomys.point_light([f32(-5.5), 2.4, 4.0]!, [f32(1.0), 0.46, 0.20]!,
		3.8, 9.0)
	cool_point := neomys.point_light([f32(5.8), 3.0, -3.2]!, [f32(0.26), 0.60, 1.0]!,
		3.2, 10.0)
	rim_spot := neomys.spot_light([f32(-8.5), 6.0, -7.0]!, normalize3([f32(8.5), -5.0, 7.0]!),
		[f32(0.70), 0.36, 1.0]!, 8.0, 18.0, 12.0, 24.0)

	// Shadow maps are recorded before the main frame. One 2048x2048 map covers the sun's
	// view; the floor receives it and the instanced cubes cast into it.
	mut shadow := renderer.create_shadow_map(shadow_size)!
	defer {
		renderer.destroy_shadow_map(mut shadow) or {}
	}
	shadow_vp := shadow_view_projection(sun_direction)
	casters := [neomys.ShadowCaster{
		mesh:      cube
		instances: cube_instances
	}]
	renderer.render_shadow_map_batch(mut frame_view, mut shadow, shadow_vp, casters)!

	// Ambient lifts the darkest sides. Fog matches the sky horizon so the floor fades out
	// instead of ending at a hard edge.
	frame_view.set_ambient([f32(0.090), 0.105, 0.160]!)
	frame_view.set_fog([f32(0.10), 0.14, 0.24]!, 0.04, 6.0)!
	ssao_active := renderer.window_ssao_active()

	started := time.now()
	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}

		// The camera orbits slowly so the view changes without hiding the light pools.
		t := f32(time.since(started).seconds())
		angle := t * 0.10
		// Nearly level: the horizon sits below the HUD, leaving a sky band in frame without losing
		// the cube/floor contacts that make the SSAO readable.
		eye := [f32(cosf(angle) * 11.5), 4.6, sinf(angle) * 11.5]!
		target := [f32(0.0), 3.5, 0.0]!
		up := [f32(0.0), 1.0, 0.0]!
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(52)), aspect, 0.1, 160.0)
		view := neomys.mat4_look_at(eye, target, up)
		vp := neomys.mat4_mul(projection, view)
		forward := normalize3([target[0] - eye[0], target[1] - eye[1], target[2] - eye[2]]!)
		tan_half_fov := f32(math.tan(26.0 * math.pi / 180.0))

		frame_view.set_camera_position(eye)
		frame_view.set_sky_camera(forward, up, tan_half_fov, aspect)
		frame_view.set_sky_colors([f32(0.018), 0.030, 0.085]!, [f32(0.20), 0.24, 0.42]!, [
			f32(0.018),
			0.022,
			0.045,
		]!)
		// The sky shader and the window SSAO pass need the same camera basis as the main view.
		frame_view.set_sky_params(0.4, 1.0, 0.9, 0.03)
		renderer.set_window_ssao_camera(tan_half_fov, aspect, 0.1, 160.0)!

		// The sweep spot moves; the other four lights stay fixed. set_lights replaces the
		// view's light list, so build the complete list each frame.
		sweep := t * 0.25
		spot_position := [f32(cosf(sweep) * 3.0), 8.0, sinf(sweep) * 3.0]!
		spot_direction := normalize3([-spot_position[0], -spot_position[1], -spot_position[2]]!)
		sweep_spot := neomys.spot_light(spot_position, spot_direction,
			[f32(1.0), 0.88, 0.62]!, 20.0, 22.0, 7.0, 15.0)
		frame_view.set_lights([sun, warm_point, cool_point, sweep_spot, rim_spot])!

		// Draw the sky first, then opaque geometry, then alpha-tested leaves, then the HUD.
		// The HUD is a 2D overlay and does not write depth.
		frame_view.clear = [f32(0.012), 0.018, 0.035, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_sky()!
		renderer.draw_lit_handle_textured(ground, neomys.mat4_identity(), vp, white)!
		renderer.draw_lit_instanced_handle_textured(&cube, vp, white, cube_instances)!
		renderer.draw_lit_instanced_handle_textured_masked(&leaves, vp, &leaf_texture,
			leaf_instances)!
		draw_hud(mut renderer, mut font, t, ssao_active)!
		renderer.end_view(mut frame_view)!
		frame++
	}
	println('rendered ${frame} lighting frames')
}

// A single large quad with an up-facing normal, used as the floor.
fn plane_mesh(size f32) neomys.LitMesh {
	half := size * 0.5
	white := [f32(0.68), 0.69, 0.65, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-half), 0.0, -half]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(-half), 0.0, half]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(half), 0.0, half]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(half), 0.0, -half]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

// Two crossed vertical cards: enough silhouette for a leafy clump without a real mesh, and a good
// test of the two-sided alpha-tested lit pipeline.
fn leaf_card_mesh() neomys.LitMesh {
	card_width := f32(2.4)
	card_height := f32(2.2)
	color := [f32(0.8), 0.95, 0.72, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-card_width * 0.5), 0.0, 0.0]!
				color:  color
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(card_width * 0.5), 0.0, 0.0]!
				color:  color
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(card_width * 0.5), card_height, 0.0]!
				color:  color
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(-card_width * 0.5), card_height, 0.0]!
				color:  color
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(0.0), 0.0, -card_width * 0.5]!
				color:  color
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(0.0), 0.0, card_width * 0.5]!
				color:  color
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(0.0), card_height, card_width * 0.5]!
				color:  color
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(0.0), card_height, -card_width * 0.5]!
				color:  color
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7]
	}
}

// Places seven lit cubes in a ring, plus a plinth and a tall block that make the shadow
// direction and the SSAO contact darkening easy to see.
fn build_cube_instances() []neomys.Instance {
	mut instances := []neomys.Instance{cap: 9}
	palette := [
		[f32(1.00), 0.76, 0.62, 1.0]!,
		[f32(0.66), 0.90, 1.00, 1.0]!,
		[f32(1.00), 0.88, 0.66, 1.0]!,
		[f32(0.80), 0.74, 1.00, 1.0]!,
		[f32(0.62), 1.00, 0.86, 1.0]!,
		[f32(1.00), 0.70, 0.74, 1.0]!,
		[f32(0.86), 0.92, 1.00, 1.0]!,
	]
	for i in 0 .. 7 {
		angle := f32(i) * 2.0 * pi / 7.0
		scale := 0.72 + 0.22 * f32(i % 3)
		x := cosf(angle) * 4.6
		z := sinf(angle) * 4.6
		model := neomys.mat4_mul(neomys.mat4_translate(x, scale * 0.5, z),
			neomys.mat4_mul(neomys.mat4_rotate_y(angle),
				neomys.mat4_scale(scale, scale, scale)))
		instances << neomys.Instance{
			transform: model
			tint:      palette[i % palette.len]
		}
	}
	// A plinth and a tall block give the SSAO a concave corner and a raised silhouette to darken,
	// and make the shadow direction easy to read.
	instances << neomys.Instance{
		transform: neomys.mat4_mul(neomys.mat4_translate(-7.8, 0.15, 0.0),
			neomys.mat4_scale(3.4, 0.3, 3.4))
		tint:      [f32(0.78), 0.74, 0.70, 1.0]!
	}
	instances << neomys.Instance{
		transform: neomys.mat4_mul(neomys.mat4_translate(-7.8, 1.9, 0.0),
			neomys.mat4_scale(0.9, 3.2, 0.9))
		tint:      [f32(0.90), 0.86, 0.80, 1.0]!
	}
	return instances
}

// Scatters alpha-tested leaf cards around the cubes. The cards are two-sided so they are
// visible from both sides of the ring.
fn build_leaf_instances() []neomys.Instance {
	mut instances := []neomys.Instance{cap: 12}
	for i in 0 .. 12 {
		angle := f32(i) * 2.0 * pi / 12.0 + 0.08
		radius := 8.4 + f32(i % 3) * 0.8
		scale := 1.05 + 0.22 * f32(i % 4)
		x := cosf(angle) * radius
		z := sinf(angle) * radius
		model := neomys.mat4_mul(neomys.mat4_translate(x, 0.0, z),
			neomys.mat4_mul(neomys.mat4_rotate_y(angle * 1.7),
				neomys.mat4_scale(scale, scale, scale)))
		instances << neomys.Instance{
			transform: model
			tint:      [f32(0.42) + 0.05 * f32(i % 3), 0.72, 0.4, 1.0]!
		}
	}
	return instances
}

// A handful of overlapping ellipses gives a leaf-cluster alpha mask. The lit shader discards texels
// below set_alpha_cutoff, so the square card becomes foliage.
fn make_leaf_texture(size int) []u8 {
	mut pixels := []u8{len: size * size * 4}
	half := f32(size) * 0.5
	for y in 0 .. size {
		for x in 0 .. size {
			fx := (f32(x) + 0.5 - half) / half
			fy := (f32(y) + 0.5 - half) / half
			mut alpha := f32(0)
			mut shade := f32(0)
			for i in 0 .. 9 {
				angle := f32(i) * 0.7
				center_x := cosf(angle) * 0.42
				center_y := sinf(angle) * 0.36
				dx := fx - center_x
				dy := fy - center_y
				rx := dx * cosf(angle * 1.3) + dy * sinf(angle * 1.3)
				ry := -dx * sinf(angle * 1.3) + dy * cosf(angle * 1.3)
				distance := (rx * rx) / (0.34 * 0.34) + (ry * ry) / (0.15 * 0.15)
				if distance < 1.0 {
					alpha = 255
					shade = 0.8 + 0.2 * f32(i % 3)
				}
			}
			// A central blob closes the rosette, so the card reads as a leaf clump, not a ring.
			if fx * fx + fy * fy < 0.34 * 0.34 {
				alpha = 255
				shade = 0.95
			}
			index := (y * size + x) * 4
			pixels[index] = u8(124 * shade)
			pixels[index + 1] = u8(224 * shade)
			pixels[index + 2] = u8(124 * shade)
			pixels[index + 3] = u8(alpha)
		}
	}
	return pixels
}

// Builds the sun's camera. It looks from ``-direction`` toward the scene and uses a square
// 55-degree projection, matching the shadow map's square texture.
fn shadow_view_projection(direction [3]f32) neomys.Mat4 {
	eye := [f32(-direction[0] * 20.0), -direction[1] * 20.0, -direction[2] * 20.0]!
	projection := neomys.mat4_perspective(f32(math.radians(55)), 1.0, 1.0, 60.0)
	view := neomys.mat4_look_at(eye, [f32(0.0), 1.0, 0.0]!, [f32(0.0), 1.0, 0.0]!)
	return neomys.mat4_mul(projection, view)
}

// Returns a unit vector, or zero for a vector too short to normalize safely.
fn normalize3(v [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])))
	if length <= 0.000001 {
		return [f32(0), 0, 0]!
	}
	return [v[0] / length, v[1] / length, v[2] / length]!
}

// Small wrappers keep the animation code readable: V's math functions use f64, while the
// renderer's matrices use f32.
fn cosf(x f32) f32 {
	return f32(math.cos(f64(x)))
}

// f32 wrapper around sin, like cosf above.
fn sinf(x f32) f32 {
	return f32(math.sin(f64(x)))
}

// Draws the 2D HUD after the 3D scene and reports which optional lighting features are active.
fn draw_hud(mut renderer neomys.Renderer, mut font nfont.TextFont, t f32, ssao_active bool) ! {
	ssao := if ssao_active { 'SSAO 4X' } else { 'SSAO OFF' }
	renderer.draw_rect(24, 24, 1000, 190, [f32(0.018), 0.028, 0.060, 0.88])!
	renderer.draw_rect(24, 24, 260, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(284, 24, 340, 3, [f32(0.42), 0.80, 1.0, 1.0])!
	renderer.draw_rect(624, 24, 400, 3, [f32(1.0), 0.56, 0.44, 1.0])!
	font.draw_text(mut renderer, 44, 40, 4.0, 'LIGHTING LAB', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 44, 82, 2.5, 'SUN SHADOW  ·  WARM POINT  ·  COOL POINT  ·  SWEEP SPOT  ·  RIM SPOT',
		[f32(0.82), 0.88, 0.98, 1.0])!
	font.draw_text(mut renderer, 44, 114, 2.4, 'AMBIENT  ·  FOG  ·  SKY  ·  ${ssao}  ·  ALPHA FOLIAGE  ·  5 LIGHTS',
		[f32(0.68), 0.80, 0.94, 1.0])!
	font.draw_text(mut renderer, 44, 146, 2.4, 'POINT RANGES 9 + 10  ·  SPOT CONES 7° + 12°  ·  SHADOW BIAS',
		[f32(0.68), 0.80, 0.94, 1.0])!
	font.draw_text(mut renderer, 44, 178, 2.2, 'T ${int(t)}  ·  CAMERA ORBIT', [
		f32(0.55),
		0.78,
		1.0,
		1.0,
	])!
}
