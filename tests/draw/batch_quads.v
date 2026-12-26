module main

import neomys

// Batching test: quads only, pushed through Renderer.draw_rect into one batch per frame.
//  - a 64x64 quad grid (4096 quads, 16384 vertices) must go out in one upload;
//  - the next frame fills the old 65536-vertex budget (16384 quads) and adds one more quad, which must
//    be accepted: the frame's vertex buffer grows instead of rejecting the draw;
//  - the frame after that draws one quad, which only fits if the batch was cleared between frames.
const grid = 64
const budget = 16384

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys batch_quads', 800, 450) or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			return
		}
		return err
	}
	mut renderer := neomys.create_renderer(window)!
	mut view := renderer.create_window_view(neomys.ViewDesc{})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	println('renderer on ${renderer.width}x${renderer.height}')

	clear := [f32(0.02), 0.02, 0.05, 1.0]!
	warm := [f32(0.90), 0.90, 0.20, 1.0]!
	hot := [f32(0.95), 0.55, 0.15, 1.0]!
	cold := [f32(0.15), 0.55, 0.95, 1.0]!
	initial_vertices := renderer.limits().max_vertices
	mut presented := 0
	mut grew := false
	for frame in 0 .. 5 {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			continue
		}
		view.clear = clear
		if !renderer.begin_view(mut view)! {
			continue
		}
		match frame {
			2 {
				for row in 0 .. grid {
					for col in 0 .. grid {
						even := (row + col) % 2 == 0
						color := if even { hot } else { cold }
						renderer.draw_rect(f32(col) * 12.0, f32(row) * 7.0, 10.0, 6.0, color)!
					}
				}
			}
			3 {
				for i in 0 .. budget {
					renderer.draw_rect(f32(i % 128) * 6.0, f32(i / 128) * 5.0, 4.0, 3.0, cold)!
				}
				// One quad past the historical 65536-vertex budget: it has to be accepted and grow
				// the frame's vertex buffer.
				renderer.draw_rect(0, 0, 1, 1, hot)!
			}
			else {
				renderer.draw_rect(4.0, 4.0, 24.0, 24.0, warm)!
			}
		}
		renderer.end_view(mut view)!
		if frame == 3 {
			stats := renderer.stats()
			if stats.vertex_count != budget * 4 + 4 {
				return error('frame recorded ${stats.vertex_count} vertices, want ${budget * 4 + 4}')
			}
			limits := renderer.limits()
			if !limits.grows_on_demand {
				return error('limits does not advertise growth')
			}
			if limits.max_vertices <= initial_vertices || limits.max_vertices < stats.vertex_count {
				return error('vertex capacity ${limits.max_vertices} did not grow past ${initial_vertices} to hold ${stats.vertex_count}')
			}
			grew = true
		}
		presented++
	}
	assert grew, 'the frame never grew past the ${initial_vertices}-vertex buffer'
	assert presented == 5, 'presented ${presented} frames instead of 5'
	println('ok: ${grid * grid} quads in one batch, ${budget} quads plus one across the initial ${initial_vertices}-vertex buffer')
}
