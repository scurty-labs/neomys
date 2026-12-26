module neomys

import math

// ============================================================================
// Mesh fracture
//
// A plane cuts a triangle mesh into two closed halves. Every cut triangle is
// clipped by the plane; the resulting cut segments are chained into ordered
// loops and ear-clipped into interior caps, so each half stays watertight —
// the caps are what stop a wrecked hull from showing the hollow inside of its
// plating.
//
// Caps are kept in a separate mesh from the shell: the game draws the shell
// with the hull material and the caps with a dark, rough interior material.
// During recursive fracture the two are re-joined with an explicit tag beside
// every vertex, so a later slice can cut through an earlier cap and still
// classify every triangle correctly. Tags are a separate array, not a UV
// channel: fracturing a mesh leaves its UV0 and UV1 exactly as authored.
//
// Everything is deterministic: fracture_mesh takes a seed and uses its own
// 31-bit LCG stream, so the same mesh and seed produce identical pieces.
// ============================================================================

// Half-space used for a cut: the "front" side satisfies
// dot(normal, point) >= offset.
pub struct FracturePlane {
pub:
	normal [3]f32
	offset f32
}

// SliceResult holds both halves of a sliced PBR mesh. The shell meshes use the source material and
// the cap meshes close the interior with the interior material; each half also reports its volume.
pub struct SliceResult {
pub:
	// Shell triangles only, ready to draw with the source material.
	front PbrMesh
	back  PbrMesh
	// Interior caps only, ready to draw with the interior material.
	front_cap PbrMesh
	back_cap  PbrMesh
	// Signed-closed volumes of each half (caps included), in mesh units cubed.
	front_volume f32
	back_volume  f32
}

// FracturePiece is one shard from fracture_mesh: shell body, interior cap, volume centroid pivot,
// bounding radius, volume and share of the source volume.
pub struct FracturePiece {
pub:
	body        PbrMesh
	cap         PbrMesh
	pivot       [3]f32
	radius      f32
	volume      f32
	volume_frac f32
}

// A plane through `point`. The normal is normalised; a zero normal is rejected
// by slice_mesh. Keeping the normal unit means `offset` is a distance, not a
// scale-dependent value.
pub fn fracture_plane(normal [3]f32, point [3]f32) FracturePlane {
	length := fr_len(normal)
	if length < 0.000001 {
		return FracturePlane{
			normal: normal
			offset: 0
		}
	}
	n := fr_norm(normal)
	return FracturePlane{
		normal: n
		offset: fr_dot(n, point)
	}
}

// Closed volume of a mesh, from the divergence theorem. Useful for tests and
// for checking that caps actually close a piece.
pub fn mesh_volume(mesh PbrMesh) f32 {
	return fr_absf(fr_mass(mesh).volume)
}

// Returns the number of triangles in a PBR mesh. Useful for budgeting fracture work and for tests
// that need to compare mesh complexity without walking the index buffer.
pub fn mesh_triangle_count(mesh PbrMesh) int {
	return mesh.indices.len / 3
}

// Cuts `mesh` with `plane` and returns both halves with their caps. Fails when
// the plane does not cross the mesh, which lets recursive callers retry with a
// different plane instead of silently producing an empty piece.
pub fn slice_mesh(mesh PbrMesh, plane FracturePlane) !SliceResult {
	if mesh.indices.len < 3 || mesh.vertices.len == 0 {
		return error('slice_mesh needs a non-empty mesh')
	}
	length := fr_len(plane.normal)
	if length < 0.000001 {
		return error('slice_mesh needs a non-zero plane normal')
	}
	return fr_slice_tagged(fr_tag_shell(mesh), fr_norm(plane.normal), plane.offset / length)
}

// Cuts an already-fractured piece with another plane. Unlike slice_mesh, this
// keeps the piece's existing cut faces tagged as interior, so re-cutting a
// fragment can never relabel an earlier cap as hull plating.
pub fn slice_piece(piece FracturePiece, plane FracturePlane) !SliceResult {
	if piece.body.indices.len < 3 || piece.body.vertices.len == 0 {
		return error('slice_piece needs a non-empty piece')
	}
	length := fr_len(plane.normal)
	if length < 0.000001 {
		return error('slice_piece needs a non-zero plane normal')
	}
	return fr_slice_tagged(fr_join(FrSplitMeshes{
		shell:    piece.body
		interior: piece.cap
	}), fr_norm(plane.normal), plane.offset / length)
}

