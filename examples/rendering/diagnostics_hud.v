module main

import math
import os
import time
import neomys
import neomys.font as nfont

// A small animated scene with an on-screen diagnostics panel:
//   - CPU timer scopes for the whole frame, the 3D scene and the HUD
//   - previous-frame GPU timestamp
//   - debug-utils labels around both passes
//   - renderer statistics and the validation-message sink
// Build: v -o diagnostics_hud diagnostics_hud.v
// Run:   xvfb-run -a ./diagnostics_hud          (or ./diagnostics_hud N for N frames)

const cube_count = 12
const budget_ms = f32(16.6667)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// bar_width turns a millisecond value into a bar width. Negative values mean "no measurement" and
// draw as zero; values over the 16.67 ms budget fill the bar so a slow frame is obvious.
fn bar_width(ms f32, max_width f32) f32 {
	value := if ms < 0 { f32(0) } else { ms }
	return if value > budget_ms { max_width } else { value / budget_ms * max_width }
}

fn run() ! {
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}
	mut window := neomys.create_sdl_window('neomys diagnostics hud', 1200, 720)!
	// Create the renderer once. It owns the swapchain, frame resources and every GPU object below.
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	// A window view holds the clear colour and pass scope for each frame.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	// Upload the cube once; every frame reuses the same GPU mesh.
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	// 2D draws sample the active texture, and a font draw leaves its atlas bound; the HUD's solid
	// bars bind this white texture again before they are recorded.
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	caps := renderer.caps()
	up := [f32(0.0), 1.0, 0.0]!
	mut last_stats := neomys.FrameStats{}
	mut frame := 0
	println('window open: close it to quit, or run ./diagnostics_hud N for N frames')

	// Each loop iteration records and presents one frame. The HUD reads the previous frame's stats,
	// because this frame has not been submitted yet.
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
		// CPU timers are named scopes; end_timer stores the result for draw_hud to read.
		frame_timer := renderer.begin_timer('frame')
		frame_view.clear = [f32(0.028), 0.04, 0.08, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			_ = renderer.end_timer(frame_timer)
			continue
		}
		t := f32(frame) * 0.018
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		// Look above the orbiting ring so the cubes fill the open lower half, clear of the HUD.
		eye := [f32(math.cos(f64(t) * 0.35) * 10.2), 5.2, f32(math.sin(f64(t) * 0.35) * 10.2)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 2.25, 0.0]!, up)

		// Debug labels group the draw calls in a GPU capture. They do not change rendering.
		scene_timer := renderer.begin_timer('scene')
		renderer.begin_debug_label('3d scene')!
		for i in 0 .. cube_count {
			angle := f32(i) * math.pi * 2.0 / f32(cube_count) + t
			radius := 2.0 + f32(i % 3) * 0.45
			model := neomys.mat4_mul(neomys.mat4_translate(f32(math.cos(f64(angle))) * radius,
				f32(math.sin(f64(angle * 1.7))) * 0.8, f32(math.sin(f64(angle))) * radius),
				neomys.mat4_mul(neomys.mat4_rotate_y(t * 1.4 + f32(i)), neomys.mat4_mul(neomys.mat4_rotate_x(t +
					f32(i) * 0.3), neomys.mat4_scale(0.66, 0.66, 0.66))))
			renderer.draw_mesh_handle(cube, neomys.mat4_mul(projection, neomys.mat4_mul(view,
				model)))!
		}
		renderer.end_debug_label()!
		_ = renderer.end_timer(scene_timer)

		// Custom metrics are app-defined values; the HUD prints whatever was recorded here.
		renderer.set_metric('cubes', f64(cube_count))
		renderer.add_metric('frames', 1)
		hud_timer := renderer.begin_timer('hud')
		renderer.begin_debug_label('diagnostics hud')!
		draw_hud(mut renderer, white, font, caps, last_stats, frame)!
		renderer.end_debug_label()!
		_ = renderer.end_timer(hud_timer)

		renderer.end_view(mut frame_view)!
		_ = renderer.end_timer(frame_timer)
		last_stats = renderer.stats()
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} diagnostics frames; validation messages=${renderer.validation_messages().len}')
}

