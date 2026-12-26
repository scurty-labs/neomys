module main

import math
import neomys

// Mesh fracture: a cube sliced in half must produce two closed halves with
// correctly oriented interior caps, and recursive fracture must account for
// the whole volume without losing or duplicating material.

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn cube(side f32) neomys.PbrMesh {
	h := side * 0.5
	mut verts := []neomys.PbrVertex{}
	mut indices := []u32{}
	add_quad(mut verts, mut indices, [h, -h, h]!, [h, -h, -h]!, [h, h, -h]!, [h, h, h]!,
		[f32(1.0), 0.0, 0.0]!)
	add_quad(mut verts, mut indices, [-h, -h, -h]!, [-h, -h, h]!, [-h, h, h]!, [-h, h, -h]!,
		[f32(-1.0), 0.0, 0.0]!)
	add_quad(mut verts, mut indices, [-h, h, h]!, [h, h, h]!, [h, h, -h]!, [-h, h, -h]!,
		[f32(0.0), 1.0, 0.0]!)
	add_quad(mut verts, mut indices, [-h, -h, -h]!, [h, -h, -h]!, [h, -h, h]!, [-h, -h, h]!,
		[f32(0.0), -1.0, 0.0]!)
	add_quad(mut verts, mut indices, [-h, -h, h]!, [h, -h, h]!, [h, h, h]!, [-h, h, h]!,
		[f32(0.0), 0.0, 1.0]!)
	add_quad(mut verts, mut indices, [h, -h, -h]!, [-h, -h, -h]!, [-h, h, -h]!, [h, h, -h]!,
		[f32(0.0), 0.0, -1.0]!)
	return neomys.PbrMesh{
		vertices: verts
		indices:  indices
	}
}

fn add_quad(mut verts []neomys.PbrVertex, mut indices []u32, a [3]f32, b [3]f32, c [3]f32,
	d [3]f32, n [3]f32) {
	base := u32(verts.len)
	for p in [a, b, c, d] {
		verts << neomys.PbrVertex{
			pos:    p
			color:  [f32(1.0), 1.0, 1.0, 1.0]!
			uv:     [f32(0.0), 0.0]!
			normal: n
			// Authored mapping, not a tag: UV1 mirrors the position so a cut
			// that rewrites the channel is caught immediately.
			uv1:    [p[0], p[1]]!
		}
	}
	indices << base
	indices << base + 1
	indices << base + 2
	indices << base
	indices << base + 2
	indices << base + 3
}

// Two disjoint cubes: a single plane crosses two separate loops, so each
// half needs two caps. A chaining bug that joins the loops would show up as a
// missing half-cube of volume.
fn double_cube() neomys.PbrMesh {
	a := cube(2.0)
	mut verts := a.vertices.clone()
	mut indices := a.indices.clone()
	base := u32(verts.len)
	for vertex in a.vertices {
		mut lifted := vertex
		lifted.pos = [vertex.pos[0], vertex.pos[1] + 3.0, vertex.pos[2]]!
		verts << lifted
	}
	for index in a.indices {
		indices << base + index
	}
	return neomys.PbrMesh{
		vertices: verts
		indices:  indices
	}
}

fn expect(ok bool, message string) ! {
	if !ok {
		return error(message)
	}
}

fn close(a f32, b f32, tolerance f32) bool {
	return a > b - tolerance && a < b + tolerance
}

// Every shell vertex that survives a cut must still carry the authored UV1
// mapping. A tag stored in UV1 would break this at once.
fn uv1_kept(mesh neomys.PbrMesh) bool {
	for vertex in mesh.vertices {
		if !close(vertex.uv1[0], vertex.pos[0], 0.001)
			|| !close(vertex.uv1[1], vertex.pos[1], 0.001) {
			return false
		}
	}
	return true
}

fn fr_face_normal(a [3]f32, b [3]f32, c [3]f32) [3]f32 {
	u := [b[0] - a[0], b[1] - a[1], b[2] - a[2]]!
	v := [c[0] - a[0], c[1] - a[1], c[2] - a[2]]!
	mut n := [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]]!
	length := f32(math.sqrt(f64(n[0] * n[0] + n[1] * n[1] + n[2] * n[2])))
	if length > 0.000001 {
		n = [n[0] / length, n[1] / length, n[2] / length]!
	}
	return n
}

