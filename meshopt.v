module neomys

import math

// Decoder for the meshoptimizer codecs used by EXT_meshopt_compression. The format and the
// reference algorithm are from zeux/meshoptimizer (MIT); this port deliberately follows the
// reference decoder so the loading path has no native library or build-time dependency.

const meshopt_header_vertex_v0 = u8(0xa0)
const meshopt_header_vertex_v1 = u8(0xa1)
const meshopt_header_index = u8(0xe1)
const meshopt_header_index_sequence = u8(0xd1)

// Reads one byte from a compressed stream with a bounds check.
// Truncated meshopt data becomes a clear load error instead of an out-of-range read.
fn meshopt_byte(source []u8, offset int) !u8 {
	if offset < 0 || offset >= source.len {
		return error('meshopt: compressed stream is truncated')
	}
	return source[offset]
}

// Returns a bounds-checked slice of a compressed stream.
// The decoder uses it for raw blocks and tail regions.
fn meshopt_slice(source []u8, offset int, length int) ![]u8 {
	if offset < 0 || length < 0 || offset + length > source.len {
		return error('meshopt: compressed stream is truncated')
	}
	return source[offset..offset + length]
}

// Decodes meshoptimizer's zigzag encoding to a signed integer.
// Vertex deltas and index predictors use zigzag values.
fn meshopt_dezig(value u32) int {
	return int(value >> 1) ^ -int(value & 1)
}

// Writes a little-endian 32-bit value into a decoded buffer with a bounds check.
// Index and vertex decoders use it to fill their output.
fn meshopt_write_u32(mut target []u8, offset int, value u32) ! {
	if offset < 0 || offset + 4 > target.len {
		return error('meshopt: decoded stream is truncated')
	}
	target[offset] = u8(value & 0xff)
	target[offset + 1] = u8((value >> 8) & 0xff)
	target[offset + 2] = u8((value >> 16) & 0xff)
	target[offset + 3] = u8((value >> 24) & 0xff)
}

// Writes a little-endian 16-bit value into a decoded buffer with a bounds check.
// The 16-bit index and vertex paths use it.
fn meshopt_write_u16(mut target []u8, offset int, value u16) ! {
	if offset < 0 || offset + 2 > target.len {
		return error('meshopt: decoded stream is truncated')
	}
	target[offset] = u8(value & 0xff)
	target[offset + 1] = u8((value >> 8) & 0xff)
}

// Reads a little-endian 32-bit value from decoded data with a bounds check.
// Filter helpers use it after a block has been reconstructed.
fn meshopt_read_u32(target []u8, offset int) !u32 {
	if offset < 0 || offset + 4 > target.len {
		return error('meshopt: decoded stream is truncated')
	}
	return u32(target[offset]) | (u32(target[offset + 1]) << 8) | (u32(target[offset + 2]) << 16) |
		(u32(target[offset + 3]) << 24)
}

// Reads a little-endian 16-bit value from decoded data with a bounds check.
// The 16-bit vertex and index paths use it.
fn meshopt_read_u16(target []u8, offset int) !u16 {
	if offset < 0 || offset + 2 > target.len {
		return error('meshopt: decoded stream is truncated')
	}
	return u16(target[offset]) | (u16(target[offset + 1]) << 8)
}

// Reads a little-endian 32-bit value and reinterprets it as signed.
// The exponential filter reads its packed float input this way.
fn meshopt_read_i32(target []u8, offset int) !i32 {
	return i32(meshopt_read_u32(target, offset)!)
}

