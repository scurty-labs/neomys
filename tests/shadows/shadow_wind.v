module main

import math
import neomys

// Swaying-foliage shadow casting: the shadow vertex stage has to replay the lit wind path's bend, or
// the grass shadow stands still while the grass moves. The caster here is a tuft of nine tall blades
// drawn from a plain Vertex mesh through ShadowCaster.sway; its instances carry the same last-row
// globals the lit wind path writes ([seconds, day, 0, 1]). Rendering at one wind time twice must give
// the identical image, and rendering at another wind time must move the shadow.
//
// The lit-format `mesh` field of a sway caster is unused, which is checked with a destroyed handle: the
// frame has to match the valid-handle frame exactly.
const width = 160
const height = 120

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn expect(ok bool, what string) ! {
	if !ok {
		return error(what)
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
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	mut floor := renderer.upload_lit_mesh(ground_quad())!
	defer {
		renderer.destroy_lit_mesh(mut floor) or {}
	}
	mut blades := renderer.upload_mesh(blade_tuft())!
	defer {
		renderer.destroy_mesh(mut blades) or {}
	}
	mut white := renderer.create_texture(2, 2, [
		u8(255),
		255,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
	])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	mut shadow := renderer.create_shadow_map(256)!
	defer {
		renderer.destroy_shadow_map(mut shadow) or {}
	}

	camera := neomys.Camera{
		eye:    [f32(0.0), 4.2, 0.001]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 0.0, 1.0]!
		fov_y:  0.85
		near:   0.1
		far:    30.0
	}
	view_projection := neomys.mat4_mul(camera.projection(f32(width) / f32(height)),
		camera.view())
	view.set_camera_position(camera.eye)
	view.set_ambient([f32(0.0), 0.0, 0.0]!)
	view.set_shadow_options(0.0001, 0.02, 0.9)!
	// The sun leans in x and z so the vertical blades are not exactly edge-on to the light, and a
	// no-wind reference cast is visible to compare the sway shadow against.
	mut sun := neomys.directional_light([f32(0.45), -1.0, 0.35]!, [f32(1.0), 1.0, 1.0]!, 1.0)
	sun.casts_shadow = true
	view.set_lights([sun])!

	light_eye := [f32(-4.5), 10.0, -3.5]!
	light_view := neomys.mat4_look_at(light_eye, [f32(0.0), 0.6, 0.0]!, [f32(0.0), 0.0, 1.0]!)
	light_projection := neomys.mat4_ortho(-5.0, 5.0, -5.0, 5.0, 1.0, 30.0)
	light_view_projection := neomys.mat4_mul(light_projection, light_view)

	still := wind_instance(0.0)
	moved := wind_instance(0.8)
	first := shoot(mut renderer, mut view, mut shadow, floor, &white, view_projection,
		light_view_projection, floor, blades, still)!
	again := shoot(mut renderer, mut view, mut shadow, floor, &white, view_projection,
		light_view_projection, floor, blades, still)!
	swayed := shoot(mut renderer, mut view, mut shadow, floor, &white, view_projection,
		light_view_projection, floor, blades, moved)!

	// Canvas sanity: the comparison must not be made on a black frame.
	mut lit := 0
	for i := 0; i + 3 < first.len; i += 4 {
		if int(first[i]) + int(first[i + 1]) + int(first[i + 2]) > 120 {
			lit++
		}
	}
	expect(lit > width * height / 4, 'frame shows a lit floor: ${lit} lit pixels')!
	expect(same_frame(first, again), 'the same wind time renders the same shadow')!
	moved_pixels := differing_pixels(first, swayed)
	expect(moved_pixels > width * height / 100,
		'a different wind time moves the shadow: ${moved_pixels} pixels changed')!

	// Anchoring: the blades' bases do not bend (height is 0 there), so the sway shadow must cover the
	// same world span as the same geometry cast through the masked path, which has no wind at all; only
	// the bent tips may reach further. A shader that read the instance's last row as the model's
	// translation would shift the whole shadow by the wind time and leave this band.
	mut rest_lit := renderer.upload_lit_mesh(blade_tuft_lit())!
	defer {
		renderer.destroy_lit_mesh(mut rest_lit) or {}
	}
	rest := shoot_rest(mut renderer, mut view, mut shadow, floor, &white, view_projection,
		light_view_projection, rest_lit)!
	rest_left, rest_right := shadow_span_world_x(rest)
	first_left, first_right := shadow_span_world_x(first)
	swayed_left, swayed_right := shadow_span_world_x(swayed)
	slack := f32(0.4)
	expect(absf(first_left - rest_left) < slack && absf(first_right - rest_right) < slack,
		'the sway shadow covers the rest pose: rest=${rest_left:.2f}..${rest_right:.2f}, first=${first_left:.2f}..${first_right:.2f}')!
	expect(absf(swayed_left - rest_left) < slack && absf(swayed_right - rest_right) < slack,
		'the sway shadow stays on the tuft while the wind moves: rest=${rest_left:.2f}..${rest_right:.2f}, swayed=${swayed_left:.2f}..${swayed_right:.2f}')!

	// One batch with a solid, a masked and a sway caster: the dispatcher has to switch its three
	// pipelines within the call, so the mixed frame must show the union of what each caster draws alone.
	mut solid_card := renderer.upload_lit_mesh(card_mesh(-1.9, -1.0, 1.3, 0.5))!
	defer {
		renderer.destroy_lit_mesh(mut solid_card) or {}
	}
	mut masked_card := renderer.upload_lit_mesh(card_mesh(1.9, -1.0, 1.3, 0.5))!
	defer {
		renderer.destroy_lit_mesh(mut masked_card) or {}
	}
	// Only half of the card's width is opaque, so drawing it through the solid pipeline (which would
	// ignore the alpha) leaves a visibly wider shadow and the union check below catches the mistake.
	mut half_texture := renderer.create_texture(2, 2, [
		u8(255),
		255,
		255,
		255,
		255,
		255,
		255,
		0,
		255,
		255,
		255,
		255,
		255,
		255,
		255,
		0,
	])!
	defer {
		renderer.destroy_texture(mut half_texture) or {}
	}
	solid_caster := neomys.ShadowCaster{
		mesh:      solid_card
		instances: [identity_instance()]
	}
	masked_caster := neomys.ShadowCaster{
		mesh:      masked_card
		instances: [identity_instance()]
		masked:    true
		texture:   &half_texture
		cutoff:    0.4
	}
	sway_caster := neomys.ShadowCaster{
		instances: [still]
		masked:    true
		texture:   &white
		cutoff:    0.4
		sway:      blades
	}
	solid_only := shoot_batch(mut renderer, mut view, mut shadow, floor, &white, view_projection,
		light_view_projection, [solid_caster])!
	masked_only := shoot_batch(mut renderer, mut view, mut shadow, floor, &white, view_projection,
		light_view_projection, [masked_caster])!
	sway_only := shoot_batch(mut renderer, mut view, mut shadow, floor, &white, view_projection,
		light_view_projection, [sway_caster])!
	mixed := shoot_batch(mut renderer, mut view, mut shadow, floor, &white, view_projection,
		light_view_projection, [solid_caster, masked_caster, sway_caster])!
	ms := dark_mask(solid_only)
	mm := dark_mask(masked_only)
	mw := dark_mask(sway_only)
	mx := dark_mask(mixed)
	expect(count_true(ms) > 150 && count_true(mm) > 150 && count_true(mw) > 150,
		'each single-kind caster draws a shadow: solid=${count_true(ms)}, masked=${count_true(mm)}, sway=${count_true(mw)}')!
	mut missing := 0
	mut extra := 0
	for i in 0 .. mx.len {
		expected := ms[i] || mm[i] || mw[i]
		if expected && !mx[i] {
			missing++
		}
		if mx[i] && !expected {
			extra++
		}
	}
	expect(missing <= 40 && extra <= 40,
		'one mixed batch draws all three kinds: missing=${missing} extra=${extra}')!

	// The lit-format mesh of a sway caster is never drawn, so even a destroyed handle must not matter.
	mut dead_lit := renderer.upload_lit_mesh(ground_quad())!
	renderer.destroy_lit_mesh(mut dead_lit)!
	ignored := shoot(mut renderer, mut view, mut shadow, floor, &white, view_projection,
		light_view_projection, dead_lit, blades, still)!
	expect(same_frame(first, ignored), 'sway casters do not use their lit-format mesh')!

	// Every invalid sway configuration is rejected before anything is recorded, and each names its own
	// reason instead of silently casting the rest pose.
	mut not_masked := ''
	renderer.render_shadow_map_batch(mut view, mut shadow, light_view_projection, [
		neomys.ShadowCaster{
			instances: [still]
			texture:   &white
			cutoff:    0.4
			sway:      blades
		},
	]) or { not_masked = err.str() }
	expect(not_masked.contains('sway shadow caster must be masked'),
		'sway caster without masking is rejected: "${not_masked}"')!

	mut no_texture := ''
	renderer.render_shadow_map_batch(mut view, mut shadow, light_view_projection, [
		neomys.ShadowCaster{
			instances: [still]
			masked:    true
			cutoff:    0.4
			sway:      blades
		},
	]) or { no_texture = err.str() }
	expect(no_texture.contains('sway shadow caster has no texture'),
		'sway caster without a texture is rejected: "${no_texture}"')!

	mut dead_blades := renderer.upload_mesh(blade_tuft())!
	renderer.destroy_mesh(mut dead_blades)!
	mut dead_rejected := ''
	renderer.render_shadow_map_batch(mut view, mut shadow, light_view_projection, [
		neomys.ShadowCaster{
			instances: [still]
			masked:    true
			texture:   &white
			cutoff:    0.4
			sway:      dead_blades
		},
	]) or { dead_rejected = err.str() }
	expect(dead_rejected.contains('sway shadow caster mesh was destroyed'),
		'destroyed sway mesh is rejected: "${dead_rejected}"')!

	println('ok: sway shadow casters replay the wind bend (${moved_pixels}px moved with time), stay ' +
		'anchored at the blades (${first_left:.2f}..${first_right:.2f}) and ignore their unused lit mesh')
}

