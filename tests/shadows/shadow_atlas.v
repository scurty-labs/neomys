module main

import neomys

// Phase 7: cascaded directional shadows with overlap blending, opt-in spot/point atlas shadows,
// and EV100 exposure calibration against the physical light-unit reference.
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

fn fabs(value f32) f32 {
	return if value < 0 { -value } else { value }
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }
	mut target := renderer.create_render_target_with_options(width, height,
		neomys.RenderTargetOptions{
			color_format: .rgba16_sfloat
		})!
	defer { renderer.destroy_render_target(mut target) or {} }
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	mut receiver := renderer.upload_pbr_mesh(pbr_quad(-1.0, 1.0, 0.0))!
	defer { renderer.destroy_pbr_mesh(mut receiver) or {} }
	mut lit_receiver := renderer.upload_lit_mesh(lit_quad(-1.0, 1.0, 0.0))!
	defer { renderer.destroy_lit_mesh(mut lit_receiver) or {} }
	mut caster := renderer.upload_lit_mesh(lit_quad(-0.9, -0.1, 0.25))!
	defer { renderer.destroy_lit_mesh(mut caster) or {} }
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.85), 0.85, 0.85, 1]!
		metallic:   0.0
		roughness:  0.9
	})!
	defer { renderer.destroy_material(mut material) or {} }
	view.set_ambient([f32(0.0), 0.0, 0.0]!)
	view.set_shadow_options(0.0002, 0.02, 0.85)!

	// Exposure calibration: the documented reference pairs 100,000 lux with EV100 0, so a physically
	// lit scene must match the arbitrary-unit reference at the same tonemap settings.
	expect(fabs(neomys.exposure_scale(0.0) - 0.8333333) < 0.00001, 'EV100 0 exposure scale')!
	expect(fabs(neomys.ev100_for_lux(100000.0)) < 0.00001, '100,000 lux calibrates to EV100 0')!
	expect(fabs(neomys.ev100_for_lux(50000.0) + 1.0) < 0.00001, 'halving lux lowers EV100 by one')!
	expect(fabs(neomys.ev100_for_candela(1000.0)) < 0.00001, '1,000 cd calibrates to EV100 0')!

	// The public grid helper matches the atlas layout: two slots pack as 2x1, a sun cascade plus a
	// point cube needs 8 slots in a 4x2 grid, and an empty layout takes one tile.
	grid_columns, grid_rows := neomys.shadow_atlas_grid(1, 1, 0)
	expect(grid_columns == 2 && grid_rows == 1, 'two slots pack as a 2x1 grid')!
	point_columns, point_rows := neomys.shadow_atlas_grid(1, 1, 1)
	expect(point_columns == 4 && point_rows == 2, 'a point cube needs a 4x2 grid')!
	empty_columns, empty_rows := neomys.shadow_atlas_grid(0, 0, 0)
	expect(empty_columns == 1 && empty_rows == 1, 'an empty atlas takes one tile')!

	camera := neomys.Camera{
		eye:    [f32(0.0), 0.0, 3.0]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	sun := neomys.directional_light([f32(0.0), 0.0, -1.0]!, [f32(1.0), 1.0, 1.0]!, 1.0)
	view.set_lights([sun])!
	reference := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	mut lux_sun := neomys.directional_light([f32(0.0), 0.0, -1.0]!, [1.0, 1.0, 1.0]!,
		100000.0)
	lux_sun.units = .lux
	view.set_lights([lux_sun])!
	calibrated := render_pbr(mut renderer, mut view, receiver, material, camera,
		neomys.ev100_for_lux(100000.0))!
	mut max_difference := 0
	for channel in 0 .. 3 {
		difference := int(calibrated[(height / 2 * width + width / 2) * 4 + channel]) -
			int(reference[(height / 2 * width + width / 2) * 4 + channel])
		if difference > max_difference {
			max_difference = difference
		}
		if -difference > max_difference {
			max_difference = -difference
		}
	}
	expect(max_difference <= 1, 'physical lux scene matches the calibrated reference (diff ${max_difference})')!

	// Four cascades cover the full camera frustum. The caster is on the left, so the left receiver
	// stays dark while the right side stays lit.
	mut sun_shadow := sun
	sun_shadow.casts_shadow = true
	view.set_lights([sun_shadow])!
	mut atlas := renderer.create_shadow_atlas(64, 4, 0, 0)!
	renderer.render_shadow_atlas(mut view, mut atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	])!
	cascaded := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	left := pixel(cascaded, 60, height / 2)
	right := pixel(cascaded, 100, height / 2)
	expect(int(left[0]) + 20 < int(right[0]),
		'cascaded directional shadow darkens the caster side: left=${left}, right=${right}')!
	first_cascade := atlas.matrices[0]

	// Moving the camera refits the cascades without losing the shadow.
	mut moved_camera := camera
	moved_camera.eye = [f32(0.15), 0.05, 3.0]!
	renderer.render_shadow_atlas(mut view, mut atlas, moved_camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	])!
	expect(atlas.matrices[0] != first_cascade, 'camera movement refits the cascade matrix')!
	moved := render_pbr(mut renderer, mut view, receiver, material, moved_camera, 0.0)!
	moved_left := pixel(moved, 60, height / 2)
	moved_right := pixel(moved, 100, height / 2)
	expect(int(moved_left[0]) + 20 < int(moved_right[0]),
		'cascaded shadow stays attached after camera movement')!

	// Shadow color: the same shadow keeps more red under a red sun when color strength is on.
	mut red_sun := sun_shadow
	red_sun.color = [f32(1.0), 0.2, 0.2]!
	view.set_lights([red_sun])!
	view.set_shadow_color_strength(0.0)!
	neutral := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	neutral_left := pixel(neutral, 60, height / 2)
	view.set_shadow_color_strength(0.5)!
	colored := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	colored_left := pixel(colored, 60, height / 2)
	expect(int(colored_left[0]) > int(neutral_left[0]) + 8,
		'colored shadow keeps the red light hue: neutral=${neutral_left}, colored=${colored_left}')!

	// Softness: the PCF branch changes the shadow edge pixels, while the core stays dark.
	view.set_shadow_color_strength(0.0)!
	view.set_lights([sun_shadow])!
	view.set_shadow_softness(0.0)!
	crisp := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	view.set_shadow_softness(1.0)!
	soft := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	mut changed := 0
	for i in 0 .. crisp.len {
		difference := int(crisp[i]) - int(soft[i])
		if difference > 2 || difference < -2 {
			changed++
		}
	}
	expect(changed > 20, 'shadow softness changes the penumbra pixels: ${changed}')!
	view.set_shadow_softness(0.0)!

	// A caster over the screen centre stays shadowed while the camera crosses every cascade
	// overlap band. This catches missing depth coverage where blending would fade a real shadow.
	center_instance := neomys.Instance{
		transform: neomys.mat4_translate(0.5, 0, 0)
		tint:      [f32(1.0), 1.0, 1.0, 1.0]!
	}
	for depth in [f32(1.6), 1.95, 2.11, 2.3, 3.0, 4.0, 4.43, 4.8, 6.4, 7.0, 7.7, 8.5] {
		mut probe_camera := camera
		probe_camera.eye = [f32(0.0), 0.0, depth]!
		renderer.render_shadow_atlas(mut view, mut atlas, probe_camera, f32(width) / height, [
			neomys.ShadowCaster{
				mesh:      caster
				instances: [instance(), center_instance]
			},
		])!
		probe_pixels := render_pbr(mut renderer, mut view, receiver, material, probe_camera, 0.0)!
		center := pixel(probe_pixels, width / 2, height / 2)
		expect(center[0] < 100,
			'cascade overlap keeps a centred shadow at depth ${depth}: center=${center}')!
	}

	// Masked casters carve the cascades with their texture's alpha. The card's left half is
	// transparent, so the probe under it must go from shadowed (solid cascade above) to lit, while the
	// probe under the opaque right half stays shadowed.
	mut half_texture := renderer.create_texture(8, 8, half_transparent_card())!
	defer {
		renderer.destroy_texture(mut half_texture) or {}
	}
	renderer.render_shadow_atlas(mut view, mut atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
			masked:    true
			texture:   &half_texture
			cutoff:    0.42
		},
	])!
	masked_cascade := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	solid_probe := pixel(cascaded, 50, height / 2)
	clear_probe := pixel(masked_cascade, 50, height / 2)
	opaque_probe := pixel(masked_cascade, 72, height / 2)
	expect(int(clear_probe[0]) > int(solid_probe[0]) + 40,
		'masked cascade lets the transparent half light the receiver: solid=${solid_probe}, masked=${clear_probe}')!
	expect(int(opaque_probe[0]) + 20 < int(clear_probe[0]),
		'masked cascade still shadows the opaque half: opaque=${opaque_probe}, clear=${clear_probe}')!

	// A sway caster goes through the atlas' sway pipeline too. The blade is a plain Vertex mesh whose
	// instance's last row carries the wind globals (time 0 here), and its lit-format `mesh` field is left
	// zero: if the atlas picked any other pipeline the caster would be rejected as stale, so a dark probe
	// proves the sway path ran. The alpha test still applies to what it writes.
	mut sway_blade := renderer.upload_mesh(sway_blade_mesh())!
	defer {
		renderer.destroy_mesh(mut sway_blade) or {}
	}
	mut sway_texture := renderer.create_texture(2, 2, [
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
		renderer.destroy_texture(mut sway_texture) or {}
	}
	renderer.render_shadow_atlas(mut view, mut atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			instances: [instance()]
			masked:    true
			texture:   &sway_texture
			cutoff:    0.4
			sway:      sway_blade
		},
	])!
	sway_cascade := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	sway_probe := pixel(sway_cascade, 62, 45)
	lit_probe := pixel(reference, 62, 45)
	expect(int(sway_probe[0]) + 20 < int(lit_probe[0]),
		'atlas sway caster casts a shadow: sway=${sway_probe}, lit=${lit_probe}')!

	// Fully transparent texels: the same sway caster must leave the receiver lit.
	mut clear_sway_texture := renderer.create_texture(2, 2, [
		u8(255),
		255,
		255,
		0,
		255,
		255,
		255,
		0,
		255,
		255,
		255,
		0,
		255,
		255,
		255,
		0,
	])!
	defer {
		renderer.destroy_texture(mut clear_sway_texture) or {}
	}
	renderer.render_shadow_atlas(mut view, mut atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			instances: [instance()]
			masked:    true
			texture:   &clear_sway_texture
			cutoff:    0.4
			sway:      sway_blade
		},
	])!
	sway_open := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	open_probe := pixel(sway_open, 62, 45)
	expect(int(open_probe[0]) + 20 > int(sway_probe[0]),
		'atlas sway caster still alpha-tests: open=${open_probe}, sway=${sway_probe}')!

	// Restore the masked cascade (the sway probes replaced it) so the rejected-call check below compares
	// against the state it expects.
	renderer.render_shadow_atlas(mut view, mut atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
			masked:    true
			texture:   &half_texture
			cutoff:    0.42
		},
	])!

	// A rejected single-map batch must not clear the atlas an earlier call bound: the single map and
	// the atlas share the view's shadow state, and validation runs before anything is reset.
	mut single_map := renderer.create_shadow_map(64)!
	defer {
		renderer.destroy_shadow_map(mut single_map) or {}
	}
	mut rejected := ''
	renderer.render_shadow_map_batch(mut view, mut single_map, neomys.mat4_identity(), [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
			masked:    true
		},
	]) or { rejected = err.str() }
	expect(rejected.contains('has no texture'),
		'masked single-map caster without texture is rejected: "${rejected}"')!
	untouched := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	untouched_probe := pixel(untouched, 72, height / 2)
	expect(int(untouched_probe[0]) + 20 < int(clear_probe[0]),
		'rejected single-map call keeps the bound atlas: ${untouched_probe}, clear=${clear_probe}')!
	renderer.destroy_shadow_atlas(mut atlas)!

	// Opt-in spot shadow: one atlas tile and a perspective light matrix.
	mut spot := neomys.spot_light([f32(0.0), 0.0, 2.0]!, [f32(0.0), 0.0, -1.0]!, [
		f32(1.0),
		1.0,
		1.0,
	]!, 4.0, 6.0, 30.0, 45.0)
	spot.casts_shadow = true
	view.set_lights([spot])!
	mut spot_atlas := renderer.create_shadow_atlas(64, 0, 1, 0)!
	expect(spot_atlas.size == 64 && spot_atlas.height == 64, 'one spot tile makes a 1x1 atlas')!
	renderer.render_shadow_atlas(mut view, mut spot_atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	])!
	spot_pixels := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	spot_left := pixel(spot_pixels, 60, height / 2)
	spot_right := pixel(spot_pixels, 100, height / 2)
	expect(int(spot_left[0]) + 15 < int(spot_right[0]),
		'spot shadow darkens the caster side: left=${spot_left}, right=${spot_right}')!
	renderer.destroy_shadow_atlas(mut spot_atlas)!

	// Two slots pack into a 2x1 atlas, so a sun cascade plus one spot uses two tiles of memory
	// instead of a full square four-tile atlas. The tile itself keeps its full resolution.
	mut pair_atlas := renderer.create_shadow_atlas(64, 0, 2, 0)!
	expect(pair_atlas.size == 128 && pair_atlas.height == 64,
		'two tiles pack into a 2x1 atlas: ${pair_atlas.size}x${pair_atlas.height}')!
	expect(pair_atlas.tiles[0][2] * f32(pair_atlas.size) == 64.0
		&& pair_atlas.tiles[0][3] * f32(pair_atlas.height) == 64.0,
		'each packed tile stays 64 px square')!
	renderer.destroy_shadow_atlas(mut pair_atlas)!

	// Half-size point faces pack a cube into two cells instead of six. A sun, one spot and one point
	// need a 2x2 grid (4 cells) instead of 4x2 (8), and each face renders into 32 px at a 64 px tile.
	mut classic := renderer.create_shadow_atlas(64, 1, 1, 1)!
	mut half_atlas := renderer.create_shadow_atlas_with_options(64, 1, 1, 1,
		neomys.ShadowAtlasOptions{
			half_point_faces: true
		})!
	expect(half_atlas.size == 128 && half_atlas.height == 128,
		'half point faces pack a sun, spot and point into a 2x2 grid: ${half_atlas.size}x${half_atlas.height}')!
	expect(half_atlas.memory_bytes() * 2 == classic.memory_bytes(),
		'half point faces halve the atlas memory: ${half_atlas.memory_bytes()} vs ${classic.memory_bytes()}')!
	point_start := 1 + 1
	mut rects := map[string]bool{}
	for face in 0 .. 6 {
		slot := point_start + face
		width_px := half_atlas.tiles[slot][2] * f32(half_atlas.size)
		height_px := half_atlas.tiles[slot][3] * f32(half_atlas.height)
		expect(width_px == 32.0 && height_px == 32.0,
			'a half point face is 32 px square: ${width_px}x${height_px}')!
		expect(half_atlas.slot_px[slot] == 32, 'a half point face renders into 32 px: ${half_atlas.slot_px[slot]}')!
		key := '${int(half_atlas.tiles[slot][0] * 1000.0)}_${int(half_atlas.tiles[slot][1] * 1000.0)}'
		expect(!(key in rects), 'point faces have separate rects: ${key}')!
		rects[key] = true
	}
	for slot in 0 .. point_start {
		expect(half_atlas.slot_px[slot] == 64, 'a full slot keeps its 64 px size')!
	}
	renderer.destroy_shadow_atlas(mut half_atlas)!
	renderer.destroy_shadow_atlas(mut classic)!

	// A casting sun needs a cascade slot. A zero-cascade atlas must reject it instead of sampling
	// the old single-map matrix through the atlas.
	view.set_lights([sun_shadow])!
	mut sun_without_cascade := renderer.create_shadow_atlas(64, 0, 1, 0)!
	mut rejected_sun := false
	renderer.render_shadow_atlas(mut view, mut sun_without_cascade, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	]) or { rejected_sun = true }
	expect(rejected_sun, 'a shadow-casting sun is rejected without cascade slots')!
	renderer.destroy_shadow_atlas(mut sun_without_cascade)!

	// Opt-in point shadow: six perspective faces; the receiver sees the -Z face, while the caster
	// blocks the left half.
	mut point := neomys.point_light([f32(0.0), 0.0, 2.0]!, [f32(1.0), 1.0, 1.0]!, 6.0, 6.0)
	point.casts_shadow = true
	view.set_lights([point])!
	mut point_atlas := renderer.create_shadow_atlas(64, 0, 0, 1)!
	renderer.render_shadow_atlas(mut view, mut point_atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	])!
	point_pixels := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	point_left := pixel(point_pixels, 60, height / 2)
	point_right := pixel(point_pixels, 100, height / 2)
	expect(int(point_left[0]) + 15 < int(point_right[0]),
		'point shadow darkens the caster side: left=${point_left}, right=${point_right}')!
	renderer.destroy_shadow_atlas(mut point_atlas)!

	// The half-face cube still casts: one 64 px cell holds four faces, so a point light needs a 2x1
	// atlas and the receiver still sees a dark left side.
	mut half_point := renderer.create_shadow_atlas_with_options(64, 0, 0, 1,
		neomys.ShadowAtlasOptions{
			half_point_faces: true
		})!
	expect(half_point.size == 128 && half_point.height == 64,
		'one half-face point cube fits two cells: ${half_point.size}x${half_point.height}')!
	renderer.render_shadow_atlas(mut view, mut half_point, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	])!
	half_point_pixels := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	half_left := pixel(half_point_pixels, 60, height / 2)
	half_right := pixel(half_point_pixels, 100, height / 2)
	expect(int(half_left[0]) + 15 < int(half_right[0]),
		'half-face point shadow still darkens the caster side: left=${half_left}, right=${half_right}')!
	renderer.destroy_shadow_atlas(mut half_point)!

	// Point-light cube faces meet at 45 degrees from the light axis. A receiver point on that seam
	// projects to local UV 0 or 1; rounding used to push it outside the tile and leave dotted lit
	// pixels in the shadow. Put the light close to the receiver so the seams at x = -0.5 and
	// y = +/-0.5 cross the caster's shadow, then check the seam pixels stay dark.
	mut seam_point := neomys.point_light([f32(0.0), 0.0, 0.5]!, [f32(1.0), 1.0, 1.0]!, 6.0, 6.0)
	seam_point.casts_shadow = true
	view.set_lights([seam_point])!
	// A large normal offset makes the seam strip wider than one test pixel: face selection uses
	// the world position while projection uses the offset position, so the chosen face can project
	// just outside local 0..1 along the boundary.
	view.set_shadow_options(0.0002, 0.1, 1.0)!
	view.set_shadow_softness(0.0)!
	view.set_shadow_color_strength(0.0)!
	mut seam_atlas := renderer.create_shadow_atlas(64, 0, 0, 1)!
	renderer.render_shadow_atlas(mut view, mut seam_atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	])!
	seam_pixels := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	expect_seam_clear(seam_pixels, 'PBR')!
	seam_lit_pixels := render_lit(mut renderer, mut view, lit_receiver, camera)!
	expect_seam_clear(seam_lit_pixels, 'lit')!
	renderer.destroy_shadow_atlas(mut seam_atlas)!

	// A 16-bit atlas halves the image memory and still casts the cascade. The create call falls back
	// to the window depth format when the device cannot render and sample D16.
	view.set_lights([sun_shadow])!
	mut d16_atlas := renderer.create_shadow_atlas_with_options(64, 1, 0, 0,
		neomys.ShadowAtlasOptions{
			depth_16: true
		})!
	if d16_atlas.bytes_per_texel() == 2 {
		expect(d16_atlas.bytes_per_texel() == 2,
			'a 16-bit atlas uses 2 bytes per texel: ${d16_atlas.bytes_per_texel()}')!
		expect(d16_atlas.memory_bytes() == u64(64) * 64 * 2,
			'a 64 px 16-bit atlas is 8 KiB: ${d16_atlas.memory_bytes()}')!
	} else {
		expect(d16_atlas.bytes_per_texel() == 4, 'the D16 fallback keeps 4 bytes per texel')!
	}
	renderer.render_shadow_atlas(mut view, mut d16_atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	])!
	d16_pixels := render_pbr(mut renderer, mut view, receiver, material, camera, 0.0)!
	d16_left := pixel(d16_pixels, 60, height / 2)
	d16_right := pixel(d16_pixels, 100, height / 2)
	expect(int(d16_left[0]) + 20 < int(d16_right[0]),
		'the 16-bit atlas casts the cascade shadow: left=${d16_left}, right=${d16_right}')!
	renderer.destroy_shadow_atlas(mut d16_atlas)!

	// Local tiles pack immediately after the used cascades, so the maximum legal layout of four
	// spots and two point lights fills all sixteen slots without indexing past the atlas.
	mut packed_atlas := renderer.create_shadow_atlas(64, 0, 4, 2)!
	view.set_lights([spot, spot, spot, spot, point, point])!
	renderer.render_shadow_atlas(mut view, mut packed_atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	])!
	// A shorter light list must clear the tile entries the removed lights used, so the next
	// scene copy cannot keep a stale local shadow.
	view.set_lights([spot])!
	renderer.render_shadow_atlas(mut view, mut packed_atlas, camera, f32(width) / height, [
		neomys.ShadowCaster{
			mesh:      caster
			instances: [instance()]
		},
	])!
	mut stale_tile := false
	for i in 1 .. packed_atlas.light_shadow_tiles.len {
		if packed_atlas.light_shadow_tiles[i][2] != 0 {
			stale_tile = true
		}
	}
	expect(!stale_tile, 'shrinking the light list clears every unused atlas tile')!
	renderer.destroy_shadow_atlas(mut packed_atlas)!

	// Same-slot overflows are rejected before any rendering happens.
	mut overflow := false
	renderer.create_shadow_atlas(64, 4, 4, 2) or { overflow = true }
	expect(overflow, 'atlas slot overflow is rejected')!

	println('ok: blended cascades, soft colored shadows, spot/point atlas shadows, cube face seams and EV100 calibration')
}

