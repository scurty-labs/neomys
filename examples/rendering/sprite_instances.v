module main

import os
import time
import neomys
import neomys.font as nfont

// 256 textured sprites drawn with one instanced call. Each instance carries its own pixel-space
// transform, tint and atlas UV rectangle; the quad geometry is uploaded once.
// Build: v -o sprite_instances sprite_instances.v
// Run:   xvfb-run -a ./sprite_instances [frames]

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
	mut window := neomys.create_sdl_window('neomys instanced sprites', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.028), 0.04, 0.08, 1.0]!
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	// One centred quad is the base shape for every sprite. Instance transforms place and scale it
	// in window pixels, so the same geometry can cover the whole grid.
	quad := neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-0.5), -0.5, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(0.5), -0.5, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(1.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(0.5), 0.5, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(1.0), 1.0]!
			},
			neomys.Vertex{
				pos:   [f32(-0.5), 0.5, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 2, 3, 0]
	}
	mut quad_handle := renderer.upload_mesh(quad)!
	defer {
		renderer.destroy_mesh(mut quad_handle) or {}
	}
	// A 2x2 checker makes the sprite UVs and filtering easy to see.
	mut checker := renderer.create_texture(2, 2, [
		u8(248),
		222,
		168,
		255,
		u8(58),
		88,
		152,
		255,
		u8(58),
		88,
		152,
		255,
		u8(92),
		210,
		214,
		255,
	])!
	defer {
		renderer.destroy_texture(mut checker) or {}
	}
	// Build a 16x16 grid. Each instance has its own pixel-space transform, tint and UV rectangle.
	mut instances := []neomys.SpriteInstance{cap: 256}
	cols := 16
	rows := 16
	for row in 0 .. rows {
		for col in 0 .. cols {
			// A centered 16x16 mosaic with clear gaps, sized to sit below the HUD without clipping.
			x := 195.0 + f32(col) * 34.0
			y := 134.0 + f32(row) * 26.0
			s := 16.0 + 3.0 * f32((row + col) % 4)
			fx := f32(col) / f32(cols - 1)
			fy := f32(row) / f32(rows - 1)
			instances << neomys.SpriteInstance{
				transform: neomys.mat4_mul(neomys.mat4_translate(x, y, 0.0),
					neomys.mat4_scale(s, s, 1.0))
				tint:      [f32(0.72) + 0.28 * fx, 0.74 + 0.22 * (1.0 - fx), 0.88 + 0.12 * fy,
					1.0]!
				uv:        [f32(0.0), 0.0, 1.0, 1.0]!
			}
		}
	}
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
		frame_view.clear = [f32(0.028), 0.04, 0.08, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// draw_sprites records one instanced draw for the whole grid. The texture is bound once.
		renderer.draw_sprites(checker, quad_handle, instances)!
		renderer.set_texture(white)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		if frame == 0 {
			stats := renderer.stats()
			println('drew ${instances.len} sprites in ${stats.draw_calls} draw call(s), ${stats.instance_count} instances')
		}
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} sprite frames')
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	renderer.draw_rect(20, 18, 580, 94, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 18, 98, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(124, 18, 452, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 32, 3.8, 'SPRITE INSTANCES', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.3, '256 TEXTURED SPRITES · ONE INSTANCED CALL', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
}
