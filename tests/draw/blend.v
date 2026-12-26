module main

import neomys

// Blend modes on the 2D batch, with no window and no swapchain: one headless renderer draws into an
// offscreen target and reads it back as RGBA8. Every case uses the same white texture and a blue
// background, so the pixel proves the blend factors and nothing else. A second frame checks that a
// transparent texel contributes nothing in screen and multiply, where a missing premultiply would
// bleed colour from the texture's transparent corner.

const width = 240
const height = 90

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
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
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	mut cutout := renderer.create_texture_with_options(2, 1, [
		u8(255),
		255,
		255,
		0,
		u8(255),
		255,
		255,
		255,
	], neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut cutout) or {}
	}

	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	// A blue frame makes every result readable: red appears only from the source, green never.
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	// Half-alpha red over blue: 0.5 red + 0.5 blue.
	renderer.draw_textured_quad(white, 30, 45, 25, 30, 0, full_uv(), [f32(1.0), 0.0, 0.0, 0.5]!,
		.alpha)!
	// Additive half-alpha red: red is added, blue stays.
	renderer.draw_textured_quad(white, 90, 45, 25, 30, 0, full_uv(), [f32(1.0), 0.0, 0.0, 0.5]!,
		.additive)!
	// Multiply half-alpha grey: blue is scaled by 0.75, so it darkens but survives.
	renderer.draw_textured_quad(white, 150, 45, 25, 30, 0, full_uv(), [f32(0.5), 0.5, 0.5, 0.5]!,
		.multiply)!
	renderer.end_view(mut view)!
	pixels := view.pixels()
	check(pixels, 30, 45, 128, 0, 127, 'alpha half red over blue')!
	check(pixels, 90, 45, 128, 0, 255, 'additive half red adds to blue')!
	check(pixels, 150, 45, 0, 0, 191, 'multiply half grey darkens blue')!

	// Screen needs a background darker than the source in the same channel, or the result clamps at
	// one and looks like additive. Over mid grey, half red gives 0.5 + 0.5 * 0.5 = 0.75 red and
	// 0.5 * 1.0 = 0.5 green; additive would leave green at 128 and red at 255.
	view.clear = [f32(0.5), 0.5, 0.5, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_textured_quad(white, 120, 45, 40, 30, 0, full_uv(), [f32(0.5), 0.0, 0.0, 1.0]!,
		.screen)!
	renderer.end_view(mut view)!
	screen := view.pixels()
	check(screen, 120, 45, 191, 128, 128, 'screen half red over mid grey')!

	// A rotated quad: its centre is covered and a point past the unrotated corner is not. This
	// proves the rotate path uses the same centre and half extents as the axis-aligned path.
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_textured_quad(white, 120, 45, 40, 10, f32(3.1415927 * 0.25), full_uv(),
		[f32(0.0), 1.0, 0.0, 1.0]!, .alpha)!
	renderer.end_view(mut view)!
	rotated := view.pixels()
	check(rotated, 120, 45, 0, 255, 0, 'a rotated quad covers its centre')!
	check(rotated, 155, 80, 0, 0, 255, 'a rotated quad leaves points past its turned corner')!

	// Transparent texel: the cutout is half transparent, half white. Tinting it red and screening
	// it must leave the transparent half fully blue. Without premultiplied colour the white texture
	// would wash the transparent half toward white.
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_textured_quad(cutout, 60, 45, 40, 30, 0, full_uv(), [f32(1.0), 0.0, 0.0, 1.0]!,
		.screen)!
	renderer.draw_textured_quad(cutout, 180, 45, 40, 30, 0, full_uv(), [f32(0.0), 0.0, 0.0, 1.0]!,
		.multiply)!
	renderer.end_view(mut view)!
	cutout_pixels := view.pixels()
	check(cutout_pixels, 30, 45, 0, 0, 255, 'a transparent texel leaves screen untouched')!
	check(cutout_pixels, 80, 45, 255, 0, 255, 'the opaque texel screens red over blue')!
	check(cutout_pixels, 150, 45, 0, 0, 255, 'a transparent texel leaves multiply untouched')!
	check(cutout_pixels, 200, 45, 0, 0, 0, 'the opaque texel multiplies blue to black')!

	// Draw order and the alpha reset. A red rect is the background, two additive quads sit on it,
	// and a half-alpha blue rect drawn last covers the right quad. The last sample is the alpha
	// result (128, 64, 128); an additive rect would give (255, 128, 128), and a rect drawn before
	// the quad would give (128, 192, 128).
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_rect(0, 0, 120, 90, [f32(1.0), 0.0, 0.0, 1.0]!)!
	renderer.draw_textured_quad(white, 30, 45, 20, 20, 0, full_uv(), [f32(0.0), 1.0, 0.0, 0.5]!,
		.additive)!
	renderer.draw_textured_quad(white, 90, 45, 20, 20, 0, full_uv(), [f32(0.0), 1.0, 0.0, 0.5]!,
		.additive)!
	renderer.draw_rect(60, 0, 60, 90, [f32(0.0), 0.0, 1.0, 0.5]!)!
	renderer.end_view(mut view)!
	ordered := view.pixels()
	check(ordered, 30, 45, 255, 128, 0, 'a rect drawn first stays behind an additive quad')!
	check(ordered, 90, 45, 128, 64, 128, 'a rect drawn after a quad covers it and resets alpha')!

	// Sprites: the same four modes on the instanced path. The unit quad is scaled by 20, so each
	// sprite is 40 pixels wide and the samples sit at the centres.
	mut quad := renderer.upload_mesh(sprite_quad())!
	defer {
		renderer.destroy_mesh(mut quad) or {}
	}
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_sprites_blend(white, quad, sprites_at(30, 45, 20, [f32(1.0), 0.0, 0.0, 0.5]!),
		.alpha)!
	renderer.draw_sprites_blend(white, quad, sprites_at(90, 45, 20, [f32(1.0), 0.0, 0.0, 0.5]!),
		.additive)!
	renderer.draw_sprites_blend(white, quad, sprites_at(150, 45, 20, [f32(0.5), 0.5, 0.5, 0.5]!),
		.multiply)!
	renderer.end_view(mut view)!
	sprite_pixels := view.pixels()
	check(sprite_pixels, 30, 45, 128, 0, 127, 'sprite alpha half red over blue')!
	check(sprite_pixels, 90, 45, 128, 0, 255, 'sprite additive half red adds to blue')!
	check(sprite_pixels, 150, 45, 0, 0, 191, 'sprite multiply half grey darkens blue')!
	view.clear = [f32(0.5), 0.5, 0.5, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_sprites_blend(white, quad, sprites_at(120, 45, 20, [f32(0.5), 0.0, 0.0, 1.0]!),
		.screen)!
	renderer.end_view(mut view)!
	check(view.pixels(), 120, 45, 191, 128, 128, 'sprite screen half red over mid grey')!
	// Scene sprites use the same pipeline set but record into the scene pass.
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_sprites_scene_blend(white, quad, sprites_at(120, 45, 20, [f32(1.0), 0.0, 0.0,
		0.5]!), .additive)!
	renderer.end_view(mut view)!
	check(view.pixels(), 120, 45, 128, 0, 255, 'scene sprite additive half red adds to blue')!

	// Transparent 3D: one full-screen quad per mode. The pass keeps its depth state and picks the
	// pipeline from the draw's blend, so the same numbers as the 2D batch must come out.
	identity := neomys.mat4_identity()
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_mesh_transparent_blend(quad_at(0.5, [f32(1.0), 0.0, 0.0, 0.5]!), identity, 0.5,
		.alpha)!
	renderer.end_view(mut view)!
	check(view.pixels(), 120, 45, 128, 0, 127, 'transparent alpha half red over blue')!
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_mesh_transparent_blend(quad_at(0.5, [f32(1.0), 0.0, 0.0, 0.5]!), identity, 0.5,
		.additive)!
	renderer.end_view(mut view)!
	check(view.pixels(), 120, 45, 128, 0, 255, 'transparent additive half red adds to blue')!
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_mesh_transparent_blend(quad_at(0.5, [f32(0.5), 0.5, 0.5, 0.5]!), identity, 0.5,
		.multiply)!
	renderer.end_view(mut view)!
	check(view.pixels(), 120, 45, 0, 0, 191, 'transparent multiply half grey darkens blue')!
	view.clear = [f32(0.5), 0.5, 0.5, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_mesh_transparent_blend(quad_at(0.5, [f32(0.5), 0.0, 0.0, 1.0]!), identity, 0.5,
		.screen)!
	renderer.end_view(mut view)!
	check(view.pixels(), 120, 45, 191, 128, 128, 'transparent screen half red over mid grey')!
	view.clear = [f32(0.5), 0.5, 0.5, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_mesh_transparent_textured_blend(quad_at(0.5, [f32(0.5), 0.0, 0.0, 1.0]!),
		identity, 0.5, white, .screen)!
	renderer.end_view(mut view)!
	check(view.pixels(), 120, 45, 191, 128, 128, 'textured transparent screen half red over mid grey')!

	// Mixed transparent modes in one frame. The pass sorts by depth and switches pipeline per draw,
	// so the call order here is near-first on purpose. Sorted far to near: alpha red, additive green,
	// multiply grey. Blue 255 -> 127 -> 127 -> 95, red 0 -> 128 -> 128 -> 96, green 0 -> 0 -> 128 ->
	// 96. A single-pipeline pass would leave one mode's result out.
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_mesh_transparent_blend(quad_at(0.1, [f32(0.5), 0.5, 0.5, 0.5]!), identity, 0.1,
		.multiply)!
	renderer.draw_mesh_transparent_blend(quad_at(0.9, [f32(1.0), 0.0, 0.0, 0.5]!), identity, 0.9,
		.alpha)!
	renderer.draw_mesh_transparent_blend(quad_at(0.5, [f32(0.0), 1.0, 0.0, 0.5]!), identity, 0.5,
		.additive)!
	renderer.end_view(mut view)!
	check(view.pixels(), 120, 45, 96, 96, 95, 'mixed transparent modes sort by depth and switch pipelines')!

	println('ok: 2D, sprite and transparent 3D alpha, additive, multiply, screen; rotation, order and premultiply')
}

fn full_uv() [4]f32 {
	return [f32(0.0), 0.0, 1.0, 1.0]!
}

// Unit-square sprite quad: the sprite transform maps it from [-1, 1] into pixels.
fn sprite_quad() neomys.Mesh {
	return quad_mesh([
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
	])
}

fn sprites_at(x f32, y f32, size f32, tint [4]f32) []neomys.SpriteInstance {
	return [
		neomys.SpriteInstance{
			transform: neomys.mat4_mul(neomys.mat4_translate(x, y, f32(0)), neomys.mat4_scale(size,
				size, 1))
			tint:      tint
			uv:        [f32(0), 0, 1, 1]!
		},
	]
}

// Full-screen NDC quad with the colour on every vertex, counter-clockwise like the 3D pipeline's
// front face.
fn quad_at(z f32, color [4]f32) neomys.Mesh {
	return quad_mesh([
		neomys.Vertex{
			pos:   [f32(-1), -1, z]!
			color: color
			uv:    [f32(0), 0]!
		},
		neomys.Vertex{
			pos:   [f32(-1), 1, z]!
			color: color
			uv:    [f32(0), 1]!
		},
		neomys.Vertex{
			pos:   [f32(1), 1, z]!
			color: color
			uv:    [f32(1), 1]!
		},
		neomys.Vertex{
			pos:   [f32(1), -1, z]!
			color: color
			uv:    [f32(1), 0]!
		},
	])
}

fn quad_mesh(vertices []neomys.Vertex) neomys.Mesh {
	return neomys.Mesh{
		vertices: vertices
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn check(pixels []u8, x int, y int, r u8, g u8, b u8, what string) ! {
	index := (y * width + x) * 4
	got_r := pixels[index]
	got_g := pixels[index + 1]
	got_b := pixels[index + 2]
	if difference(got_r, r) > 8 || difference(got_g, g) > 8 || difference(got_b, b) > 8 {
		return error('${what}: pixel (${x}, ${y}) is (${got_r}, ${got_g}, ${got_b}), want (${r}, ${g}, ${b})')
	}
}

fn difference(a u8, b u8) int {
	return if a > b { int(a) - int(b) } else { int(b) - int(a) }
}
