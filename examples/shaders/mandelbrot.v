module main

import math
import neomys
import neomys.font as nfont
import os
import time

// Mandelbrot set: a user fragment shader iterates z = z^2 + c per pixel and colours the escape time
// with a smooth palette. The camera opens on the whole set and automatically dives into the
// seahorse valley, then restarts. Arrow keys take over for manual zoom and pan; R restarts the dive.
// Build: v -o mandelbrot mandelbrot.v
// Run:   ./mandelbrot            (or ./mandelbrot N for N frames)

const start_center_x = f32(-0.6)
const start_center_y = f32(0.0)
const start_half_h = f32(3.0)
const deep_center_x = f32(-0.7436439)
const deep_center_y = f32(0.1318259)
const deep_half_h = f32(0.0009)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Builds a custom pipeline from the embedded vertex and fragment SPIR-V. The fragment shader does
// the Mandelbrot iteration; the vertex shader only supplies the fullscreen triangle.
fn create_mandelbrot_pipeline(mut renderer neomys.Renderer) !neomys.CustomPipeline {
	vert_file := $embed_file('../../shaders/desktop/mandelbrot.vert.spv')
	frag_file := $embed_file('../../shaders/desktop/mandelbrot.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	return renderer.create_custom_pipeline(vert_words, frag_words, neomys.CustomPipelineOptions{
		blend: false
	})!
}

// One triangle large enough to cover the viewport after clipping. This avoids a quad's diagonal
// seam and keeps the pixel shader workload uniform.
fn fullscreen_triangle() neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-1.0), -1.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(3.0), -1.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(2.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(-1.0), 3.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 2.0]!
			},
		]
		indices:  [u32(0), 1, 2]
	}
}

fn run() ! {
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}
	mut window := neomys.create_sdl_window('neomys mandelbrot', 1100, 700)!
	// The default window path is enough; the fractal is drawn by the custom pipeline.
	mut renderer := neomys.create_renderer_from_provider(&window)!
	// The renderer owns GPU objects, so destroy it before the window.
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	// Upload the fullscreen triangle once; the camera changes live in the push constant.
	mut triangle := renderer.upload_mesh(fullscreen_triangle())!
	defer {
		renderer.destroy_mesh(mut triangle) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	mut pipeline := create_mandelbrot_pipeline(mut renderer)!
	defer {
		renderer.destroy_custom_pipeline(mut pipeline) or {}
	}

	// The camera state the shader receives. The auto dive rewrites it while active; the arrow keys
	// take it over, and R hands it back to the dive.
	mut auto := true
	mut cycle := f32(0.0)
	mut center_x := start_center_x
	mut center_y := start_center_y
	mut half_h := start_half_h
	mut iterations := 90
	mut t := f32(0.0)
	mut last := time.now()

	println('window open: close it to quit, or run ./mandelbrot N for N frames')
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
			// A custom pipeline is tied to the swapchain pass identity it was created for.
			renderer.destroy_custom_pipeline(mut pipeline)!
			renderer.resize(window.width, window.height)!
			pipeline = create_mandelbrot_pipeline(mut renderer)!
		}
		now := time.now()
		mut dt := f32(math.min(f64(time.since(last).seconds()), 0.05))
		dt = math.max(dt, 0.001)
		last = now
		t += dt
		aspect := f32(renderer.width) / f32(renderer.height)

		if window.key_pressed(neomys.Key.r) {
			auto = true
			cycle = 0.0
		}
		mut moved := false
		if window.key_pressed(.up) {
			half_h *= f32(math.exp(f64(-dt * 1.4)))
			moved = true
		}
		if window.key_pressed(.down) {
			half_h *= f32(math.exp(f64(dt * 1.4)))
			moved = true
		}
		if window.key_pressed(.left) {
			center_x -= half_h * aspect * dt * 0.8
			moved = true
		}
		if window.key_pressed(.right) {
			center_x += half_h * aspect * dt * 0.8
			moved = true
		}
		if moved {
			auto = false
		}
		// The automatic tour eases from the whole set into a deep zoom. Half-height shrinks
		// geometrically, so the zoom looks even instead of slowing down near the target.
		if auto {
			cycle += dt
			phase := mod_f32(cycle * 0.06, 1.0)
			ease := smoothstep(f32(math.min(f64(phase * 2.2), 1.0)))
			center_x = start_center_x + (deep_center_x - start_center_x) * ease
			center_y = start_center_y + (deep_center_y - start_center_y) * ease
			half_h = start_half_h * f32(math.pow(f64(deep_half_h / start_half_h), f64(phase)))
			iterations = int(90 + 620 * phase)
		} else {
			half_h = math.clamp(half_h, f32(0.00001), f32(4.0))
			iterations = 260
		}

		if !renderer.begin_view(mut frame_view)! {
			// An out-of-date acquire can recreate the swapchain and invalidate the pass identity.
			renderer.destroy_custom_pipeline(mut pipeline) or {}
			pipeline = create_mandelbrot_pipeline(mut renderer)!
			continue
		}
		// The custom pipeline receives one Mat4. The first row is the view rectangle, the second
		// holds the iteration count and time; the fragment shader reads them from the same offsets.
		mut push := neomys.mat4_identity()
		push[0][0] = center_x
		push[0][1] = center_y
		push[0][2] = half_h
		push[0][3] = aspect
		push[1][0] = f32(iterations)
		push[1][1] = t
		renderer.draw_custom_handle(triangle, push, pipeline)!

		zoom := start_half_h / half_h
		renderer.draw_rect(20, 18, 760, 122, [f32(0.018), 0.028, 0.060, 0.86]!)!
		renderer.draw_rect(20, 18, 220, 3, [f32(1.0), 0.80, 0.48, 1.0])!
		renderer.draw_rect(240, 18, 280, 3, [f32(0.42), 0.80, 1.0, 1.0])!
		renderer.draw_rect(520, 18, 260, 3, [f32(1.0), 0.56, 0.44, 1.0])!
		font.draw_text(mut renderer, 32, 30, 3.8, 'MANDELBROT SET', [f32(1.0), 0.92, 0.78, 1.0]!)!
		font.draw_text(mut renderer, 32, 68, 2.4,
			'ZOOM ${zoom:.1f}  ·  ITER ${iterations}  ·  ${if auto {
				'AUTO DIVE'
			} else {
				'MANUAL'
			}}', [
				f32(0.82),
				0.88,
				0.98,
				1.0,
			]!)!
		font.draw_text(mut renderer, 32, 98, 2.2,
			'C ${center_x:.5f} ${center_y:.5f}  ·  UP/DOWN ZOOM  ·  LEFT/RIGHT PAN  ·  R AUTO', [
				f32(0.68),
				0.80,
				0.94,
				1.0,
			]!)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; ended at zoom ${start_half_h / half_h:.1f}')
}

// Smooth 0..1 ramp used to ease the automatic zoom between key points. It removes the visible jolt
// a linear interpolation would give at the start and end of the dive.
fn smoothstep(x f32) f32 {
	clamped := math.clamp(x, f32(0.0), f32(1.0))
	return clamped * clamped * (3.0 - 2.0 * clamped)
}

fn mod_f32(a f32, b f32) f32 {
	if b == 0 {
		return 0
	}
	remainder := a - f32(math.floor(f64(a / b))) * b
	return if remainder < 0 { remainder + b } else { remainder }
}
