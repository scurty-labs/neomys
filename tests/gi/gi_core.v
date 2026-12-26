module main

import math
import neomys

// Headless GI core checks: triangle/BVH upload, fixed 8x8 octahedral probe map, one-bounce
// emission and direct lighting, shadow rays, distance statistics, reset, rolling partial updates
// and probe readback.

fn expect(ok bool, what string) {
	if !ok {
		panic(what)
	}
}

fn expect_error(failed bool, what string) ! {
	if !failed {
		return error('expected an error: ${what}')
	}
}

fn push_quad(mut tris []neomys.GiTriangle, a [3]f32, b [3]f32, c [3]f32, d [3]f32,
	albedo [3]f32, emission [3]f32) {
	tris << neomys.GiTriangle{
		a:        a
		b:        b
		c:        c
		albedo:   albedo
		emission: emission
	}
	tris << neomys.GiTriangle{
		a:        a
		b:        c
		c:        d
		albedo:   albedo
		emission: emission
	}
}

// A closed cube room of half-extent `half`, two triangles per wall. The -X wall can override the
// base albedo and emission, which lets one fixture be an emissive red wall and another a lit white
// room.
fn make_room(half f32, base_albedo [3]f32, base_emission [3]f32, xmin_albedo [3]f32,
	xmin_emission [3]f32) []neomys.GiTriangle {
	mut tris := []neomys.GiTriangle{}
	h := half
	push_quad(mut tris, [f32(-h), -h, -h]!, [f32(-h), -h, h]!, [f32(-h), h, h]!,
		[f32(-h), h, -h]!, xmin_albedo, xmin_emission)
	push_quad(mut tris, [f32(h), -h, -h]!, [f32(h), h, -h]!, [f32(h), h, h]!, [f32(h), -h, h]!,
		base_albedo, base_emission)
	push_quad(mut tris, [f32(-h), -h, -h]!, [f32(h), -h, -h]!, [f32(h), -h, h]!, [
		f32(-h),
		-h,
		h,
	]!,
		base_albedo, base_emission)
	push_quad(mut tris, [f32(-h), h, -h]!, [f32(-h), h, h]!, [f32(h), h, h]!, [f32(h), h, -h]!,
		base_albedo, base_emission)
	push_quad(mut tris, [f32(-h), -h, -h]!, [f32(-h), h, -h]!, [f32(h), h, -h]!, [
		f32(h),
		-h,
		-h,
	]!,
		base_albedo, base_emission)
	push_quad(mut tris, [f32(-h), -h, h]!, [f32(h), -h, h]!, [f32(h), h, h]!, [
		f32(-h),
		h,
		h,
	]!,
		base_albedo, base_emission)
	return tris
}

// Must match gi_common.glsl: octahedral UV of a texel center to a unit direction.
fn octahedral_direction(texel int) [3]f32 {
	ex := (f32(texel % 8) + 0.5) / 4.0 - 1.0
	ey := (f32(texel / 8) + 0.5) / 4.0 - 1.0
	mut vx := ex
	mut vy := ey
	vz := 1.0 - math.abs(ex) - math.abs(ey)
	if vz < 0.0 {
		old_x := vx
		old_y := vy
		vx = (1.0 - math.abs(old_y)) * if old_x >= 0.0 { f32(1.0) } else { f32(-1.0) }
		vy = (1.0 - math.abs(old_x)) * if old_y >= 0.0 { f32(1.0) } else { f32(-1.0) }
	}
	length := f32(math.sqrt(f64(vx * vx + vy * vy + vz * vz)))
	return [vx / length, vy / length, vz / length]!
}

// Distance from a probe inside the cube to the first wall along a unit direction.
fn room_hit_distance(origin [3]f32, dir [3]f32, half f32) f32 {
	mut best := f32(1e30)
	for axis in 0 .. 3 {
		if math.abs(dir[axis]) > 0.000001 {
			bound := if dir[axis] > 0.0 { half } else { -half }
			t := (bound - origin[axis]) / dir[axis]
			if t > 0.0 && t < best {
				best = t
			}
		}
	}
	return best
}

