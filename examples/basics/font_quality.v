module main

import math
import os
import time
import neomys
import neomys.font as nfont
import neomys.font.core as fontcore

// Font quality sheet for visual inspection. It draws the bundled DejaVu Sans face at sizes from
// 7 px to 70 px through the dynamic signed-distance atlas, shows a live runtime scale swatch and
// compares the same draw size against a fixed 1x bitmap atlas. The atlas is baked once, and every
// dynamic glyph is antialiased by the shader with a one-pixel screen-space ramp. On startup it also
// measures the draw cost of the same text block through both font paths in an offscreen target and
// reports the median CPU record time and frame submit/wait time in the sheet and on stdout.
// Build: v -o font_quality font_quality.v
// Run:   xvfb-run -a ./font_quality      (or ./font_quality N for N frames)

const bg = [f32(0.022), 0.030, 0.050, 1.0]!
const card = [f32(0.034), 0.044, 0.070, 1.0]!
const panel = [f32(0.048), 0.060, 0.092, 1.0]!
const edge = [f32(0.14), 0.19, 0.28, 1.0]!
const ink = [f32(0.92), 0.95, 1.0, 1.0]!
const dim = [f32(0.60), 0.69, 0.84, 1.0]!
const gold = [f32(1.0), 0.80, 0.48, 1.0]!
const cyan = [f32(0.42), 0.80, 1.0, 1.0]!
const mint = [f32(0.55), 0.92, 0.76, 1.0]!
const rose = [f32(1.0), 0.56, 0.44, 1.0]!

const bench_sample = 'The quick brown fox jumps over the lazy dog. 0123456789'
const bench_w = 960
const bench_h = 540
const bench_scale = 3.5
const bench_rows = 20
const bench_warmup = 3
const bench_frames = 16

struct DrawCost {
	cpu_ms   f64
	frame_ms f64
	gpu_ms   f64
}

struct DrawCostComparison {
	sdf    DrawCost
	bitmap DrawCost
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}
	mut window := neomys.create_sdl_window('neomys font quality', 1180, 760)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: bg
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	started := time.now()
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	bake_ms := f32(time.since(started).microseconds()) / 1000.0
	defer {
		font.destroy(mut renderer) or {}
	}
	// The fixed 1x bitmap atlas shows why dynamic scaling is the recommended choice for scaled text.
	mut bitmap := nfont.load_default_text_font(mut renderer)!
	defer {
		bitmap.destroy(mut renderer) or {}
	}
	metrics := font.metrics()
	println('window open: close it to quit, or run ./font_quality N for N frames')
	println('dynamic SDF atlas baked in ${bake_ms:.2f} ms · cap ${metrics.cap_height:.1f} px · line ${font.line_height(1.0):.1f} px')
	cost := measure_draw_cost(mut renderer, font, bitmap)!
	glyphs := glyph_count(bench_sample, bench_rows)
	println('draw cost · ${glyphs} glyphs/frame · ${bench_frames} frames after ${bench_warmup} warm-up · ${bench_w}x${bench_h} target')
	println('  dynamic SDF: cpu record ${cost.sdf.cpu_ms:.3f} ms · frame ${cost.sdf.frame_ms:.3f} ms · gpu ${gpu_label(cost.sdf.gpu_ms)}')
	println('  bitmap 1x:   cpu record ${cost.bitmap.cpu_ms:.3f} ms · frame ${cost.bitmap.frame_ms:.3f} ms · gpu ${gpu_label(cost.bitmap.gpu_ms)}')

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
		frame_view.clear = bg
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		draw_panels(mut renderer, f32(renderer.width), f32(renderer.height))!
		draw_sheet(mut renderer, font, bitmap, metrics, bake_ms, frame, cost, glyphs)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames of font quality')
}

// draw_panels records every solid rectangle before the glyph draws, while the plain white
// texture is still bound for the 2D batch.
fn draw_panels(mut renderer neomys.Renderer, w f32, h f32) ! {
	left_x := f32(52.0)
	right_w := f32(420.0)
	right_x := w - 52.0 - right_w
	left_w := right_x - 20.0 - left_x
	panel_y := f32(144.0)
	footer_y := h - 78.0
	panel_h := footer_y - 18.0 - panel_y

	renderer.draw_rect(30, 24, w - 60, h - 48, card)!
	renderer.draw_rect(30, 24, 150, 3, gold)!
	renderer.draw_rect(180, 24, 260, 3, cyan)!
	renderer.draw_rect(440, 24, 130, 3, rose)!
	renderer.draw_rect(56, 128, w - 112, 1.5, edge)!

	renderer.draw_rect(left_x, panel_y, left_w, panel_h, panel)!
	renderer.draw_rect(left_x, panel_y, left_w, 2, gold)!
	renderer.draw_rect(right_x, panel_y, right_w, panel_h, panel)!
	renderer.draw_rect(right_x, panel_y, right_w, 2, cyan)!

	renderer.draw_rect(left_x + 22, 480, left_w - 44, 1, edge)!
	renderer.draw_rect(right_x + 22, 258, right_w - 44, 1, edge)!
	renderer.draw_rect(right_x + 22, 352, right_w - 44, 1, edge)!

	renderer.draw_rect(30, footer_y, w - 60, 46, panel)!
	renderer.draw_rect(30, footer_y, w - 60, 1, edge)!
}