// The lit wind path stores [seconds, day, 0, 1] in the instance's last row; the shadow shader reads the
// same slot, so a caster can share the lit instance data unchanged.
fn wind_instance(seconds f32) neomys.Instance {
	mut transform := neomys.mat4_identity()
	transform[3] = [seconds, 0.35, 0.0, 1.0]!
	return neomys.Instance{
		transform: transform
	}
}

// Casts the same geometry through the masked (no-wind) path, as the reference for anchoring.
fn shoot_rest(mut renderer neomys.Renderer, mut view neomys.View, mut shadow neomys.ShadowMap,
	floor neomys.LitMeshHandle, floor_texture &neomys.Texture, view_projection neomys.Mat4,
	light_view_projection neomys.Mat4, blades neomys.LitMeshHandle) ![]u8 {
	return shoot_batch(mut renderer, mut view, mut shadow, floor, floor_texture, view_projection,
		light_view_projection, [
			neomys.ShadowCaster{
				mesh:      blades
				instances: [neomys.Instance{
					transform: neomys.mat4_identity()
				}]
				masked:    true
				texture:   floor_texture
				cutoff:    0.4
			},
		])
}

fn shoot(mut renderer neomys.Renderer, mut view neomys.View, mut shadow neomys.ShadowMap,
	floor neomys.LitMeshHandle, floor_texture &neomys.Texture, view_projection neomys.Mat4,
	light_view_projection neomys.Mat4, lit_mesh neomys.LitMeshHandle, blades neomys.MeshHandle,
	place neomys.Instance) ![]u8 {
	return shoot_batch(mut renderer, mut view, mut shadow, floor, floor_texture, view_projection,
		light_view_projection, [
			neomys.ShadowCaster{
				mesh:      lit_mesh
				instances: [place]
				masked:    true
				texture:   floor_texture
				cutoff:    0.4
				sway:      blades
			},
		])
}