fn render_pbr(mut renderer neomys.Renderer, mut view neomys.View, receiver &neomys.PbrMeshHandle,
	material &neomys.Material, camera neomys.Camera, ev100 f32) ![]u8 {
	view_projection := neomys.mat4_mul(camera.projection(f32(width) / height), camera.view())
	view.set_camera_position(camera.eye)
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(receiver, neomys.mat4_identity(), view_projection, material)!
	renderer.end_view(mut view)!
	return renderer.tonemap_pixels(view, ev100)
}

fn render_lit(mut renderer neomys.Renderer, mut view neomys.View, receiver &neomys.LitMeshHandle,
	camera neomys.Camera) ![]u8 {
	view_projection := neomys.mat4_mul(camera.projection(f32(width) / height), camera.view())
	view.set_camera_position(camera.eye)
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle(receiver, neomys.mat4_identity(), view_projection)!
	renderer.end_view(mut view)!
	return renderer.tonemap_pixels(view, 0.0)
}

// The seam scene's shadow covers receiver x [-1, -0.2], which is screen x 43..73, across the full
// height. Check the lit and shadowed sides, then scan the shadow interior so any lit dot along the
// x = -0.5 or y = +/-0.5 cube face seams is caught on both the PBR and lit paths.
fn expect_seam_clear(pixels []u8, label string) ! {
	seam_lit := pixel(pixels, 98, 60)
	seam_dark := pixel(pixels, 54, 60)
	expect(int(seam_lit[0]) > 150, '${label} seam test has a lit receiver side: ${seam_lit}')!
	expect(int(seam_dark[0]) < 40, '${label} seam test has a shadowed receiver side: ${seam_dark}')!
	mut seam_bright := 0
	for y in 26 .. 94 {
		for x in 44 .. 71 {
			p := pixel(pixels, x, y)
			if int(p[0]) > 80 {
				seam_bright++
			}
		}
	}
	expect(seam_bright == 0, '${label} point shadow face seam has no lit dots: ${seam_bright} bright pixels')!
}