// Decodes one EXT_meshopt_compression buffer view. mode is ATTRIBUTES, TRIANGLES or INDICES;
// filter is NONE or one of the four meshoptimizer attribute filters.
pub fn meshopt_decode_buffer(mode string, filter string, count int, byte_stride int, source []u8) ![]u8 {
	if count < 0 {
		return error('meshopt: negative element count')
	}
	if byte_stride <= 0 {
		return error('meshopt: invalid byteStride')
	}
	if source.len == 0 {
		return error('meshopt: empty compressed stream')
	}
	if mode != 'ATTRIBUTES' && filter != '' && filter != 'NONE' {
		return error('meshopt: filters are only valid for ATTRIBUTES views')
	}
	mut decoded := match mode {
		'ATTRIBUTES' { meshopt_decode_vertex(count, byte_stride, source)! }
		'TRIANGLES' { meshopt_decode_index(count, byte_stride, source)! }
		'INDICES' { meshopt_decode_index_sequence(count, byte_stride, source)! }
		else { return error('meshopt: unsupported mode ${mode}') }
	}
	if filter != '' && filter != 'NONE' {
		match filter {
			'OCTAHEDRAL' { meshopt_filter_octahedral(mut decoded, count, byte_stride)! }
			'QUATERNION' { meshopt_filter_quaternion(mut decoded, count, byte_stride)! }
			'EXPONENTIAL' { meshopt_filter_exponential(mut decoded, count, byte_stride)! }
			'COLOR' { meshopt_filter_color(mut decoded, count, byte_stride)! }
			else { return error('meshopt: unsupported filter ${filter}') }
		}
	}
	return decoded
}