fn shoot_batch(mut renderer neomys.Renderer, mut view neomys.View, mut shadow neomys.ShadowMap,
	floor neomys.LitMeshHandle, floor_texture &neomys.Texture, view_projection neomys.Mat4,
	light_view_projection neomys.Mat4, casters []neomys.ShadowCaster) ![]u8 {
	renderer.render_shadow_map_batch(mut view, mut shadow, light_view_projection, casters)!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle_textured(floor, neomys.mat4_identity(), view_projection,
		floor_texture)!
	renderer.end_view(mut view)!
	return view.pixels()
}

// World x span of the shadowed pixels, using the test camera's known projection (eye 4.2 m above the
// floor, fov_y 0.85, look-at straight down).
fn shadow_span_world_x(pixels []u8) (f32, f32) {
	mut brightest := f32(0)
	for i := 0; i + 3 < pixels.len; i += 4 {
		luma := f32(pixels[i]) + f32(pixels[i + 1]) + f32(pixels[i + 2])
		if luma > brightest {
			brightest = luma
		}
	}
	mut left := width
	mut right := -1
	for y in 0 .. height {
		for x in 0 .. width {
			i := (y * width + x) * 4
			luma := f32(pixels[i]) + f32(pixels[i + 1]) + f32(pixels[i + 2])
			if luma >= brightest * 0.5 {
				continue
			}
			if x < left {
				left = x
			}
			if x > right {
				right = x
			}
		}
	}
	tan_half := f32(math.tan(0.85 / 2))
	half_width := tan_half * f32(width) / f32(height) * 4.2
	if right < left {
		return f32(999.0), f32(999.0)
	}
	left_world := (f32(left) + 0.5) / f32(width) * 2.0 * half_width - half_width
	right_world := (f32(right) + 0.5) / f32(width) * 2.0 * half_width - half_width
	return left_world, right_world
}

