module main

import math
import neomys
import neomys.font as nfont
import os
import time

// Screen-space ambient occlusion from the offscreen depth buffer. The scene is rendered into a
// single-sample target; a post pass reconstructs view-space positions and normals from depth, samples
// a 24-tap hemisphere per pixel and multiplies the AO into the loaded colour. The window then displays
// the post-processed target.
//
// Build: v -o ssao ssao.v
// Run:   ./ssao            (or ./ssao N for N frames)

const scene_w = 960
const scene_h = 540

// Entry point. Errors are printed and turned into a non-zero exit code.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Renders the scene to a target, applies SSAO, and displays the result.
fn run() ! {
	// An optional frame count keeps automated captures bounded.
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}
	mut window := neomys.create_sdl_window('neomys ssao', 1100, 700)!
	defer { window.destroy() }
	mut renderer := neomys.create_renderer_from_provider(&window)!
	// The window view only composites the finished scene target. The scene itself is drawn
	// into an offscreen target, so SSAO can read its depth without a window-size dependency.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.025), 0.035, 0.075, 1.0]!
	})!
	defer { renderer.destroy() }
	mut target := renderer.create_render_target(scene_w, scene_h)!
	defer { renderer.destroy_render_target(mut target) or {} }
	// The target is only sampled, not read back to the CPU, so skip the readback copy.
	mut target_view := renderer.create_target_view(target, neomys.ViewDesc{
		clear:    [f32(0.10), 0.12, 0.26, 1.0]!
		readback: false
	})!
	// Resources used by every frame: a HUD font, a white fallback texture, the floor and
	// cube geometry, and one fullscreen triangle for the SSAO pass.
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer { font.destroy(mut renderer) or {} }
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer { renderer.destroy_texture(mut white) or {} }
	mut floor := renderer.upload_lit_mesh(floor_mesh())!
	defer { renderer.destroy_lit_mesh(mut floor) or {} }
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer { renderer.destroy_lit_mesh(mut cube) or {} }
	mut fullscreen := renderer.upload_mesh(fullscreen_mesh())!
	defer { renderer.destroy_mesh(mut fullscreen) or {} }
	// The SSAO pipeline is tied to the target's pass identity. Recreate it if the target is
	// replaced; this example keeps one target for its whole run.
	mut ssao_pipeline := renderer.create_ssao_pipeline(target)!
	defer { renderer.destroy_custom_pipeline(mut ssao_pipeline) or {} }

	// A single directional light gives the cubes clear sides and floor shadows. Ambient
	// keeps the unlit faces from going completely black.
	target_view.set_ambient([f32(0.20), 0.22, 0.31]!)
	target_view.set_lights([neomys.directional_light([f32(-0.55), -0.85, -0.35]!, [
		f32(1.0),
		0.92,
		0.82,
	]!, 1.45)])!
	// Fog blends the distant floor into the twilight horizon so the ground never ends on a hard edge.
	target_view.set_fog([f32(0.28), 0.27, 0.44]!, 0.016, 12.0)!
	target_view.set_sky_colors([f32(0.05), 0.08, 0.22]!, [f32(0.44), 0.38, 0.58]!, [
		f32(0.10),
		0.11,
		0.16,
	]!)
	target_view.set_sky_params(0.5, 0.18, 0.3, 0.18)

	// Four cubes at different sizes and heights create the corners and contact points where
	// ambient occlusion is easiest to see.
	cubes := [
		neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate(-1.7, 0.65, -0.4),
				neomys.mat4_mul(neomys.mat4_rotate_y(0.35), neomys.mat4_scale(1.3, 1.3, 1.3)))
			tint:      [f32(0.62), 0.86, 0.72, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate(0.0, 0.425, 1.0),
				neomys.mat4_mul(neomys.mat4_rotate_y(-0.25), neomys.mat4_scale(0.85, 0.85, 0.85)))
			tint:      [f32(0.96), 0.62, 0.48, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate(1.8, 0.575, -0.9),
				neomys.mat4_mul(neomys.mat4_rotate_y(0.6), neomys.mat4_scale(1.15, 1.15, 1.15)))
			tint:      [f32(0.56), 0.76, 0.98, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate(2.3, 0.3, 1.6),
				neomys.mat4_scale(0.6, 0.6, 0.6))
			tint:      [f32(0.98), 0.82, 0.48, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate(-2.8, 0.275, 1.4),
				neomys.mat4_mul(neomys.mat4_rotate_y(0.2), neomys.mat4_scale(0.55, 0.55, 0.55)))
			tint:      [f32(0.78), 0.64, 0.98, 1.0]!
		},
	]
	// The camera and projection stay fixed, so every frame has the same depth buffer and the
	// SSAO settings are easy to compare.
	fov := f32(math.radians(50))
	aspect := f32(scene_w) / f32(scene_h)
	tan_half := f32(math.tan(f64(fov) * 0.5))
	eye := [f32(4.8), 3.0, 5.4]!
	focus := [f32(0.2), 0.65, 0.15]!
	up := [f32(0.0), 1.0, 0.0]!
	projection := neomys.mat4_perspective(fov, aspect, 0.1, 80.0)
	view := neomys.mat4_look_at(eye, focus, up)
	vp := neomys.mat4_mul(projection, view)
	forward := unit3([focus[0] - eye[0], focus[1] - eye[1], focus[2] - eye[2]]!)
	target_view.set_sky_camera(forward, up, tan_half, aspect)

	started := time.now()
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
		t := f32(time.since(started).seconds())
		// Three stages per frame: draw the lit scene and depth, apply SSAO to the target,
		// then composite the finished texture into the window with a small border.
		// First pass: lit scene and its depth.
		target_view.clear = [f32(0.10), 0.12, 0.26, 1.0]!
		renderer.begin_view(mut target_view)!
		renderer.draw_sky()!
		renderer.draw_lit_handle_textured(floor, neomys.mat4_identity(), vp, white)!
		renderer.draw_lit_instanced_handle_textured(&cube, vp, white, cubes)!
		renderer.end_view(mut target_view)!
		// Second pass: SSAO multiplied into the scene colour. Both passes stay on the GPU; the window
		// samples the finished target, so nothing is read back to the CPU.
		renderer.record_ssao(mut target, fullscreen, ssao_pipeline, neomys.SsaoSettings{
			radius:    0.65
			bias:      0.022
			intensity: 1.1
		}, tan_half, aspect, 0.1, 80.0)!

		// Final pass: a 2D quad samples the SSAO target. The window never owns the scene
		// depth buffer, so it only needs the target texture.
		frame_view.clear = [f32(0.025), 0.035, 0.075, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		w := f32(renderer.width)
		h := f32(renderer.height)
		x := (w - f32(scene_w)) * 0.5
		y := (h - f32(scene_h)) * 0.5 + 38
		renderer.draw_rect(x - 4, y - 4, f32(scene_w) + 8, f32(scene_h) + 8, [
			f32(0.22),
			0.34,
			0.52,
			1.0,
		])!
		renderer.set_texture(target.texture)!
		renderer.draw_rect(x, y, f32(scene_w), f32(scene_h), [f32(1.0), 1.0, 1.0, 1.0]!)!
		renderer.draw_rect(24, 18, 960, 92, [f32(0.018), 0.028, 0.060, 0.88])!
		renderer.draw_rect(24, 18, 280, 3, [f32(1.0), 0.80, 0.48, 1.0])!
		renderer.draw_rect(304, 18, 360, 3, [f32(0.42), 0.80, 1.0, 1.0])!
		renderer.draw_rect(664, 18, 320, 3, [f32(1.0), 0.56, 0.44, 1.0])!
		font.draw_text(mut renderer, 40, 30, 4.0, 'DEPTH SSAO', [f32(1.0), 0.92, 0.78, 1.0])!
		font.draw_text(mut renderer, 40, 68, 2.4, '24-TAP HEMISPHERE  ·  DEPTH NORMALS  ·  T=${t:.1f}',
			[f32(0.82), 0.88, 0.98, 1.0])!
		renderer.end_view(mut frame_view)!
		frame++
	}
	println('rendered ${frame} SSAO frames')
}

// A large ground quad with an up-facing normal so the lit shader can shade it.
fn floor_mesh() neomys.LitMesh {
	white := [f32(0.48), 0.50, 0.58, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-200.0), 0.0, -200.0]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(-200.0), 0.0, 200.0]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(200.0), 0.0, 200.0]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(200.0), 0.0, -200.0]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

// A triangle large enough to cover the whole clip-space viewport.
fn fullscreen_mesh() neomys.Mesh {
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

// Returns a unit-length copy of a 3D vector for the sky camera basis.
fn unit3(v [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])))
	if length == 0 {
		return [f32(0), 0, 0]!
	}
	return [v[0] / length, v[1] / length, v[2] / length]!
}
