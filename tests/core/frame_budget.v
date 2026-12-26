module main

import neomys
import os

// An opt-in frame-budget probe. With no environment budget it only reports numbers; the real-GPU
// gate sets NEOMYS_FRAME_BUDGET_MS, making a p95 overrun a failure. The workload is deliberately
// small and blocking (target readback), so the threshold catches structural regressions rather than
// claiming to be a hardware benchmark.
const width = u32(320)
const height = u32(180)
const frames = 60
const rects = 128

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(width, height)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	for _ in 0 .. frames {
		view_target.clear = [f32(0.02), 0.03, 0.05, 1.0]!
		renderer.begin_view(mut view_target)!
		for i in 0 .. rects {
			x := f32((i * 37) % 280)
			y := f32((i * 53) % 150)
			renderer.draw_rect(x, y, 12, 8, [f32(0.2) + f32(i % 5) * 0.1, 0.5, 0.8, 1.0]!)!
		}
		renderer.end_view(mut view_target)!
	}
	timing := renderer.metrics().timing
	budget_text := os.getenv('NEOMYS_FRAME_BUDGET_MS')
	if budget_text.len == 0 {
		println('frame_budget p50=${timing.p50_ms:.2f}ms p95=${timing.p95_ms:.2f}ms p99=${timing.p99_ms:.2f}ms (no budget set)')
		return
	}
	budget := budget_text.f32()
	if budget <= 0 {
		return error('NEOMYS_FRAME_BUDGET_MS must be positive, got ${budget_text}')
	}
	if timing.p95_ms > budget {
		return error('frame budget exceeded: p95 ${timing.p95_ms:.2f}ms > ${budget:.2f}ms over ${frames} frames')
	}
	println('ok: frame budget met: p95 ${timing.p95_ms:.2f}ms <= ${budget:.2f}ms')
}