// Splits a mesh into `cells` irregular pieces. Each piece carries its shell,
// its interior cap, a volume centroid to tumble around, a bounding radius and
// its share of the source volume. Convex input yields exactly `cells` pieces;
// a plane that misses (possible on deeply concave input) is retried up to 16
// times before the split is abandoned, so this never loops forever.
pub fn fracture_mesh(mesh PbrMesh, cells int, seed u32) []FracturePiece {
	if cells <= 0 || mesh.indices.len < 3 || mesh.vertices.len == 0 {
		return []
	}
	mut rng := FrRng{
		state: (u64(seed) & u64(0x7fffffff)) ^ u64(0x2545f491)
	}
	mut pieces := []FrSplitMeshes{cap: cells}
	mut stats := []FrStats{cap: cells}
	mut volumes := []f32{cap: cells}
	first := FrSplitMeshes{
		shell: mesh
	}
	first_stats := fr_solid_stats(mesh, PbrMesh{})
	pieces << first
	stats << first_stats
	volumes << fr_absf(first_stats.volume)
	for pieces.len < cells {
		// Always split the largest piece: that keeps the cell sizes even and
		// stops a long thin sliver from consuming every remaining cut.
		mut pick := 0
		for i in 1 .. pieces.len {
			if volumes[i] > volumes[pick] {
				pick = i
			}
		}
		mut split := false
		for _ in 0 .. 16 {
			dir := rng.unit_sphere()
			// A small jitter around the centroid produces irregular cells
			// instead of a neat lattice of identical halves.
			jitter := (rng.unit() - 0.5) * stats[pick].radius * 0.5
			offset := fr_dot(dir, stats[pick].centroid) + jitter
			joined := fr_join(pieces[pick])
			result := fr_slice_tagged(joined, dir, offset) or { continue }
			if result.front.indices.len < 9 || result.back.indices.len < 9 {
				continue
			}
			pieces[pick] = FrSplitMeshes{
				shell:    result.front
				interior: result.front_cap
			}
			volumes[pick] = fr_absf(result.front_volume)
			stats[pick] = fr_solid_stats(result.front, result.front_cap)
			pieces << FrSplitMeshes{
				shell:    result.back
				interior: result.back_cap
			}
			volumes << fr_absf(result.back_volume)
			stats << fr_solid_stats(result.back, result.back_cap)
			split = true
			break
		}
		if !split {
			break
		}
	}
	mut total := f32(0)
	for volume in volumes {
		total += volume
	}
	mut out := []FracturePiece{cap: pieces.len}
	for i, piece in pieces {
		frac := if total > 0 { volumes[i] / total } else { f32(0) }
		out << FracturePiece{
			body:        piece.shell
			cap:         piece.interior
			pivot:       stats[i].centroid
			radius:      stats[i].radius
			volume:      volumes[i]
			volume_frac: frac
		}
	}
	return out
}

// ============================================================================
// Internal representation
// ============================================================================

struct FrSplitMeshes {
	shell    PbrMesh
	interior PbrMesh
}

struct FrStats {
	volume   f32
	centroid [3]f32
	radius   f32
}

struct FrMass {
	volume f32
	// Volume-weighted tetrahedron centroids, summed.
	moment [3]f32
}

struct FrBasis {
	u [3]f32
	v [3]f32
}

struct FrP2 {
	x f32
	y f32
}

struct FrRng {
mut:
	state u64
}

struct FrBuilder {
mut:
	vertices []PbrVertex
	// One tag per vertex: 0 shell, 1 interior cap. Parallel to `vertices`.
	tags    []u8
	indices []u32
}

// A mesh plus its per-vertex interior tags, kept beside the geometry so no
// texture coordinate is borrowed for engine bookkeeping.
struct FrTaggedMesh {
	mesh PbrMesh
	tags []u8
}

struct FrSegment {
	a int
	b int
}

// A cap loop. Kept as a struct rather than a raw [][][3]f32 so appending it to
// the loop list stays a plain struct push.
struct FrLoop {
	points [][3]f32
}

