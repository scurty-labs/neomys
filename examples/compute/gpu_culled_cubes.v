module main

import math
import os
import time
import neomys
import neomys.font as nfont

// 8000 cached cubes. A compute pass tests each instance's bounding sphere against the view frustum,
// compacts visible instances into indirect commands, and one indirect-count draw issues them. The
// dispatch is submitted without waiting: the indirect draw reads the commands later on the same queue.
// Build: v -o gpu_culled_cubes gpu_culled_cubes.v
// Run:   xvfb-run -a ./gpu_culled_cubes [frames]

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
	mut window := neomys.create_sdl_window('neomys GPU culling', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.025), 0.035, 0.085, 1.0]!
	})!
	frame_view.set_sky_colors([f32(0.025), 0.035, 0.10]!, [f32(0.30), 0.22, 0.42]!,
		[f32(0.025), 0.03, 0.055]!)
	frame_view.set_sky_params(0.25, 0.35, 0.55, 0.15)
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	mut cube := renderer.upload_mesh(pastel_cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
	// Fill a 20x20x20 lattice of small cubes with clear negative space between them. Most are
	// outside the camera frustum at any moment, which gives the cull pass useful work to remove.
	mut instances := []neomys.Instance{cap: 8000}
	for z in 0 .. 20 {
		for y in 0 .. 20 {
			for x in 0 .. 20 {
				fx := f32(x) / 19.0
				fy := f32(y) / 19.0
				fz := f32(z) / 19.0
				instances << neomys.Instance{
					transform: neomys.mat4_mul(neomys.mat4_translate(f32(x) * 4.0 - 38.0,
						f32(y) * 4.0 - 38.0, f32(z) * 4.0 - 38.0), neomys.mat4_scale(0.48,
						0.48, 0.48))
					tint:      [f32(0.42) + 0.22 * (0.55 * fx + 0.45 * fy),
						0.62 + 0.26 * (0.45 * fy + 0.55 * fz),
						0.84 + 0.14 * (0.5 * fz + 0.5 * (1.0 - fx)), 1.0]!
				}
			}
		}
	}
	// CullSystem owns the instance bounds and the GPU buffers for visible indices and indirect
	// commands. The built-in pipeline runs the frustum test on the compute queue.
	mut cull := renderer.create_cull_system(cube, instances)!
	defer {
		renderer.destroy_cull_system(mut cull) or {}
	}
	mut cull_pipeline := renderer.create_cull_pipeline()!
	defer {
		renderer.destroy_compute_pipeline(mut cull_pipeline) or {}
	}
	up := [f32(0.0), 1.0, 0.0]!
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
		// Orbit the camera around the volume. The same view-projection is used by the cull pass and
		// the draw, so visible and submitted instances always agree.
		t := f32(frame) * 0.01
		eye := [f32(math.cos(f64(t)) * 180.0), 60.0, f32(math.sin(f64(t)) * 180.0)]!
		target := [f32(0.0), 22.0, 0.0]!
		aspect := f32(renderer.width) / f32(renderer.height)
		fov := f32(math.radians(55))
		projection := neomys.mat4_perspective(fov, aspect, 0.5, 400.0)
		view := neomys.mat4_look_at(eye, target, up)
		vp := neomys.mat4_mul(projection, view)
		// Submit the cull before opening the frame. The async dispatch does not wait; the indirect
		// draw is queued later on the same queue, so it sees the finished commands.
		renderer.dispatch_cull_async(cull_pipeline, mut cull, vp)!
		forward := unit3([target[0] - eye[0], target[1] - eye[1], target[2] - eye[2]]!)
		frame_view.set_sky_camera(forward, up, f32(math.tan(f64(fov) * 0.5)), aspect)
		frame_view.clear = [f32(0.025), 0.035, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_sky()!
		renderer.draw_culled(cube, vp, cull)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		// Reading the visible count waits for the GPU. Do it once for diagnostics, not every frame.
		if frame == 0 {
			visible := renderer.read_cull_visible(mut cull)!
			stats := renderer.stats()
			println('${visible} of ${cull.count} instances visible; ${stats.draw_calls} indirect draw call(s)')
		}
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} culled frames')
}

// Neutral shaded faces let each instance tint become a clean pastel color while keeping a
// faceted 3D look instead of a flat silhouette.
fn pastel_cube_mesh() neomys.Mesh {
	base := neomys.cube_mesh()
	shades := [f32(1.0), 0.86, 0.64, 0.74, 0.90, 0.56]!
	mut vertices := []neomys.Vertex{cap: base.vertices.len}
	for i, vertex in base.vertices {
		shade := shades[(i / 4) % shades.len]
		vertices << neomys.Vertex{
			pos:   vertex.pos
			color: [shade, shade, shade, 1.0]!
			uv:    vertex.uv
		}
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  base.indices.clone()
	}
}

// Returns a unit-length copy of a 3D vector for the sky camera basis.
fn unit3(v [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])))
	if length == 0 {
		return [f32(0), 0, 0]!
	}
	return [v[0] / length, v[1] / length, v[2] / length]!
}

// A compact glassy header over the culled volume.
fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	w := f32(renderer.width)
	panel_w := f32(math.min(720.0, f64(w - 44.0)))
	renderer.draw_rect(22, 20, panel_w, 124, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(22, 20, 140, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(166, 20, panel_w - 150, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 38, 34, 3.8, 'GPU CULLING', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 38, 74, 2.3, '8,000 CUBES · COMPUTE FRUSTUM CULL · ONE INDIRECT DRAW', [
		f32(0.80),
		0.88,
		0.98,
		1.0,
	]!)!
	font.draw_text(mut renderer, 38, 100, 2.2, 'ASYNC DISPATCH · VISIBLE COUNT READ ONCE', [
		f32(0.58),
		0.72,
		0.90,
		1.0,
	])!
}