fn instance() neomys.Instance {
	return neomys.Instance{
		transform: neomys.mat4_identity()
		tint:      [f32(1.0), 1.0, 1.0, 1.0]!
	}
}

// An 8x8 white card whose left half (u < 0.5) is fully transparent.
// A vertical blade at z=0.25: the plain Vertex mesh a lit wind pipeline would draw for a grass tuft.
fn sway_blade_mesh() neomys.Mesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-0.8), 0.0, 0.25]!
				color: white
				uv:    [f32(0.0), 1.0]!
			},
			neomys.Vertex{
				pos:   [f32(-0.2), 0.0, 0.25]!
				color: white
				uv:    [f32(1.0), 1.0]!
			},
			neomys.Vertex{
				pos:   [f32(-0.2), 1.4, 0.25]!
				color: white
				uv:    [f32(1.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(-0.8), 1.4, 0.25]!
				color: white
				uv:    [f32(0.0), 0.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn half_transparent_card() []u8 {
	mut pixels := []u8{len: 8 * 8 * 4}
	for y in 0 .. 8 {
		for x in 0 .. 8 {
			i := (y * 8 + x) * 4
			pixels[i] = 255
			pixels[i + 1] = 255
			pixels[i + 2] = 255
			pixels[i + 3] = if x < 4 { 0 } else { 255 }
		}
	}
	return pixels
}

fn pbr_quad(x0 f32, x1 f32, z f32) neomys.PbrMesh {
	return neomys.PbrMesh{
		vertices: [
			neomys.PbrVertex{
				pos:    [x0, -1.0, z]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.PbrVertex{
				pos:    [x1, -1.0, z]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.PbrVertex{
				pos:    [x1, 1.0, z]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.PbrVertex{
				pos:    [x0, 1.0, z]!
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn lit_quad(x0 f32, x1 f32, z f32) neomys.LitMesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [x0, -1.0, z]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [x1, -1.0, z]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [x1, 1.0, z]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [x0, 1.0, z]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	index := (y * width + x) * 4
	return [pixels[index], pixels[index + 1], pixels[index + 2]]!
}