// One triangle's clipped polygons and the cut segment between them. The
// segment is emitted once; the caller collects them and chains them into cap
// loops.
fn fr_clip_triangle(a PbrVertex, b PbrVertex, c PbrVertex, ta u8, tb u8, tc u8, n [3]f32,
	offset f32, mut front FrBuilder, mut back FrBuilder, mut segments [][2][3]f32) {
	verts := [a, b, c]!
	tags := [ta, tb, tc]!
	dist := [fr_dot(n, a.pos) - offset, fr_dot(n, b.pos) - offset, fr_dot(n, c.pos) - offset]!
	mut front_poly := []PbrVertex{cap: 4}
	mut front_tags := []u8{cap: 4}
	mut back_poly := []PbrVertex{cap: 4}
	mut back_tags := []u8{cap: 4}
	mut hits := []PbrVertex{cap: 3}
	for i in 0 .. 3 {
		j := (i + 1) % 3
		di := dist[i]
		dj := dist[j]
		if di >= 0 {
			front_poly << verts[i]
			front_tags << tags[i]
		}
		if di <= 0 {
			back_poly << verts[i]
			back_tags << tags[i]
		}
		if (di > 0 && dj < 0) || (di < 0 && dj > 0) {
			t := di / (di - dj)
			hit := fr_lerp_vertex(verts[i], verts[j], t)
			// An intersection on an existing cap stays interior; one on a
			// shell edge (or a mixed edge) is a fresh cut face, tagged shell.
			hit_tag := tags[i] & tags[j]
			front_poly << hit
			front_tags << hit_tag
			back_poly << hit
			back_tags << hit_tag
			hits << hit
		}
	}
	if front_poly.len >= 3 {
		front.add_polygon(front_poly, front_tags)
	}
	if back_poly.len >= 3 {
		back.add_polygon(back_poly, back_tags)
	}
	if hits.len == 2 {
		segments << [hits[0].pos, hits[1].pos]!
	}
}

// Core tagged-mesh splitter. It clips every triangle, chains the cut segments into loops, caps both
// halves, and splits the result back into shell and interior meshes.
fn fr_slice_tagged(input FrTaggedMesh, n [3]f32, offset f32) !SliceResult {
	mut front := FrBuilder{}
	mut back := FrBuilder{}
	mut segments := [][2][3]f32{}
	mesh := input.mesh
	for i := 0; i + 2 < mesh.indices.len; i += 3 {
		i0 := int(mesh.indices[i])
		i1 := int(mesh.indices[i + 1])
		i2 := int(mesh.indices[i + 2])
		if i0 >= mesh.vertices.len || i1 >= mesh.vertices.len || i2 >= mesh.vertices.len {
			continue
		}
		t0 := if i0 < input.tags.len { input.tags[i0] } else { u8(0) }
		t1 := if i1 < input.tags.len { input.tags[i1] } else { u8(0) }
		t2 := if i2 < input.tags.len { input.tags[i2] } else { u8(0) }
		fr_clip_triangle(mesh.vertices[i0], mesh.vertices[i1], mesh.vertices[i2], t0, t1, t2, n,
			offset, mut front, mut back, mut segments)
	}
	if front.indices.len == 0 || back.indices.len == 0 {
		return error('plane does not intersect the mesh')
	}
	loops := fr_chain_loops(segments, n)
	// The front half faces along -n; the back half along +n.
	fr_cap_mesh(loops, n, true, mut front)
	fr_cap_mesh(loops, n, false, mut back)
	front_split := fr_split_by_tag(front)
	back_split := fr_split_by_tag(back)
	front_stats := fr_solid_stats(front_split.shell, front_split.interior)
	back_stats := fr_solid_stats(back_split.shell, back_split.interior)
	return SliceResult{
		front:        front_split.shell
		back:         back_split.shell
		front_cap:    front_split.interior
		back_cap:     back_split.interior
		front_volume: front_stats.volume
		back_volume:  back_stats.volume
	}
}

