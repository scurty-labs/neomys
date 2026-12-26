module main

import neomys

// Sprite material push-param check with no window. A horizontal dissolve reads threshold and edge
// width from the material push block. The first frame cuts at 0.5; the second frame changes the
// threshold to 0.2, so the same material reveals more of the sprite without a pipeline rebuild.

const width = 200
const height = 120
const sprite_half = f32(40)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn check(pixels []u8, x int, y int, r u8, g u8, b u8, what string) ! {
	i := (y * width + x) * 4
	if pixels[i] != r || pixels[i + 1] != g || pixels[i + 2] != b {
		return error('${what}: (${pixels[i]}, ${pixels[i + 1]}, ${pixels[i + 2]}), want (${r}, ${g}, ${b})')
	}
}

fn sprite_quad() neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-1), -1, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(0), 0]!
			},
			neomys.Vertex{
				pos:   [f32(1), -1, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(1), 0]!
			},
			neomys.Vertex{
				pos:   [f32(1), 1, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(1), 1]!
			},
			neomys.Vertex{
				pos:   [f32(-1), 1, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(0), 1]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn sprite_at(x f32, y f32) []neomys.SpriteInstance {
	return [
		neomys.SpriteInstance{
			transform: neomys.mat4_mul(neomys.mat4_translate(x, y, f32(0)),
				neomys.mat4_scale(sprite_half, sprite_half, 1))
			tint:      [f32(1), 1, 1, 1]!
			uv:        [f32(0), 0, 1, 1]!
		},
	]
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
	mut texture := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut texture) or {}
	}
	mut quad := renderer.upload_mesh(sprite_quad())!
	defer {
		renderer.destroy_mesh(mut quad) or {}
	}
	frag_file := $embed_file('shaders/sprite_dissolve.frag.spv')
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	mut material := renderer.create_sprite_material_with_params(frag_words,
		neomys.SpriteMaterialParams{
			threshold:  0.5
			edge_width: 0.1
		})!
	defer {
		renderer.destroy_sprite_material(mut material) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_sprites_material(texture, quad, sprite_at(100, 60), material, .alpha)!
	renderer.end_view(mut view)!
	pixels := view.pixels()
	check(pixels, 70, 60, 0, 0, 0, 'threshold 0.5 hides the left part')!
	check(pixels, 104, 60, 255, 0, 0, 'edge width colours the cut band red')!
	check(pixels, 120, 60, 255, 255, 255, 'the revealed part keeps the sprite colour')!

	renderer.set_sprite_material_params(material, neomys.SpriteMaterialParams{
		threshold:  0.2
		edge_width: 0.1
	})!
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_sprites_material(texture, quad, sprite_at(100, 60), material, .alpha)!
	renderer.end_view(mut view)!
	changed := view.pixels()
	check(changed, 70, 60, 0, 0, 0, 'the lower threshold still hides the left edge')!
	check(changed, 80, 60, 255, 0, 0, 'the moved edge is red')!
	check(changed, 88, 60, 255, 255, 255, 'the lower threshold reveals more of the sprite')!
	println('ok: sprite material threshold and edge width came from the push block')
}
