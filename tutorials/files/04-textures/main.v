module main

import math
import os
import time
import neomys

// Tutorial 04: a texture, an offscreen render target and a readback.
// Pass 1 draws a textured quad into a 320x200 target. The CPU reads those pixels back.
// Pass 2 draws the target's colour texture into the window.
//
// Build from the repository root:
//   v -d x11 -o /tmp/neomys-tutorial-04 shrew/neomys/tutorials/files/04-textures/main.v
// Run with a desktop display:
//   /tmp/neomys-tutorial-04
// Run for 120 frames:
//   /tmp/neomys-tutorial-04 120

const scene_w = 320
const scene_h = 200
const checker_size = 32

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys tutorial 04 - textures', 900, 520)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.01), 0.01, 0.02, 1.0]!
	})!

	// Create a colour texture from CPU bytes. Pixels are RGBA8 and stored top row first.
	// sRGB is for colour data that people see. Leave srgb false for masks, normals and data.
	// Nearest filtering keeps this pixel-art checker crisp. Mipmaps help when it is scaled down.
	mut checker := renderer.create_texture_with_options(checker_size, checker_size, make_checker(),
		neomys.TextureOptions{
			filter:  .nearest
			wrap:    .repeat
			mipmaps: true
			srgb:    true
		})!
	defer {
		// Destroy owned textures outside begin_view and end_view.
		renderer.destroy_texture(mut checker) or {}
	}

	// A render target is an offscreen colour image with a depth image. It does not present to a
	// window, so its size can stay fixed while the window changes size.
	mut target := renderer.create_render_target(scene_w, scene_h)!
	defer {
		// The target owns target.texture and target.depth_texture. Destroy only the target.
		renderer.destroy_render_target(mut target) or {}
	}
	// A target view renders into the target. readback is true by default here, so pixels() works.
	// Set readback: false when a later pass only samples target.texture and the CPU never reads it.
	mut scene_view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.03), 0.05, 0.10, 1.0]!
	})!

	// Optional frame limit, as in the earlier tutorials.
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

	// This quad is CPU geometry. Its UVs point to the four corners of the checker texture.
	quad := textured_quad()
	eye := [f32(0.0), 0.0, 3.2]!
	origin := [f32(0.0), 0.0, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!
	mut readback_printed := false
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

		t := f32(frame) * 0.02

		// Pass 1: draw the textured quad into the offscreen target.
		renderer.begin_view(mut scene_view)!
		projection := neomys.mat4_perspective(f32(math.radians(50)), f32(scene_w) / f32(scene_h),
			0.1, 100.0)
		camera_view := neomys.mat4_look_at(eye, origin, up)
		// Turn the quad a little to show that its UVs stay attached to the surface.
		yaw := f32(math.sin(f64(t))) * 0.45
		model := neomys.mat4_mul(neomys.mat4_rotate_y(yaw), neomys.mat4_scale(1.8, 1.8, 1.8))
		mvp := neomys.mat4_mul(projection, neomys.mat4_mul(camera_view, model))
		renderer.draw_mesh_textured(quad, mvp, &checker)!
		renderer.end_view(mut scene_view)!

		// pixels() returns the RGBA8 readback of the target view, top row first. The image is
		// scene_w * scene_h * 4 bytes. Read it once and print one pixel as a simple check. The
		// target is a linear rgba8_unorm image, so the sRGB checker colour arrives as linear RGB.
		pixels := scene_view.pixels()
		if !readback_printed && pixels.len >= scene_w * scene_h * 4 {
			px := scene_w * 5 / 8
			py := scene_h * 3 / 8
			index := (py * scene_w + px) * 4
			println('target readback: ${pixels.len} bytes, pixel (${px}, ${py}) RGB ${pixels[index]}, ${pixels[index + 1]}, ${pixels[index + 2]}')
			readback_printed = true
		}

		// Pass 2: draw the target's colour texture into the window. target.texture is a normal
		// sampler texture. set_texture makes draw_rect sample it with UV 0..1.
		if !renderer.begin_view(mut view)! {
			continue
		}
		w := f32(renderer.width)
		h := f32(renderer.height)
		renderer.draw_rect(0, 0, w, h, [f32(0.02), 0.02, 0.04, 1.0]!)!
		x := (w - f32(scene_w)) * 0.5
		y := (h - f32(scene_h)) * 0.5
		// Draw a border behind the target image.
		renderer.draw_rect(x - 4, y - 4, f32(scene_w) + 8, f32(scene_h) + 8,
			[f32(0.25), 0.35, 0.55, 1.0]!)!
		renderer.set_texture(&target.texture)!
		renderer.draw_rect(x, y, f32(scene_w), f32(scene_h), [f32(1.0), 1.0, 1.0, 1.0]!)!
		renderer.end_view(mut view)!

		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; a ${scene_w}x${scene_h} target sampled in the window')
}

// make_checker returns a 32x32 RGBA8 image with four 16x16 squares. Row 0 is the top row.
fn make_checker() []u8 {
	mut pixels := []u8{len: checker_size * checker_size * 4}
	cell := checker_size / 2
	for y in 0 .. checker_size {
		for x in 0 .. checker_size {
			dark := ((x / cell) + (y / cell)) % 2 == 0
			// Use strong colours so the sRGB conversion is easy to see.
			r := if dark { u8(40) } else { u8(235) }
			g := if dark { u8(90) } else { u8(170) }
			b := if dark { u8(150) } else { u8(70) }
			i := (y * checker_size + x) * 4
			pixels[i] = r
			pixels[i + 1] = g
			pixels[i + 2] = b
			pixels[i + 3] = 255
		}
	}
	return pixels
}

// textured_quad builds a 1x1 quad in the XY plane facing +Z. Winding is counter-clockwise seen
// from +Z. UV (0, 0) is the top-left of the texture, so the bottom corners use v = 1.
fn textured_quad() neomys.Mesh {
	vertices := [
		neomys.Vertex{
			pos:   [f32(-0.5), -0.5, 0.0]!
			color: [f32(1.0), 1.0, 1.0, 1.0]!
			uv:    [f32(0.0), 1.0]!
		},
		neomys.Vertex{
			pos:   [f32(0.5), -0.5, 0.0]!
			color: [f32(1.0), 1.0, 1.0, 1.0]!
			uv:    [f32(1.0), 1.0]!
		},
		neomys.Vertex{
			pos:   [f32(0.5), 0.5, 0.0]!
			color: [f32(1.0), 1.0, 1.0, 1.0]!
			uv:    [f32(1.0), 0.0]!
		},
		neomys.Vertex{
			pos:   [f32(-0.5), 0.5, 0.0]!
			color: [f32(1.0), 1.0, 1.0, 1.0]!
			uv:    [f32(0.0), 0.0]!
		},
	]
	return neomys.Mesh{
		vertices: vertices
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}
