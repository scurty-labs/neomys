module main

import neomys

// Masked shadow casting: a leaf-card caster that is back-facing to the light must still write depth
// (the masked pipeline disables culling for two-sided cards), and the depth it writes must follow the
// texture's alpha channel rather than the full quad. A top-down camera photographs the floor while a
// single card hangs above it, so the only thing that changes the picture is the caster's pipeline.
const width = 128
const height = 96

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
	// The card's winding faces down: from the light above it is a back face, which the solid shadow
	// pipeline culls away.
	mut card := renderer.upload_lit_mesh(card_quad(false, 0.0))!
	defer {
		renderer.destroy_lit_mesh(mut card) or {}
	}
	// The same card wound the other way, used as the solid half of the mixed batch.
	mut front_card := renderer.upload_lit_mesh(card_quad(true, 0.0))!
	defer {
		renderer.destroy_lit_mesh(mut front_card) or {}
	}
	mut floor_texture := renderer.create_texture(2, 2, [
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
		renderer.destroy_texture(mut floor_texture) or {}
	}
	// Left half (u < 0.5) fully transparent, right half opaque.
	mut cutout_texture := renderer.create_texture(8, 8, card_pixels(true, 255))!
	defer {
		renderer.destroy_texture(mut cutout_texture) or {}
	}
	mut opaque_texture := renderer.create_texture(8, 8, card_pixels(false, 255))!
	defer {
		renderer.destroy_texture(mut opaque_texture) or {}
	}
	// Half-alpha texels sit between two cutoffs, which only a shader reading the real float cutoff at
	// the right push-constant offset can tell apart.
	mut mid_texture := renderer.create_texture(8, 8, card_pixels(false, 128))!
	defer {
		renderer.destroy_texture(mut mid_texture) or {}
	}
	mut shadow := renderer.create_shadow_map(256)!
	defer {
		renderer.destroy_shadow_map(mut shadow) or {}
	}

	camera := neomys.Camera{
		eye:    [f32(0.0), 8.0, 0.001]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 0.0, 1.0]!
		fov_y:  1.0
		near:   0.1
		far:    30.0
	}
	view_projection := neomys.mat4_mul(camera.projection(f32(width) / f32(height)), camera.view())
	view.set_camera_position(camera.eye)
	view.set_ambient([f32(0.0), 0.0, 0.0]!)
	view.set_shadow_options(0.0001, 0.02, 0.9)!
	mut sun := neomys.directional_light([f32(0.45), -1.0, 0.0]!, [f32(1.0), 1.0, 1.0]!, 1.0)
	sun.casts_shadow = true
	view.set_lights([sun])!

	// Light camera sits on the sun side, looking down at the origin with an orthographic projection so
	// the floor and the card's shadow stay in frame.
	light_eye := [f32(-4.5), 10.0, 0.0]!
	light_view := neomys.mat4_look_at(light_eye, [f32(0.0), 0.0, 0.0]!, [f32(0.0), 0.0, 1.0]!)
	light_projection := neomys.mat4_ortho(-5.0, 5.0, -5.0, 5.0, 1.0, 30.0)
	light_view_projection := neomys.mat4_mul(light_projection, light_view)

	origin := neomys.Instance{
		transform: neomys.mat4_identity()
	}

	// Solid culling drops the back-facing card entirely: no depth is written, the floor stays lit.
	solid := shoot(mut renderer, mut view, mut shadow, floor, &floor_texture, view_projection,
		light_view_projection, [neomys.ShadowCaster{
			mesh:      card
			instances: [origin]
		}])!
	solid_stats := frame_stats(solid)

	// The masked two-sided pipeline keeps the card. Alpha testing then removes its transparent half,
	// so only half of the quad's projection darkens the floor.
	cutout := shoot_masked(mut renderer, mut view, mut shadow, floor, &floor_texture,
		view_projection, light_view_projection, card, &cutout_texture, 0.42, origin)!
	cutout_stats := frame_stats(cutout)

	// The same caster with a fully opaque texture writes the whole quad, giving the reference area the
	// alpha-tested shadow must beat.
	opaque := shoot_masked(mut renderer, mut view, mut shadow, floor, &floor_texture,
		view_projection, light_view_projection, card, &opaque_texture, 0.42, origin)!
	opaque_stats := frame_stats(opaque)

	// Canvas sanity: every comparison above is against the frame's own brightest floor pixel, so a black
	// frame would otherwise report "no shadow" and pass.
	expect(cutout_stats.lit > width * height / 4,
		'frame shows a lit floor: ${cutout_stats.lit} lit pixels')!
	expect(solid_stats.dark == 0,
		'solid pipeline culls the back-facing card: ${solid_stats.dark} shadowed pixels')!
	expect(cutout_stats.dark > 0,
		'masked pipeline casts from a back-facing card: ${cutout_stats.dark} shadowed pixels')!
	expect(cutout_stats.dark * 5 < opaque_stats.dark * 3,
		'alpha test halves the shadow: cutout=${cutout_stats.dark} opaque=${opaque_stats.dark}')!
	expect(cutout_stats.dark * 5 > opaque_stats.dark * 2,
		'alpha test keeps the opaque half: cutout=${cutout_stats.dark} opaque=${opaque_stats.dark}')!
	expect(cutout_stats.span * 5 < opaque_stats.span * 3,
		'alpha-tested shadow is narrower: cutout=${cutout_stats.span} opaque=${opaque_stats.span}')!
	expect(cutout_stats.span * 5 > opaque_stats.span * 2,
		'alpha-tested shadow is not a sliver: cutout=${cutout_stats.span} opaque=${opaque_stats.span}')!

	// A masked caster must never silently fall back to a solid quad: every invalid configuration is
	// rejected before anything is recorded, and each failure names its own reason.
	mut missing_texture := ''
	renderer.render_shadow_map_batch(mut view, mut shadow, light_view_projection, [
		neomys.ShadowCaster{
			mesh:      card
			instances: [origin]
			masked:    true
		},
	]) or { missing_texture = err.str() }
	expect(missing_texture.contains('has no texture'),
		'masked caster without a texture is rejected: "${missing_texture}"')!

	mut dead_texture := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	renderer.destroy_texture(mut dead_texture)!
	mut dead_rejected := ''
	renderer.render_shadow_map_batch(mut view, mut shadow, light_view_projection, [
		neomys.ShadowCaster{
			mesh:      card
			instances: [origin]
			masked:    true
			texture:   &dead_texture
			cutoff:    0.42
		},
	]) or { dead_rejected = err.str() }
	expect(dead_rejected.contains('texture was destroyed'),
		'destroyed masked caster texture is rejected: "${dead_rejected}"')!

	mut range_rejected := ''
	renderer.render_shadow_map_batch(mut view, mut shadow, light_view_projection, [
		neomys.ShadowCaster{
			mesh:      card
			instances: [origin]
			masked:    true
			texture:   &opaque_texture
			cutoff:    1.5
		},
	]) or { range_rejected = err.str() }
	expect(range_rejected.contains('cutoff must be between 0 and 1'),
		'cutoff outside 0..1 is rejected: "${range_rejected}"')!

	// NaN fails every comparison, so the range check must reject it too instead of letting the shader
	// discard every texel.
	zero := f32(0)
	nan := zero / zero
	mut nan_rejected := ''
	renderer.render_shadow_map_batch(mut view, mut shadow, light_view_projection, [
		neomys.ShadowCaster{
			mesh:      card
			instances: [origin]
			masked:    true
			texture:   &opaque_texture
			cutoff:    nan
		},
	]) or { nan_rejected = err.str() }
	expect(nan_rejected.contains('cutoff must be between 0 and 1'),
		'NaN cutoff is rejected: "${nan_rejected}"')!

	// A half-alpha texture passes a 0.3 cutoff and fails a 0.7 one. Binary alpha would give the same
	// shadow for both, so this pins the cutoff value to the shader's float at offset 64.
	below := shoot_masked(mut renderer, mut view, mut shadow, floor, &floor_texture,
		view_projection, light_view_projection, card, &mid_texture, 0.3, origin)!
	below_stats := frame_stats(below)
	above := shoot_masked(mut renderer, mut view, mut shadow, floor, &floor_texture,
		view_projection, light_view_projection, card, &mid_texture, 0.7, origin)!
	above_stats := frame_stats(above)
	expect(below_stats.dark * 4 > opaque_stats.dark * 3,
		'cutoff below the texel alpha keeps the whole card: ${below_stats.dark} of ${opaque_stats.dark}')!
	expect(above_stats.dark == 0,
		'cutoff above the texel alpha discards the card: ${above_stats.dark} shadowed pixels')!

	// Cutoff 0 is the documented two-sided-solid mode: even the transparent half must shadow the floor.
	// (This pins the documented behaviour of the mode; alpha discard itself is covered by the cutout
	// and mid-alpha cases.)
	zero_cutoff := shoot_masked(mut renderer, mut view, mut shadow, floor, &floor_texture,
		view_projection, light_view_projection, card, &cutout_texture, 0.0, origin)!
	zero_stats := frame_stats(zero_cutoff)
	expect(zero_stats.dark * 4 > opaque_stats.dark * 3,
		'cutoff 0 casts the whole two-sided card: ${zero_stats.dark} of ${opaque_stats.dark}')!

	// Mixed batch, masked caster first and an opaque caster second: the shadow pass has to switch
	// pipelines (and push the right constants for each) inside one recorded scope. Both sides of the
	// floor must be shadowed.
	mixed := shoot(mut renderer, mut view, mut shadow, floor, &floor_texture, view_projection,
		light_view_projection, [
			neomys.ShadowCaster{
				mesh:      card
				instances: [neomys.Instance{
					transform: neomys.mat4_translate(2.2, 0.0, 0.0)
				}]
				masked:    true
				texture:   &cutout_texture
				cutoff:    0.42
			},
			neomys.ShadowCaster{
				mesh:      front_card
				instances: [neomys.Instance{
					transform: neomys.mat4_translate(-2.2, 0.0, 0.0)
				}]
			},
		])!
	mixed_stats := frame_stats(mixed)
	expect(mixed_stats.left_dark > 20,
		'solid caster after a masked one still casts: ${mixed_stats.left_dark} left shadowed pixels')!
	expect(mixed_stats.right_dark > 20,
		'masked caster before a solid one still casts: ${mixed_stats.right_dark} right shadowed pixels')!

	println('ok: masked shadow casting keeps back-facing leaf cards, follows the texture alpha and ' +
		'switches pipelines mid-batch (cutout ${cutout_stats.dark}px/${cutout_stats.span} wide, ' +
		'opaque ${opaque_stats.dark}px/${opaque_stats.span} wide)')
}

