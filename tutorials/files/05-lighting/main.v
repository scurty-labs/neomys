module main

import math
import os
import time
import neomys

// Lighting and shadows tutorial.
// A directional sun lights a floor and two spinning cubes. The cubes render into a depth shadow
// map first, and the lit pass samples that map so the cubes cast shadows onto the floor.
// Build: v -d x11 -o /tmp/tutorial-05 shrew/neomys/tutorials/files/05-lighting/main.v
// Run:   /tmp/tutorial-05          (or /tmp/tutorial-05 120 for 120 frames)

const width = 900
const height = 560

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// Read an optional frame count. No argument runs until the window closes.
	mut limit := 0
	for arg in os.args[1..] {
		if arg == '--' {
			continue
		}
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	// A window borrows a Vulkan surface from X11; the renderer owns the device and swapchain.
	mut window := neomys.create_window('neomys tutorial 05 - lighting', width, height)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		// Destroy the renderer before the window it presents into.
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.012), 0.016, 0.028, 1.0]!
	})!

	// The built-in cube carries normals and per-face colours. Upload it once, then draw it with
	// many model matrices.
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut cube) or {}
	}
	// A floor is one lit quad with an up-facing normal. Without a normal the lit shader cannot
	// calculate the angle to the light.
	mut floor := renderer.upload_lit_mesh(floor_mesh(8.0))!
	defer {
		renderer.destroy_lit_mesh(mut floor) or {}
	}

	// One typed directional light. The direction is the direction the light travels, so a
	// negative y component points down toward the floor.
	mut sun := neomys.directional_light([f32(-0.45), -1.0, -0.35]!,
		[f32(1.0), 0.95, 0.82]!, 1.35)
	// A single-map view shadows one directional light. Mark the sun as the caster.
	sun.casts_shadow = true
	frame_view.set_lights([sun])!
	// Ambient fill lifts the faces that point away from the sun.
	frame_view.set_ambient([f32(0.06), 0.075, 0.11]!)
	// Bias and normal offset keep shadow acne away; darkness 1.0 is a full shadow.
	frame_view.set_shadow_options(0.00005, 0.03, 0.72)!

	// A shadow map is a depth texture rendered from the light's point of view.
	mut shadow := renderer.create_shadow_map(1024)!
	defer {
		renderer.destroy_shadow_map(mut shadow) or {}
	}
	// The light camera stands opposite the light travel direction. It looks at the origin and
	// covers the floor and both cubes. The aspect is 1 because the shadow map is square.
	light_eye := [f32(4.5), 9.0, 3.5]!
	light_target := [f32(0.0), 0.4, 0.0]!
	light_up := [f32(0.0), 1.0, 0.0]!
	light_projection := neomys.mat4_perspective(f32(math.radians(55)), 1.0, 0.1, 30.0)
	light_view := neomys.mat4_look_at(light_eye, light_target, light_up)
	light_vp := neomys.mat4_mul(light_projection, light_view)

	// The main camera looks down at the tabletop scene.
	eye := [f32(5.2), 3.6, 6.0]!
	target := [f32(0.0), 0.5, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!

	started := time.now()
	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			// A minimized window has a zero-sized drawable. Wait for it to return.
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}

		// Seconds since the first frame drive the cube rotation.
		t := f32(time.since(started).seconds())
		spin := t * 0.7
		cube_instances := [
			neomys.Instance{
				transform: neomys.mat4_mul(neomys.mat4_translate(0.0, 0.68, 0.0),
					neomys.mat4_mul(neomys.mat4_rotate_y(spin), neomys.mat4_scale(1.25, 1.25,
						1.25)))
				tint:      [f32(0.95), 0.62, 0.42, 1.0]!
			},
			neomys.Instance{
				transform: neomys.mat4_mul(neomys.mat4_translate(1.6, 0.4, 0.55),
					neomys.mat4_mul(neomys.mat4_rotate_y(-spin * 1.3), neomys.mat4_scale(0.72,
						0.72, 0.72)))
				tint:      [f32(0.48), 0.72, 0.95, 1.0]!
			},
		]

		// Render the depth map before the main view. This call also makes the map the view's
		// shadow source, so lit draws below pick it up without extra binding code. The shadow
		// pass runs first on the queue; the lit pass samples its finished depth values.
		renderer.render_shadow_map(mut frame_view, mut shadow, light_vp, cube, cube_instances)!

		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(52)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, target, up)
		vp := neomys.mat4_mul(projection, view)
		frame_view.set_camera_position(eye)

		if !renderer.begin_view(mut frame_view)! {
			// The swapchain was out of date. Try again on the next loop iteration.
			continue
		}
		// The floor is not a shadow caster, so it only appears in the main lit pass.
		renderer.draw_lit_handle(floor, neomys.mat4_identity(), vp)!
		// One instanced lit draw queues both cubes. The shader applies the sun, ambient and the
		// shadow map to each fragment.
		renderer.draw_lit_instanced_handle(cube, vp, cube_instances)!
		renderer.end_view(mut frame_view)!

		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} lighting frames')
}

// Builds one horizontal quad with an up-facing normal. Lit vertices need position, colour, UV
// and normal; the colour is multiplied by every light.
fn floor_mesh(size f32) neomys.LitMesh {
	half := size * 0.5
	color := [f32(0.55), 0.58, 0.56, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-half), 0.0, -half]!
				color:  color
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(-half), 0.0, half]!
				color:  color
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(half), 0.0, half]!
				color:  color
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(half), 0.0, -half]!
				color:  color
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}