// Pixels the combined frame draws much darker than the brightest lit floor pixel.
fn dark_mask(pixels []u8) []bool {
	mut brightest := f32(0)
	for i := 0; i + 3 < pixels.len; i += 4 {
		luma := f32(pixels[i]) + f32(pixels[i + 1]) + f32(pixels[i + 2])
		if luma > brightest {
			brightest = luma
		}
	}
	mut mask := []bool{len: pixels.len / 4}
	for i in 0 .. mask.len {
		luma := f32(pixels[i * 4]) + f32(pixels[i * 4 + 1]) + f32(pixels[i * 4 + 2])
		mask[i] = luma < brightest * 0.5
	}
	return mask
}

fn count_true(values []bool) int {
	mut count := 0
	for value in values {
		if value {
			count++
		}
	}
	return count
}

fn identity_instance() neomys.Instance {
	return neomys.Instance{
		transform: neomys.mat4_identity()
	}
}

// A horizontal square occluder at (cx, y, cz), used to mix a solid and a masked caster into one batch.
fn card_mesh(cx f32, cz f32, y f32, half f32) neomys.LitMesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	up := [f32(0.0), 1.0, 0.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [cx - half, y, cz - half]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [cx + half, y, cz - half]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [cx + half, y, cz + half]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [cx - half, y, cz + half]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: up
			},
		]
		// Wound the other way from the floor: the solid shadow pipeline culls back faces, and the light
		// looks down at this card from above.
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn absf(value f32) f32 {
	return if value < 0 { -value } else { value }
}

fn same_frame(a []u8, b []u8) bool {
	if a.len != b.len {
		return false
	}
	for i, byte in a {
		if b[i] != byte {
			return false
		}
	}
	return true
}

fn differing_pixels(a []u8, b []u8) int {
	mut count := 0
	for i := 0; i + 3 < a.len; i += 4 {
		da := int(a[i]) + int(a[i + 1]) + int(a[i + 2])
		db := int(b[i]) + int(b[i + 1]) + int(b[i + 2])
		if da - db > 8 || db - da > 8 {
			count++
		}
	}
	return count
}

// A large up-facing quad used as the shadow receiver.
fn ground_quad() neomys.LitMesh {
	half := f32(8.0)
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	up := [f32(0.0), 1.0, 0.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-half), 0.0, -half]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(half), 0.0, -half]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(half), 0.0, half]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(-half), 0.0, half]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: up
			},
		]
		indices:  [u32(0), 2, 1, 0, 3, 2]
	}
}

// The same blades in the lit vertex format, for the masked (no-wind) reference cast.
fn blade_tuft_lit() neomys.LitMesh {
	plain := blade_tuft()
	mut vertices := []neomys.LitVertex{cap: plain.vertices.len}
	normal := [f32(0.0), 0.0, 1.0]!
	for vertex in plain.vertices {
		vertices << neomys.LitVertex{
			pos:    vertex.pos
			color:  vertex.color
			uv:     vertex.uv
			normal: normal
		}
	}
	return neomys.LitMesh{
		vertices: vertices
		indices:  plain.indices
	}
}

// Nine vertical blades in a fan: each is a thin quad from the floor up to a varied height, so the wind
// bend moves their tops (and the shadows they cast) by a visible amount.
fn blade_tuft() neomys.Mesh {
	mut vertices := []neomys.Vertex{}
	mut indices := []u32{}
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	for blade in 0 .. 9 {
		x := -1.0 + f32(blade) * 0.25
		half_width := f32(0.08)
		top := f32(1.8) + f32(blade % 3) * 0.4
		base := u32(vertices.len)
		vertices << neomys.Vertex{
			pos:   [x - half_width, 0.0, 0.0]!
			color: white
			uv:    [f32(0.0), 1.0]!
		}
		vertices << neomys.Vertex{
			pos:   [x + half_width, 0.0, 0.0]!
			color: white
			uv:    [f32(1.0), 1.0]!
		}
		vertices << neomys.Vertex{
			pos:   [x + half_width, top, 0.0]!
			color: white
			uv:    [f32(1.0), 0.0]!
		}
		vertices << neomys.Vertex{
			pos:   [x - half_width, top, 0.0]!
			color: white
			uv:    [f32(0.0), 0.0]!
		}
		for index in [base, base + 1, base + 2, base, base + 2, base + 3]! {
			indices << index
		}
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  indices
	}
}
