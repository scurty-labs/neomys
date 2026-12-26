module neomys

import os
import time

// Material data parsed from an MTL file. Texture fields are basenames; resolve them against the OBJ
// directory before loading. The map names are kept separate from the material factors so a caller
// can bind combined ORM or neutral maps without re-parsing the MTL. metal_rough_map holds a single
// combined ORM map when the MTL has one map or map_Pr and map_Pm name the same file. It is empty
// when roughness_map and metallic_map name separate files to pack into ORM at load.
pub struct ObjMaterial {
pub mut:
	base_color      [4]f32 = [f32(1), 1, 1, 1]!
	metallic        f32    = 0.0
	roughness       f32    = 1.0
	emissive        [3]f32 = [f32(0), 0, 0]!
	base_color_map  string
	normal_map      string
	metal_rough_map string
	roughness_map   string
	metallic_map    string
	occlusion_map   string
	emissive_map    string
}

// One drawable material group of an OBJ. `texture` is the map_Kd basename from the MTL (empty when
// the material has no diffuse map); `desc` carries the remaining PBR factors and map basenames.
pub struct ObjPart {
pub:
	material string
	texture  string
	desc     ObjMaterial
	mesh     LitMesh
}

// Converts this OBJ part's lit mesh to a PBR mesh. Use it before uploading the part through the
// PBR path; tangents are derived in the shader.
pub fn (part &ObjPart) pbr_mesh() PbrMesh {
	return pbr_mesh_from_lit(part.mesh)
}

// Builds a MaterialDesc from the OBJ material factors. Texture maps are resolved separately, so
// callers can bind their own ORM or neutral maps.
pub fn (material &ObjMaterial) material_desc() MaterialDesc {
	return MaterialDesc{
		base_color: material.base_color
		metallic:   material.metallic
		roughness:  material.roughness
		emissive:   material.emissive
	}
}

// ObjModel is a parsed OBJ file as drawable material groups. Each ObjPart keeps its material
// name, diffuse map basename and lit mesh.
pub struct ObjModel {
pub:
	parts []ObjPart
}

// Loads an OBJ and its mtllib MTL files, preserving usemtl groups. Unlike load_obj this keeps the
// material names and diffuse texture basenames the scene needs to bind the right atlas.
pub fn load_obj_model(path string) !ObjModel {
	return load_obj_model_inner(path) or {
		debug_log('OBJ ${path} · ${err}')
		return err
	}
}

fn load_obj_model_inner(path string) !ObjModel {
	started := time.now()
	text := os.read_file(path)!
	mut mtl_text := ''
	mut missing_mtl := []string{}
	for raw in text.split_into_lines() {
		line := raw.trim_space()
		if !line.starts_with('mtllib ') {
			continue
		}
		for name in line.fields()[1..] {
			mtl_path := os.join_path(os.dir(path), name)
			if os.exists(mtl_path) {
				mtl_text += os.read_file(mtl_path)! + '\n'
			} else {
				missing_mtl << mtl_path
			}
		}
	}
	for mtl_path in missing_mtl {
		debug_log('OBJ ${path} · missing material file ${mtl_path}')
	}
	model := parse_obj_model(text, mtl_text)!
	mut vertices := 0
	mut indices := 0
	for part in model.parts {
		vertices += part.mesh.vertices.len
		indices += part.mesh.indices.len
	}
	debug_log('OBJ model ${path} · ${model.parts.len} parts · ${vertices} vertices · ${indices / 3} triangles · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return model
}

// Parses an OBJ plus the concatenated MTL text. Exposed for tests and for callers that already have
// the material text; load_obj_model handles the file plumbing.
pub fn parse_obj_model(text string, mtl_text string) !ObjModel {
	materials := parse_mtl_materials(mtl_text)
	mut positions := [][3]f32{}
	mut uvs := [][2]f32{}
	mut normals := [][3]f32{}
	mut groups := []ObjBuildGroup{}
	mut group_index := map[string]int{}
	mut current := -1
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
			'usemtl' {
				if fields.len < 2 {
					return error('OBJ usemtl needs a material name: ${line}')
				}
				name := fields[1..].join(' ')
				if name !in group_index {
					group_index[name] = groups.len
					groups << ObjBuildGroup{
						material: name
					}
				}
				current = group_index[name]
			}
			'f' {
				if fields.len < 4 {
					return error('OBJ face needs at least 3 corners: ${line}')
				}
				if current < 0 {
					if '' !in group_index {
						group_index[''] = groups.len
						groups << ObjBuildGroup{}
					}
					current = group_index['']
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
						// Blender's OBJ UV origin is bottom-left; create_texture uploads top row
						// first, so flip v while loading instead of flipping every texture.
						uv = [uvs[uv_index][0], 1.0 - uvs[uv_index][1]]!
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
				group := groups[current]
				base := u32(group.vertices.len)
				for vertex in face {
					groups[current].vertices << vertex
				}
				for i in 1 .. face.len - 1 {
					groups[current].indices << base
					groups[current].indices << base + u32(i)
					groups[current].indices << base + u32(i + 1)
				}
			}
			else {}
		}
	}
	if positions.len == 0 {
		return error('OBJ has no positions')
	}
	mut parts := []ObjPart{cap: groups.len}
	for group in groups {
		if group.vertices.len == 0 || group.indices.len == 0 {
			continue
		}
		for index in group.indices {
			if int(index) >= group.vertices.len {
				return error('OBJ index ${index} is outside ${group.vertices.len} vertices')
			}
		}
		material := materials[group.material] or { ObjMaterial{} }
		parts << ObjPart{
			material: group.material
			texture:  material.base_color_map
			desc:     material
			mesh:     LitMesh{
				vertices: group.vertices
				indices:  group.indices
			}
		}
	}
	if parts.len == 0 {
		return error('OBJ has no material groups with faces')
	}
	return ObjModel{
		parts: parts
	}
}