fn draw_sheet(mut renderer neomys.Renderer, font nfont.TextFont, bitmap nfont.TextFont, metrics fontcore.Metrics, bake_ms f32, frame int, cost DrawCostComparison, glyphs int) ! {
	w := f32(renderer.width)
	h := f32(renderer.height)
	left_x := f32(52.0)
	right_w := f32(420.0)
	right_x := w - 52.0 - right_w
	footer_y := h - 78.0

	// Header.
	font.draw_text(mut renderer, 56, 54, 6.4, 'FONT QUALITY', ink)!
	font.draw_text(mut renderer, 56, 106, 2.0, 'ANTIALIASED RUNTIME SCALING · ONE R8 ATLAS · NO REBAKES',
		dim)!
	right_label := 'DEJAVU SANS · DYNAMIC SDF'
	right_w_text := font.text_width(right_label, 2.2)
	font.draw_text(mut renderer, w - 56.0 - right_w_text, 68, 2.2, right_label, cyan)!

	// Left: size ladder.
	font.draw_text(mut renderer, left_x + 22, 164, 1.8, 'SIZE LADDER · DYNAMIC SDF', mint)!
	draw_row(mut renderer, font, metrics, 198, 1.0, '7 PX', 'The quick brown fox jumps over the lazy dog.',
		[f32(0.82), 0.88, 0.98, 1.0]!)!
	draw_row(mut renderer, font, metrics, 226, 2.0, '14 PX', 'The quick brown fox jumps over the lazy dog.',
		ink)!
	draw_row(mut renderer, font, metrics, 262, 3.0, '21 PX', 'Sphinx of black quartz, judge my vow.', ink)!
	draw_row(mut renderer, font, metrics, 302, 4.0, '28 PX', 'Neomys renders sharp text.', ink)!
	draw_row(mut renderer, font, metrics, 350, 6.0, '42 PX', 'Aa Bb Gg 0123', gold)!
	draw_row(mut renderer, font, metrics, 412, 10.0, '70 PX', 'Aa Gg 0123', gold)!
	font.draw_text(mut renderer, left_x + 22, 500, 1.7, 'EDGES STAY SMOOTH FROM HUD TO DISPLAY SIZE',
		dim)!
	font.draw_text(mut renderer, left_x + 22, 526, 1.7, 'ONE R8 DISTANCE FIELD · LINEAR FILTER · CLAMP',
		dim)!
	font.draw_text(mut renderer, left_x + 22, 552, 1.7, 'RUNTIME SCALE CHANGES NEED NO REBAKE OR UPLOAD',
		mint)!

	// Right: close-up, live scale and the fixed bitmap comparison.
	font.draw_text(mut renderer, right_x + 22, 164, 1.8, 'QUALITY CLOSE-UP', mint)!
	font.draw_text(mut renderer, right_x + 22, 196, 8.6, 'Aa Gg', ink)!
	font.draw_text(mut renderer, right_x + 22, 278, 1.7, 'LIVE RUNTIME SCALE', cyan)!
	live_scale := f32(3.4) + f32(math.sin(f64(f32(frame) * 0.05))) * f32(0.7)
	font.draw_text(mut renderer, right_x + 22, 304, live_scale, 'Sharp', gold)!
	scale_label := '${live_scale:.2f}x'
	scale_width := font.text_width(scale_label, 2.0)
	font.draw_text(mut renderer, right_x + right_w - 22.0 - scale_width, 312, 2.0, scale_label, ink)!

	bitmap_label := 'BITMAP 1x ATLAS · SCALED 4x'
	font.draw_text(mut renderer, right_x + 22, 368, 1.7, bitmap_label, dim)!
	bitmap.draw_text(mut renderer, right_x + 22, 394, 4.0, 'Aa Gg 0123', ink)!
	sdf_label := 'DYNAMIC SDF · SCALED 4x'
	font.draw_text(mut renderer, right_x + 22, 438, 1.7, sdf_label, cyan)!
	font.draw_text(mut renderer, right_x + 22, 464, 4.0, 'Aa Gg 0123', ink)!
	font.draw_text(mut renderer, right_x + 22, 512, 1.6, 'SAME FACE · SAME 28 PX DRAW SIZE', dim)!

	// Measured draw cost from the startup offscreen benchmark.
	font.draw_text(mut renderer, right_x + 22, 542, 1.7, 'DRAW COST · ${glyphs} GLYPHS/FRAME', mint)!
	sdf_line := 'SDF  ${cost.sdf.cpu_ms:.3f} MS RECORD · ${cost.sdf.frame_ms:.3f} MS FRAME'
	bitmap_line := 'BITMAP  ${cost.bitmap.cpu_ms:.3f} MS RECORD · ${cost.bitmap.frame_ms:.3f} MS FRAME'
	font.draw_text(mut renderer, right_x + 22, 568, 1.45, sdf_line, gold)!
	font.draw_text(mut renderer, right_x + 22, 592, 1.45, bitmap_line, dim)!
	font.draw_text(mut renderer, right_x + 22, 616, 1.3, 'SAME TEXT & SCALE · MEDIAN OF ${bench_frames} FRAMES', dim)!

	// Footer: atlas facts and runtime design metrics.
	footer_text_y := footer_y + 15.0
	left_footer := 'SDF ATLAS 1024 x 1024 R8 · BAKED IN ${bake_ms:.0f} MS · CAP ${metrics.cap_height:.1f} PX · LINE ${font.line_height(1.0):.1f} PX'
	font.draw_text(mut renderer, 56, footer_text_y, 1.8, left_footer, dim)!
	right_footer := 'SDF TEXT BATCHES LIKE ANY OTHER QUAD'
	right_footer_w := font.text_width(right_footer, 1.8)
	font.draw_text(mut renderer, w - 56.0 - right_footer_w, footer_text_y, 1.8, right_footer, mint)!
}

