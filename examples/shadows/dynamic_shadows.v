module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Dynamic lighting and real-time shadows: two cubes stand on a floor while one spot light, mounted on
// a figure-8 orbit, aims at them and sweeps its cone across the yard. No ray tracing: the spot gets
// its own 1024x1024 shadow-atlas tile, PCF filtered and rebuilt from its current orbit position every
// frame, and the lit shader samples each casting light's own map (spot lights one tile, point lights
// six faces, cascades for the first directional light). A dim unshadowed fill keeps the yard readable
// outside the cone.
// Build: v -o dynamic_shadows dynamic_shadows.v
// Run:   xvfb-run -a ./dynamic_shadows      (or ./dynamic_shadows N for N frames)

const shadow_tile = 1024
const orbit_radius = 8.0
const orbit_height = 6.5
// The figure-8 is pushed a little past the centre so the light never points straight down, which
// would make the light camera's up vector degenerate.
const orbit_center_z = 2.0

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys dynamic shadows', 960, 600)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	// Cleanup runs in reverse order at function exit: renderer resources first, then the window.
	defer {
		renderer.destroy()
		window.destroy()
	}
	// A view owns the target, clear colour and camera/light state for one rendered frame.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.028), 0.040, 0.085, 1.0]!
	})!
	// Upload the floor and cube once. Every frame draws the same GPU-resident meshes.
	mut floor := renderer.upload_lit_mesh(floor_mesh())!
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut floor) or {}
		renderer.destroy_lit_mesh(mut cube) or {}
	}
	// Atlas arguments: tile size, directional cascades, spot tiles and point-light faces.
	// No cascades: the only casting light is the orbiting spot, which takes one atlas tile.
	mut atlas := renderer.create_shadow_atlas(shadow_tile, 0, 1, 0)!
	defer {
		renderer.destroy_shadow_atlas(mut atlas) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	frame_view.set_ambient([f32(0.19), 0.20, 0.28]!)
	// Depth bias and a small world-space normal offset keep the floor free of acne at this light
	// distance; darkness 0.82 keeps a little ambient in the shadow so the cubes stay readable.
	frame_view.set_shadow_options(0.00004, 0.05, 0.82)!
	frame_view.set_sky_colors([f32(0.045), 0.065, 0.16]!, [f32(0.34), 0.30, 0.52]!, [
		f32(0.05),
		0.05,
		0.08,
	]!)
	frame_view.set_sky_params(0.35, 0.18, 0.3, 0.15)

	up := [f32(0.0), 1.0, 0.0]!
	eye := [f32(0.0), 5.1, 11.6]!
	target := [f32(0.0), 0.75, 0.4]!
	// A small yard of coloured cubes gives the sweeping spot shadows more shapes to play across.
	cubes := [
		cube_instance(-2.0, 0.7, 1.35, 0.35, [f32(0.97), 0.94, 0.86, 1.0]!),
		cube_instance(2.0, 0.7, 1.15, -0.35, [f32(1.0), 0.72, 0.46, 1.0]!),
		cube_instance(-4.6, -0.4, 0.85, 0.7, [f32(0.52), 0.84, 0.95, 1.0]!),
		cube_instance(0.3, -2.8, 0.7, 0.2, [f32(0.78), 0.64, 1.0, 1.0]!),
		cube_instance(4.4, -0.2, 0.9, -0.6, [f32(0.55), 0.92, 0.76, 1.0]!),
		cube_instance(-3.4, 3.0, 0.55, 1.0, [f32(1.0), 0.84, 0.52, 1.0]!),
		cube_instance(3.5, 3.2, 0.6, -0.2, [f32(1.0), 0.68, 0.68, 1.0]!),
	]
	casters := [neomys.ShadowCaster{
		mesh:      cube
		instances: cubes
	}]
	camera := neomys.Camera{
		eye:    eye
		target: target
		up:     up
		fov_y:  f32(math.radians(45.0))
		near:   0.1
		far:    80.0
	}

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}
	println('window open: close it to quit, or run ./dynamic_shadows N for N frames')

	mut frame := 0
	started := time.now()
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
		t := f32(time.since(started).seconds())
		// Lemniscate of Gerono in a horizontal plane: x = a*cos(u), z = a*sin(u)*cos(u). The result is
		// a closed figure-8 that crosses itself once per loop.
		u := f64(t) * 0.45
		orbit_x := f32(orbit_radius * math.cos(u))
		orbit_z := f32(orbit_radius * math.sin(u) * math.cos(u) + orbit_center_z)
		light_position := [orbit_x, f32(orbit_height), orbit_z]!
		// The orbiting light is a real spot mounted on the orbit: it aims at the cubes and carries a
		// cone, so its shadow is a local light shadow rather than a parallel projection. A dim fill
		// (no shadow) keeps everything outside the cone readable.
		aim := [f32(0.0), 0.55, 0.4]!
		light_direction := unit3([aim[0] - light_position[0], aim[1] - light_position[1],
			aim[2] - light_position[2]]!)
		mut spot := neomys.spot_light(light_position, light_direction, [f32(1.0), 0.72, 0.38]!, 7.5,
			36.0, 26.0, 48.0)
		spot.casts_shadow = true
		fill := neomys.directional_light([f32(-0.25), -1.0, -0.4]!, [f32(0.32), 0.50, 1.0]!, 0.42)
		frame_view.set_lights([spot, fill])!
		frame_view.set_camera_position(eye)

		aspect := f32(renderer.width) / f32(renderer.height)
		// This is the "not baked" part: the atlas re-renders the spot's tile from its current orbit
		// position every frame, and the lit pass reads that light's own tile and matrix. The shadow
		// pass runs before begin_view because it submits its own depth-only command buffer.
		renderer.render_shadow_atlas(mut frame_view, mut atlas, camera, aspect, casters)!

		projection := neomys.mat4_perspective(f32(math.radians(45)), aspect, 0.1, 80.0)
		view := neomys.mat4_look_at(eye, target, up)
		vp := neomys.mat4_mul(projection, view)
		forward := unit3([target[0] - eye[0], target[1] - eye[1], target[2] - eye[2]]!)
		frame_view.set_sky_camera(forward, up, f32(math.tan(f64(math.radians(45)) * 0.5)), aspect)
		frame_view.clear = [f32(0.028), 0.040, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// Draw order matters: the sky writes only pixels with no geometry, the floor receives the
		// shadows, and the instanced cubes are lit and shadowed by the atlas above.
		renderer.draw_sky()!
		renderer.draw_lit_handle(floor, neomys.mat4_identity(), vp)!
		renderer.draw_lit_instanced_handle(cube, vp, cubes)!
		draw_hud(mut renderer, font, t, light_direction, light_position)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; ${shadow_tile}x${shadow_tile} spot shadow tile rebuilt each frame')
}

