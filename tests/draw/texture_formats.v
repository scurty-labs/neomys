module main

import neomys

// Single-channel, sRGB and optional BC1 textures share the format-aware upload path.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }
	mut target := renderer.create_render_target(32, 16)!
	defer { renderer.destroy_render_target(mut target) or {} }
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	mut single := renderer.create_texture_with_options(2, 2, [u8(255), 64, 0, 128],
		neomys.TextureOptions{
			format: .r8_unorm
			filter: .nearest
		})!
	defer { renderer.destroy_texture(mut single) or {} }
	mut rejected := false
	renderer.create_texture_with_options(2, 2, [u8(1), 2, 3], neomys.TextureOptions{
		format: .r8_unorm
	}) or { rejected = true }
	if !rejected {
		return error('R8 texture accepted RGBA byte count')
	}
	mut srgb := renderer.create_texture_with_options(1, 1, [u8(255), 0, 0, 255],
		neomys.TextureOptions{
			format: .rgba8_srgb
		})!
	defer { renderer.destroy_texture(mut srgb) or {} }
	if renderer.caps().texture_compression_bc {
		mut bc1 := renderer.create_texture_with_options(4, 4, [u8(0), 0, 0, 0, 0, 0, 0, 0],
			neomys.TextureOptions{
				format: .bc1_rgba_unorm
			})!
		renderer.destroy_texture(mut bc1)!
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.set_texture(single)!
	renderer.draw_rect(0, 0, 32, 16, [f32(1.0), 1.0, 1.0, 1.0])!
	renderer.end_view(mut view)!
	pixels := view.pixels()
	if pixels[0] < 200 || pixels[1] > 64 {
		return error('R8 texture did not sample as a red channel')
	}
	renderer.update_texture(mut single, [u8(32), 32, 32, 32])!
	println('ok: R8, sRGB and guarded BC1 texture formats upload and sample')
}