fn draw_row(mut renderer neomys.Renderer, font nfont.TextFont, metrics fontcore.Metrics, y f32, scale f32, label string, sample string, color [4]f32) ! {
	label_scale := f32(1.6)
	label_y := y + (metrics.cap_height * scale - metrics.cap_height * label_scale) * 0.5
	font.draw_text(mut renderer, 74, label_y, label_scale, label, dim)!
	font.draw_text(mut renderer, 174, y, scale, sample, color)!
}

fn glyph_count(text string, rows int) int {
	mut count := 0
	for ch in text.runes() {
		if int(ch) != 32 {
			count++
		}
	}
	return count * rows
}

fn gpu_label(ms f64) string {
	if ms < 0 {
		return 'timestamp unavailable'
	}
	return '${ms:.3f} ms'
}

fn median(sorted []f64) f64 {
	if sorted.len == 0 {
		return -1.0
	}
	mid := sorted.len / 2
	if sorted.len % 2 == 1 {
		return sorted[mid]
	}
	return (sorted[mid - 1] + sorted[mid]) * 0.5
}

fn draw_bench_block(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	line_step := font.line_height(bench_scale)
	for row in 0 .. bench_rows {
		y := 20.0 + f32(row) * line_step
		font.draw_text(mut renderer, 24, y, bench_scale, bench_sample, ink)!
	}
}

fn measure_mode(mut renderer neomys.Renderer, font nfont.TextFont, mut view neomys.View) !DrawCost {
	mut cpu := []f64{cap: bench_frames}
	mut frame := []f64{cap: bench_frames}
	mut gpu := []f64{cap: bench_frames}
	for index in 0 .. bench_warmup + bench_frames {
		view.clear = bg
		if !renderer.begin_view(mut view)! {
			return error('benchmark target view did not start')
		}
		draw_started := time.now()
		draw_bench_block(mut renderer, font)!
		cpu_elapsed := f64(time.since(draw_started).microseconds()) / 1000.0
		end_started := time.now()
		renderer.end_view(mut view)!
		frame_elapsed := f64(time.since(end_started).microseconds()) / 1000.0
		if index >= bench_warmup {
			cpu << cpu_elapsed
			frame << frame_elapsed
			gpu_ms := renderer.gpu_time_ms()
			if gpu_ms >= 0 {
				gpu << f64(gpu_ms)
			}
		}
	}
	cpu.sort()
	frame.sort()
	gpu.sort()
	return DrawCost{
		cpu_ms:   median(cpu)
		frame_ms: median(frame)
		gpu_ms:   if gpu.len > 0 { median(gpu) } else { -1.0 }
	}
}

fn measure_draw_cost(mut renderer neomys.Renderer, font nfont.TextFont, bitmap nfont.TextFont) !DrawCostComparison {
	mut target := renderer.create_render_target(bench_w, bench_h)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear:    bg
		readback: false
	})!
	sdf := measure_mode(mut renderer, font, mut view)!
	bitmap_cost := measure_mode(mut renderer, bitmap, mut view)!
	return DrawCostComparison{
		sdf:    sdf
		bitmap: bitmap_cost
	}
}
