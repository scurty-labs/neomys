module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Tutorial 12: metrics, diagnostics and validation.
// Build: v -d x11 -o /tmp/tutorial_12_diagnostics shrew/neomys/tutorials/files/12-diagnostics/main.v
// Run:   /tmp/tutorial_12_diagnostics 2       (or pass another frame count; close the window to quit)
//
// The scene draws eight spinning cubes. A small bitmap-font HUD shows frame timing, counters and
// memory. The program also prints a one-line summary to stdout, so it is easy to read in a
// terminal or a log. Validation messages appear when the Vulkan validation layer is enabled.

const cube_count = 8
const summary_every = 60

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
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

	mut window := neomys.create_window('neomys diagnostics tutorial', 1000, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}

	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.012), 0.016, 0.03, 1.0]!
	})!

	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}

	// The built-in bitmap font needs no asset file. It draws uppercase ASCII through the 2D batch.
	mut font := nfont.create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut font.texture) or {}
	}

	// caps() and limits() are fixed facts about the device and the current recorder capacities.
	caps := renderer.caps()
	limits := renderer.limits()
	startup := renderer.startup_stats()
	println('device: ${caps.device_name} (${caps.device_type}), api ${caps.api_version}')
	println('msaa ${caps.sample_counts} present ${caps.present_modes} timestamps ${caps.timestamp_supported} debug utils ${caps.debug_utils}')
	println('limits: ${limits.max_vertices} vertices, ${limits.max_indices} indices, ${limits.max_instances} instances, ${limits.max_lights} lights, grows on demand ${limits.grows_on_demand}')
	println('startup: total ${startup.total_ms:.2f} ms (pipelines ${startup.pipelines_ms:.2f} ms), cache ${startup.pipeline_cache_loaded_bytes} bytes at ${startup.pipeline_cache_path}')

	// Mark a frame as slow when its work costs more than 20 ms. This does not pace the frame rate.
	renderer.set_slow_frame_threshold(20.0)!
	renderer.reset_frame_timing()

	mut last_stats := neomys.FrameStats{}
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
	mut frame := 0
	println('window open: close it to quit, or run this program with a frame count')

	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		// Device loss is sticky. Stop instead of sending more work to a lost device.
		if renderer.is_lost() {
			println('device lost: stopping')
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}

		// Named CPU timers measure the whole frame, the 3D scene and the HUD.
		frame_timer := renderer.begin_timer('frame')
		if !renderer.begin_view(mut view)! {
			_ = renderer.end_timer(frame_timer)
			continue
		}

		t := f32(frame) * 0.018
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55.0)), aspect, 0.1, 100.0)
		eye := [f32(math.cos(f64(t) * 0.35) * 6.2), 2.4, f32(math.sin(f64(t) * 0.35) * 6.2)]!
		look := neomys.mat4_look_at(eye, origin, up)
		vp := neomys.mat4_mul(projection, look)

		// Debug labels group the commands in a GPU capture. They do nothing when VK_EXT_debug_utils
		// is absent; end_debug_label still balances the call.
		scene_timer := renderer.begin_timer('scene')
		renderer.begin_debug_label('3d scene')!
		for i in 0 .. cube_count {
			angle := f32(i) * math.pi * 2.0 / f32(cube_count) + t
			radius := 2.0 + f32(i % 3) * 0.4
			model := neomys.mat4_mul(neomys.mat4_translate(f32(math.cos(f64(angle))) * radius,
				f32(math.sin(f64(angle * 1.7))) * 0.8, f32(math.sin(f64(angle))) * radius),
				neomys.mat4_mul(neomys.mat4_rotate_y(t * 1.4 + f32(i)), neomys.mat4_rotate_x(t +
					f32(i) * 0.3)))
			renderer.draw_mesh_handle(cube, neomys.mat4_mul(vp, model))!
		}
		renderer.end_debug_label()!
		_ = renderer.end_timer(scene_timer)

		// Application metrics live beside the renderer's counters. A gauge replaces its value;
		// a counter adds to it.
		renderer.set_metric('cubes', f64(cube_count))
		renderer.add_metric('frames', 1)

		hud_timer := renderer.begin_timer('hud')
		renderer.begin_debug_label('diagnostics hud')!
		draw_hud(mut renderer, font, caps, last_stats, frame)!
		renderer.end_debug_label()!
		_ = renderer.end_timer(hud_timer)

		renderer.end_view(mut view)!
		_ = renderer.end_timer(frame_timer)

		// stats() describes the frame that just completed. The HUD above used the previous frame's
		// copy because the current frame is not submitted yet.
		last_stats = renderer.stats()
		if frame == 1 || (frame > 0 && frame % summary_every == 0) {
			print_summary(renderer, last_stats, frame)
		}
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	validation := renderer.validation_messages()
	println('rendered ${frame} frames; validation messages ${validation.len}')
	if validation.len > 0 {
		println('first validation message: ${validation[0].severity} ${validation[0].id_name}: ${validation[0].message}')
	}
}