fn shoot_masked(mut renderer neomys.Renderer, mut view neomys.View, mut shadow neomys.ShadowMap,
	floor neomys.LitMeshHandle, floor_texture &neomys.Texture, view_projection neomys.Mat4,
	light_view_projection neomys.Mat4, card neomys.LitMeshHandle, card_texture &neomys.Texture,
	cutoff f32, place neomys.Instance) ![]u8 {
	return shoot(mut renderer, mut view, mut shadow, floor, floor_texture, view_projection,
		light_view_projection, [neomys.ShadowCaster{
			mesh:      card
			instances: [place]
			masked:    true
			texture:   card_texture
			cutoff:    cutoff
		}])
}

fn shoot(mut renderer neomys.Renderer, mut view neomys.View, mut shadow neomys.ShadowMap,
	floor neomys.LitMeshHandle, floor_texture &neomys.Texture, view_projection neomys.Mat4,
	light_view_projection neomys.Mat4, casters []neomys.ShadowCaster) ![]u8 {
	renderer.render_shadow_map_batch(mut view, mut shadow, light_view_projection, casters)!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle_textured(floor, neomys.mat4_identity(), view_projection,
		floor_texture)!
	renderer.end_view(mut view)!
	return view.pixels()
}

struct FrameStats {
mut:
	dark       int
	lit        int
	span       int
	left_dark  int
	right_dark int
}