struct ObjBuildGroup {
mut:
	material string
	vertices []LitVertex
	indices  []u32
}

// Parses MTL statements into material records keyed by name. It accepts the PBR and map fields this
// renderer supports and ignores unknown lines.
fn parse_mtl_materials(text string) map[string]ObjMaterial {
	mut materials := map[string]ObjMaterial{}
	mut current_name := ''
	mut current := ObjMaterial{}
	for raw in text.split_into_lines() {
		line := raw.trim_space()
		if line.len == 0 || line.starts_with('#') {
			continue
		}
		fields := line.fields()
		if fields.len < 2 {
			continue
		}
		match fields[0] {
			'newmtl' {
				if current_name.len > 0 {
					finalize_mtl_material(mut current)
					materials[current_name] = current
				}
				current_name = fields[1..].join(' ')
				current = ObjMaterial{}
			}
			'Kd' {
				if fields.len >= 4 {
					alpha := if fields.len >= 5 { fields[4].f32() } else { f32(1.0) }
					current.base_color = [fields[1].f32(), fields[2].f32(), fields[3].f32(), alpha]!
				}
			}
			'Pr' {
				current.roughness = fields[1].f32()
			}
			'Pm' {
				current.metallic = fields[1].f32()
			}
			'Ke' {
				if fields.len >= 4 {
					current.emissive = [fields[1].f32(), fields[2].f32(), fields[3].f32()]!
				}
			}
			'map_Kd' {
				current.base_color_map = texture_basename(fields[fields.len - 1])
			}
			'map_d' {
				if current.base_color_map == '' {
					current.base_color_map = texture_basename(fields[fields.len - 1])
				}
			}
			'map_Pr' {
				current.roughness_map = texture_basename(fields[fields.len - 1])
			}
			'map_Pm' {
				current.metallic_map = texture_basename(fields[fields.len - 1])
			}
			'norm', 'map_Bump' {
				current.normal_map = texture_basename(fields[fields.len - 1])
			}
			'map_Ao' {
				current.occlusion_map = texture_basename(fields[fields.len - 1])
			}
			'map_Ke' {
				current.emissive_map = texture_basename(fields[fields.len - 1])
			}
			else {}
		}
	}
	if current_name.len > 0 {
		finalize_mtl_material(mut current)
		materials[current_name] = current
	}
	return materials
}

// finalize_mtl_material sets the combined ORM alias for one parsed material: a single map_Pr or
// map_Pm, or both naming the same file, becomes metal_rough_map. Two different map names leave it
// empty so the image loader packs them into one ORM texture.
fn finalize_mtl_material(mut material ObjMaterial) {
	if material.roughness_map != '' && material.metallic_map != '' {
		material.metal_rough_map = if material.roughness_map == material.metallic_map {
			material.roughness_map
		} else {
			''
		}
	} else if material.roughness_map != '' {
		material.metal_rough_map = material.roughness_map
	} else if material.metallic_map != '' {
		material.metal_rough_map = material.metallic_map
	}
}

// Returns the final path component of a texture reference. MTL files often use Windows paths or
// relative folders; callers resolve the basename against the OBJ directory.
fn texture_basename(path string) string {
	normalized := path.replace('\\', '/')
	return normalized.split('/').last()
}
