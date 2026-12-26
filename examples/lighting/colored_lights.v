module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Coloured lighting with visible light sources: three spot lights, one red, one green and one blue,
// orbit above three cubes on a floor. Each spot carries its own 1024x1024 shadow-atlas tile, so every
// colour casts its own shadow, and each one sets `glow` so the light itself is drawn as a halo in the
// air (renderer.draw_light_glows). Each light styles its own halo, so the red source is a wide soft
// diamond, the green a round bloom and the blue a tight square. Where the coloured pools overlap they
// add.
// Build: v -o colored_lights colored_lights.v
// Run:   xvfb-run -a ./colored_lights      (or ./colored_lights N for N frames)

const shadow_tile = 1024
const orbit_radius = 5.4
const orbit_height = 3.1
const cube_radius = 2.2

// One halo style per light, in the same order as `colors`: the shape, spread, edge softness and core
// strength all differ, so three glows with different colors still read apart where they overlap.
const glow_shapes = [neomys.GlowShape.diamond, .circle, .square]
const glow_falloffs = [f32(1.2), 2.5, 6.0]
const glow_softnesses = [f32(0.6), 0.35, 0.1]
const glow_cores = [f32(0.4), 1.0, 1.0]

// Entry point. Errors are printed and turned into a non-zero exit code.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Creates the scene and runs the animated render loop.
fn run() ! {
	// This example creates a window and a renderer for it. The deferred calls run on every
	// exit path, so a failed argument or asset load cannot leak the window or its GPU objects.
	mut window := neomys.create_sdl_window('neomys colored lights', 1080, 680)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	// The view owns the clear colour, camera and light state. Create it once and reuse it;
	// begin_view refreshes its size and pass scope after a resize.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.035), 0.048, 0.095, 1.0]!
	})!
	// Static meshes are uploaded once. Every frame can then draw them without another CPU
	// copy or GPU allocation.
	mut floor := renderer.upload_lit_mesh(floor_mesh())!
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut floor) or {}
		renderer.destroy_lit_mesh(mut cube) or {}
	}
	// Three casting spots, three atlas tiles, no cascades: the slots after them stay unused.
	mut atlas := renderer.create_shadow_atlas(shadow_tile, 0, 3, 0)!
	defer {
		renderer.destroy_shadow_atlas(mut atlas) or {}
	}
	// The text atlas is a regular renderer texture, so the example destroys it explicitly.
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	// Scene-wide look: a cool ambient fill, a small shadow bias and a dark night sky. The
	// coloured spot lights provide almost all of the visible light.
	frame_view.set_ambient([f32(0.14), 0.15, 0.20]!)
	frame_view.set_shadow_options(0.00004, 0.05, 0.8)!
	frame_view.set_sky_colors([f32(0.03), 0.045, 0.10]!, [f32(0.18), 0.20, 0.34]!, [
		f32(0.025),
		0.03,
		0.05,
	]!)
	frame_view.set_sky_params(0.32, 0.0, 0.3, 0.15)

	// A fixed camera looks slightly down at the ring of cubes. Only the spot lights move.
	up := [f32(0.0), 1.0, 0.0]!
	eye := [f32(0.0), 5.4, 11.4]!
	target := [f32(0.0), 1.7, 0.0]!
	fov := f32(math.radians(45.0))
	camera := neomys.Camera{
		eye:    eye
		target: target
		up:     up
		fov_y:  fov
		near:   0.1
		far:    80.0
	}
	// Each cube sits at the phase of its own light, so the light hovers over the cube it lights.
	cube_angles := [math.pi * 0.5, math.pi * 0.5 + math.pi * 2.0 / 3.0,
		math.pi * 0.5 + math.pi * 4.0 / 3.0]
	colors := [[f32(1.0), 0.16, 0.12]!, [f32(0.18), 1.0, 0.26]!, [f32(0.22), 0.42, 1.0]!]
	mut cubes := []neomys.Instance{cap: 3}
	for angle in cube_angles {
		cubes << neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate(f32(cube_radius * math.cos(angle)), 0.5,
				f32(cube_radius * math.sin(angle))), neomys.mat4_rotate_y(f32(angle)))
			tint:      [f32(0.96), 0.95, 0.93, 1.0]!
		}
	}
	// The floor only receives shadows. The cube instances are the casters, so the shadow
	// atlas stores three copies of the same mesh under different lights.
	casters := [neomys.ShadowCaster{
		mesh:      cube
		instances: cubes
	}]

	// An optional frame count makes the example usable in automated captures.
	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}
	println('window open: close it to quit, or run ./colored_lights N for N frames')

	mut frame := 0
	mut halos := 0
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
		// The spots orbit, so their light data is rebuilt every frame. The meshes stay fixed;
		// only the light positions and directions change.
		t := f32(time.since(started).seconds())
		mut spots := [][3]f32{cap: 3}
		mut lights := []neomys.Light{cap: 4}
		for i in 0 .. 3 {
			angle := f64(cube_angles[i] + t * 0.5)
			position := [f32(orbit_radius * math.cos(angle)), f32(orbit_height),
				f32(orbit_radius * math.sin(angle))]!
			aim := [f32(cube_radius * math.cos(cube_angles[i])), 0.5,
				f32(cube_radius * math.sin(cube_angles[i]))]!
			mut spot := neomys.spot_light(position, unit3([aim[0] - position[0], aim[1] - position[1],
				aim[2] - position[2]]!), colors[i], 3.2, 28.0, 16.0, 30.0)
			spot.casts_shadow = true
			// The optional visible effect: the light draws its own halo, tinted by its color and
			// styled by the knobs below, which are per light rather than one look for every source.
			spot.glow = true
			spot.glow_radius = 1.05
			spot.glow_shape = glow_shapes[i]
			spot.glow_falloff = glow_falloffs[i]
			spot.glow_softness = glow_softnesses[i]
			spot.glow_core = glow_cores[i]
			lights << spot
			spots << position
		}
		// A dim neutral fill keeps the shaded sides readable without washing the colours out.
		lights << neomys.directional_light([f32(-0.2), -1.0, -0.35]!, [f32(0.5), 0.55, 0.7]!, 0.28)
		frame_view.set_lights(lights)!
		frame_view.set_camera_position(eye)

		// Record the shadow atlas before the main scene. Each casting spot gets its own tile,
		// so the three coloured pools do not share one depth map.
		aspect := f32(renderer.width) / f32(renderer.height)
		renderer.render_shadow_atlas(mut frame_view, mut atlas, camera, aspect, casters)!

		projection := neomys.mat4_perspective(fov, aspect, 0.1, 80.0)
		view := neomys.mat4_look_at(eye, target, up)
		vp := neomys.mat4_mul(projection, view)
		forward := unit3([target[0] - eye[0], target[1] - eye[1], target[2] - eye[2]]!)
		frame_view.set_sky_camera(forward, up, f32(math.tan(f64(fov) * 0.5)), aspect)
		// Draw order matters: sky first, then opaque geometry, then transparent glows and HUD.
		// Glows test against the cube depth, so they stay hidden behind solid objects.
		frame_view.clear = [f32(0.035), 0.048, 0.095, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_sky()!
		renderer.draw_lit_handle(floor, neomys.mat4_identity(), vp)!
		renderer.draw_lit_instanced_handle(cube, vp, cubes)!
		// The light sources themselves, after the opaque scene so they depth-test against it.
		halos = renderer.draw_light_glows(frame_view, camera, aspect)!
		draw_hud(mut renderer, font, t, spots, halos)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; ${shadow_tile}x${shadow_tile} tile per coloured spot, ${halos} glowing light sources')
}