// Chains unordered cut segments into ordered loops. A watertight cut through a
// manifold mesh produces exactly two end points per loop; if the segments do
// not chain (non-manifold or numerically ambiguous input), a convex hull of the
// cut points is used instead so the piece is still capped rather than open.
fn fr_chain_loops(segments [][2][3]f32, n [3]f32) []FrLoop {
	mut points := [][3]f32{}
	mut point_index := map[string]int{}
	mut raw := []FrSegment{cap: segments.len}
	mut seen := map[string]bool{}
	for segment in segments {
		a := fr_point_key(segment[0])
		b := fr_point_key(segment[1])
		if a == b {
			continue
		}
		key := if a < b { '${a}|${b}' } else { '${b}|${a}' }
		if key in seen {
			continue
		}
		seen[key] = true
		if a !in point_index {
			point_index[a] = points.len
			points << segment[0]
		}
		if b !in point_index {
			point_index[b] = points.len
			points << segment[1]
		}
		raw << FrSegment{
			a: point_index[a]
			b: point_index[b]
		}
	}
	if raw.len < 3 {
		return [FrLoop{
			points: fr_hull_loop(points, n)
		}]
	}
	mut adj := [][]int{len: points.len}
	for i, segment in raw {
		adj[segment.a] << i
		adj[segment.b] << i
	}
	mut visited := []bool{len: raw.len}
	mut loops := []FrLoop{}
	mut ok := true
	for start in 0 .. raw.len {
		if visited[start] {
			continue
		}
		first := raw[start].a
		mut cur := raw[start].b
		visited[start] = true
		mut chain := []int{cap: raw.len}
		chain << first
		chain << cur
		for chain.len <= raw.len + 1 {
			if cur == first {
				break
			}
			mut next := -1
			for candidate in adj[cur] {
				if !visited[candidate] {
					next = candidate
					break
				}
			}
			if next < 0 {
				ok = false
				break
			}
			visited[next] = true
			other := if raw[next].a == cur { raw[next].b } else { raw[next].a }
			chain << other
			cur = other
		}
		if !ok || cur != first || chain.len < 4 {
			ok = false
			break
		}
		mut loop := [][3]f32{cap: chain.len - 1}
		for i in 0 .. chain.len - 1 {
			loop << points[chain[i]]
		}
		loops << FrLoop{
			points: loop
		}
	}
	if !ok || loops.len == 0 {
		return [FrLoop{
			points: fr_hull_loop(points, n)
		}]
	}
	return loops
}

// Convex hull of the cut points in plane space, as one ordered 3D loop. This is
// the safety net for a cut that cannot be chained; it may overfill a concave
// cross-section, but it always closes the piece.
fn fr_hull_loop(points [][3]f32, n [3]f32) [][3]f32 {
	if points.len < 3 {
		return []
	}
	basis := fr_basis(n)
	mut projected := []FrP2{cap: points.len}
	mut keep := []int{cap: points.len}
	for i, p in points {
		projected << FrP2{
			x: fr_dot(p, basis.u)
			y: fr_dot(p, basis.v)
		}
		keep << i
	}
	// Insertion sort by x then y; the point count is small (a cut loop is
	// tens of points), so this is cheaper and simpler than a comparator sort.
	for i in 1 .. projected.len {
		mut j := i
		for j > 0 && (projected[j - 1].x > projected[j].x
			|| (projected[j - 1].x == projected[j].x && projected[j - 1].y > projected[j].y)) {
			projected[j - 1], projected[j] = projected[j], projected[j - 1]
			keep[j - 1], keep[j] = keep[j], keep[j - 1]
			j--
		}
	}
	mut hull := []int{}
	// Lower hull.
	for i in 0 .. projected.len {
		for hull.len >= 2
			&& fr_cross2(projected[hull[hull.len - 2]], projected[hull[hull.len - 1]],
				projected[i]) <= 0.000000001 {
			hull.delete(hull.len - 1)
		}
		hull << i
	}
	// Upper hull.
	lower := hull.len + 1
	for i := projected.len - 2; i >= 0; i-- {
		for hull.len >= lower
			&& fr_cross2(projected[hull[hull.len - 2]], projected[hull[hull.len - 1]],
				projected[i]) <= 0.000000001 {
			hull.delete(hull.len - 1)
		}
		hull << i
	}
	if hull.len > 1 {
		hull.delete(hull.len - 1)
	}
	if hull.len < 3 {
		return []
	}
	mut loop := [][3]f32{cap: hull.len}
	for i in hull {
		loop << points[keep[i]]
	}
	if fr_area2(projected, hull) < 0 {
		return fr_reverse3(loop)
	}
	return loop
}

