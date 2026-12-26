module neomys

import neomys.vulkan

struct SpirvType {
mut:
	kind      string
	width     u32
	count     u32
	component u32
	pointee   u32
	storage   u32
}

// Reads a NUL-terminated string from a SPIR-V word stream. It returns the text and the word index
// after the terminator.
fn spirv_string(words []u32, start int) (string, int) {
	mut bytes := []u8{cap: (words.len - start) * 4}
	mut index := start
	for index < words.len {
		word := words[index]
		for shift in [0, 8, 16, 24] {
			b := u8((word >> shift) & 0xff)
			if b == 0 {
				return bytes.bytestr(), index + 1
			}
			bytes << b
		}
		index++
	}
	return bytes.bytestr(), index
}

// Maps a SPIR-V scalar kind and component count to the engine's vertex format name. Unsupported
// counts return an error.
fn spirv_format(kind string, count u32) !string {
	prefix := if kind == 'int' { 'ivec' } else { 'vec' }
	return match count {
		1 {
			if kind == 'int' { 'int' } else { 'float' }
		}
		2 { '${prefix}2' }
		3 { '${prefix}3' }
		4 { '${prefix}4' }
		else { return error('unsupported vertex input component count ${count}') }
	}
}

// Returns the byte offset for a custom-pipeline vertex location in the fixed vertex contract.
// Locations outside 0..7 are rejected.
fn vertex_attribute_offset(location u32) !u32 {
	return match location {
		0 { u32(0) }
		1 { u32(12) }
		2 { u32(28) }
		3 { u32(0) }
		4 { u32(16) }
		5 { u32(32) }
		6 { u32(48) }
		7 { u32(64) }
		else {
			return error('custom pipeline vertex location ${location} is outside the supported 0..7 contract')
		}
	}
}

// Returns the vertex buffer binding for a custom-pipeline location. Locations 0..2 use binding 0; the
// rest use binding 1.
fn vertex_attribute_binding(location u32) u32 {
	return if location <= 2 { u32(0) } else { u32(1) }
}

// reflect_vertex_inputs reads the vertex entry point's Input variables, their Location decorations
// and scalar/vector types. It is intentionally small: the custom-pipeline contract supports float or
// int scalars/vectors at locations 0..7, which covers the supplied vertex layouts. Built-ins and
// fragment inputs are ignored. The returned attributes are sorted by location.
pub fn reflect_vertex_inputs(words []u32) ![]PipelineAttribute {
	if words.len < 5 || words[0] != 0x07230203 {
		return error('reflect_vertex_inputs: not a SPIR-V module')
	}
	mut locations := map[u32]u32{}
	mut builtins := map[u32]bool{}
	mut types := map[u32]SpirvType{}
	mut variables := map[u32]u32{} // variable id -> pointer type id
	mut vertex_interface := map[u32]bool{}
	mut interface_count := 0

	mut index := 5
	for index < words.len {
		word := words[index]
		count := int(word >> 16)
		opcode := int(word & 0xffff)
		if count == 0 || index + count > words.len {
			return error('reflect_vertex_inputs: malformed instruction at word ${index}')
		}
		match opcode {
			15 { // OpEntryPoint
				if count >= 4 && words[index + 1] == 0 {
					_, after_name := spirv_string(words, index + 3)
					for j in after_name .. index + count {
						vertex_interface[words[j]] = true
						interface_count++
					}
				}
			}
			21 { // OpTypeInt
				if count >= 4 {
					types[words[index + 1]] = SpirvType{
						kind:  'int'
						width: words[index + 2]
					}
				}
			}
			22 { // OpTypeFloat
				if count >= 3 {
					types[words[index + 1]] = SpirvType{
						kind:  'float'
						width: words[index + 2]
					}
				}
			}
			23 { // OpTypeVector
				if count >= 4 {
					types[words[index + 1]] = SpirvType{
						kind:      'vector'
						count:     words[index + 3]
						component: words[index + 2]
					}
				}
			}
			32 { // OpTypePointer
				if count >= 4 {
					types[words[index + 1]] = SpirvType{
						kind:    'pointer'
						storage: words[index + 2]
						pointee: words[index + 3]
					}
				}
			}
			59 { // OpVariable
				if count >= 4 {
					variables[words[index + 2]] = words[index + 1]
				}
			}
			71 { // OpDecorate
				if count >= 4 {
					target := words[index + 1]
					decoration := words[index + 2]
					if decoration == 30 {
						locations[target] = words[index + 3]
					} else if decoration == 11 {
						builtins[target] = true
					}
				}
			}
			else {}
		}
		index += count
	}

	mut attributes := []PipelineAttribute{}
	mut seen := map[u32]bool{}
	for variable_id, pointer_id in variables {
		pointer := types[pointer_id] or { continue }
		if pointer.kind != 'pointer' || pointer.storage != 1 { // Input
			continue
		}
		if interface_count > 0 && !vertex_interface[variable_id] {
			continue
		}
		if builtins[variable_id] {
			continue
		}
		location := locations[variable_id] or { continue }
		if seen[location] {
			return error('reflect_vertex_inputs: duplicate vertex location ${location}')
		}
		value := types[pointer.pointee] or {
			return error('reflect_vertex_inputs: missing type for location ${location}')
		}
		mut kind := value.kind
		mut components := value.count
		if kind == 'float' || kind == 'int' {
			components = 1
		} else if kind == 'vector' {
			base := types[value.component] or {
				return error('reflect_vertex_inputs: missing vector component type at location ${location}')
			}
			kind = base.kind
			components = value.count
		}
		if value.width != 0 && value.width != 32 {
			return error('reflect_vertex_inputs: only 32-bit vertex components are supported')
		}
		format := spirv_format(kind, components)!
		seen[location] = true
		attributes << PipelineAttribute{
			location: location
			binding:  vertex_attribute_binding(location)
			format:   format
			offset:   vertex_attribute_offset(location)!
		}
	}
	attributes.sort_with_compare(fn (a &PipelineAttribute, b &PipelineAttribute) int {
		if a.location < b.location {
			return -1
		}
		if a.location > b.location {
			return 1
		}
		return 0
	})
	if attributes.len == 0 {
		return error('reflect_vertex_inputs: vertex entry point has no supported Input variables')
	}
	return attributes
}

// Maps a reflected format name to a Vulkan vertex format. It is the last step before building the
// pipeline's input state.
fn spirv_vertex_format(format string) !vulkan.Format {
	return match format {
		'float' { .r32_sfloat }
		'vec2' { .r32_g32_sfloat }
		'vec3' { .r32_g32_b32_sfloat }
		'vec4' { .r32_g32_b32_a32_sfloat }
		'int' { .r32_sint }
		'ivec2' { .r32_g32_sint }
		'ivec3' { .r32_g32_b32_sint }
		'ivec4' { .r32_g32_b32_a32_sint }
		else { return error('unsupported vertex input format ${format}') }
	}
}