// Decodes an EXT_meshopt_compression vertex attribute stream.
// It handles version 0/1 blocks, channel modes and the delta tail that filters consume.
fn meshopt_decode_vertex(element_count int, byte_stride int, source []u8) ![]u8 {
	header := source[0]
	if header != meshopt_header_vertex_v0 && header != meshopt_header_vertex_v1 {
		return error('meshopt: invalid vertex stream header')
	}
	version := int(header & 0x0f)
	if version > 1 {
		return error('meshopt: unsupported vertex stream version ${version}')
	}
	if version == 1 && byte_stride % 4 != 0 {
		return error('meshopt: version 1 vertex stream needs a four-byte aligned stride')
	}
	mut max_block_elements := (0x2000 / byte_stride) & ~0x0f
	if max_block_elements > 0x100 {
		max_block_elements = 0x100
	}
	if byte_stride % 4 != 0 {
		return error('meshopt: vertex stride must be a multiple of four')
	}
	if max_block_elements <= 0 {
		return error('meshopt: vertex stride is too large')
	}
	tail_size := if version == 0 { byte_stride } else { byte_stride + byte_stride / 4 }
	if source.len < 1 + tail_size {
		return error('meshopt: vertex stream tail is truncated')
	}
	tail_data_offset := source.len - tail_size
	mut temp_data := source[tail_data_offset..tail_data_offset + byte_stride].clone()
	channels := if version == 0 {
		[]u8{}
	} else {
		source[tail_data_offset + byte_stride..tail_data_offset + tail_size].clone()
	}
	header_modes := [[0, 2, 4, 8], [0, 1, 2, 4], [1, 2, 4, 8]]
	mut source_offset := 1
	mut target := []u8{len: element_count * byte_stride}

	mut block_start := 0
	for block_start < element_count {
		block_count := if element_count - block_start < max_block_elements {
			element_count - block_start
		} else {
			max_block_elements
		}
		group_count := ((block_count + 0x0f) & ~0x0f) >> 4
		header_byte_count := ((group_count + 0x03) & ~0x03) >> 2

		control_bits_offset := source_offset
		if version == 1 {
			source_offset += byte_stride / 4
			if control_bits_offset + byte_stride / 4 > source.len {
				return error('meshopt: vertex control stream is truncated')
			}
		}
		mut deltas := []u8{len: max_block_elements * byte_stride}

		for byte in 0 .. byte_stride {
			control_mode := if version == 0 {
				0
			} else {
				int((meshopt_byte(source, control_bits_offset + (byte >> 2))! >>
					((byte & 0x03) << 1)) & 0x03)
			}
			delta_base := byte * block_count
			if control_mode == 2 {
				continue
			}
			if control_mode == 3 {
				raw := meshopt_slice(source, source_offset, block_count)!
				for i in 0 .. block_count {
					deltas[delta_base + i] = raw[i]
				}
				source_offset += block_count
				continue
			}
			header_bits_offset := source_offset
			source_offset += header_byte_count
			if header_bits_offset + header_byte_count > source.len {
				return error('meshopt: vertex block header is truncated')
			}
			for group in 0 .. group_count {
				mode := int((meshopt_byte(source, header_bits_offset + (group >> 2))! >>
					((group & 0x03) << 1)) & 0x03)
				mode_index := if version == 0 { 0 } else { control_mode + 1 }
				mode_bits := header_modes[mode_index][mode]
				delta_offset := delta_base + (group << 4)
				if mode_bits == 0 {
					// all sixteen deltas are zero
				} else if mode_bits == 1 {
					base := source_offset
					source_offset += 2
					if base + 2 > source.len {
						return error('meshopt: vertex bit mask is truncated')
					}
					for m in 0 .. 0x10 {
						shift := m & 0x07
						mut delta := int((meshopt_byte(source, base + (m >> 3))! >> shift) & 0x01)
						if delta == 1 {
							delta = int(meshopt_byte(source, source_offset)!)
							source_offset++
						}
						deltas[delta_offset + m] = u8(delta)
					}
				} else if mode_bits == 2 {
					base := source_offset
					source_offset += 4
					if base + 4 > source.len {
						return error('meshopt: vertex bit mask is truncated')
					}
					for m in 0 .. 0x10 {
						shift := 6 - ((m & 0x03) << 1)
						mut delta := int((meshopt_byte(source, base + (m >> 2))! >> shift) & 0x03)
						if delta == 3 {
							delta = int(meshopt_byte(source, source_offset)!)
							source_offset++
						}
						deltas[delta_offset + m] = u8(delta)
					}
				} else if mode_bits == 4 {
					base := source_offset
					source_offset += 8
					if base + 8 > source.len {
						return error('meshopt: vertex bit mask is truncated')
					}
					for m in 0 .. 0x10 {
						shift := 4 - ((m & 0x01) << 2)
						mut delta := int((meshopt_byte(source, base + (m >> 1))! >> shift) & 0x0f)
						if delta == 0x0f {
							delta = int(meshopt_byte(source, source_offset)!)
							source_offset++
						}
						deltas[delta_offset + m] = u8(delta)
					}
				} else {
					raw := meshopt_slice(source, source_offset, 0x10)!
					source_offset += 0x10
					for m in 0 .. 0x10 {
						deltas[delta_offset + m] = raw[m]
					}
				}
			}
		}

		for element in 0 .. block_count {
			for byte_group := 0; byte_group < byte_stride; byte_group += 4 {
				channel_mode := if version == 0 {
					0
				} else {
					int(channels[byte_group >> 2] & 0x03)
				}
				if channel_mode == 3 {
					return error('meshopt: invalid vertex channel mode')
				}
				if channel_mode == 0 {
					for byte in byte_group .. byte_group + 4 {
						delta := meshopt_dezig(u32(deltas[byte * block_count + element]))
						value := (int(temp_data[byte]) + delta) & 0xff
						temp_data[byte] = u8(value)
						target[(block_start + element) * byte_stride + byte] = u8(value)
					}
				} else if channel_mode == 1 {
					mut byte := byte_group
					for byte < byte_group + 4 {
						low := int(deltas[byte * block_count + element])
						high := int(deltas[(byte + 1) * block_count + element]) << 8
						delta := meshopt_dezig(u32(low | high))
						value := ((int(temp_data[byte]) | (int(temp_data[byte + 1]) << 8)) + delta) &
							0xffff
						temp_data[byte] = u8(value & 0xff)
						temp_data[byte + 1] = u8((value >> 8) & 0xff)
						target[(block_start + element) * byte_stride + byte] = u8(value & 0xff)
						target[(block_start + element) * byte_stride + byte + 1] = u8((value >> 8) &
							0xff)
						byte += 2
					}
				} else {
					byte := byte_group
					delta := u32(deltas[byte * block_count + element]) |
						(u32(deltas[(byte + 1) * block_count + element]) << 8) |
						(u32(deltas[(byte + 2) * block_count + element]) << 16) |
						(u32(deltas[(byte + 3) * block_count + element]) << 24)
					mut value := u32(temp_data[byte]) | (u32(temp_data[byte + 1]) << 8) |
						(u32(temp_data[byte + 2]) << 16) | (u32(temp_data[byte + 3]) << 24)
					rot := int(channels[byte_group >> 2] >> 4)
					rotated := if rot == 0 { delta } else { (delta >> rot) | (delta << (32 - rot)) }
					value ^= rotated
					temp_data[byte] = u8(value & 0xff)
					temp_data[byte + 1] = u8((value >> 8) & 0xff)
					temp_data[byte + 2] = u8((value >> 16) & 0xff)
					temp_data[byte + 3] = u8((value >> 24) & 0xff)
					target[(block_start + element) * byte_stride + byte] = u8(value & 0xff)
					target[(block_start + element) * byte_stride + byte + 1] = u8((value >> 8) &
						0xff)
					target[(block_start + element) * byte_stride + byte + 2] = u8((value >> 16) &
						0xff)
					target[(block_start + element) * byte_stride + byte + 3] = u8((value >> 24) &
						0xff)
				}
			}
		}
		block_start += block_count
	}

	tail_padded := if version == 0 {
		if tail_size > 32 { tail_size } else { 32 }
	} else {
		if tail_size > 24 { tail_size } else { 24 }
	}
	if source_offset != source.len - tail_padded {
		return error('meshopt: vertex stream size does not match its tail')
	}
	return target
}