// Builds the interior cap for one side of the cut. `flip` picks the front
// half's outward normal (-n) and reverses the triangle winding.
fn fr_cap_mesh(loops []FrLoop, n [3]f32, flip bool, mut out FrBuilder) {
	if loops.len == 0 {
		return
	}
	basis := fr_basis(n)
	goal := if flip { fr_neg(n) } else { n }
	for item in loops {
		pts := fr_clean_loop(item.points)
		if pts.len < 3 {
			continue
		}
		mut p2 := []FrP2{cap: pts.len}
		for p in pts {
			p2 << FrP2{
				x: fr_dot(p, basis.u)
				y: fr_dot(p, basis.v)
			}
		}
		mut ordered := pts.clone()
		if fr_area2(p2, []int{}) < 0 {
			ordered = fr_reverse3(pts)
			p2 = []FrP2{cap: ordered.len}
			for p in ordered {
				p2 << FrP2{
					x: fr_dot(p, basis.u)
					y: fr_dot(p, basis.v)
				}
			}
		}
		tris := fr_ear_clip(p2)
		if tris.len < 3 {
			continue
		}
		base := u32(out.vertices.len)
		for p in ordered {
			out.vertices << PbrVertex{
				pos:    p
				color:  [f32(1.0), 1.0, 1.0, 1.0]!
				uv:     [f32(0.5), 0.5]!
				normal: goal
				uv1:    [f32(0.5), 0.5]!
			}
			out.tags << 1
		}
		for t := 0; t + 2 < tris.len; t += 3 {
			a := base + u32(tris[t])
			b := base + u32(tris[t + 1])
			c := base + u32(tris[t + 2])
			if flip {
				out.indices << a
				out.indices << c
				out.indices << b
			} else {
				out.indices << a
				out.indices << b
				out.indices << c
			}
		}
	}
}

// Ear clipping in plane space. Returns CCW triangle indices into `p2`. If the
// polygon defeats the ear test (self-intersection from numerical drift), the
// whole polygon falls back to a fan, so the caller never gets a partial cap.
fn fr_ear_clip(p2 []FrP2) []int {
	n := p2.len
	if n < 3 {
		return []
	}
	mut idx := []int{len: n}
	for i in 0 .. n {
		idx[i] = i
	}
	mut tris := []int{cap: (n - 2) * 3}
	mut guard := 0
	for idx.len > 3 && guard < n * n + 16 {
		guard++
		mut clipped := false
		for i in 0 .. idx.len {
			prev := (i + idx.len - 1) % idx.len
			next := (i + 1) % idx.len
			a := p2[idx[prev]]
			b := p2[idx[i]]
			c := p2[idx[next]]
			if fr_cross2(a, b, c) <= 0.000000001 {
				continue
			}
			mut contains := false
			for j in 0 .. idx.len {
				if j == prev || j == i || j == next {
					continue
				}
				if fr_point_in_tri(p2[idx[j]], a, b, c) {
					contains = true
					break
				}
			}
			if contains {
				continue
			}
			tris << idx[prev]
			tris << idx[i]
			tris << idx[next]
			idx.delete(i)
			clipped = true
			break
		}
		if !clipped {
			break
		}
	}
	if idx.len == 3 {
		tris << idx[0]
		tris << idx[1]
		tris << idx[2]
		return tris
	}
	// Ear clipping failed part-way: discard the partial result and fan the
	// entire polygon instead.
	mut fan := []int{cap: (n - 2) * 3}
	for i := 1; i < n - 1; i++ {
		fan << 0
		fan << i
		fan << i + 1
	}
	return fan
}

// Reports whether a plane-space point lies inside a triangle, including its edges. Ear clipping uses
// this to reject a candidate ear that contains another loop vertex.
fn fr_point_in_tri(p FrP2, a FrP2, b FrP2, c FrP2) bool {
	d1 := fr_cross2(a, b, p)
	d2 := fr_cross2(b, c, p)
	d3 := fr_cross2(c, a, p)
	has_neg := d1 < -0.000000001 || d2 < -0.000000001 || d3 < -0.000000001
	has_pos := d1 > 0.000000001 || d2 > 0.000000001 || d3 > 0.000000001
	return !(has_neg && has_pos)
}

// Splits a clipped builder into shell and interior meshes by the explicit
// vertex tag. A triangle is interior only when all three vertices carry it: a
// triangle that mixes a cap vertex with a shell vertex could otherwise be
// misfiled by vertex order. Triangles are copied whole, so each output mesh
// owns its vertices.
fn fr_split_by_tag(builder FrBuilder) FrSplitMeshes {
	mut shell := FrBuilder{}
	mut interior := FrBuilder{}
	mesh := builder.mesh()
	for t := 0; t + 2 < mesh.indices.len; t += 3 {
		i0 := int(mesh.indices[t])
		i1 := int(mesh.indices[t + 1])
		i2 := int(mesh.indices[t + 2])
		if i0 >= mesh.vertices.len || i1 >= mesh.vertices.len || i2 >= mesh.vertices.len {
			continue
		}
		if i0 >= builder.tags.len || i1 >= builder.tags.len || i2 >= builder.tags.len {
			continue
		}
		interior_tri := builder.tags[i0] > 0 && builder.tags[i1] > 0 && builder.tags[i2] > 0
		if interior_tri {
			base := u32(interior.vertices.len)
			interior.vertices << mesh.vertices[i0]
			interior.vertices << mesh.vertices[i1]
			interior.vertices << mesh.vertices[i2]
			interior.indices << base
			interior.indices << base + 1
			interior.indices << base + 2
		} else {
			base := u32(shell.vertices.len)
			shell.vertices << mesh.vertices[i0]
			shell.vertices << mesh.vertices[i1]
			shell.vertices << mesh.vertices[i2]
			shell.indices << base
			shell.indices << base + 1
			shell.indices << base + 2
		}
	}
	return FrSplitMeshes{
		shell:    shell.mesh()
		interior: interior.mesh()
	}
}

