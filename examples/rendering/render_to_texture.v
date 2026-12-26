module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Render to texture: a 320x200 target holds the 3D scene, and the window samples that target as a
// regular texture. The window never draws the cubes directly; it only draws the target's image.
// Build: v -o render_to_texture render_to_texture.v
// Run:   xvfb-run -a ./render_to_texture      (or ./render_to_texture N for N frames)

const scene_w = 480
const scene_h = 280

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys render to texture', 1080, 620)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.025), 0.035, 0.075, 1.0]!
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	// The target is a normal colour image with a depth buffer. Its size is independent of the
	// window, so the scene keeps the same resolution when the window changes.
	mut target := renderer.create_render_target(scene_w, scene_h)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	// The window samples the finished target, so it never needs a CPU readback. The frame batch
	// records the target pass and the window pass into one command buffer and submits it once.
	mut target_view := renderer.create_target_view(target, neomys.ViewDesc{
		clear:    [f32(0.04), 0.06, 0.12, 1.0]!
		readback: false
	})!
	println('window open: close it to quit, or run ./render_to_texture N for N frames')

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
	eye := [f32(0.0), 1.4, 3.6]!
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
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
		t := f32(frame) * 0.02
		// A frame batch records both passes into one command buffer and submits once.
		renderer.begin_frame()!

		// Pass 1: the 3D scene into the offscreen target.
		target_view.clear = [f32(0.04), 0.06, 0.12, 1.0]!
		renderer.begin_view(mut target_view)!
		aspect := f32(scene_w) / f32(scene_h)
		projection := neomys.mat4_perspective(f32(math.radians(60)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, origin, up)
		for i in 0 .. 3 {
			angle := t + f32(i) * 2.0
			model := neomys.mat4_mul(neomys.mat4_translate(f32(math.cos(f64(angle))) * 1.2,
				f32(math.sin(f64(angle * 0.7))) * 0.4, f32(math.sin(f64(angle))) * 0.8),
				neomys.mat4_mul(neomys.mat4_rotate_y(t * 1.2 + f32(i)), neomys.mat4_scale(0.7,
					0.7, 0.7)))
			renderer.draw_mesh_handle(cube, neomys.mat4_mul(projection, neomys.mat4_mul(view, model)))!
		}
		renderer.draw_rect(8, 8, 96, 5, [f32(1.0), 0.80, 0.44, 1.0]!)!
		renderer.draw_rect(112, 8, 64, 5, [f32(0.42), 0.82, 1.0, 1.0]!)!
		renderer.end_view(mut target_view)!

		// Pass 2: the window samples that target as a texture. No cube geometry is drawn here;
		// the target's colour image is the whole scene.
		frame_view.clear = [f32(0.025), 0.035, 0.075, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			renderer.end_frame()!
			continue
		}
		w := f32(renderer.width)
		h := f32(renderer.height)
		renderer.draw_rect(0, 0, w, h, [f32(0.025), 0.035, 0.075, 1.0]!)!
		x := (w - f32(scene_w)) * 0.5
		y := (h - f32(scene_h)) * 0.5 + 18.0
		renderer.draw_rect(x - 10, y - 10, f32(scene_w) + 20, f32(scene_h) + 20,
			[f32(0.36), 0.58, 0.94, 1.0]!)!
		renderer.draw_rect(x - 5, y - 5, f32(scene_w) + 10, f32(scene_h) + 10,
			[f32(0.07), 0.11, 0.20, 1.0]!)!
		// Bind the target's sampleable texture and draw it into the window rectangle.
		renderer.set_texture(target.texture)!
		renderer.draw_rect(x, y, f32(scene_w), f32(scene_h), [f32(1.0), 1.0, 1.0, 1.0]!)!
		renderer.set_texture(white)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		renderer.end_frame()!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; a ${scene_w}x${scene_h} target sampled in the window')
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	renderer.draw_rect(20, 18, 590, 94, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 18, 104, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(130, 18, 460, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 32, 3.8, 'RENDER TO TEXTURE', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.3, '480x280 TARGET · SAMPLED IN THE WINDOW', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
}