struct MeshoptFifo {
mut:
	data   []u32
	offset int
}

// Reads the n-th most recent value from the ring buffer.
// Triangle decoding uses it to predict an index from the edge or vertex FIFO.
fn (mut fifo MeshoptFifo) read(n int) u32 {
	return fifo.data[(fifo.offset - 1 - n) & (fifo.data.len - 1)]
}

// Pushes a value into the ring buffer and advances the write cursor.
// The triangle decoder updates its edge and vertex FIFOs after each triangle.
fn (mut fifo MeshoptFifo) push(value u32) {
	fifo.data[fifo.offset] = value
	fifo.offset = (fifo.offset + 1) & (fifo.data.len - 1)
}

// Decodes an EXT_meshopt_compression triangle index stream.
// It reconstructs triangles from edge/vertex FIFOs and writes 16- or 32-bit indices.
fn meshopt_decode_index(index_count int, byte_stride int, source []u8) ![]u8 {
	if source[0] != meshopt_header_index {
		return error('meshopt: invalid index stream header')
	}
	if index_count % 3 != 0 {
		return error('meshopt: triangle index count is not a multiple of three')
	}
	if byte_stride != 2 && byte_stride != 4 {
		return error('meshopt: triangle index stride must be two or four')
	}
	triangle_count := index_count / 3
	mut code_offset := 1
	mut data_offset := code_offset + triangle_count
	codeaux_offset := source.len - 0x10
	if codeaux_offset < data_offset {
		return error('meshopt: index stream is truncated')
	}
	mut edge_fifo := MeshoptFifo{
		data: []u32{len: 32}
	}
	mut vertex_fifo := MeshoptFifo{
		data: []u32{len: 16}
	}
	mut next := 0
	mut last := 0
	mut target := []u8{len: index_count * byte_stride}
	mut target_offset := 0

	for _ in 0 .. triangle_count {
		code := meshopt_byte(source, code_offset)!
		code_offset++
		b0 := int(code >> 4)
		b1 := int(code & 0x0f)
		mut a := 0
		mut b := 0
		mut c := 0
		if b0 < 0x0f {
			a = int(edge_fifo.read((b0 << 1) + 0))
			b = int(edge_fifo.read((b0 << 1) + 1))
			if b1 == 0x00 {
				c = next
				next++
				vertex_fifo.push(u32(c))
			} else if b1 < 0x0d {
				c = int(vertex_fifo.read(b1))
			} else if b1 == 0x0d {
				last--
				c = last
				vertex_fifo.push(u32(c))
			} else if b1 == 0x0e {
				last++
				c = last
				vertex_fifo.push(u32(c))
			} else {
				value, next_offset := meshopt_read_leb128(source, data_offset)!
				data_offset = next_offset
				last += meshopt_dezig(value)
				c = last
				vertex_fifo.push(u32(c))
			}
			// FIFO pushes are in reverse triangle order.
			edge_fifo.push(u32(b))
			edge_fifo.push(u32(c))
			edge_fifo.push(u32(c))
			edge_fifo.push(u32(a))
		} else {
			if b1 < 0x0e {
				e := meshopt_byte(source, codeaux_offset + b1)!
				z := int(e >> 4)
				w := int(e & 0x0f)
				a = next
				next++
				b = if z == 0 {
					next++
				} else {
					int(vertex_fifo.read(z - 1))
				}
				c = if w == 0 {
					next++
				} else {
					int(vertex_fifo.read(w - 1))
				}
				vertex_fifo.push(u32(a))
				if z == 0 { vertex_fifo.push(u32(b)) }
				if w == 0 { vertex_fifo.push(u32(c)) }
			} else {
				e := meshopt_byte(source, data_offset)!
				data_offset++
				if e == 0x00 {
					next = 0
				}
				z := int(e >> 4)
				w := int(e & 0x0f)
				a = if b1 == 0x0e {
					next++
				} else {
					value, next_offset := meshopt_read_leb128(source, data_offset)!
					data_offset = next_offset
					last += meshopt_dezig(value)
					last
				}
				b = if z == 0 {
					next++
				} else if z == 0x0f {
					value, next_offset := meshopt_read_leb128(source, data_offset)!
					data_offset = next_offset
					last += meshopt_dezig(value)
					last
				} else {
					int(vertex_fifo.read(z - 1))
				}
				c = if w == 0 {
					next++
				} else if w == 0x0f {
					value, next_offset := meshopt_read_leb128(source, data_offset)!
					data_offset = next_offset
					last += meshopt_dezig(value)
					last
				} else {
					int(vertex_fifo.read(w - 1))
				}
				vertex_fifo.push(u32(a))
				if z == 0 || z == 0x0f { vertex_fifo.push(u32(b)) }
				if w == 0 || w == 0x0f { vertex_fifo.push(u32(c)) }
			}
			edge_fifo.push(u32(a))
			edge_fifo.push(u32(b))
			edge_fifo.push(u32(b))
			edge_fifo.push(u32(c))
			edge_fifo.push(u32(c))
			edge_fifo.push(u32(a))
		}
		if a < 0 || b < 0 || c < 0 {
			return error('meshopt: decoded a negative index')
		}
		if byte_stride == 2 {
			if a > 0xffff || b > 0xffff || c > 0xffff {
				return error('meshopt: decoded index exceeds 16 bits')
			}
			meshopt_write_u16(mut target, target_offset, u16(a))!
			meshopt_write_u16(mut target, target_offset + 2, u16(b))!
			meshopt_write_u16(mut target, target_offset + 4, u16(c))!
		} else {
			meshopt_write_u32(mut target, target_offset, u32(a))!
			meshopt_write_u32(mut target, target_offset + 4, u32(b))!
			meshopt_write_u32(mut target, target_offset + 8, u32(c))!
		}
		target_offset += 3 * byte_stride
	}
	return target
}

