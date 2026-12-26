module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Shadowed instancing: the lit cube grid is rendered once into a 1024x1024 depth map from the light,
// then the lit pass samples that map through set 2 and darkens occluded fragments.
// Build: v -o shadow_cubes shadow_cubes.v
// Run:   xvfb-run -a ./shadow_cubes          (or ./shadow_cubes N for N frames)

const grid = 6
const spacing = 0.5
const cube_scale = 0.34

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys shadow cubes', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.028), 0.040, 0.085, 1.0]!
	})!
	// The renderer must release its swapchain resources before the window disappears.
	defer {
		renderer.destroy()
		window.destroy()
	}
	// One cube mesh is uploaded once and instanced 216 times below.
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut cube) or {}
	}
	// A single 1024x1024 depth map is enough for one directional light and this small scene.
	mut shadow := renderer.create_shadow_map(1024)!
	defer {
		renderer.destroy_shadow_map(mut shadow) or {}
	}
	// One warm directional light. Its direction points down and back, so the cubes cast visible
	// shadows toward the camera.
	frame_view.set_light([f32(-0.4), -1.0, -0.35]!, [f32(1.0), 0.88, 0.70]!)!
	frame_view.set_ambient([f32(0.17), 0.19, 0.25]!)
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}

	// The shadow pass renders depth from the light's point of view. A perspective projection is
	// fine here because this demo uses a small, local area.
	// The light camera looks from the opposite side of the light direction at the origin.
	light_eye := [f32(3.2), 8.0, 2.8]!
	light_target := [f32(0.0), 0.0, 0.0]!
	light_up := [f32(0.0), 1.0, 0.0]!
	light_projection := neomys.mat4_perspective(f32(math.radians(55)), 1.0, 0.1, 30.0)
	light_view := neomys.mat4_look_at(light_eye, light_target, light_up)
	light_vp := neomys.mat4_mul(light_projection, light_view)

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}
	eye := [f32(2.8), 2.6, 5.0]!
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
	last := f32(grid - 1)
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
		// Rebuild the spinning cube grid each frame. The positions stay fixed; only the per-cube
		// yaw changes, which makes the shadows move across the other cubes.
		t := f32(frame) * 0.012
		half := f32(grid - 1) * 0.5
		mut instances := []neomys.Instance{cap: grid * grid * grid}
		for z in 0 .. grid {
			for y in 0 .. grid {
				for x in 0 .. grid {
					px := (f32(x) - half) * spacing
					py := (f32(y) - half) * spacing
					pz := (f32(z) - half) * spacing
					spin := t + f32(x + y * grid + z * grid * grid) * 0.05
					model := neomys.mat4_mul(neomys.mat4_translate(px, py, pz), neomys.mat4_mul(neomys.mat4_rotate_y(spin), neomys.mat4_scale(cube_scale, cube_scale,
						cube_scale)))
					fx := f32(x) / last
					fy := f32(y) / last
					fz := f32(z) / last
					tint := [f32(0.58) + 0.42 * (0.65 * fx + 0.35 * fy), 0.68 + 0.32 * (0.55 * fy +
						0.45 * fz), 0.80 + 0.20 * (0.5 * fz + 0.5 * fx), 1.0]!
					instances << neomys.Instance{
						transform: model
						tint:      tint
					}
				}
			}
		}
		// Render the depth map first. The lit draw below then samples it through the view's shadow
		// descriptor, so no manual descriptor binding is needed in this example.
		renderer.render_shadow_map(mut frame_view, mut shadow, light_vp, cube, instances)!
		frame_view.clear = [f32(0.028), 0.040, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, origin, up)
		// One instanced draw submits all 216 cubes. The lit shader tests each fragment against the
		// shadow map rendered above.
		renderer.draw_lit_instanced_handle(cube, neomys.mat4_mul(projection, view), instances)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} shadowed frames, ${grid * grid * grid} instances per frame')
}

// A compact glassy header over the shaded scene.
fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	w := f32(renderer.width)
	panel_w := f32(math.min(620.0, f64(w - 44.0)))
	renderer.draw_rect(22, 20, panel_w, 116, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(22, 20, 130, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(156, 20, panel_w - 140, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 38, 34, 3.8, 'SHADOW CUBES', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 38, 76, 2.3, '216 LIT INSTANCES · 1024 SHADOW MAP · WARM SUN', [
		f32(0.78),
		0.86,
		0.98,
		1.0,
	]!)!
}