// frame_stats classifies floor pixels against the frame's brightest pixel, which is the lit floor, so
// the test does not depend on the exact lighting scale. "lit" counts the pixels that gave that
// reference, which catches an all-black frame that would otherwise look shadow-free.
fn frame_stats(pixels []u8) FrameStats {
	mut brightest := f32(0)
	for i := 0; i + 3 < pixels.len; i += 4 {
		luma := f32(pixels[i]) + f32(pixels[i + 1]) + f32(pixels[i + 2])
		if luma > brightest {
			brightest = luma
		}
	}
	mut stats := FrameStats{
		span: 0
	}
	mut left := width
	mut right := -1
	for y in 0 .. height {
		for x in 0 .. width {
			i := (y * width + x) * 4
			luma := f32(pixels[i]) + f32(pixels[i + 1]) + f32(pixels[i + 2])
			if luma >= brightest * 0.9 {
				stats.lit++
			}
			if luma >= brightest * 0.5 {
				continue
			}
			stats.dark++
			if x < width / 2 {
				stats.left_dark++
			} else {
				stats.right_dark++
			}
			if x < left {
				left = x
			}
			if x > right {
				right = x
			}
		}
	}
	if right >= left {
		stats.span = right - left + 1
	}
	return stats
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

// The leaf card hangs one and a half units above the floor, centred on the given x. With `front` its
// triangles wind so the culling shadow pipeline keeps them; without it the card is a back face when
// the light above looks down on it and only the no-culling masked pipeline can draw it.
fn card_quad(front bool, x f32) neomys.LitMesh {
	half := f32(0.8)
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	normal := if front { [f32(0.0), 1.0, 0.0]! } else { [f32(0.0), -1.0, 0.0]! }
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [x - half, 1.5, -half]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: normal
			},
			neomys.LitVertex{
				pos:    [x + half, 1.5, -half]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: normal
			},
			neomys.LitVertex{
				pos:    [x + half, 1.5, half]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: normal
			},
			neomys.LitVertex{
				pos:    [x - half, 1.5, half]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: normal
			},
		]
		indices:  if front { [u32(0), 1, 2, 0, 2, 3] } else { [u32(0), 2, 1, 0, 3, 2] }
	}
}

// An 8x8 white card with `alpha` everywhere, or with a fully transparent left half when `cutout`.
fn card_pixels(cutout bool, alpha u8) []u8 {
	mut pixels := []u8{len: 8 * 8 * 4}
	for y in 0 .. 8 {
		for x in 0 .. 8 {
			i := (y * 8 + x) * 4
			pixels[i] = 255
			pixels[i + 1] = 255
			pixels[i + 2] = 255
			pixels[i + 3] = if cutout && x < 4 { 0 } else { alpha }
		}
	}
	return pixels
}