// Reads an unsigned LEB128 value and returns it with the next cursor.
// The index decoders use it for variable-length index deltas.
fn meshopt_read_leb128(source []u8, offset int) !(u32, int) {
	mut value := u32(0)
	mut shift := 0
	mut cursor := offset
	for {
		if cursor < 0 || cursor >= source.len {
			return error('meshopt: LEB128 value is truncated')
		}
		byte := source[cursor]
		cursor++
		if shift >= 32 {
			return error('meshopt: LEB128 value is too large')
		}
		value |= u32(byte & 0x7f) << shift
		if byte < 0x80 {
			return value, cursor
		}
		shift += 7
	}
}

// Decodes an EXT_meshopt_compression index sequence stream.
// Two delta predictors alternate to reconstruct a list of indices.
fn meshopt_decode_index_sequence(index_count int, byte_stride int, source []u8) ![]u8 {
	if source[0] != meshopt_header_index_sequence {
		return error('meshopt: invalid index sequence header')
	}
	if byte_stride != 2 && byte_stride != 4 {
		return error('meshopt: index sequence stride must be two or four')
	}
	mut offset := 1
	mut last := [0, 0]
	mut target := []u8{len: index_count * byte_stride}
	for i in 0 .. index_count {
		value, next_offset := meshopt_read_leb128(source, offset)!
		offset = next_offset
		which := int(value & 0x01)
		last[which] += meshopt_dezig(value >> 1)
		if last[which] < 0 {
			return error('meshopt: decoded a negative index')
		}
		if byte_stride == 2 {
			if last[which] > 0xffff {
				return error('meshopt: decoded index exceeds 16 bits')
			}
			meshopt_write_u16(mut target, i * 2, u16(last[which]))!
		} else {
			meshopt_write_u32(mut target, i * 4, u32(last[which]))!
		}
	}
	return target
}