// Re-joins a piece for another cut, tagging shell vertices 0 and interior
// vertices 1 beside the geometry. Vertex data, including both UV sets, is
// copied untouched.
fn fr_join(piece FrSplitMeshes) FrTaggedMesh {
	mut builder := FrBuilder{}
	for vertex in piece.shell.vertices {
		builder.vertices << vertex
		builder.tags << 0
	}
	builder.indices << piece.shell.indices
	base := u32(builder.vertices.len)
	for vertex in piece.interior.vertices {
		builder.vertices << vertex
		builder.tags << 1
	}
	for index in piece.interior.indices {
		builder.indices << base + index
	}
	return builder.tagged()
}

// Converts a plain shell mesh into the tagged form used by the splitter. Every source vertex starts as
// hull plating (tag 0); existing cap tags are added later by fr_join.
fn fr_tag_shell(mesh PbrMesh) FrTaggedMesh {
	mut builder := FrBuilder{}
	for vertex in mesh.vertices {
		builder.vertices << vertex
		builder.tags << 0
	}
	builder.indices << mesh.indices
	return builder.tagged()
}

// Combines shell and cap geometry into one solid's volume, centroid and bounding radius. The centroid
// uses the volume moment when possible and falls back to the vertex average for open or degenerate
// meshes, so a piece still gets a usable tumble pivot.
fn fr_solid_stats(shell PbrMesh, interior PbrMesh) FrStats {
	shell_mass := fr_mass(shell)
	interior_mass := fr_mass(interior)
	volume := shell_mass.volume + interior_mass.volume
	moment := [
		shell_mass.moment[0] + interior_mass.moment[0],
		shell_mass.moment[1] + interior_mass.moment[1],
		shell_mass.moment[2] + interior_mass.moment[2],
	]!
	mut centroid := [f32(0.0), 0.0, 0.0]!
	if fr_absf(volume) > 0.000000001 {
		centroid = [moment[0] / volume, moment[1] / volume, moment[2] / volume]!
	} else {
		mut count := 0
		for vertex in shell.vertices {
			centroid = fr_add(centroid, vertex.pos)
			count++
		}
		for vertex in interior.vertices {
			centroid = fr_add(centroid, vertex.pos)
			count++
		}
		if count > 0 {
			centroid = fr_scale(centroid, 1.0 / f32(count))
		}
	}
	mut radius := f32(0)
	for vertex in shell.vertices {
		d := fr_len(fr_sub(vertex.pos, centroid))
		if d > radius {
			radius = d
		}
	}
	for vertex in interior.vertices {
		d := fr_len(fr_sub(vertex.pos, centroid))
		if d > radius {
			radius = d
		}
	}
	return FrStats{
		volume:   volume
		centroid: centroid
		radius:   radius
	}
}

// Signed volume and volume-weighted tetrahedron moment. A closed, outward-wound
// mesh gives a positive volume; the sign is preserved so the centroid stays
// correct even for a mesh with inverted winding.
fn fr_mass(mesh PbrMesh) FrMass {
	mut volume := f32(0)
	mut mx := f32(0)
	mut my := f32(0)
	mut mz := f32(0)
	for t := 0; t + 2 < mesh.indices.len; t += 3 {
		i0 := int(mesh.indices[t])
		i1 := int(mesh.indices[t + 1])
		i2 := int(mesh.indices[t + 2])
		if i0 >= mesh.vertices.len || i1 >= mesh.vertices.len || i2 >= mesh.vertices.len {
			continue
		}
		a := mesh.vertices[i0].pos
		b := mesh.vertices[i1].pos
		c := mesh.vertices[i2].pos
		tet := fr_dot(a, fr_cross(b, c)) / 6.0
		volume += tet
		mx += tet * (a[0] + b[0] + c[0]) * 0.25
		my += tet * (a[1] + b[1] + c[1]) * 0.25
		mz += tet * (a[2] + b[2] + c[2]) * 0.25
	}
	return FrMass{
		volume: volume
		moment: [mx, my, mz]!
	}
}

