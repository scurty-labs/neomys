module main

import neomys
import neomys.font as nfont

// Rasterizer verification with no window and no swapchain: a headless renderer draws one frame into
// an offscreen RenderTarget, which is submitted, waited on and read back as RGBA8. Nothing is
// acquired or presented. Everything is drawn in NDC through an identity mvp so the expected pixel
// positions are just the viewport mapping.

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
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	// The descriptor pool holds 64 sets; more textures than that must still be creatable because
	// destroy_texture returns its set to the pool. This used to fail after 64 creates.
	for _ in 0 .. 70 {
		mut scratch := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
		renderer.destroy_texture(mut scratch)!
	}

	mut texture := renderer.create_texture(2, 2, [
		u8(255),
		0,
		0,
		255, // top-left red
		0,
		255,
		0,
		255, // top-right green
		0,
		0,
		255,
		255, // bottom-left blue
		255,
		255,
		255,
		255, // bottom-right white
	])!
	defer {
		renderer.destroy_texture(mut texture) or {}
	}

	green := [f32(0.0), 1.0, 0.0, 1.0]!
	red := [f32(1.0), 0.0, 0.0, 1.0]!
	magenta := [f32(1.0), 0.0, 1.0, 1.0]!
	yellow := [f32(1.0), 1.0, 0.0, 1.0]!
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	identity := neomys.mat4_identity()

	near := quad(-1, -1, 0, 1, 0.25, green)
	far := quad(-1, -1, 1, 1, 0.9, red)
	front := quad(0.1, -0.9, 0.5, -0.5, 0.5, magenta)
	culled := quad_reversed(0.1, 0.2, 0.5, 0.6, 0.5, magenta)
	overlay := quad(0.5, 0.667, 0.8, 0.933, 0.0, yellow)
	assert quad_area(front) > 0, 'the front quad must have positive Vulkan area'
	assert quad_area(culled) < 0, 'the culled quad must have negative Vulkan area'

	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	// Depth: near green first, then far red over the whole screen. With depth testing the right half
	// stays red; without it the far quad would overwrite the near one.
	renderer.draw_mesh(near, identity)!
	renderer.draw_mesh(far, identity)!
	// Culling: the same quad twice, one wound front-facing, one reversed.
	renderer.draw_mesh(front, identity)!
	renderer.draw_mesh(culled, identity)!
	// A 3D quad at z = 0 is covered by nothing else in its corner.
	renderer.draw_mesh(overlay, identity)!
	// 2D overlay: textured quad over the left half of the 3D scene, with the checker texture.
	renderer.set_texture(texture)!
	renderer.draw_rect(4, 40, 64, 64, white)!
	renderer.end_view(mut view)!
	pixels := view.pixels()

	check(pixels, 20, 20, 0, 255, 0, 'near quad beats far quad')!
	check(pixels, 140, 60, 255, 0, 0, 'far quad where nothing covers it')!
	check(pixels, 100, 18, 255, 0, 255, 'front-facing quad is drawn')!
	check(pixels, 100, 84, 255, 0, 0, 'back-facing quad is culled')!
	check(pixels, 7, 43, 255, 0, 0, 'texture top-left texel')!
	check(pixels, 65, 43, 0, 255, 0, 'texture top-right texel')!
	check(pixels, 7, 101, 0, 0, 255, 'texture bottom-left texel')!
	check(pixels, 65, 101, 255, 255, 255, 'texture bottom-right texel')!
	check(pixels, 130, 108, 255, 255, 0, '3D overlay quad on top')!

	// The same target can render again: the previous pass leaves it in colour-attachment layout and
	// the next pass discards and clears it.
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.end_view(mut view)!
	again := view.pixels()
	check(again, 80, 60, 0, 0, 255, 'reused render target clears to blue')!

	// Instancing: one geometry upload, two instances with different model matrices and tints.
	mut instanced_handle := renderer.upload_mesh(quad(-1, -1, 1, 1, 0.0, white))!
	defer {
		renderer.destroy_mesh(mut instanced_handle) or {}
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	instances := [
		neomys.Instance{
			transform: neomys.mat4_translate(0, 0, 0.2)
			tint:      [f32(1.0), 0.0, 0.0, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_translate(0.5, 0, 0)
			tint:      [f32(0.0), 1.0, 0.0, 1.0]!
		},
	]
	renderer.draw_mesh_instanced_handle(instanced_handle, neomys.mat4_identity(), instances)!
	renderer.end_view(mut view)!
	instanced := view.pixels()
	stats := renderer.stats()
	assert stats.draw_calls == 1, 'one instanced draw, got ${stats.draw_calls}'
	assert stats.instance_count == 2, 'two instances, got ${stats.instance_count}'
	assert stats.uploaded_bytes == 2 * int(sizeof(neomys.Instance)), 'only instance data is uploaded'
	check(instanced, 20, 60, 255, 0, 0, 'first instance')!
	check(instanced, 140, 60, 0, 255, 0, 'instance matrix moves the second copy')!
	// Lighting: the same quad, normals facing toward and away from the light. The lit shader must show
	// the lit face brighter than the ambient-only back face.
	mut front_lit := renderer.upload_lit_mesh(lit_quad([f32(0.0), 0.0, 1.0]!))!
	defer {
		renderer.destroy_lit_mesh(mut front_lit) or {}
	}
	mut back_lit := renderer.upload_lit_mesh(lit_quad([f32(0.0), 0.0, -1.0]!))!
	defer {
		renderer.destroy_lit_mesh(mut back_lit) or {}
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle(front_lit, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut view)!
	lit := view.pixels()
	front_pixel := pixel(lit, 80, 60)
	assert front_pixel[0] > 80 && front_pixel[1] > 80 && front_pixel[2] > 80, 'front-lit quad should be brighter than ambient, got ${front_pixel}'
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle(back_lit, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut view)!
	back := view.pixels()
	back_pixel := pixel(back, 80, 60)
	assert back_pixel[0] < front_pixel[0] && back_pixel[1] < front_pixel[1]
		&& back_pixel[2] < front_pixel[2], 'back-facing normal should be ambient only: ${back_pixel} vs ${front_pixel}'
	// Shadows: render a caster at z = 0.3 into a depth map with an identity light matrix, then draw a
	// receiver at z = 0.5. The receiver must be darker than the same lit quad without a caster.
	mut caster := renderer.upload_lit_mesh(lit_quad_at([f32(0.0), 0.0, 1.0]!, 0.3))!
	defer {
		renderer.destroy_lit_mesh(mut caster) or {}
	}
	mut shadow := renderer.create_shadow_map(64)!
	defer {
		renderer.destroy_shadow_map(mut shadow) or {}
	}
	shadow_instances := [neomys.Instance{
		transform: neomys.mat4_identity()
		tint:      [f32(1.0), 1.0, 1.0, 1.0]!
	}]
	renderer.render_shadow_map(mut view, mut shadow, neomys.mat4_identity(), caster,
		shadow_instances)!
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle(front_lit, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut view)!
	shadowed := view.pixels()
	shadow_pixel := pixel(shadowed, 80, 60)
	assert shadow_pixel[0] < front_pixel[0] && shadow_pixel[1] < front_pixel[1]
		&& shadow_pixel[2] < front_pixel[2], 'shadow map should darken the receiver: ${shadow_pixel} vs ${front_pixel}'
	// The shadow binding is per-view: a fresh view draws the same receiver unshadowed even though
	// `view` samples the map.
	mut unshadowed_view := renderer.create_target_view(target, neomys.ViewDesc{})!
	unshadowed_view.set_camera_position([f32(0.0), 0.0, 2.0]!)
	renderer.begin_view(mut unshadowed_view)!
	renderer.draw_lit_handle(front_lit, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut unshadowed_view)!
	unshadowed_pixel := pixel(unshadowed_view.pixels(), 80, 60)
	if unshadowed_pixel[0] <= shadow_pixel[0] || unshadowed_pixel[1] <= shadow_pixel[1]
		|| unshadowed_pixel[2] <= shadow_pixel[2] {
		return error('shadow binding leaked into another view: ${unshadowed_pixel} vs ${shadow_pixel}')
	}
	// Destroying the map leaves the view naming it; the next frame falls back to the default shadow
	// source instead of binding a freed descriptor set.
	renderer.destroy_shadow_map(mut shadow)!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle(front_lit, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut view)!
	fallback_pixel := pixel(view.pixels(), 80, 60)
	if int(fallback_pixel[0]) + 8 < int(unshadowed_pixel[0]) {
		return error('destroyed shadow map did not fall back: ${fallback_pixel} vs ${unshadowed_pixel}')
	}
	// Scene state belongs to the view: the same lit quad is black under a view with no ambient and no
	// lights, while a fresh view keeps the default fill. use_scene copies a configured scene so a
	// second view renders it without repeating the setters.
	mut lit_view := renderer.create_target_view(target, neomys.ViewDesc{})!
	lit_view.set_camera_position([f32(0.0), 0.0, 2.0]!)
	renderer.begin_view(mut lit_view)!
	renderer.draw_lit_handle(front_lit, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut lit_view)!
	lit_pixel := pixel(lit_view.pixels(), 80, 60)
	mut dark_view := renderer.create_target_view(target, neomys.ViewDesc{})!
	dark_view.clear_lights()
	dark_view.set_ambient([f32(0.0), 0.0, 0.0]!)
	renderer.begin_view(mut dark_view)!
	renderer.draw_lit_handle(front_lit, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut dark_view)!
	dark_pixel := pixel(dark_view.pixels(), 80, 60)
	if dark_pixel[0] > 8 || dark_pixel[1] > 8 || dark_pixel[2] > 8 {
		return error('a view with no ambient and no lights still lit the quad: ${dark_pixel}')
	}
	if int(lit_pixel[0]) < int(dark_pixel[0]) + 8 || int(lit_pixel[1]) < int(dark_pixel[1]) + 8 {
		return error('scene state leaked into another view: ${lit_pixel} vs ${dark_pixel}')
	}
	mut adopted := renderer.create_target_view(target, neomys.ViewDesc{})!
	adopted.use_scene(dark_view)
	renderer.begin_view(mut adopted)!
	renderer.draw_lit_handle(front_lit, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut adopted)!
	adopted_pixel := pixel(adopted.pixels(), 80, 60)
	if adopted_pixel != dark_pixel {
		return error('use_scene did not copy the scene: ${adopted_pixel} vs ${dark_pixel}')
	}
	// Instanced sprites: two tinted 20x20 quads in one draw. Checking both catches a wrong instance
	// stride, not just the first instance.
	mut sprite_texture := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut sprite_texture) or {}
	}
	mut sprite_quad := renderer.upload_mesh(centered_quad())!
	defer {
		renderer.destroy_mesh(mut sprite_quad) or {}
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_sprites(sprite_texture, sprite_quad, [
		neomys.SpriteInstance{
			transform: neomys.mat4_mul(neomys.mat4_translate(60.0, 60.0, 0.0),
				neomys.mat4_scale(20.0, 20.0, 1.0))
			tint:      [f32(1.0), 0.0, 0.0, 1.0]!
			uv:        [f32(0.0), 0.0, 1.0, 1.0]!
		},
		neomys.SpriteInstance{
			transform: neomys.mat4_mul(neomys.mat4_translate(100.0, 60.0, 0.0),
				neomys.mat4_scale(20.0, 20.0, 1.0))
			tint:      [f32(0.0), 1.0, 0.0, 1.0]!
			uv:        [f32(0.0), 0.0, 1.0, 1.0]!
		},
	])!
	renderer.end_view(mut view)!
	sprite_pixels := view.pixels()
	red_pixel := pixel(sprite_pixels, 60, 60)
	green_pixel := pixel(sprite_pixels, 100, 60)
	assert red_pixel[0] > 200 && red_pixel[1] < 40, 'first sprite should be red: ${red_pixel}'
	assert green_pixel[1] > 200 && green_pixel[0] < 40, 'second sprite should be green: ${green_pixel}'

	// Two textures in one 2D frame must become separate descriptor-bound draw ranges.
	mut red_texture := renderer.create_texture(1, 1, [u8(255), 0, 0, 255])!
	defer {
		renderer.destroy_texture(mut red_texture) or {}
	}
	mut green_texture := renderer.create_texture(1, 1, [u8(0), 255, 0, 255])!
	defer {
		renderer.destroy_texture(mut green_texture) or {}
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.set_texture(red_texture)!
	renderer.draw_rect(0, 0, 80, 120, white)!
	renderer.set_texture(green_texture)!
	renderer.draw_rect(80, 0, 80, 120, white)!
	renderer.end_view(mut view)!
	two_textures := view.pixels()
	check(two_textures, 20, 60, 255, 0, 0, 'first 2D texture')!
	check(two_textures, 140, 60, 0, 255, 0, 'second 2D texture')!

	// Texture options: nearest sampling keeps the 2x2 texel boundaries hard, while the default linear
	// sampler blends across the same halfway point.
	mut nearest_texture := renderer.create_texture_with_options(2, 2, [
		u8(255),
		0,
		0,
		255,
		u8(0),
		255,
		0,
		255,
		u8(0),
		0,
		255,
		255,
		u8(255),
		255,
		255,
		255,
	], neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut nearest_texture) or {}
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.set_texture(nearest_texture)!
	renderer.draw_rect(4, 40, 64, 64, white)!
	renderer.end_view(mut view)!
	nearest_pixels := view.pixels()
	nearest_mid := pixel(nearest_pixels, 28, 56)
	assert nearest_mid[0] > 220 && nearest_mid[1] < 20, 'nearest must not blend texels: ${nearest_mid}'
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.set_texture(texture)!
	renderer.draw_rect(4, 40, 64, 64, white)!
	renderer.end_view(mut view)!
	linear_pixels := view.pixels()
	linear_mid := pixel(linear_pixels, 28, 56)
	assert linear_mid[0] > 150 && linear_mid[1] > 30, 'linear sampling should blend texels: ${linear_mid}'

	// Updating an owned texture must reuse its descriptor and be visible to the next frame.
	mut updated := renderer.create_texture_with_options(1, 1, [
		u8(255),
		0,
		0,
		255,
	], neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut updated) or {}
	}
	renderer.update_texture(mut updated, [u8(0), 0, 255, 255])!
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.set_texture(updated)!
	renderer.draw_rect(20, 20, 20, 20, white)!
	renderer.end_view(mut view)!
	updated_pixels := view.pixels()
	check(updated_pixels, 30, 30, 0, 0, 255, 'updated texture contents')!

	// sRGB storage, repeating wrap and a full mip chain are one code path through the sampler and the
	// upload blits; drawing at two scales catches a bad mip count or a missing barrier.
	mut fancy := renderer.create_texture_with_options(4, 4, [
		u8(200),
		40,
		40,
		255,
		u8(40),
		200,
		40,
		255,
		u8(40),
		40,
		200,
		255,
		u8(200),
		200,
		40,
		255,
		u8(40),
		40,
		200,
		255,
		u8(200),
		40,
		40,
		255,
		u8(200),
		200,
		40,
		255,
		u8(40),
		200,
		40,
		255,
		u8(40),
		200,
		40,
		255,
		u8(200),
		200,
		40,
		255,
		u8(200),
		40,
		40,
		255,
		u8(40),
		40,
		200,
		255,
		u8(200),
		200,
		40,
		255,
		u8(40),
		40,
		200,
		255,
		u8(40),
		200,
		40,
		255,
		u8(200),
		40,
		40,
		255,
	], neomys.TextureOptions{
		filter:  .linear
		wrap:    .repeat
		mipmaps: true
		srgb:    true
	})!
	defer {
		renderer.destroy_texture(mut fancy) or {}
	}
	assert fancy.mip_levels == 3, '4x4 mip chain should have 3 levels, got ${fancy.mip_levels}'
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.set_texture(fancy)!
	renderer.draw_rect(0, 0, 4, 4, white)!
	renderer.draw_rect(100, 0, 40, 40, white)!
	renderer.end_view(mut view)!
	fancy_pixels := view.pixels()
	assert pixel(fancy_pixels, 2, 2)[0] > 20, 'small sRGB mip sample was black'
	assert pixel(fancy_pixels, 120, 20)[0] > 10, 'magnified sRGB sample was black'
	renderer.update_texture(mut fancy, [
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
		u8(255),
		255,
		255,
		255,
	])!

	// The font atlas must contain ink, not just transparent cells.
	mut font := nfont.create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut font.texture) or {}
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	font.draw_text(mut renderer, 10, 10, 8, 'A', white)!
	renderer.end_view(mut view)!
	font_pixels := view.pixels()
	font_index := (14 * width + 22) * 4
	if font_pixels[font_index] < 150 || font_pixels[font_index + 1] < 150
		|| font_pixels[font_index + 2] < 150 {
		return error('font glyph A has no ink: (${font_pixels[font_index]}, ${font_pixels[font_index + 1]}, ${font_pixels[font_index + 2]})')
	}
	// HUD strings rely on punctuation for units, ratios and decimals, and a missing glyph is silent,
	// so the symbol row must have ink too.
	renderer.begin_view(mut view)!
	font.draw_text(mut renderer, 10, 10, 8, '.:-/%=', white)!
	renderer.end_view(mut view)!
	punct_pixels := view.pixels()
	mut punct_ink := 0
	for i in 0 .. width * height {
		if punct_pixels[i * 4] > 150 {
			punct_ink++
		}
	}
	if punct_ink < 100 {
		return error('font punctuation row has too little ink: ${punct_ink} pixels')
	}

	println('ok: offscreen texture, depth, culling, overlay, instancing, lighting, shadow, sprite, multi-texture and font pixels')
}