// Draws a small status panel after the lit scene. 2D draws are recorded into the same frame and
// appear over the 3D result.
fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont, t f32, light_dir [3]f32,
	light_pos [3]f32) ! {
	w := f32(renderer.width)
	panel_w := f32(math.min(840.0, f64(w - 40.0)))
	renderer.draw_rect(20, 18, panel_w, 158, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 18, 140, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(166, 18, 150, 3, [f32(1.0), 0.56, 0.44, 0.95])!
	renderer.draw_rect(322, 18, panel_w - 312, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 30, 4.0, 'DYNAMIC SPOT SHADOWS', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.4, '1024 SPOT TILE · REBUILT EVERY FRAME', [
		f32(0.80),
		0.88,
		0.98,
		1.0,
	]!)!
	font.draw_text(mut renderer, 34, 102, 2.4, 'FIGURE-8 ORBIT · T=${t:.1f} · POS ${light_pos[0]:.1f} ${light_pos[1]:.1f} ${light_pos[2]:.1f}', [
		f32(0.68),
		0.80,
		0.94,
		1.0,
	]!)!
	font.draw_text(mut renderer, 34, 132, 2.2, 'DIR ${light_dir[0]:.2f} ${light_dir[1]:.2f} ${light_dir[2]:.2f} · SPOT SHADOW + COOL FILL', [
		f32(0.58),
		0.68,
		0.84,
		1.0,
	]!)!
}

// Builds one grounded, uniformly scaled cube instance for the yard.
fn cube_instance(x f32, z f32, scale f32, yaw f32, tint [4]f32) neomys.Instance {
	return neomys.Instance{
		transform: neomys.mat4_mul(neomys.mat4_translate(x, scale * 0.5, z),
			neomys.mat4_mul(neomys.mat4_rotate_y(yaw), neomys.mat4_scale(scale, scale, scale)))
		tint:      tint
	}
}

// Returns a unit-length copy of a 3D vector. Light directions must be normalized, or the shader's
// dot products change brightness with the vector's length.
fn unit3(v [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])))
	if length == 0 {
		return [f32(0), 0, 0]!
	}
	return [v[0] / length, v[1] / length, v[2] / length]!
}

// A 40x40 floor with an up-facing normal; the lit pipeline culls back faces, so the winding has to
// face +y.
fn floor_mesh() neomys.LitMesh {
	size := f32(20.0)
	color := [f32(0.68), 0.65, 0.74, 1.0]!
	up := [f32(0.0), 1.0, 0.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-size), 0.0, -size]!
				color:  color
				uv:     [f32(0.0), 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(size), 0.0, -size]!
				color:  color
				uv:     [f32(1.0), 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(size), 0.0, size]!
				color:  color
				uv:     [f32(1.0), 1.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(-size), 0.0, size]!
				color:  color
				uv:     [f32(0.0), 1.0]!
				normal: up
			},
		]
		indices:  [u32(0), 2, 1, 0, 3, 2]
	}
}