// Reconstructs octahedral-encoded normals in place.
// The filter converts compact normal data back to the renderer's expected vector layout.
fn meshopt_filter_octahedral(mut data []u8, element_count int, byte_stride int) ! {
	if byte_stride != 4 && byte_stride != 8 {
		return error('meshopt: OCTAHEDRAL needs a four- or eight-byte stride')
	}
	max_int := if byte_stride == 4 { 127.0 } else { 32767.0 }
	for element in 0 .. element_count {
		index := element * byte_stride
		mut x := 0.0
		mut y := 0.0
		mut one := 0.0
		if byte_stride == 4 {
			x = f64(i8(data[index]))
			y = f64(i8(data[index + 1]))
			one = f64(i8(data[index + 2]))
		} else {
			x = f64(i16(meshopt_read_u16(data, index)!))
			y = f64(i16(meshopt_read_u16(data, index + 2)!))
			one = f64(i16(meshopt_read_u16(data, index + 4)!))
		}
		x /= one
		y /= one
		z := 1.0 - math.abs(x) - math.abs(y)
		t := if z < 0.0 { -z } else { 0.0 }
		x -= if x >= 0.0 { t } else { -t }
		y -= if y >= 0.0 { t } else { -t }
		h := max_int / math.sqrt(x * x + y * y + z * z)
		if byte_stride == 4 {
			data[index] = u8(i8(meshopt_round_i32(x * h)))
			data[index + 1] = u8(i8(meshopt_round_i32(y * h)))
			data[index + 2] = u8(i8(meshopt_round_i32(z * h)))
		} else {
			meshopt_write_u16(mut data, index, u16(i16(meshopt_round_i32(x * h))))!
			meshopt_write_u16(mut data, index + 2, u16(i16(meshopt_round_i32(y * h))))!
			meshopt_write_u16(mut data, index + 4, u16(i16(meshopt_round_i32(z * h))))!
		}
	}
}

// Rounds a float to the nearest integer for meshopt filter output.
// Keeping one rounding helper makes the filters deterministic across platforms.
fn meshopt_round_i32(value f64) int {
	return int(math.round(value))
}

// Reconstructs quaternion attributes from three stored components.
// The largest-component code selects the omitted component, matching the meshopt filter format.
fn meshopt_filter_quaternion(mut data []u8, element_count int, byte_stride int) ! {
	if byte_stride != 8 {
		return error('meshopt: QUATERNION needs an eight-byte stride')
	}
	for i in 0 .. element_count {
		offset := i * 8
		input_w := int(i16(meshopt_read_u16(data, offset + 6)!))
		max_component := input_w & 0x03
		divisor := input_w | 0x03
		s := math.sqrt(0.5) / f64(divisor)
		x := f64(i16(meshopt_read_u16(data, offset)!)) * s
		y := f64(i16(meshopt_read_u16(data, offset + 2)!)) * s
		z := f64(i16(meshopt_read_u16(data, offset + 4)!)) * s
		w := math.sqrt(math.max(0.0, 1.0 - x * x - y * y - z * z))
		values := [x, y, z, w]
		for component in 0 .. 4 {
			// The reconstructed W is written at maxComponent; x/y/z follow it. This ordering is
			// part of the meshopt filter format, not the source quaternion's component order.
			target_index := (max_component + component + 1) % 4
			meshopt_write_u16(mut data, offset + target_index * 2,
				u16(i16(meshopt_round_i32(values[component] * 32767.0))))!
		}
	}
}