// draw_hud records the 2D panel after the 3D scene. Every call is queued into the same frame and
// drawn in order by end_view. Shapes are recorded first, then all glyphs, so every bar stays solid.
fn draw_hud(mut renderer neomys.Renderer, white neomys.Texture, font nfont.TextFont,
	caps neomys.Caps, stats neomys.FrameStats, frame int) ! {
	w := f32(renderer.width)
	renderer.set_texture(white)!
	renderer.draw_rect(20, 18, w - 40, 352, [f32(0.018), 0.028, 0.06, 0.88])!
	renderer.draw_rect(20, 18, 136, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(162, 18, w - 182, 3, [f32(0.42), 0.80, 1.0, 0.9])!

	cpu_frame := renderer.timer_ms('frame')
	timing := renderer.frame_timing()
	memory := renderer.memory_stats()
	scene_ms := renderer.timer_ms('scene')
	hud_ms := renderer.timer_ms('hud')
	gpu_ms := renderer.gpu_time_ms()
	gpu_text := if gpu_ms < 0 { 'N/A' } else { '${gpu_ms:.2f}' }
	validation := renderer.validation_messages()
	validation_text := if validation.len == 0 {
		'VALIDATION 0 MESSAGES'
	} else {
		'VALIDATION ${validation.len} ${validation[0].severity}'
	}
	debug_state := if caps.debug_utils { 'ON' } else { 'OFF' }
	timestamp_state := if caps.timestamp_supported { 'ON' } else { 'OFF' }

	// Budget bars use the same 16.67 ms scale for CPU scene time, CPU frame time and GPU time.
	bar_x := f32(748)
	bar_w := w - f32(790)
	mut bar_y := f32(112)
	renderer.draw_rect(bar_x, bar_y, bar_w, 12, [f32(0.035), 0.055, 0.105, 1.0])!
	renderer.draw_rect(bar_x, bar_y, bar_width(cpu_frame, bar_w), 12, [f32(0.42), 0.80, 1.0, 1.0])!
	renderer.draw_rect(bar_x, bar_y, bar_w, 1, [f32(0.16), 0.24, 0.38, 1.0])!
	bar_y += 58
	renderer.draw_rect(bar_x, bar_y, bar_w, 12, [f32(0.035), 0.055, 0.105, 1.0])!
	renderer.draw_rect(bar_x, bar_y, bar_width(gpu_ms, bar_w), 12, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(bar_x, bar_y, bar_w, 1, [f32(0.16), 0.24, 0.38, 1.0])!
	bar_y += 58
	renderer.draw_rect(bar_x, bar_y, bar_w, 12, [f32(0.035), 0.055, 0.105, 1.0])!
	renderer.draw_rect(bar_x, bar_y, bar_width(scene_ms, bar_w), 12, [f32(0.55), 0.92, 0.76, 1.0])!
	renderer.draw_rect(bar_x, bar_y, bar_w, 1, [f32(0.16), 0.24, 0.38, 1.0])!
	bar_y += 58
	renderer.draw_rect(bar_x, bar_y, bar_w, 12, [f32(0.035), 0.055, 0.105, 1.0])!
	renderer.draw_rect(bar_x, bar_y, bar_width(hud_ms, bar_w), 12, [f32(0.72), 0.62, 1.0, 1.0])!
	renderer.draw_rect(bar_x, bar_y, bar_w, 1, [f32(0.16), 0.24, 0.38, 1.0])!

	font.draw_text(mut renderer, 40, 32, 4.2, 'DIAGNOSTICS HUD', [f32(1.0), 0.92, 0.78, 1.0])!
	// FPS is the uncapped rate the frame's work allows; this example is paced to 60 Hz, so the numbers
	// beside it are the work cost, not the 16.7 ms display interval.
	font.draw_text(mut renderer, 40, 86, 2.4, 'FRAME ${frame}  ${timing.fps:.0f} FPS  WORK ${timing.cost_avg_ms:.2f} MS  P95 ${timing.cost_p95_ms:.2f} MS', [
		f32(0.82),
		0.89,
		1.0,
		1.0,
	])!
	font.draw_text(mut renderer, 40, 118, 2.4, 'SCENE ${scene_ms:.2f} MS  HUD ${hud_ms:.2f} MS', [
		f32(0.72),
		0.82,
		0.96,
		1.0,
	])!
	font.draw_text(mut renderer, 40, 150, 2.4, 'DRAWS ${stats.draw_calls}  PIPELINE BINDS ${stats.pipeline_binds}  UPLOADED ${stats.uploaded_bytes}', [
		f32(0.70),
		0.80,
		0.94,
		1.0,
	])!
	font.draw_text(mut renderer, 40, 182, 2.4, validation_text, if validation.len == 0 {
		[f32(0.55), 0.92, 0.76, 1.0]!
	} else {
		[f32(1.0), 0.56, 0.44, 1.0]!
	})!
	font.draw_text(mut renderer, 40, 214, 2.4, 'DEBUG UTILS ${debug_state}  TIMESTAMPS ${timestamp_state}', [
		f32(0.68),
		0.78,
		0.94,
		1.0,
	])!
	font.draw_text(mut renderer, 40, 246, 2.4, 'MEM ${memory.live_allocations} ALLOCS  ${memory.live_bytes / 1048576} MIB  PEAK ${memory.peak_bytes / 1048576} MIB', [
		f32(0.66),
		0.78,
		0.94,
		1.0,
	])!
	font.draw_text(mut renderer, 40, 286, 2.2, '${caps.device_name}', [f32(0.56), 0.66, 0.82, 1.0])!
	// Custom metrics are whatever the application reported with set_metric/add_metric; with none set,
	// the line keeps the logging hint.
	custom := renderer.metrics().custom
	custom_text := if custom.len == 0 {
		'METRICS  ·  LOG 1 FOR THE VALIDATION TRACE'
	} else {
		mut text := 'METRICS'
		for metric in custom {
			text += '  ${metric.name.to_upper()} ${metric.value:.2f}'
		}
		text
	}
	font.draw_text(mut renderer, 40, 318, 2.2, custom_text, [f32(0.56), 0.66, 0.82, 1.0])!

	mut label_y := f32(84)
	font.draw_text(mut renderer, bar_x, label_y, 2.2, 'CPU FRAME ${cpu_frame:.2f} MS', [
		f32(0.62),
		0.86,
		1.0,
		1.0,
	])!
	label_y += 58
	font.draw_text(mut renderer, bar_x, label_y, 2.2, 'GPU ${gpu_text} MS', [
		f32(1.0),
		0.86,
		0.62,
		1.0,
	])!
	label_y += 58
	font.draw_text(mut renderer, bar_x, label_y, 2.2, 'SCENE CPU ${scene_ms:.2f} MS', [
		f32(0.66),
		0.95,
		0.82,
		1.0,
	])!
	label_y += 58
	font.draw_text(mut renderer, bar_x, label_y, 2.2, 'HUD CPU ${hud_ms:.2f} MS', [
		f32(0.80),
		0.72,
		1.0,
		1.0,
	])!
}
