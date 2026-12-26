module main

import math
import os
import neomys
import neomys.font as nfont

// Headless screenshot: render a scene into an offscreen target, then write it as a binary PPM (P6).
// No window, no display and no swapchain are involved.
// Build: v -o screenshot screenshot.v
// Run:   ./screenshot                 (writes neomys_screenshot.ppm in the temp directory)
//        ./screenshot out.ppm         (or wherever you want it)

const shot_w = 960
const shot_h = 540

// shaded_cube builds a cube with one base colour and six face shades, so the rendered cubes read as
// dimensional objects even without a lit pipeline.
fn shaded_cube(base [4]f32) neomys.Mesh {
	corners := [
		[f32(-0.5), -0.5, -0.5]!,
		[f32(0.5), -0.5, -0.5]!,
		[f32(0.5), 0.5, -0.5]!,
		[f32(-0.5), 0.5, -0.5]!,
		[f32(-0.5), -0.5, 0.5]!,
		[f32(0.5), -0.5, 0.5]!,
		[f32(0.5), 0.5, 0.5]!,
		[f32(-0.5), 0.5, 0.5]!,
	]
	faces := [
		[0, 3, 2, 1]!,
		[4, 5, 6, 7]!,
		[4, 7, 3, 0]!,
		[1, 2, 6, 5]!,
		[4, 0, 1, 5]!,
		[3, 7, 6, 2]!,
	]
	shades := [f32(0.72), 0.86, 0.96, 1.0, 0.58, 1.0]!
	mut vertices := []neomys.Vertex{cap: 24}
	mut indices := []u32{cap: 36}
	for face, indices_in_face in faces {
		base_index := u32(face * 4)
		shade := shades[face]
		color := [base[0] * shade, base[1] * shade, base[2] * shade, 1.0]!
		for corner_index, vertex_index in indices_in_face {
			uv_x := if corner_index == 1 || corner_index == 2 { f32(1) } else { f32(0) }
			uv_y := if corner_index >= 2 { f32(1) } else { f32(0) }
			vertices << neomys.Vertex{
				pos:   corners[vertex_index]
				color: color
				uv:    [uv_x, uv_y]!
			}
		}
		indices << base_index
		indices << base_index + 1
		indices << base_index + 2
		indices << base_index
		indices << base_index + 2
		indices << base_index + 3
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  indices
	}
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	path := if os.args.len > 1 && os.args[1].ends_with('.ppm') {
		os.args[1]
	} else {
		os.join_path(os.temp_dir(), 'neomys_screenshot.ppm')
	}
	// A headless renderer has no window or swapchain. It can still render into offscreen targets,
	// which is all a screenshot needs.
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(shot_w, shot_h)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut target_view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.025), 0.038, 0.078, 1.0]!
	})!
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	colors := [
		[f32(1.0), 0.62, 0.50, 1.0]!,
		[f32(0.50), 0.88, 1.0, 1.0]!,
		[f32(1.0), 0.90, 0.66, 1.0]!,
	]
	mut cubes := []neomys.Mesh{cap: colors.len}
	for color in colors {
		cubes << shaded_cube(color)
	}
	origin := [f32(0.0), 0.15, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!
	projection := neomys.mat4_perspective(f32(math.radians(52)), f32(shot_w) / f32(shot_h),
		0.1, 100.0)
	view := neomys.mat4_look_at([f32(0.0), 1.55, 4.5]!, origin, up)

	// Record one complete frame into the target. The 2D bands, panel and text are drawn after the
	// 3D cubes so they sit cleanly over the background.
	target_view.clear = [f32(0.025), 0.038, 0.078, 1.0]!
	renderer.begin_view(mut target_view)!
	// Translucent backdrop beams add depth behind the cubes.
	renderer.draw_triangle(f32(shot_w) * 0.12, 0, f32(shot_w) * 0.56, 0,
		f32(shot_w) * 0.34, f32(shot_h) * 0.84, [f32(0.10), 0.16, 0.34, 0.28]!)!
	renderer.draw_triangle(f32(shot_w) * 0.66, 0, f32(shot_w) * 1.02, 0,
		f32(shot_w) * 0.80, f32(shot_h) * 0.76, [f32(0.22), 0.14, 0.34, 0.24]!)!
	renderer.draw_rect(0, f32(shot_h) * 0.70, f32(shot_w), f32(shot_h) * 0.30,
		[f32(0.018), 0.028, 0.06, 0.55]!)!
	for i in 0 .. 3 {
		angle := f32(i) * 2.15 + 0.45
		model := neomys.mat4_mul(neomys.mat4_translate(f32(math.cos(f64(angle))) * 1.55,
			f32(math.sin(f64(angle * 1.7))) * 0.22, f32(math.sin(f64(angle))) * 1.15),
			neomys.mat4_mul(neomys.mat4_rotate_y(angle * 1.3), neomys.mat4_mul(neomys.mat4_rotate_x(angle * 0.7), neomys.mat4_scale(0.86, 0.86, 0.86))))
		renderer.draw_mesh(cubes[i], neomys.mat4_mul(projection, neomys.mat4_mul(view, model)))!
	}
	// Top-left title card and bottom caption panel. All solid rectangles are queued before the
	// glyph draws so they sample the default white texture, not the font atlas.
	renderer.draw_rect(34, 28, 340, 78, [f32(0.018), 0.028, 0.06, 0.84]!)!
	renderer.draw_rect(34, 28, 102, 3, [f32(1.0), 0.80, 0.48, 1.0]!)!
	renderer.draw_rect(136, 28, 150, 3, [f32(0.42), 0.80, 1.0, 1.0]!)!
	renderer.draw_rect(0, f32(shot_h) - 104, f32(shot_w), 104, [f32(0.018), 0.028, 0.06, 0.82]!)!
	renderer.draw_rect(36, f32(shot_h) - 104, 140, 3, [f32(1.0), 0.80, 0.48, 1.0]!)!
	renderer.draw_rect(176, f32(shot_h) - 104, 240, 3, [f32(0.42), 0.80, 1.0, 1.0]!)!
	renderer.draw_rect(416, f32(shot_h) - 104, 140, 3, [f32(1.0), 0.56, 0.44, 1.0]!)!
	font.draw_text(mut renderer, 52, 44, 3.2, 'NEOMYS', [f32(1.0), 0.92, 0.78, 1.0]!)!
	font.draw_text(mut renderer, 52, 76, 2.2, 'OFFSCREEN SCREENSHOT', [f32(0.72), 0.82, 0.96, 1.0]!)!
	font.draw_text(mut renderer, 36, f32(shot_h) - 76, 3.6, 'HEADLESS SCREENSHOT',
		[f32(1.0), 0.92, 0.78, 1.0]!)!
	font.draw_text(mut renderer, 36, f32(shot_h) - 34, 2.4, '960 x 540 PPM · NO WINDOW · NO DISPLAY',
		[f32(0.82), 0.88, 0.98, 1.0]!)!
	renderer.end_view(mut target_view)!
	// pixels() submits the frame, waits for the GPU and returns tightly packed RGBA8.
	pixels := target_view.pixels()

	// PPM P6 expects three bytes per pixel, so drop the alpha byte from each RGBA group.
	header := 'P6\n${shot_w} ${shot_h}\n255\n'
	mut ppm := []u8{cap: header.len + shot_w * shot_h * 3}
	ppm << header.bytes()
	for i := 0; i < pixels.len; i += 4 {
		ppm << pixels[i]
		ppm << pixels[i + 1]
		ppm << pixels[i + 2]
	}
	os.write_file_array(path, ppm)!
	println('wrote ${path} (${shot_w}x${shot_h}, ${ppm.len} bytes)')
	println('ok')
}