// Draws the 2D overlay after the 3D scene. A HUD is just textured rectangles and bitmap text;
// it does not need a separate render pass.
fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont, t f32, spots [][3]f32,
	halos int) ! {
	w := f32(renderer.width)
	renderer.draw_rect(20, 18, 720, 156, [f32(0.018), 0.028, 0.060, 0.88])!
	renderer.draw_rect(20, 18, 220, 3, [f32(1.0), 0.56, 0.44, 1.0])!
	renderer.draw_rect(240, 18, 240, 3, [f32(0.55), 0.92, 0.76, 1.0])!
	renderer.draw_rect(480, 18, 260, 3, [f32(0.42), 0.80, 1.0, 1.0])!
	font.draw_text(mut renderer, 34, 34, 4.0, 'COLOURED LIGHTS', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 74, 2.4, 'THREE SPOTS  ·  THREE SHADOW TILES  ·  ${halos} GLOWS', [
		f32(0.82),
		0.88,
		0.98,
		1.0,
	]!)!
	font.draw_text(mut renderer, 34, 104, 2.4, 'POOLS ADD WHERE THEY OVERLAP  ·  EACH LIGHT HAS ITS OWN GLOW STYLE', [
		f32(0.68),
		0.80,
		0.94,
		1.0,
	]!)!
	font.draw_text(mut renderer, 34, 134, 2.2, 'R ${spots[0][0]:.1f},${spots[0][2]:.1f}   G ${spots[1][0]:.1f},${spots[1][2]:.1f}   B ${spots[2][0]:.1f},${spots[2][2]:.1f}   T=${t:.1f}', [
		f32(0.55),
		0.78,
		1.0,
		1.0,
	]!)!
	// The same SDF glow in pixel space: the 2D entry point draws these HUD pips, one per shape, with the
	// falloff rising left to right so the tighter halo is visible beside the wider one.
	shapes := [neomys.GlowShape.circle, .square, .diamond]
	colors := [[f32(1.0), 0.42, 0.32]!, [0.42, 0.95, 0.5]!, [0.5, 0.62, 1.0]!]
	for i, shape in shapes {
		renderer.draw_glow_2d(w - 214.0 + f32(i) * 56.0, 88.0, neomys.GlowStyle{
			color:     colors[i]
			intensity: 1.0
			radius:    24.0
			falloff:   1.6 + f32(i) * 1.4
			softness:  0.35
			core:      0.9
			shape:     shape
		})!
	}
	font.draw_text(mut renderer, w - 220.0, 130.0, 2.2, 'SDF GLOW 2D', [f32(0.82), 0.88, 0.98,
		1.0])!
}

// Returns a unit-length copy of a vector. A zero vector stays zero, so a spot with a bad
// aim vector cannot produce NaNs.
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
	color := [f32(0.66), 0.68, 0.74, 1.0]!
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