fn run() ! {
	mesh := cube(2.0)
	expect(neomys.mesh_triangle_count(mesh) == 12, 'cube should have 12 triangles')!
	source_volume := neomys.mesh_volume(mesh)
	expect(close(source_volume, 8.0, 0.01), 'cube volume ${source_volume}, expected 8')!

	// A plane through the centre cuts the cube into two 4-unit halves. The
	// volume check is the cap check: an uncapped half of this cube integrates
	// to 4/3, not 4.
	plane := neomys.fracture_plane([f32(1.0), 0.0, 0.0]!, [f32(0.0), 0.0, 0.0]!)
	half := neomys.slice_mesh(mesh, plane)!
	expect(close(half.front_volume, 4.0, 0.04), 'front half volume ${half.front_volume}, expected 4')!
	expect(close(half.back_volume, 4.0, 0.04), 'back half volume ${half.back_volume}, expected 4')!
	expect(neomys.mesh_triangle_count(half.front_cap) > 0, 'front half has no interior cap')!
	expect(neomys.mesh_triangle_count(half.back_cap) > 0, 'back half has no interior cap')!
	expect(neomys.mesh_triangle_count(half.front) > 0, 'front half has no shell')!
	expect(neomys.mesh_triangle_count(half.back) > 0, 'back half has no shell')!
	expect(uv1_kept(half.front), 'slice rewrote the front shell UV1')!
	expect(uv1_kept(half.back), 'slice rewrote the back shell UV1')!

	// The front half's cut faces point away from the front side (-X); the
	// back half's point along +X. A cap with the wrong winding is invisible
	// from outside the piece.
	for vertex in half.front_cap.vertices {
		n := vertex.normal
		expect(n[0] < -0.999, 'front cap normal ${n.str()} is not -X')!
	}
	for vertex in half.back_cap.vertices {
		n := vertex.normal
		expect(n[0] > 0.999, 'back cap normal ${n.str()} is not +X')!
	}
	// Stored normals can be right while the triangle winding is reversed,
	// and a reversed cap is culled and invisible from outside the piece.
	for t := 0; t + 2 < half.front_cap.indices.len; t += 3 {
		a := half.front_cap.vertices[half.front_cap.indices[t]].pos
		b := half.front_cap.vertices[half.front_cap.indices[t + 1]].pos
		c := half.front_cap.vertices[half.front_cap.indices[t + 2]].pos
		geom := fr_face_normal(a, b, c)
		expect(geom[0] < -0.9, 'front cap triangle ${t / 3} winds toward ${geom.str()}')!
	}
	for t := 0; t + 2 < half.back_cap.indices.len; t += 3 {
		a := half.back_cap.vertices[half.back_cap.indices[t]].pos
		b := half.back_cap.vertices[half.back_cap.indices[t + 1]].pos
		c := half.back_cap.vertices[half.back_cap.indices[t + 2]].pos
		geom := fr_face_normal(a, b, c)
		expect(geom[0] > 0.9, 'back cap triangle ${t / 3} winds toward ${geom.str()}')!
	}

	// Eight cells from the same cube: every triangle of the source belongs to
	// exactly one piece, and the sum of the closed piece volumes equals the
	// source volume.
	pieces := neomys.fracture_mesh(mesh, 8, 0x51ed)
	expect(pieces.len == 8, 'fracture produced ${pieces.len} pieces, expected 8')!
	mut total := f32(0)
	mut frac_total := f32(0)
	mut cap_pieces := 0
	mut min_triangles := 1 << 30
	for piece in pieces {
		total += piece.volume
		frac_total += piece.volume_frac
		tris := neomys.mesh_triangle_count(piece.body) + neomys.mesh_triangle_count(piece.cap)
		if tris < min_triangles {
			min_triangles = tris
		}
		if neomys.mesh_triangle_count(piece.cap) > 0 {
			cap_pieces++
		}
		expect(piece.radius > 0.05, 'piece radius ${piece.radius} is degenerate')!
		expect(piece.volume > 0.001, 'piece volume ${piece.volume} is degenerate')!
		expect(piece.pivot[0] > -1.05 && piece.pivot[0] < 1.05, 'piece pivot escaped the cube')!
		expect(piece.pivot[1] > -1.05 && piece.pivot[1] < 1.05, 'piece pivot escaped the cube')!
		expect(piece.pivot[2] > -1.05 && piece.pivot[2] < 1.05, 'piece pivot escaped the cube')!
	}
	expect(close(total, 8.0, 0.16), 'fractured volume ${total}, expected 8')!
	expect(close(frac_total, 1.0, 0.001), 'volume fractions sum to ${frac_total}')!
	expect(cap_pieces == pieces.len, '${pieces.len - cap_pieces} pieces have no interior cap')!
	expect(min_triangles >= 8, 'smallest piece has only ${min_triangles} triangles')!

	// A cut through two separate components produces two cap loops per half;
	// both must be filled or each half loses a cube's worth of closure.
	pair := double_cube()
	expect(close(neomys.mesh_volume(pair), 16.0, 0.02), 'double cube volume is not 16')!
	two := neomys.slice_mesh(pair, plane)!
	expect(close(two.front_volume, 8.0, 0.05), 'two-loop front volume ${two.front_volume}, expected 8')!
	expect(close(two.back_volume, 8.0, 0.05), 'two-loop back volume ${two.back_volume}, expected 8')!
	expect(neomys.mesh_triangle_count(two.front_cap) >= 4,
		'two-loop cut capped with only ${neomys.mesh_triangle_count(two.front_cap)} triangles')!
	expect(neomys.mesh_triangle_count(two.back_cap) >= 4,
		'two-loop cut back capped with only ${neomys.mesh_triangle_count(two.back_cap)} triangles')!

	// Re-cutting a finished fragment must keep its earlier cut faces tagged as
	// interior. Without the tag surviving the interpolation, an old cap would
	// be relabelled as shell and drawn with hull plating in the middle of the
	// wreck.
	fragment := pieces[0]
	recut_plane := neomys.fracture_plane([f32(0.0), 1.0, 0.0]!, [f32(0.0), fragment.pivot[1], 0.0]!)
	recut := neomys.slice_piece(fragment, recut_plane)!
	expect(neomys.mesh_triangle_count(recut.front_cap) > 0, 're-cut front lost its interior cap')!
	expect(neomys.mesh_triangle_count(recut.back_cap) > 0, 're-cut back lost its interior cap')!
	expect(close(recut.front_volume + recut.back_volume, fragment.volume, 0.02),
		're-cut halves close to ${recut.front_volume + recut.back_volume}, piece is ${fragment.volume}')!
	expect(uv1_kept(recut.front), 're-cut front shell UV1 was rewritten')!
	expect(uv1_kept(recut.back), 're-cut back shell UV1 was rewritten')!

	// The same seed must produce the same cells: debris has to be stable
	// across runs, and a changed RNG stream would change every fragment.
	again := neomys.fracture_mesh(mesh, 8, 0x51ed)
	expect(again.len == pieces.len, 'same seed produced a different piece count')!
	for i, piece in pieces {
		expect(close(piece.volume, again[i].volume, 0.0001), 'piece ${i} volume is not deterministic')!
		expect(close(piece.pivot[0], again[i].pivot[0], 0.0001),
			'piece ${i} pivot is not deterministic')!
	}

	// A plane that misses the mesh must report it instead of returning one
	// empty half that callers would spawn as invisible debris.
	miss := neomys.fracture_plane([f32(1.0), 0.0, 0.0]!, [f32(4.0), 0.0, 0.0]!)
	mut missed := false
	neomys.slice_mesh(mesh, miss) or { missed = true }
	expect(missed, 'a plane outside the mesh did not report a miss')!

	println('fracture: cube -> ${pieces.len} pieces, volume ${total:.3f}/${source_volume:.3f}, caps ${cap_pieces}/${pieces.len}, min ${min_triangles} tris')
}