// Appends a convex polygon as a triangle fan and copies its per-vertex tags. This is the single write
// path for clipped triangles, so the vertex/tag arrays cannot drift apart.
fn (mut b FrBuilder) add_polygon(poly []PbrVertex, tags []u8) {
	if poly.len < 3 {
		return
	}
	// A tag per vertex is an invariant: dropping the polygon here would
	// silently lose a cap from the cut result.
	assert tags.len == poly.len, 'fr: polygon has ${poly.len} vertices but ${tags.len} tags'
	base := u32(b.vertices.len)
	for i, vertex in poly {
		b.vertices << vertex
		b.tags << tags[i]
	}
	for i := 1; i < poly.len - 1; i++ {
		b.indices << base
		b.indices << base + u32(i)
		b.indices << base + u32(i + 1)
	}
}

// Returns the builder's geometry as a plain PbrMesh without the tag array. Use this for drawable
// shell or cap output where tags are no longer needed.
fn (b &FrBuilder) mesh() PbrMesh {
	return PbrMesh{
		vertices: b.vertices
		indices:  b.indices
	}
}

// Returns the builder's geometry together with a copy of its per-vertex tags. The copy lets the
// builder be reused or dropped while the tagged mesh keeps a stable tag array.
fn (b &FrBuilder) tagged() FrTaggedMesh {
	return FrTaggedMesh{
		mesh: b.mesh()
		tags: b.tags.clone()
	}
}

// Interpolates every vertex attribute at a cut edge, including normals and both UV sets.
fn fr_lerp_vertex(a PbrVertex, b PbrVertex, t f32) PbrVertex {
	return PbrVertex{
		pos:    fr_lerp3(a.pos, b.pos, t)
		color:  [a.color[0] + (b.color[0] - a.color[0]) * t,
			a.color[1] + (b.color[1] - a.color[1]) * t, a.color[2] + (b.color[2] - a.color[2]) * t,
			a.color[3] + (b.color[3] - a.color[3]) * t]!
		uv:     [a.uv[0] + (b.uv[0] - a.uv[0]) * t, a.uv[1] + (b.uv[1] - a.uv[1]) * t]!
		normal: fr_norm(fr_lerp3(a.normal, b.normal, t))
		uv1:    [a.uv1[0] + (b.uv1[0] - a.uv1[0]) * t, a.uv1[1] + (b.uv1[1] - a.uv1[1]) * t]!
	}
}

// Removes consecutive duplicate points and a repeated closing point from a cap loop. Cleaning before
// triangulation prevents zero-area ears from numerical noise.
fn fr_clean_loop(raw [][3]f32) [][3]f32 {
	mut out := [][3]f32{cap: raw.len}
	for p in raw {
		if out.len == 0 || fr_len(fr_sub(out[out.len - 1], p)) > 0.000001 {
			out << p
		}
	}
	if out.len > 1 && fr_len(fr_sub(out[0], out[out.len - 1])) <= 0.000001 {
		out.delete_last()
	}
	return out
}

// Returns a loop in reverse order. Reversing a cap loop flips its winding so the generated cap faces
// outward on the correct side of the cut.
fn fr_reverse3(a [][3]f32) [][3]f32 {
	mut out := [][3]f32{cap: a.len}
	for i := a.len - 1; i >= 0; i-- {
		out << a[i]
	}
	return out
}

// Signed area of a projected polygon. Passing an optional index list lets the
// hull reuse the projected points.
fn fr_area2(points []FrP2, order []int) f32 {
	if points.len < 3 {
		return 0
	}
	mut area := f32(0)
	if order.len == 0 {
		for i in 0 .. points.len {
			j := (i + 1) % points.len
			area += points[i].x * points[j].y - points[j].x * points[i].y
		}
	} else {
		for i in 0 .. order.len {
			j := (i + 1) % order.len
			area += points[order[i]].x * points[order[j]].y - points[order[j]].x * points[order[i]].y
		}
	}
	return area * 0.5
}

