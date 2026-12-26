module main

import neomys

// Alpha blending with no window and no swapchain: one headless renderer draws into an offscreen
// RenderTarget and reads it back as RGBA8. The frames isolate the three places alpha can appear - the
// 2D overlay tint, a sprite tint or texture, and the alpha-blended 3D pass - so a blend factor or a
// depth-state change cannot hide behind another family's coverage.

const width = 160
const height = 120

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

	red := [f32(1.0), 0.0, 0.0, 1.0]!
	green_half := [f32(0.0), 1.0, 0.0, 0.5]!
	blue_quarter := [f32(0.0), 0.0, 1.0, 0.25]!
	invisible_green := [f32(0.0), 1.0, 0.0, 0.0]!
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	identity := neomys.mat4_identity()

	// 2D overlay: the tint alpha scales the source colour and leaves the rest of the target. The four
	// quarter-width bands over an opaque red background exercise 0.5, 0.25, 0 and 1 alpha.
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_rect(0, 0, width, height, red)!
	renderer.draw_rect(0, 0, 40, height, green_half)!
	renderer.draw_rect(40, 0, 40, height, blue_quarter)!
	renderer.draw_rect(80, 0, 40, height, invisible_green)!
	renderer.draw_rect(120, 0, 40, height, white)!
	renderer.end_view(mut view_target)!
	overlay := view_target.pixels()
	check(overlay, 20, 60, 128, 128, 0, '2D 0.5 alpha blends half the overlay green')!
	check(overlay, 60, 60, 191, 0, 64, '2D 0.25 alpha blends a quarter of the overlay blue')!
	check(overlay, 100, 60, 255, 0, 0, '2D 0 alpha leaves the background untouched')!
	check(overlay, 140, 60, 255, 255, 255, '2D 1 alpha replaces the background')!

	// Sprites: a white texture with a half-alpha green tint, a texture whose left texel has alpha 0
	// and whose right texel is opaque white, and a fully transparent tint.
	mut white_texture := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white_texture) or {}
	}
	mut cutout := renderer.create_texture_with_options(2, 1, [
		u8(255),
		255,
		255,
		0, // left texel is fully transparent
		u8(255),
		255,
		255,
		255, // right texel is opaque
	], neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut cutout) or {}
	}
	mut quad := renderer.upload_mesh(sprite_quad())!
	defer {
		renderer.destroy_mesh(mut quad) or {}
	}
	view_target.clear = [f32(1.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_sprites(white_texture, quad, sprites_at(40, 60, 20, [f32(0.0), 1.0, 0.0, 0.5]!))!
	renderer.draw_sprites(cutout, quad, sprites_at(110, 60, 30, white))!
	renderer.draw_sprites(white_texture, quad, sprites_at(40, 20, 10, invisible_green))!
	renderer.end_view(mut view_target)!
	sprite_pixels := view_target.pixels()
	check(sprite_pixels, 40, 60, 128, 128, 0, 'sprite tint alpha blends over the target')!
	check(sprite_pixels, 95, 60, 255, 0, 0, 'a transparent texel leaves the target untouched')!
	check(sprite_pixels, 125, 60, 255, 255, 255, 'an opaque texel replaces the target')!
	check(sprite_pixels, 40, 20, 255, 0, 0, 'a zero-alpha sprite tint draws nothing')!

	// Transparent 3D pass: two full-screen quads submitted near-first. The renderer sorts back to
	// front (larger depth first), so the far red layers under the near green: blue -> red -> green.
	view_target.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_mesh_transparent(quad_at(0.5, green_half), identity, 0.5)!
	renderer.draw_mesh_transparent(quad_at(0.9, red_with_alpha(0.5)), identity, 0.9)!
	renderer.end_view(mut view_target)!
	sorted := view_target.pixels()
	check(sorted, 80, 60, 64, 128, 64, 'transparent draws blend far to near whatever the call order')!

	// The transparent pass tests against opaque depth but writes none: a quad behind the opaque white
	// one is hidden, a quad in front blends over it. The opaque quad carries alpha 0.5, which the
	// opaque pipeline ignores. The near blue quad covers only the left half, leaving opaque white to
	// sample on the right.
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_mesh(quad_at(0.5, [f32(1.0), 1.0, 1.0, 0.5]!), identity)!
	renderer.draw_mesh_transparent(quad_at(0.9, green_half), identity, 0.9)!
	renderer.draw_mesh_transparent(partial_quad_at(0.1, [f32(0.0), 0.0, 1.0, 0.5]!), identity, 0.1)!
	renderer.end_view(mut view_target)!
	depth := view_target.pixels()
	check(depth, 80, 60, 128, 128, 255, 'transparent depth-tests against opaque geometry')!
	check(depth, 140, 60, 255, 255, 255, 'opaque 3D ignores vertex alpha')!

	// Two overlapping transparent quads at the same depth. No depth write means the second one blends
	// over the first whichever order the sort keeps; a depth write would reject it and leave one pure
	// colour. Both blended outcomes have red and green and no blue, so either order passes.
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_mesh_transparent(quad_at(0.2, red_with_alpha(0.5)), identity, 0.2)!
	renderer.draw_mesh_transparent(quad_at(0.2, green_half), identity, 0.2)!
	renderer.end_view(mut view_target)!
	layered := view_target.pixels()
	check_layered(layered, 80, 60, 'the transparent pass writes no depth')!

	println('ok: 2D tint alpha, sprite tint and texture alpha, transparent sort and depth')
}

fn red_with_alpha(alpha f32) [4]f32 {
	return [f32(1.0), 0.0, 0.0, alpha]!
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

// NDC quad covering the left three quarters (x -1..0.5), otherwise the same as quad_at.
fn partial_quad_at(z f32, color [4]f32) neomys.Mesh {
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
			pos:   [f32(0.5), 1, z]!
			color: color
			uv:    [f32(1), 1]!
		},
		neomys.Vertex{
			pos:   [f32(0.5), -1, z]!
			color: color
			uv:    [f32(1), 0]!
		},
	])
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

// Both orders of a half-alpha red/green overlap leave red and green in the pixel; a depth-written
// second draw would leave one channel at zero.
fn check_layered(pixels []u8, x int, y int, what string) ! {
	index := (y * width + x) * 4
	r := pixels[index]
	g := pixels[index + 1]
	b := pixels[index + 2]
	if r < 40 || g < 40 || b > 16 {
		return error('${what}: pixel (${x}, ${y}) is (${r}, ${g}, ${b}), want a red/green blend')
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