// draw_hud draws the 2D panel after the 3D scene. All calls are recorded into the same frame.
fn draw_hud(mut renderer neomys.Renderer, font nfont.BitmapFont, caps neomys.Caps,
	stats neomys.FrameStats, frame int) ! {
	w := f32(renderer.width)
	renderer.draw_rect(20, 18, w - 40, 190, [f32(0.008), 0.016, 0.035, 0.88]!)!
	renderer.draw_rect(20, 18, w - 40, 3, [f32(0.2), 0.55, 0.9, 1.0]!)!

	timing := renderer.frame_timing()
	memory := renderer.memory_stats()
	scene_ms := renderer.timer_ms('scene')
	cpu_frame := renderer.timer_ms('frame')
	gpu_text := if timing.gpu_available { '${timing.gpu_avg_ms:.2f} MS' } else { 'N/A' }
	validation := renderer.validation_messages()
	validation_text := if validation.len == 0 {
		'VALIDATION 0 MESSAGES'
	} else {
		'VALIDATION ${validation.len} MESSAGES'
	}
	// Custom metrics are sorted by name in the snapshot.
	mut custom_text := 'METRICS'
	for metric in renderer.metrics().custom {
		custom_text += ' ${metric.name.to_upper()} ${metric.value:.0f}'
	}

	font.draw_text(mut renderer, 36, 32, 2.0, 'NEOMYS DIAGNOSTICS', [f32(1.0), 0.64, 0.26, 1.0]!)!
	font.draw_text(mut renderer, 36, 60, 1.0, 'FRAME ${frame}  FPS ${timing.fps:.0f}  PRESENTED ${timing.presented_fps:.0f}  COST ${timing.cost_avg_ms:.2f} MS', [
		f32(0.78),
		0.88,
		1.0,
		1.0,
	]!)!
	font.draw_text(mut renderer, 36, 78, 1.0, 'AVG ${timing.avg_ms:.2f} MS  P95 ${timing.p95_ms:.2f} MS  P99 ${timing.p99_ms:.2f} MS  SLOW ${timing.slow_frames}/${timing.total_frames}', [
		f32(0.78),
		0.88,
		1.0,
		1.0,
	]!)!
	font.draw_text(mut renderer, 36, 96, 1.0, 'CPU FRAME ${cpu_frame:.2f} MS  SCENE ${scene_ms:.2f} MS  GPU ${gpu_text}', [
		f32(0.65),
		0.78,
		0.95,
		1.0,
	]!)!
	font.draw_text(mut renderer, 36, 114, 1.0, 'DRAWS ${stats.draw_calls}  INSTANCES ${stats.instance_count}  UPLOADED ${stats.uploaded_bytes} B', [
		f32(0.58),
		0.7,
		0.86,
		1.0,
	]!)!
	font.draw_text(mut renderer, 36, 132, 1.0, 'MEM ${memory.live_allocations} ALLOCS  ${memory.live_bytes / 1048576} MIB  PEAK ${memory.peak_bytes / 1048576} MIB', [
		f32(0.45),
		0.62,
		0.78,
		1.0,
	]!)!
	font.draw_text(mut renderer, 36, 150, 1.0, validation_text, if validation.len == 0 {
		[f32(0.45), 0.9, 0.58, 1.0]!
	} else {
		[f32(1.0), 0.45, 0.3, 1.0]!
	})!
	debug_text := if caps.debug_utils { 'DEBUG UTILS ON' } else { 'DEBUG UTILS OFF' }
	font.draw_text(mut renderer, 36, 168, 1.0, '${debug_text}  ${custom_text}', [
		f32(0.42),
		0.52,
		0.66,
		1.0,
	]!)!
}

// print_summary writes one compact line to stdout. Read fps as the rate the work allows;
// presented_fps includes vsync and the example delay.
fn print_summary(renderer &neomys.Renderer, stats neomys.FrameStats, frame int) {
	timing := renderer.frame_timing()
	memory := renderer.memory_stats()
	gpu := if timing.gpu_available { '${timing.gpu_avg_ms:.2f}ms' } else { 'n/a' }
	validation := renderer.validation_messages()
	println('frame ${frame}: fps ${timing.fps:.1f} presented ${timing.presented_fps:.1f} cost ${timing.cost_avg_ms:.2f}ms p95 ${timing.p95_ms:.2f}ms cpu ${timing.cpu_avg_ms:.2f}ms gpu ${gpu} draws ${stats.draw_calls} instances ${stats.instance_count} vram ${memory.live_bytes} B validation ${validation.len} lost ${renderer.is_lost()}')
}
