module main

import neomys

// A paced example must still report its headroom. The meter's fps comes from the frame's own work
// (the larger of CPU record time and GPU time), so a window paced to 60 Hz reports the rate it could
// reach, while presented_fps and the interval statistics describe the 60 Hz cap.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys fps headroom', 320, 200) or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			return
		}
		return err
	}
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		target_fps: 60
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	// Below the 16.67 ms an uncapped frame would take at 60 Hz, but far above what this frame costs,
	// so a meter that flags the paced interval would count every frame as slow.
	renderer.set_slow_frame_threshold(15.0)!
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.03, 0.05, 1.0]!
	})!
	mut frames := 0
	for _ in 0 .. 6 {
		if !window.poll() {
			break
		}
		if !renderer.begin_view(mut view)! {
			continue
		}
		renderer.draw_rect(8, 8, 32, 32, [f32(0.8), 0.5, 0.2, 1.0]!)!
		renderer.end_view(mut view)!
		frames++
	}
	if frames < 3 {
		return error('only ${frames} window frames rendered')
	}
	timing := renderer.frame_timing()
	if timing.frames == 0 {
		return error('frame timing recorded no intervals')
	}
	println('fps ${timing.fps:.0f} uncapped / ${timing.presented_fps:.0f} presented, work ${timing.cost_avg_ms:.2f} ms, interval ${timing.avg_ms:.2f} ms')
	if timing.presented_fps < 30 || timing.presented_fps > 70 {
		return error('paced window presented ${timing.presented_fps:.0f} fps, want about 60')
	}
	if timing.avg_ms <= 15.0 {
		return error('paced window interval is ${timing.avg_ms:.2f} ms, want the 60 Hz cadence')
	}
	if timing.fps < timing.presented_fps * 3 {
		return error('uncapped ${timing.fps:.0f} fps is not above the presented ${timing.presented_fps:.0f} fps')
	}
	if timing.cost_avg_ms >= timing.avg_ms {
		return error('work cost ${timing.cost_avg_ms:.2f} ms is not below the paced interval ${timing.avg_ms:.2f} ms')
	}
	if timing.slow_frames != 0 {
		return error('pacing was counted as slow work: ${timing.slow_frames}/${timing.frames} frames')
	}
	println('ok: paced window reports ${timing.fps:.0f} fps of headroom while presenting ${timing.presented_fps:.0f} fps')
}
