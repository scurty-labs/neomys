module main

import neomys

// A transparent additive mesh goes through the world cache and an additive sprite goes through the
// overlay cache. The mesh covers the frame, so its green centre proves the world draw. The sprite
// adds red at one corner, so that pixel proves the overlay draw. A missing mesh pipeline leaves the
// centre at the clear colour; a missing sprite pipeline leaves the corner green, without red.
const width = 160
const height = 120

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// quad_mesh is the unit square with the colour on every vertex. A sprite instance scales it to
// pixels; the mesh draw uses it as NDC. The corner order is load-bearing: the transparent pipeline
// culls the counter-clockwise order that the sprite tests use, so this order keeps the mesh visible.
fn quad_mesh(color [4]f32) neomys.Mesh {
	mut vertices := []neomys.Vertex{cap: 4}
	for corner in [[f32(-1), -1], [-1, 1], [1, 1], [1, -1]] {
		vertices << neomys.Vertex{
			pos:   [corner[0], corner[1], f32(0)]!
			color: color
			uv:    [corner[0] * 0.5 + 0.5, corner[1] * 0.5 + 0.5]!
		}
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	i := (y * width + x) * 4
	return [pixels[i], pixels[i + 1], pixels[i + 2]]!
}

fn run() ! {
	mut window := neomys.create_window('neomys blend window', width, height) or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			return
		}
		return err
	}
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		pbr: true
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut texture := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut texture) or {}
	}
	mut quad := renderer.upload_mesh(quad_mesh([f32(1), 1, 1, 1]!))!
	defer {
		renderer.destroy_mesh(mut quad) or {}
	}
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.02, 0.04, 1.0]!
	})!
	renderer.request_capture()!
	if !renderer.begin_view(mut view)! {
		return error('blend frame did not start')
	}
	renderer.draw_mesh_transparent_blend(quad_mesh([f32(0.0), 1.0, 0.0, 0.35]!),
		neomys.mat4_identity(), 0.0, .additive)!
	renderer.draw_sprites_blend(texture, quad, [
		neomys.SpriteInstance{
			transform: neomys.mat4_mul(neomys.mat4_translate(40, 30, f32(0)), neomys.mat4_scale(10,
				10, 1))
			tint:      [f32(1), 0, 0, 1]!
			uv:        [f32(0), 0, 1, 1]!
		},
	], .additive)!
	renderer.end_view(mut view)!
	pixels := renderer.capture()!
	if pixels.len != width * height * 4 {
		return error('capture returned ${pixels.len} bytes')
	}
	centre := pixel(pixels, width / 2, height / 2)
	sprite_pixel := pixel(pixels, 40, 30)
	if int(centre[1]) < 80 || int(centre[1]) < int(centre[0]) + 40 {
		return error('transparent additive mesh did not paint the centre: rgb ${centre}')
	}
	// The overlay sprite adds at full red. The scene path tone-maps the same sprite to about 227.
	if int(sprite_pixel[0]) < 250 || int(sprite_pixel[0]) < int(sprite_pixel[1]) + 40 {
		return error('additive overlay sprite did not paint its pixel: rgb ${sprite_pixel}')
	}
	println('ok: window HDR additive mesh used the world cache; additive sprite used the overlay cache')
	println('ok: centre rgb ${centre}, sprite rgb ${sprite_pixel}')
}