// Expands meshopt's shared-exponent float encoding into IEEE floats in place.
// This restores float attributes such as positions or UVs after vertex decoding.
fn meshopt_filter_exponential(mut data []u8, element_count int, byte_stride int) ! {
	if byte_stride % 4 != 0 {
		return error('meshopt: EXPONENTIAL needs a four-byte aligned stride')
	}
	for i in 0 .. element_count * (byte_stride / 4) {
		offset := i * 4
		value := meshopt_read_i32(data, offset)!
		exponent := value >> 24
		mantissa := (value << 8) >> 8
		decoded := math.ldexp(1.0, int(exponent)) * f64(mantissa)
		meshopt_write_u32(mut data, offset, math.f32_bits(f32(decoded)))!
	}
}

// Returns the index of the highest set bit, or -1 for zero.
// The colour filter uses it to derive the alpha scale.
fn meshopt_highest_bit(value u32) int {
	mut bit := -1
	mut v := value
	for v != 0 {
		bit++
		v >>= 1
	}
	return bit
}

// Reconstructs YCoCg colour and alpha into the target colour layout in place.
// This restores compact colour attributes after vertex decoding.
fn meshopt_filter_color(mut data []u8, element_count int, byte_stride int) ! {
	if byte_stride != 4 && byte_stride != 8 {
		return error('meshopt: COLOR needs a four- or eight-byte stride')
	}
	max_int := f64((1 << (byte_stride * 2)) - 1)
	for i in 0 .. element_count {
		offset := i * byte_stride
		mut y := 0.0
		mut co := 0.0
		mut cg := 0.0
		mut alpha_input := u32(0)
		if byte_stride == 4 {
			y = f64(data[offset])
			co = f64(i8(data[offset + 1]))
			cg = f64(i8(data[offset + 2]))
			alpha_input = u32(data[offset + 3])
		} else {
			y = f64(meshopt_read_u16(data, offset)!)
			co = f64(i16(meshopt_read_u16(data, offset + 2)!))
			cg = f64(i16(meshopt_read_u16(data, offset + 4)!))
			alpha_input = u32(meshopt_read_u16(data, offset + 6)!)
		}
		alpha_bit := meshopt_highest_bit(alpha_input)
		scale_alpha := f64((1 << (alpha_bit + 1)) - 1)
		r := y + co - cg
		g := y + cg
		b := y - co - cg
		mut a := alpha_input & (u32(scale_alpha) >> 1)
		a = (a << 1) | (a & 1)
		scale := max_int / scale_alpha
		if byte_stride == 4 {
			data[offset] = u8(meshopt_round_i32(r * scale))
			data[offset + 1] = u8(meshopt_round_i32(g * scale))
			data[offset + 2] = u8(meshopt_round_i32(b * scale))
			data[offset + 3] = u8(meshopt_round_i32(f64(a) * scale))
		} else {
			meshopt_write_u16(mut data, offset, u16(meshopt_round_i32(r * scale)))!
			meshopt_write_u16(mut data, offset + 2, u16(meshopt_round_i32(g * scale)))!
			meshopt_write_u16(mut data, offset + 4, u16(meshopt_round_i32(b * scale)))!
			meshopt_write_u16(mut data, offset + 6, u16(meshopt_round_i32(f64(a) * scale)))!
		}
	}
}

// meshoptimizer license:
//
// Copyright (c) 2016-2026 Arseny Kapoulkine
//
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
// associated documentation files (the "Software"), to deal in the Software without restriction,
// including without limitation the rights to use, copy, modify, merge, publish, distribute,
// sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all copies or
// substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
// NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
// NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
// DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