// Corners are counter-clockwise in NDC, which is what the 3D pipeline treats as front-facing.
fn quad(x0 f32, y0 f32, x1 f32, y1 f32, z f32, color [4]f32) neomys.Mesh {
	return quad_mesh([
		neomys.Vertex{
			pos:   [x0, y0, z]!
			color: color
			uv:    [f32(0), 0]!
		},
		neomys.Vertex{
			pos:   [x0, y1, z]!
			color: color
			uv:    [f32(0), 1]!
		},
		neomys.Vertex{
			pos:   [x1, y1, z]!
			color: color
			uv:    [f32(1), 1]!
		},
		neomys.Vertex{
			pos:   [x1, y0, z]!
			color: color
			uv:    [f32(1), 0]!
		},
	])
}

fn quad_reversed(x0 f32, y0 f32, x1 f32, y1 f32, z f32, color [4]f32) neomys.Mesh {
	mesh := quad(x0, y0, x1, y1, z, color)
	return quad_mesh([
		mesh.vertices[0],
		mesh.vertices[3],
		mesh.vertices[2],
		mesh.vertices[1],
	])
}

fn quad_mesh(vertices []neomys.Vertex) neomys.Mesh {
	return neomys.Mesh{
		vertices: vertices
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

// Vulkan area, a = -1/2 sum(x_i*y_j - x_j*y_i), in framebuffer coordinates. Positive is front-facing
// because the pipeline uses VK_FRONT_FACE_COUNTER_CLOCKWISE.
fn quad_area(mesh neomys.Mesh) f32 {
	mut twice := f32(0)
	for i in 0 .. 4 {
		j := (i + 1) % 4
		x_i := (mesh.vertices[i].pos[0] + 1) * 0.5 * width
		y_i := (mesh.vertices[i].pos[1] + 1) * 0.5 * height
		x_j := (mesh.vertices[j].pos[0] + 1) * 0.5 * width
		y_j := (mesh.vertices[j].pos[1] + 1) * 0.5 * height
		twice += x_i * y_j - x_j * y_i
	}
	return -0.5 * twice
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

fn pixel(pixels []u8, x int, y int) [3]u8 {
	index := (y * width + x) * 4
	return [pixels[index], pixels[index + 1], pixels[index + 2]]!
}

fn centered_quad() neomys.Mesh {
	return neomys.Mesh{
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
}

fn lit_quad(normal [3]f32) neomys.LitMesh {
	return lit_quad_at(normal, 0.5)
}

fn lit_quad_at(normal [3]f32, z f32) neomys.LitMesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-1.0), -1.0, z]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: normal
			},
			neomys.LitVertex{
				pos:    [f32(-1.0), 1.0, z]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: normal
			},
			neomys.LitVertex{
				pos:    [f32(1.0), 1.0, z]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: normal
			},
			neomys.LitVertex{
				pos:    [f32(1.0), -1.0, z]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: normal
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn difference(a u8, b u8) int {
	d := int(a) - int(b)
	return if d < 0 { -d } else { d }
}
