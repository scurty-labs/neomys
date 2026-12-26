module main

import math
import neomys

// Per-light shadows on the lit path: the lit shader used to shadow only light 0 when it was a
// directional light and the view had a single shadow map. It now reads the shadow atlas, so every
// casting spot/point light gets its own tile. This scene puts two spot lights on opposite sides of two
// cubes: each light casts its own shadows, and a point shadowed from one side must still be lit by the
// other. A shader that sampled one map for both lights would leave those points dark.
const width = 320
const height = 240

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
	mut floor := renderer.upload_lit_mesh(floor_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut floor) or {}
	}
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut cube) or {}
	}
	// Two spot tiles and no cascades: the casts in this test are local lights only.
	mut atlas := renderer.create_shadow_atlas(256, 0, 2, 0)!
	defer {
		renderer.destroy_shadow_atlas(mut atlas) or {}
	}

	camera := neomys.Camera{
		eye:    [f32(0.0), 7.0, 0.001]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 0.0, 1.0]!
		fov_y:  f32(math.radians(45.0))
		near:   0.1
		far:    40.0
	}
	view_projection := neomys.mat4_mul(camera.projection(f32(width) / f32(height)),
		camera.view())
	view.set_camera_position(camera.eye)
	view.set_ambient([f32(0.0), 0.0, 0.0]!)
	view.set_shadow_options(0.0005, 0.02, 1.0)!

	// One cube in the middle: each spot pushes its shadow to its own side, so the two shadow regions
	// are disjoint and a point can be shadowed from one spot and lit by the other.
	cubes := [
		neomys.Instance{
			transform: neomys.mat4_translate(0.0, 0.5, 0.0)
		},
	]
	// The same geometry dropped far below the floor: still a valid caster, but it occludes nothing.
	hidden := [
		neomys.Instance{
			transform: neomys.mat4_translate(0.0, -40.0, 0.0)
		},
	]
	casters := [
		neomys.ShadowCaster{
			mesh:      cube
			instances: cubes
		},
	]
	unobstructed := [
		neomys.ShadowCaster{
			mesh:      cube
			instances: hidden
		},
	]

	left := spot(-4.0)
	right := spot(4.0)
	left_only := shoot(mut renderer, mut view, mut atlas, camera, view_projection, floor, casters,
		[left])!
	left_clear := shoot(mut renderer, mut view, mut atlas, camera, view_projection, floor,
		unobstructed, [left])!
	right_only := shoot(mut renderer, mut view, mut atlas, camera, view_projection, floor, casters,
		[right])!
	right_clear := shoot(mut renderer, mut view, mut atlas, camera, view_projection, floor,
		unobstructed, [right])!
	both := shoot(mut renderer, mut view, mut atlas, camera, view_projection, floor, casters, [
		left,
		right,
	])!

	// Canvas sanity: one spot lights the floor, so the frame is not black.
	mut lit := 0
	for i := 0; i + 3 < both.len; i += 4 {
		if luma(both, i) > 24 {
			lit++
		}
	}
	expect(lit > width * height / 8, 'the two spots light the floor: ${lit} lit pixels')!

	// Each spot casts its own shadows. The masks compare against the same scene drawn without the
	// cubes blocking anything, so cube shading and the cone falloff cancel out.
	left_shadow := shadow_mask(left_only, left_clear)
	right_shadow := shadow_mask(right_only, right_clear)
	left_count := count_true(left_shadow)
	right_count := count_true(right_shadow)
	expect(left_count > 150, 'the left spot casts a shadow: ${left_count} px')!
	expect(right_count > 150, 'the right spot casts a shadow: ${right_count} px')!
	// Per-light maps: with both lights casting, a point shadowed only by the left spot is lit by the
	// right one, so it must match the right-only frame (and vice versa). One shared map would either
	// double-shadow it, or drop the second light's shadow entirely; both show up as a mismatch.
	band := f32(18)
	mut checked := 0
	mut mismatched := 0
	for i in 0 .. left_shadow.len {
		if left_shadow[i] && !right_shadow[i] {
			checked++
			if absf(luma(both, i * 4) - luma(right_only, i * 4)) > band {
				mismatched++
			}
		} else if right_shadow[i] && !left_shadow[i] {
			checked++
			if absf(luma(both, i * 4) - luma(left_only, i * 4)) > band {
				mismatched++
			}
		}
	}
	expect(checked > 300, 'the two shadows cover separate floor areas: ${checked} px')!
	// Shadow edges differ sub-texel between tile slots, so only the bulk of the interior has to match;
	// a shared or missing map changes nearly every probed pixel instead of a band along the edges.
	expect(mismatched < checked / 5,
		'each light keeps its own shadow map: ${mismatched} of ${checked} probed pixels mismatched')!

	println('ok: lit path shadows each spot light from its own atlas tile (left ${left_count} px, ' +
		'right ${right_count} px, ${checked} cross-checked, ${mismatched} mismatched)')
}

// A spot 6 m up on one side, aimed at the middle of the yard.
fn spot(x f32) neomys.Light {
	position := [x, f32(6.0), 0.0]!
	direction := unit3([-x, f32(-6.0), 0.0]!)
	mut light := neomys.spot_light(position, direction, [f32(1.0), 0.97, 0.92]!, 5.0, 40.0,
		26.0, 40.0)
	light.casts_shadow = true
	return light
}

// Only the floor is drawn: the cubes are invisible occluders, so the pixels that change between the
// obstructed and unobstructed frames are exactly the floor shadows (no cube self-shadowing).
fn shoot(mut renderer neomys.Renderer, mut view neomys.View, mut atlas neomys.ShadowAtlas,
	camera neomys.Camera, view_projection neomys.Mat4, floor neomys.LitMeshHandle,
	casters []neomys.ShadowCaster, lights []neomys.Light) ![]u8 {
	view.set_lights(lights)!
	renderer.render_shadow_atlas(mut view, mut atlas, camera, f32(width) / f32(height), casters)!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle(floor, neomys.mat4_identity(), view_projection)!
	renderer.end_view(mut view)!
	return view.pixels()
}

// Pixels at least 25 luma darker in the shadowed frame than in the unobstructed one.
fn shadow_mask(shadowed []u8, clear []u8) []bool {
	mut mask := []bool{len: shadowed.len / 4}
	for i in 0 .. mask.len {
		mask[i] = luma(clear, i * 4) - luma(shadowed, i * 4) > 25.0
	}
	return mask
}

fn absf(value f32) f32 {
	return if value < 0 { -value } else { value }
}

fn luma(pixels []u8, index int) f32 {
	return f32(pixels[index]) + f32(pixels[index + 1]) + f32(pixels[index + 2])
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

fn unit3(v [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])))
	if length == 0 {
		return [f32(0), 0, 0]!
	}
	return [v[0] / length, v[1] / length, v[2] / length]!
}

// A 40x40 white floor facing up, so the spot pools and their shadows read against black ambient.
fn floor_mesh() neomys.LitMesh {
	size := f32(20.0)
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	up := [f32(0.0), 1.0, 0.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-size), 0.0, -size]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(size), 0.0, -size]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(size), 0.0, size]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(-size), 0.0, size]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: up
			},
		]
		indices:  [u32(0), 2, 1, 0, 3, 2]
	}
}