// 2D cross product of the vectors AB and BC. Its sign gives the turn direction used by ear clipping
// and convex-hull tests.
fn fr_cross2(a FrP2, b FrP2, c FrP2) f32 {
	return (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
}

// Builds an orthonormal 2D basis for the cut plane. Projecting cap points into this basis turns the
// 3D triangulation into a stable 2D ear-clipping problem.
fn fr_basis(n [3]f32) FrBasis {
	helper := if fr_absf(n[0]) < 0.9 {
		[f32(1.0), 0.0, 0.0]!
	} else {
		[f32(0.0), 1.0, 0.0]!
	}
	u := fr_norm(fr_cross(helper, n))
	v := fr_cross(n, u)
	return FrBasis{
		u: u
		v: v
	}
}

// Quantises a cut point into a string key. Matching endpoints from adjacent triangles share a key,
// which is how unordered cut segments are chained into loops.
fn fr_point_key(p [3]f32) string {
	return '${int(math.round(f64(p[0]) * 10000.0))},${int(math.round(f64(p[1]) * 10000.0))},${int(math.round(f64(p[2]) * 10000.0))}'
}

// 31-bit LCG. The state and the product both stay inside 63 bits, so the
// sequence is identical with or without V's overflow checks. A 31-bit stream
// is plenty for picking cut-plane directions.
fn (mut r FrRng) next() u64 {
	r.state = (r.state * u64(1103515245) + u64(12345)) & u64(0x7fffffff)
	return r.state
}

// Returns the next random value in [0, 1). Fracture uses it for jittered cut offsets and directions.
fn (mut r FrRng) unit() f32 {
	return f32(r.next()) / 2147483648.0
}

// Returns a uniformly distributed direction on the unit sphere. Random cut directions keep fracture
// cells irregular instead of producing one repeated split axis.
fn (mut r FrRng) unit_sphere() [3]f32 {
	z := 2.0 * r.unit() - 1.0
	angle := 6.283185307 * r.unit()
	radius := f32(math.sqrt(f64(fr_maxf(0.0, 1.0 - z * z))))
	return [radius * f32(math.cos(f64(angle))), radius * f32(math.sin(f64(angle))), z]!
}

// Linear interpolation between two 3D points. Used for cut-edge positions and centroid blending.
fn fr_lerp3(a [3]f32, b [3]f32, t f32) [3]f32 {
	return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t]!
}

// Adds two 3D vectors. Kept local so fracture math does not depend on a larger vector module.
fn fr_add(a [3]f32, b [3]f32) [3]f32 {
	return [a[0] + b[0], a[1] + b[1], a[2] + b[2]]!
}

// Subtracts one 3D vector from another. Used for edge vectors, distances and centroid offsets.
fn fr_sub(a [3]f32, b [3]f32) [3]f32 {
	return [a[0] - b[0], a[1] - b[1], a[2] - b[2]]!
}

// Multiplies a 3D vector by a scalar. Used to normalise accumulated sums such as vertex averages.
fn fr_scale(a [3]f32, s f32) [3]f32 {
	return [a[0] * s, a[1] * s, a[2] * s]!
}

// Negates a 3D vector. Used to face the front cap along the opposite side of the cut plane.
fn fr_neg(a [3]f32) [3]f32 {
	return [-a[0], -a[1], -a[2]]!
}

// Dot product of two 3D vectors. It drives plane distances, projections and volume moments.
fn fr_dot(a [3]f32, b [3]f32) f32 {
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

// Cross product of two 3D vectors. Used for plane bases, polygon normals and tetrahedron volumes.
fn fr_cross(a [3]f32, b [3]f32) [3]f32 {
	return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]!
}

// Length of a 3D vector. Fracture uses it for plane normalisation and bounding radii.
fn fr_len(a [3]f32) f32 {
	return f32(math.sqrt(f64(a[0] * a[0] + a[1] * a[1] + a[2] * a[2])))
}

// Normalises a 3D vector, returning +Z for a near-zero input. The fallback keeps a degenerate cut
// plane from producing NaNs.
fn fr_norm(a [3]f32) [3]f32 {
	length := fr_len(a)
	if length < 0.000000001 {
		return [f32(0.0), 0.0, 1.0]!
	}
	return [a[0] / length, a[1] / length, a[2] / length]!
}

// Absolute value of a float. Used for volume magnitudes and tolerance checks.
fn fr_absf(v f32) f32 {
	return if v < 0 { -v } else { v }
}

// Larger of two floats. Used to clamp the sphere-sample radius before the square root.
fn fr_maxf(a f32, b f32) f32 {
	return if a > b { a } else { b }
}
