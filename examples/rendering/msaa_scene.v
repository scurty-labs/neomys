module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Two offscreen targets render the same scene: one with a single sample, one with 4x MSAA. The window
// samples both and labels them with the bundled default font, so the edge difference is visible side by side.
// Build: v -o msaa_scene msaa_scene.v
// Run:   xvfb-run -a ./msaa_scene      (or ./msaa_scene N for N frames)

const view_w = 400
const view_h = 235

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys msaa scene', 920, 440)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	// Both targets have the same size and scene. The first stores one sample per pixel; the second
	// stores four and resolves them when the pass ends, which smooths polygon edges.
	mut plain := renderer.create_render_target(view_w, view_h)!
	defer {
		renderer.destroy_render_target(mut plain) or {}
	}
	mut msaa := renderer.create_render_target_samples(view_w, view_h, 4)!
	defer {
		renderer.destroy_render_target(mut msaa) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	// The window samples both targets, so neither needs a CPU readback. Views and the cube are also
	// created once: rebuilding them every frame cost more than drawing the scene. The frame batch
	// records both target passes and the window pass into one command buffer, submitted once.
	mut plain_view := renderer.create_target_view(plain, neomys.ViewDesc{
		clear:    [f32(0.045), 0.065, 0.125, 1.0]!
		readback: false
	})!
	mut msaa_view := renderer.create_target_view(msaa, neomys.ViewDesc{
		clear:    [f32(0.045), 0.065, 0.125, 1.0]!
		readback: false
	})!
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
	println('window open: close it to quit, or run ./msaa_scene N for N frames')

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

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
		t := f32(frame) * 0.03
		// A frame batch records the two target passes and the window composite into one command
		// buffer, then submits and waits once. Both target passes see the same animation time.
		renderer.begin_frame()!
		render_scene(mut renderer, mut plain_view, cube, t)!
		render_scene(mut renderer, mut msaa_view, cube, t)!

		frame_view.clear = [f32(0.028), 0.04, 0.08, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			renderer.end_frame()!
			continue
		}
		// The window only draws 2D quads here. Each quad samples one target texture, so the
		// difference between 1x and 4x is visible side by side.
		left := f32(32.0)
		top := f32(126.0)
		right := left + f32(view_w) + f32(24.0)
		renderer.draw_rect(left - 8, top - 8, f32(view_w) + 16, f32(view_h) + 16,
			[f32(0.018), 0.028, 0.06, 0.9])!
		renderer.draw_rect(left - 3, top - 3, f32(view_w) + 6, f32(view_h) + 6,
			[f32(0.42), 0.80, 1.0, 0.95])!
		renderer.draw_rect(right - 8, top - 8, f32(view_w) + 16, f32(view_h) + 16,
			[f32(0.018), 0.028, 0.06, 0.9])!
		renderer.draw_rect(right - 3, top - 3, f32(view_w) + 6, f32(view_h) + 6,
			[f32(1.0), 0.80, 0.48, 0.95])!
		renderer.set_texture(plain.texture)!
		renderer.draw_rect(left, top, f32(view_w), f32(view_h), [f32(1.0), 1.0, 1.0, 1.0]!)!
		renderer.set_texture(msaa.texture)!
		renderer.draw_rect(right, top, f32(view_w), f32(view_h), [f32(1.0), 1.0, 1.0, 1.0]!)!
		renderer.set_texture(white)!
		draw_hud(mut renderer, font, left, top, right)!
		renderer.end_view(mut frame_view)!
		renderer.end_frame()!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; 1x target beside a 4x MSAA target')
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont, left f32, top f32, right f32) ! {
	renderer.draw_rect(20, 16, 600, 88, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 16, 116, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(142, 16, 470, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 28, 3.8, 'MSAA COMPARISON', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 68, 2.2, 'SAME SCENE · 1X vs 4X SAMPLE EDGES', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
	renderer.draw_rect(left + 14, top + 14, 92, 42, [f32(0.018), 0.028, 0.06, 0.88])!
	renderer.draw_rect(left + 14, top + 14, 4, 42, [f32(0.42), 0.80, 1.0, 1.0])!
	font.draw_text(mut renderer, left + 30, top + 24, 2.8, '1X', [f32(0.86), 0.93, 1.0, 1.0])!
	renderer.draw_rect(right + 14, top + 14, 168, 42, [f32(0.018), 0.028, 0.06, 0.88])!
	renderer.draw_rect(right + 14, top + 14, 4, 42, [f32(1.0), 0.80, 0.48, 1.0])!
	font.draw_text(mut renderer, right + 30, top + 24, 2.8, '4X MSAA', [f32(1.0), 0.88, 0.60, 1.0])!
	font.draw_text(mut renderer, 24, 408, 2.2, 'BOTH TARGETS STAY ON THE GPU · WINDOW SAMPLES THEM DIRECTLY', [
		f32(0.60),
		0.71,
		0.86,
		1.0,
	])!
}

// render_scene records the same two-cube scene into one target view. The caller changes only the
// view, so the plain and MSAA targets receive identical geometry and animation.
fn render_scene(mut renderer neomys.Renderer, mut tview neomys.View, cube neomys.MeshHandle,
	t f32) ! {
	renderer.begin_view(mut tview)!
	projection := neomys.mat4_perspective(f32(math.radians(55)), tview.aspect(), 0.1, 100.0)
	view := neomys.mat4_look_at([f32(0.0), 1.2, 3.4]!, [f32(0.0), 0.0, 0.0]!,
		[f32(0.0), 1.0, 0.0]!)
	for i in 0 .. 2 {
		angle := t + f32(i) * 2.3
		model := neomys.mat4_mul(neomys.mat4_translate(f32(math.cos(f64(angle))) * 1.0, 0,
			f32(math.sin(f64(angle))) * 0.6), neomys.mat4_mul(neomys.mat4_rotate_y(t + f32(i)),
			neomys.mat4_rotate_x(t * 0.7)))
		renderer.draw_mesh_handle(cube, neomys.mat4_mul(projection, neomys.mat4_mul(view, model)))!
	}
	renderer.end_view(mut tview)!
}