// Expected mean hit distance and variance for the fixed 64-ray pattern inside the cube.
fn expected_distance_stats(origin [3]f32, half f32) (f32, f32) {
	mut sum := f32(0)
	mut sum_sq := f32(0)
	for texel in 0 .. 64 {
		distance := room_hit_distance(origin, octahedral_direction(texel), half)
		sum += distance
		sum_sq += distance * distance
	}
	mean := sum / 64.0
	variance := f32(math.max(f64(sum_sq / 64.0 - mean * mean), 0.0))
	return mean, variance
}

// Nearest texel to a target direction, so the test does not depend on hard-coded map indices.
fn texel_toward(direction [3]f32) int {
	mut best := 0
	mut best_dot := f32(-2.0)
	for texel in 0 .. 64 {
		d := octahedral_direction(texel)
		dot := d[0] * direction[0] + d[1] * direction[1] + d[2] * direction[2]
		if dot > best_dot {
			best_dot = dot
			best = texel
		}
	}
	return best
}

fn channel_sums(probe neomys.GiProbe) [3]f32 {
	mut sums := [3]f32{}
	for texel in 0 .. 64 {
		for channel in 0 .. 3 {
			sums[channel] += probe.irradiance[texel][channel]
		}
	}
	return sums
}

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
	zero := [f32(0.0), 0.0, 0.0]!
	white := [f32(1.0), 1.0, 1.0]!
	red_emission := [f32(4.0), 0.0, 0.0]!

	// ---- emissive red wall: BVH hits, fixed rays, octahedral integration and distance stats ----
	emissive_tris := make_room(1.0, zero, zero, zero, red_emission)
	mut emissive := renderer.create_gi_volume(emissive_tris, neomys.GiVolumeDesc{
		bounds_min: [f32(-1.0), -1.0, -1.0]!
		bounds_max: [f32(1.0), 1.0, 1.0]!
		grid_x:     2
		grid_y:     1
		grid_z:     1
	})!
	defer {
		renderer.destroy_gi_volume(mut emissive) or {}
	}
	expect(emissive.triangle_count == 12, 'two triangles per wall: got ${emissive.triangle_count}')
	expect(emissive.node_count >= 2, 'the CPU builder must produce a BVH: ${emissive.node_count} nodes')
	expect(emissive.probe_count == 2, 'grid 2x1x1 must make 2 probes: ${emissive.probe_count}')
	expect(emissive.max_distance > 0, 'max_distance 0 must resolve to a positive default')

	probes := renderer.read_gi_probes(emissive)!
	expect(probes.len == 2, 'readback returns one record per probe')
	expect(!probes[0].valid && !probes[1].valid, 'new volumes start with unevaluated probes')
	expect(probes[0].mean_distance == 0.0 && probes[0].irradiance[0][0] == 0.0,
		'new volumes start with zeroed probe buffers')

	updated := renderer.update_gi_volume(mut emissive, []neomys.Light{}, 0)!
	expect(updated == 2, 'probe_count 0 must update every probe, got ${updated}')
	after := renderer.read_gi_probes(emissive)!
	expect(after[0].valid && after[1].valid, 'a full update must mark every probe valid')

	// Probe 0 sits at (-0.5, 0, 0) and probe 1 at (+0.5, 0, 0); the walls are at +/-1.
	mean0, variance0 := expected_distance_stats([f32(-0.5), 0.0, 0.0]!, 1.0)
	mean1, variance1 := expected_distance_stats([f32(0.5), 0.0, 0.0]!, 1.0)
	expect(math.abs(after[0].mean_distance - mean0) < 0.001,
		'probe 0 mean distance ${after[0].mean_distance:.4f} must match fixed rays ${mean0:.4f}')
	expect(math.abs(after[0].variance - variance0) < 0.002,
		'probe 0 distance variance ${after[0].variance:.4f} must match ${variance0:.4f}')
	expect(math.abs(after[1].mean_distance - mean1) < 0.001,
		'probe 1 mean distance ${after[1].mean_distance:.4f} must match fixed rays ${mean1:.4f}')
	expect(math.abs(after[1].variance - variance1) < 0.002,
		'probe 1 distance variance ${after[1].variance:.4f} must match ${variance1:.4f}')

	toward_red := texel_toward([f32(-1.0), 0.0, 0.0]!)
	away_from_red := texel_toward([f32(1.0), 0.0, 0.0]!)
	red_texel := after[0].irradiance[toward_red]
	expect(red_texel[0] > 0.1,
		'the red emissive wall must light the -X hemisphere: R=${red_texel[0]}')
	expect(red_texel[1] < 0.0001 && red_texel[2] < 0.0001,
		'the red wall bounce must stay red: ${red_texel}')
	dark_texel := after[0].irradiance[away_from_red]
	expect(dark_texel[0] < 0.0001 && dark_texel[1] < 0.0001 && dark_texel[2] < 0.0001,
		'the +X hemisphere sees only black walls: ${dark_texel}')

	// ---- reset clears data and the update cursor ----
	renderer.reset_gi_volume(mut emissive)!
	reset_probes := renderer.read_gi_probes(emissive)!
	expect(!reset_probes[0].valid && !reset_probes[1].valid, 'reset must invalidate every probe')
	expect(reset_probes[0].irradiance[toward_red][0] == 0.0,
		'reset must clear the probe map')
	expect(reset_probes[0].mean_distance == 0.0 && reset_probes[0].variance == 0.0,
		'reset must clear probe distance metadata')

	// ---- rolling partial updates ----
	expect(renderer.update_gi_volume(mut emissive, []neomys.Light{}, 1)! == 1,
		'one-probe update must update one probe')
	mut partial := renderer.read_gi_probes(emissive)!
	expect(partial[0].valid && !partial[1].valid,
		'partial update must update probe 0 and leave probe 1 invalid')
	expect(renderer.update_gi_volume(mut emissive, []neomys.Light{}, 1)! == 1,
		'second one-probe update must update one probe')
	partial = renderer.read_gi_probes(emissive)!
	expect(partial[0].valid && partial[1].valid, 'second partial update must cover probe 1')

	// Cursor is back at 0. After reset it advances to 1, and a two-probe request wraps around.
	renderer.reset_gi_volume(mut emissive)!
	expect(renderer.update_gi_volume(mut emissive, []neomys.Light{}, 1)! == 1, 'cursor step failed')
	expect(renderer.update_gi_volume(mut emissive, []neomys.Light{}, 2)! == 2,
		'requests larger than the grid must clamp to the probe count')
	wrapped := renderer.read_gi_probes(emissive)!
	expect(wrapped[0].valid && wrapped[1].valid && wrapped[0].irradiance[toward_red][0] > 0.1,
		'the wrapped update must evaluate both probes')

	// ---- lit white room: one-bounce direct light, colour, shadow rays and directional lights ----
	lit_tris := make_room(2.0, white, zero, white, zero)
	lit_desc := neomys.GiVolumeDesc{
		bounds_min: [f32(-1.2), -0.2, -0.2]!
		bounds_max: [f32(-0.8), 0.2, 0.2]!
		grid_x:     1
		grid_y:     1
		grid_z:     1
	}
	mut lit := renderer.create_gi_volume(lit_tris, lit_desc)!
	defer {
		renderer.destroy_gi_volume(mut lit) or {}
	}
	// The default trace distance uses the combined box of the probe volume and all scene triangles
	// (the +/-2 room), not just the small probe box: twice sqrt(4^2 + 4^2 + 4^2) ~= 13.856.
	expect(math.abs(f64(lit.max_distance) - 13.856406) < 0.01,
		'default max_distance must cover the whole scene box: ${lit.max_distance}')
	lamp := neomys.point_light([f32(0.0), 0.0, 0.0]!, [f32(1.0), 0.25, 0.25]!, 2.0, 20.0)
	expect(renderer.update_gi_volume(mut lit, [lamp], 0)! == 1, 'lit room update failed')
	lit_probes := renderer.read_gi_probes(lit)!
	expect(lit_probes[0].valid, 'lit room probe must be valid')
	lit_sum := channel_sums(lit_probes[0])
	expect(lit_sum[0] > 0.01, 'a lit white room must bounce light into the probe: ${lit_sum}')
	expect(lit_sum[0] > lit_sum[1] * 2.0,
		'the red-biased lamp must tint the bounced light: ${lit_sum}')
	expect(lit_sum[1] > 0.0 && math.abs(lit_sum[1] - lit_sum[2]) < 0.001,
		'lamp green and blue channels must stay equal: ${lit_sum}')

	// A directional light cannot enter a closed room: every shadow ray hits another wall. Open the
	// -X wall, aim a white sun along +X and check it lights the +X wall and keeps the bounce
	// neutral.
	mut open_tris := []neomys.GiTriangle{}
	for tri in make_room(2.0, white, zero, white, zero)[2..] {
		open_tris << tri
	}
	mut open := renderer.create_gi_volume(open_tris, lit_desc)!
	defer {
		renderer.destroy_gi_volume(mut open) or {}
	}
	directional := neomys.directional_light([f32(1.0), -0.5, 0.0]!, white, 1.0)
	expect(renderer.update_gi_volume(mut open, [directional], 0)! == 1,
		'directional GI update failed')
	dir_probes := renderer.read_gi_probes(open)!
	dir_sum := channel_sums(dir_probes[0])
	expect(dir_sum[0] > 0.01, 'a directional light must bounce into the probe: ${dir_sum}')
	expect(math.abs(dir_sum[0] - dir_sum[1]) < 0.001 && math.abs(dir_sum[1] - dir_sum[2]) < 0.001,
		'a white directional light must produce a neutral bounce: ${dir_sum}')
	plus_x_texel := dir_probes[0].irradiance[texel_toward([f32(1.0), 0.0, 0.0]!)]
	expect(plus_x_texel[0] > 0.05,
		'the +X wall facing the sun must light the +X texel: ${plus_x_texel}')

	// A black closed cube around the lamp blocks every shadow ray, so all bounces become zero.
	mut blocked_tris := make_room(2.0, white, zero, white, zero)
	inner := make_room(0.3, zero, zero, zero, zero)
	for tri in inner {
		blocked_tris << tri
	}
	mut blocked := renderer.create_gi_volume(blocked_tris, lit_desc)!
	expect(renderer.update_gi_volume(mut blocked, [lamp], 0)! == 1, 'blocked room update failed')
	blocked_probes := renderer.read_gi_probes(blocked)!
	expect(blocked_probes[0].valid, 'blocked room probe must be valid')
	blocked_sum := channel_sums(blocked_probes[0])
	expect(blocked_sum[0] < 0.0001 && blocked_sum[1] < 0.0001 && blocked_sum[2] < 0.0001,
		'shadow rays must block the enclosed lamp: ${blocked_sum}')
	expect(blocked_probes[0].mean_distance > 0.0,
		'blocked rays still record hit distances')

	// ---- octahedral solid-angle weights: uniform white emission gives E = pi ----
	white_emission := make_room(1.0, zero, white, zero, white)
	mut uniform := renderer.create_gi_volume(white_emission, neomys.GiVolumeDesc{
		bounds_min: [f32(-0.1), -0.1, -0.1]!
		bounds_max: [f32(0.1), 0.1, 0.1]!
		grid_x:     1
		grid_y:     1
		grid_z:     1
	})!
	defer {
		renderer.destroy_gi_volume(mut uniform) or {}
	}
	expect(renderer.update_gi_volume(mut uniform, []neomys.Light{}, 0)! == 1,
		'uniform emission update failed')
	uniform_probe := renderer.read_gi_probes(uniform)!
	plus_x := texel_toward([f32(1.0), 0.0, 0.0]!)
	pi := f32(math.pi)
	for channel in 0 .. 3 {
		value := uniform_probe[0].irradiance[plus_x][channel]
		// Texel-center quadrature on +X is within 0.6% of pi with true octahedral solid angles; a
		// constant 4*pi/64 weight is off by about 1.66% because texel areas vary.
		expect(math.abs(f64(value - pi)) <= 0.01 * math.pi,
			'uniform white emission on +X must give E = pi: channel ${channel} got ${value}, pi=${pi}')
	}

	// ---- invalid calls and handle lifecycle ----
	mut failed := false
	renderer.create_gi_volume([]neomys.GiTriangle{}, lit_desc) or { failed = true }
	expect_error(failed, 'GI volume with no triangles')!
	failed = false
	renderer.create_gi_volume(lit_tris, neomys.GiVolumeDesc{
		bounds_min: [f32(1.0), 0.0, 0.0]!
		bounds_max: [f32(0.0), 1.0, 1.0]!
		grid_x:     1
		grid_y:     1
		grid_z:     1
	}) or { failed = true }
	expect_error(failed, 'GI volume with inverted bounds')!
	failed = false
	renderer.create_gi_volume(lit_tris, neomys.GiVolumeDesc{
		bounds_min: [f32(-1.0), -1.0, -1.0]!
		bounds_max: [f32(1.0), 1.0, 1.0]!
		grid_x:     0
		grid_y:     1
		grid_z:     1
	}) or { failed = true }
	expect_error(failed, 'GI volume with a zero grid axis')!
	failed = false
	renderer.create_gi_volume(lit_tris, neomys.GiVolumeDesc{
		bounds_min: [f32(-1.0), -1.0, -1.0]!
		bounds_max: [f32(1.0), 1.0, 1.0]!
		grid_x:     65536
		grid_y:     65536
		grid_z:     1
	}) or { failed = true }
	expect_error(failed, 'GI grid probe count overflow')!
	failed = false
	renderer.create_gi_volume(lit_tris, neomys.GiVolumeDesc{
		bounds_min: [f32(-3.0e38), -1.0, -1.0]!
		bounds_max: [f32(3.0e38), 1.0, 1.0]!
		grid_x:     1
		grid_y:     1
		grid_z:     1
	}) or { failed = true }
	expect_error(failed, 'GI volume with a non-finite bounds extent')!
	failed = false
	renderer.update_gi_volume(mut lit, [lamp, lamp, lamp], 0) or { failed = true }
	expect_error(failed, 'more than two GI lights')!
	spot := neomys.spot_light([f32(0.0), 0.0, 0.0]!, [f32(1.0), 0.0, 0.0]!, white, 1.0, 20.0,
		10.0, 20.0)
	failed = false
	renderer.update_gi_volume(mut lit, [spot], 0) or { failed = true }
	expect_error(failed, 'a spot light in a GI update')!

	// Another renderer rejects the handle, and a copy goes stale after the original is destroyed.
	mut other := neomys.create_headless_renderer()!
	defer {
		other.destroy()
	}
	failed = false
	other.read_gi_probes(lit) or { failed = true }
	expect_error(failed, 'another renderer rejecting a GI volume read')!
	mut foreign := lit
	failed = false
	other.update_gi_volume(mut foreign, [], 0) or { failed = true }
	expect_error(failed, 'another renderer rejecting a GI volume update')!
	failed = false
	other.destroy_gi_volume(mut foreign) or { failed = true }
	expect_error(failed, 'another renderer rejecting a GI volume destroy')!
	expect(renderer.read_gi_probes(lit)!.len == 1, 'a foreign destroy must not free the volume')

	mut blocked_copy := blocked
	renderer.destroy_gi_volume(mut blocked)!
	renderer.destroy_gi_volume(mut blocked)!
	failed = false
	renderer.destroy_gi_volume(mut blocked_copy) or { failed = true }
	expect_error(failed, 'destroying a stale GI volume copy')!
	failed = false
	renderer.read_gi_probes(blocked_copy) or { failed = true }
	expect_error(failed, 'reading a stale GI volume copy')!

	// Destroying a renderer releases its live volumes; later calls on the stale handle fail.
	mut owner := neomys.create_headless_renderer()!
	mut owned_volume := owner.create_gi_volume(emissive_tris, neomys.GiVolumeDesc{
		bounds_min: [f32(-0.2), -0.2, -0.2]!
		bounds_max: [f32(0.2), 0.2, 0.2]!
		grid_x:     1
		grid_y:     1
		grid_z:     1
	})!
	owner.destroy()
	failed = false
	owner.destroy_gi_volume(mut owned_volume) or { failed = true }
	expect_error(failed, 'destroy_gi_volume rejects a handle after renderer destroy')!

	println('ok: GI triangles, BVH, probe buffers, trace/integrate shaders, reset, updates and readback')
}
