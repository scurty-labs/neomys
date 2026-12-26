module main

import gfx
import neomys.mathx
import neomys
import neomys.font as nfont
import os
import time

// The 4096 default cap goes through the batched 3D path and then through the old one-draw-per-
// particle path. The draw counts prove the batch; the printed times show its CPU cost on this
// machine; the pixel compare proves both paths draw the same frame.
const count = 4096
const width = 320
const height = 240

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// texture_path finds a particle mask in the examples folder from any working directory.
fn texture_path() string {
	return os.join_path(os.dir(os.dir(os.dir(os.dir(os.dir(os.abs_path(@FILE)))))), 'examples',
		'particles', 'assets', 'circle_03_a.png')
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
	mut font := nfont.create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut font.texture) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.01), 0.01, 0.02, 1.0]!
	})!
	mut d := gfx.new(renderer, font, mathx.vec2(width, height))
	mut texture := d.load_texture(texture_path())!
	defer {
		d.destroy_texture(mut texture)
	}
	camera := gfx.new_camera3d(mathx.vec3(0.0, 0.0, 14.0), mathx.vec3(0.0, 0.0, 0.0))
	mut billboards := []gfx.Billboard{len: count, cap: count}
	for i in 0 .. count {
		billboards[i] = gfx.Billboard{
			position: mathx.vec3(f32(i % 64 - 32) * 0.12, f32(i / 64 - 32) * 0.12, 0.0)
			size:     0.1
			color:    [f32(1.0), 0.85, 0.6, 0.5]!
		}
	}
	// Two large quads overlap at the centre, and the near blue one comes first in the list. The
	// one-by-one path sorts by depth; the batch must sort inside its mesh to match it.
	billboards[0] = gfx.Billboard{
		position: mathx.vec3(0.0, 0.0, 0.25)
		size:     1.0
		color:    [f32(0.0), 0.2, 1.0, 0.5]!
	}
	billboards[1] = gfx.Billboard{
		position: mathx.vec3(0.0, 0.0, 0.0)
		size:     1.0
		color:    [f32(1.0), 0.1, 0.0, 0.5]!
	}

	// One call: one merged mesh, one transparent draw. The mesh sorts itself for alpha. The timer
	// covers the whole frame, so it includes command recording, the readback wait and the software
	// GPU's work on lavapipe, not only the front-end calls.
	batched_start := time.now()
	renderer.begin_view(mut view)!
	d.billboards_textured(billboards, texture, .alpha, camera)!
	renderer.end_view(mut view)!
	batched_ms := f32(time.since(batched_start).microseconds()) / 1000.0
	batched := renderer.stats()
	batched_pixels := view.pixels().clone()

	// The old shape: one billboard call per particle, which also means one transparent draw each.
	single_start := time.now()
	renderer.begin_view(mut view)!
	for billboard in billboards {
		d.billboard_textured(billboard.position, billboard.size, billboard.color, texture,
			.alpha, camera)!
	}
	renderer.end_view(mut view)!
	single_ms := f32(time.since(single_start).microseconds()) / 1000.0
	single := renderer.stats()
	single_pixels := view.pixels().clone()

	if batched_pixels != single_pixels {
		return error('batched frame differs from the one-by-one frame')
	}
	if batched.draw_calls != 1 {
		return error('${count} billboards used ${batched.draw_calls} draws, want 1')
	}
	if batched.index_count != count * 6 {
		return error('batched frame drew ${batched.index_count} indices, want ${count * 6}')
	}
	if single.draw_calls != count {
		return error('one-by-one path used ${single.draw_calls} draws, want ${count}')
	}
	println('ok: ${count} alpha billboards batched into ${batched.draw_calls} draw (${batched_ms:.2f} ms frame), one by one ${single.draw_calls} draws (${single_ms:.2f} ms frame); images equal')
}
