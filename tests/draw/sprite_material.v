module main

import neomys

// Custom sprite fragment check with no window: a built-in sprite and a material sprite use the same
// transparent-border texture. The built-in leaves the border black; the outline material turns the
// one-texel border white, so the pixels prove that the custom fragment ran. Tint and fill still come
// from the normal sprite path.

const width = 240
const height = 120
const sprite_half = f32(32)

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

// texture_rgba is a 4x4 white image with a transparent border and an opaque 2x2 centre.
fn texture_rgba() []u8 {
	mut rgba := []u8{len: 4 * 4 * 4}
	for y in 0 .. 4 {
		for x in 0 .. 4 {
			i := (y * 4 + x) * 4
			opaque := x >= 1 && x <= 2 && y >= 1 && y <= 2
			rgba[i] = 255
			rgba[i + 1] = 255
			rgba[i + 2] = 255
			rgba[i + 3] = if opaque { u8(255) } else { u8(0) }
		}
	}
	return rgba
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

// sprite_at centres a 64x64 sprite. The texture is 4x4, so each texel is 16 pixels and the outline
// is 16 pixels wide.
fn sprite_at(x f32, y f32, tint [4]f32) []neomys.SpriteInstance {
	return [
		neomys.SpriteInstance{
			transform: neomys.mat4_mul(neomys.mat4_translate(x, y, f32(0)),
				neomys.mat4_scale(sprite_half, sprite_half, 1))
			tint:      tint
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
	mut texture := renderer.create_texture_with_options(4, 4, texture_rgba(),
		neomys.TextureOptions{
			filter: .nearest
		})!
	defer {
		renderer.destroy_texture(mut texture) or {}
	}
	mut quad := renderer.upload_mesh(sprite_quad())!
	defer {
		renderer.destroy_mesh(mut quad) or {}
	}
	frag_file := $embed_file('shaders/sprite_outline.frag.spv')
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	mut material := renderer.create_sprite_material(frag_words)!
	defer {
		renderer.destroy_sprite_material(mut material) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	// Built-in material: fill is white, the transparent border is not drawn.
	renderer.draw_sprites(texture, quad, sprite_at(60, 60, [f32(1), 1, 1, 1]!))!
	// Custom material: the outline fills one transparent texel around the opaque centre. The red
	// tint proves the custom fragment receives the per-sprite colour.
	renderer.draw_sprites_material(texture, quad, sprite_at(160, 60, [f32(1), 0, 0, 1]!),
		material, .alpha)!
	renderer.end_view(mut view)!
	pixels := view.pixels()
	check(pixels, 60, 60, 255, 255, 255, 'built-in sprite keeps its opaque centre')!
	check(pixels, 36, 60, 0, 0, 0, 'built-in sprite drops its transparent border')!
	check(pixels, 160, 60, 255, 0, 0, 'material sprite keeps its tinted centre')!
	check(pixels, 136, 60, 255, 0, 0, 'material outline uses the sprite tint')!
	check(pixels, 120, 60, 0, 0, 0, 'material outline stops outside the sprite')!
	println('ok: custom sprite fragment drew a tinted one-texel outline; built-in border stayed clear')
}
