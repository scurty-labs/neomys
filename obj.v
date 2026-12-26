module neomys

import math
import os
import time

// Minimal OBJ: positions, optional UVs and normals, polygonal faces triangulated as a fan. Material
// names and other statements are ignored; vertices are emitted per face corner, so UV/normal seams
// stay correct without deduplication.
pub fn load_obj(path string) !LitMesh {
	return load_obj_inner(path) or {
		debug_log('OBJ ${path} · ${err}')
		return err
	}
}

fn load_obj_inner(path string) !LitMesh {
	started := time.now()
	text := os.read_file(path)!
	mesh := parse_obj(text)!
	debug_log('OBJ ${path} · ${mesh.vertices.len} vertices · ${mesh.indices.len / 3} triangles · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return mesh
}

// Parses OBJ text into a LitMesh, triangulating polygonal faces as fans. It emits vertices per face
// corner so UV and normal seams stay correct.
pub fn parse_obj(text string) !LitMesh {
	mut positions := [][3]f32{}
	mut uvs := [][2]f32{}
	mut normals := [][3]f32{}
	mut vertices := []LitVertex{}
	mut indices := []u32{}
	for raw in text.split_into_lines() {
		line := raw.trim_space()
		if line.len == 0 || line.starts_with('#') {
			continue
		}
		fields := line.fields()
		if fields.len == 0 {
			continue
		}
		match fields[0] {
			'v' {
				if fields.len < 4 {
					return error('OBJ vertex needs 3 coordinates: ${line}')
				}
				positions << [fields[1].f32(), fields[2].f32(), fields[3].f32()]!
			}
			'vt' {
				if fields.len < 3 {
					return error('OBJ uv needs 2 coordinates: ${line}')
				}
				uvs << [fields[1].f32(), fields[2].f32()]!
			}
			'vn' {
				if fields.len < 4 {
					return error('OBJ normal needs 3 coordinates: ${line}')
				}
				normals << [fields[1].f32(), fields[2].f32(), fields[3].f32()]!
			}
			'f' {
				if fields.len < 4 {
					return error('OBJ face needs at least 3 corners: ${line}')
				}
				mut face := []LitVertex{cap: fields.len - 1}
				mut missing_normal := false
				for token in fields[1..] {
					parts := token.split('/')
					position_index := obj_index(parts[0], positions.len)
					if position_index < 0 {
						return error('OBJ position index out of range: ${token}')
					}
					mut uv := [f32(0), 0]!
					if parts.len > 1 && parts[1] != '' {
						uv_index := obj_index(parts[1], uvs.len)
						if uv_index < 0 {
							return error('OBJ uv index out of range: ${token}')
						}
						uv = uvs[uv_index]
					}
					mut normal := [f32(0), 0, 0]!
					if parts.len > 2 && parts[2] != '' {
						normal_index := obj_index(parts[2], normals.len)
						if normal_index < 0 {
							return error('OBJ normal index out of range: ${token}')
						}
						normal = normals[normal_index]
					} else {
						missing_normal = true
					}
					face << LitVertex{
						pos:    positions[position_index]
						color:  [f32(1.0), 1.0, 1.0, 1.0]!
						uv:     uv
						normal: normal
					}
				}
				if missing_normal && face.len >= 3 {
					normal := face_normal(face[0].pos, face[1].pos, face[2].pos)
					for i in 0 .. face.len {
						mut fixed := face[i]
						fixed.normal = normal
						face[i] = fixed
					}
				}
				base := u32(vertices.len)
				for vertex in face {
					vertices << vertex
				}
				for i in 1 .. face.len - 1 {
					indices << base
					indices << base + u32(i)
					indices << base + u32(i + 1)
				}
			}
			else {}
		}
	}
	if positions.len == 0 {
		return error('OBJ has no positions')
	}
	if vertices.len == 0 || indices.len == 0 {
		return error('OBJ has no faces')
	}
	for index in indices {
		if int(index) >= vertices.len {
			return error('OBJ index ${index} is outside ${vertices.len} vertices')
		}
	}
	return LitMesh{
		vertices: vertices
		indices:  indices
	}
}

// Converts an OBJ one-based or negative index into a zero-based array index. It returns -1 when the
// index is outside the array.
fn obj_index(token string, count int) int {
	if token.len == 0 {
		return 0
	}
	raw := token.int()
	index := if raw > 0 { raw - 1 } else { count + raw }
	if index < 0 || index >= count {
		return -1
	}
	return index
}

// Computes a unit normal from a triangle's counter-clockwise winding. Degenerate faces fall back to
// an upward normal.
fn face_normal(a [3]f32, b [3]f32, c [3]f32) [3]f32 {
	// Outward normal from counter-clockwise winding, matching the renderer's front face.
	e1 := [b[0] - a[0], b[1] - a[1], b[2] - a[2]]!
	e2 := [c[0] - a[0], c[1] - a[1], c[2] - a[2]]!
	normal := [
		e1[1] * e2[2] - e1[2] * e2[1],
		e1[2] * e2[0] - e1[0] * e2[2],
		e1[0] * e2[1] - e1[1] * e2[0],
	]!
	length := f32(math.sqrt(f64(normal[0] * normal[0] + normal[1] * normal[1] +
		normal[2] * normal[2])))
	if length == 0 {
		return [f32(0), 1, 0]!
	}
	return [normal[0] / length, normal[1] / length, normal[2] / length]!
}
