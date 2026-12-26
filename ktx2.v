module neomys

import time
import neomys.vulkan

#flag -I @VMODROOT/third_party/basis/include
#flag -L @VMODROOT/third_party/basis/lib
#flag -lneomys_basis
#include "basis_wrapper.h"

fn C.neomys_basis_ktx2_open(data voidptr, size u32, err voidptr, err_size u32) voidptr
fn C.neomys_basis_ktx2_close(handle voidptr)
fn C.neomys_basis_ktx2_width(handle voidptr) u32
fn C.neomys_basis_ktx2_height(handle voidptr) u32
fn C.neomys_basis_ktx2_levels(handle voidptr) u32
fn C.neomys_basis_ktx2_srgb(handle voidptr) int
fn C.neomys_basis_ktx2_transcode(handle voidptr, level u32, target u32, out voidptr,
	out_size u32, err voidptr, err_size u32) int

// KTX2 loading for GPU-compressed BC1/BC5/BC7 textures. Uncompressed BC1/BC5/BC7 and Basis
// Universal files (ETC1S/BasisLZ and UASTC) load directly; Basis content is transcoded to BC7.
// Zstd and zlib supercompression still need their own decompressors and are rejected.

const ktx2_identifier = [u8(0xAB), 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A,
	0x0A]

// Ktx2Level is one mip level of a KTX2 image: its dimensions and compressed byte slice.
pub struct Ktx2Level {
pub:
	width  u32
	height u32
	data   []u8
}

// Ktx2Image is a parsed KTX2 container: its dimensions, texture format and mip levels. The level
// slices borrow the caller's bytes passed to parse_ktx2; keep that buffer alive and unchanged
// until load_texture_ktx2 has uploaded it.
pub struct Ktx2Image {
pub:
	width  u32
	height u32
	format TextureFormat
	levels []Ktx2Level
}

// Reads a little-endian 64-bit value from a byte slice. It rejects offsets that would read past the
// end.
fn ktx2_read_u64(data []u8, offset int) !u64 {
	if offset < 0 || offset + 8 > data.len {
		return error('KTX2: truncated 64-bit field at ${offset}')
	}
	mut value := u64(0)
	for i in 0 .. 8 {
		value |= u64(data[offset + i]) << (u64(i) * 8)
	}
	return value
}

// Maps a KTX2 Vulkan format number to the supported BC texture format. Unsupported formats return
// an error naming the supported set.
fn ktx2_format(vk_format u32) !TextureFormat {
	return match vk_format {
		131 { TextureFormat.bc1_rgb_unorm }
		132 { TextureFormat.bc1_rgb_srgb }
		133 { TextureFormat.bc1_rgba_unorm }
		134 { TextureFormat.bc1_rgba_srgb }
		141 { TextureFormat.bc5_unorm }
		145 { TextureFormat.bc7_rgba_unorm }
		146 { TextureFormat.bc7_rgba_srgb }
		else {
			return error('KTX2: unsupported vkFormat ${vk_format}; supported formats are BC1, BC5 and BC7')
		}
	}
}

// Returns the byte size of one compressed block for a BC format. BC1 uses 8 bytes; BC5 and BC7 use
// 16.
fn ktx2_block_bytes(format TextureFormat) u32 {
	return match format {
		.bc1_rgb_unorm, .bc1_rgb_srgb, .bc1_rgba_unorm, .bc1_rgba_srgb { 8 }
		else { 16 }
	}
}

// Reports whether a BC format stores sRGB colour. The loader uses it to select the right sampler
// format.
fn ktx2_is_srgb(format TextureFormat) bool {
	return format == .bc1_rgb_srgb || format == .bc1_rgba_srgb || format == .bc7_rgba_srgb
}

// Parses a KTX2 container without uploading it. 2D, single-layer, single-face BC1/BC5/BC7 images
// and Basis Universal files (transcoded to BC7) are accepted; every level must match its block
// count. Zstd/zlib supercompression is rejected with an explicit error.
pub fn parse_ktx2(data []u8) !Ktx2Image {
	if data.len < 12 {
		return error('KTX2: header is truncated')
	}
	for i, byte in ktx2_identifier {
		if data[i] != byte {
			return error('KTX2: invalid identifier')
		}
	}
	// Header: 12-byte identifier + 9 u32 fields + DFD/KVD u32 pairs + two u64 SGD fields.
	if data.len < 80 {
		return error('KTX2: header is truncated')
	}
	vk_format := read_u32_le(data, 12)!
	type_size := read_u32_le(data, 16)!
	width := read_u32_le(data, 20)!
	height := read_u32_le(data, 24)!
	depth := read_u32_le(data, 28)!
	layers := read_u32_le(data, 32)!
	faces := read_u32_le(data, 36)!
	raw_levels := read_u32_le(data, 40)!
	supercompression := read_u32_le(data, 44)!
	if type_size != 1 {
		return error('KTX2: compressed texel block typeSize must be 1, got ${type_size}')
	}
	if width == 0 || height == 0 {
		return error('KTX2: width and height must be non-zero')
	}
	if depth != 0 {
		return error('KTX2: 3D textures are not supported')
	}
	if layers > 1 {
		return error('KTX2: array textures are not supported')
	}
	if faces != 1 {
		return error('KTX2: cubemaps are not supported')
	}
	if supercompression == 2 || supercompression == 3 {
		name := if supercompression == 2 { 'zstd' } else { 'zlib' }
		return error('KTX2: ${name} decompression is not supported; create an uncompressed KTX2 with ktx create')
	}
	if supercompression != 0 && supercompression != 1 {
		return error('KTX2: supercompression scheme ${supercompression} is not supported')
	}
	dfd_offset := read_u32_le(data, 48)!
	dfd_length := read_u32_le(data, 52)!
	if dfd_length < 4 || u64(dfd_offset) + u64(dfd_length) > u64(data.len) {
		return error('KTX2: DFD is missing or out of range')
	}
	dfd_total := read_u32_le(data, int(dfd_offset))!
	if dfd_total != dfd_length {
		return error('KTX2: DFD total size ${dfd_total} does not match dfdByteLength ${dfd_length}')
	}
	// BasisLZ uses supercompression scheme 1 and vkFormat 0; UASTC also uses vkFormat 0. The
	// vendored Basis transcoder handles both and returns every mip level as BC7.
	if supercompression == 1 || vk_format == 0 {
		return parse_basis_ktx2(data, width, height, raw_levels)
	}
	level_count := if raw_levels == 0 { 1 } else { int(raw_levels) }
	if level_count > 32 {
		return error('KTX2: too many mip levels (${level_count})')
	}
	format := ktx2_format(vk_format)!
	block_bytes := ktx2_block_bytes(format)
	// The level index follows the 80-byte header: sgdByteOffset and sgdByteLength are u64.
	index_start := 80
	index_size := level_count * 24
	if data.len < index_start + index_size {
		return error('KTX2: level index is truncated')
	}
	mut levels := []Ktx2Level{cap: level_count}
	for level in 0 .. level_count {
		entry := index_start + level * 24
		offset_u := ktx2_read_u64(data, entry)!
		length_u := ktx2_read_u64(data, entry + 8)!
		if offset_u > u64(data.len) || length_u > u64(data.len) - offset_u {
			return error('KTX2: level ${level} data is out of range')
		}
		shifted_width := width >> u32(level)
		shifted_height := height >> u32(level)
		level_width := if shifted_width > 0 { shifted_width } else { u32(1) }
		level_height := if shifted_height > 0 { shifted_height } else { u32(1) }
		expected := u64((level_width + 3) / 4) * u64((level_height + 3) / 4) * u64(block_bytes)
		if length_u != expected {
			return error('KTX2: level ${level} has ${length_u} bytes, expected ${expected} for ${level_width}x${level_height} ${format}')
		}
		offset := int(offset_u)
		length := int(length_u)
		levels << Ktx2Level{
			width:  level_width
			height: level_height
			data:   data[offset..offset + length]
		}
	}
	return Ktx2Image{
		width:  width
		height: height
		format: format
		levels: levels
	}
}

// Reads a C error buffer from the Basis wrapper and returns a V string. An empty buffer gives an
// empty string so callers can add their own error prefix.
fn ktx2_c_error(buffer []u8) string {
	mut end := 0
	for end < buffer.len && buffer[end] != 0 {
		end++
	}
	return buffer[..end].bytestr()
}

// Transcodes a Basis Universal KTX2 container (ETC1S/BasisLZ or UASTC) into BC7 mip levels. The
// wrapper owns the decoder state; each output level is copied into a V-owned slice.
fn parse_basis_ktx2(data []u8, width u32, height u32, raw_levels u32) !Ktx2Image {
	mut err := []u8{len: 256}
	handle := C.neomys_basis_ktx2_open(data.data, u32(data.len), err.data, u32(err.len))
	if handle == unsafe { nil } {
		message := ktx2_c_error(err)
		return error('KTX2: Basis transcode failed: ${if message == '' {
			'invalid container'
		} else {
			message
		}}')
	}
	defer {
		C.neomys_basis_ktx2_close(handle)
	}
	basis_width := C.neomys_basis_ktx2_width(handle)
	basis_height := C.neomys_basis_ktx2_height(handle)
	basis_levels := C.neomys_basis_ktx2_levels(handle)
	if basis_width != width || basis_height != height {
		return error('KTX2: Basis dimensions ${basis_width}x${basis_height} do not match header ${width}x${height}')
	}
	if raw_levels != 0 && basis_levels != raw_levels {
		return error('KTX2: Basis has ${basis_levels} levels, header says ${raw_levels}')
	}
	if basis_levels == 0 || basis_levels > 32 {
		return error('KTX2: Basis has an invalid level count (${basis_levels})')
	}
	format := if C.neomys_basis_ktx2_srgb(handle) != 0 {
		TextureFormat.bc7_rgba_srgb
	} else {
		TextureFormat.bc7_rgba_unorm
	}
	mut levels := []Ktx2Level{cap: int(basis_levels)}
	for level in 0 .. int(basis_levels) {
		shifted_width := width >> u32(level)
		shifted_height := height >> u32(level)
		level_width := if shifted_width > 0 { shifted_width } else { u32(1) }
		level_height := if shifted_height > 0 { shifted_height } else { u32(1) }
		blocks := u64((level_width + 3) / 4) * u64((level_height + 3) / 4)
		mut bytes := []u8{len: int(blocks * 16)}
		ok := C.neomys_basis_ktx2_transcode(handle, u32(level), 0, bytes.data, u32(bytes.len),
			err.data, u32(err.len))
		if ok == 0 {
			message := ktx2_c_error(err)
			return error('KTX2: Basis level ${level} transcode failed: ${if message == '' {
				'transcoder rejected the data'
			} else {
				message
			}}')
		}
		levels << Ktx2Level{
			width:  level_width
			height: level_height
			data:   bytes
		}
	}
	return Ktx2Image{
		width:  width
		height: height
		format: format
		levels: levels
	}
}

// Uploads a pre-compressed KTX2 texture and its full mip chain. `options` controls filtering and
// wrapping; the storage format comes from the KTX2 header because it must match the encoded blocks.
pub fn (mut r Renderer) load_texture_ktx2(data []u8, label string, options TextureOptions) !Texture {
	return r.load_texture_ktx2_inner(data, label, options) or {
		debug_log('KTX2 ${label} · ${err}')
		return err
	}
}

fn (mut r Renderer) load_texture_ktx2_inner(data []u8, label string, options TextureOptions) !Texture {
	started := time.now()
	if r.destroyed {
		return error('load_texture_ktx2 called after destroy')
	}
	if data.len == 0 {
		return error('load_texture_ktx2: data is empty')
	}
	image := parse_ktx2(data)!
	if !r.device.texture_compression_bc {
		return error('load_texture_ktx2: BC compression is not supported by this device')
	}
	mut texture_options := options
	texture_options.format = image.format
	texture_options.mipmaps = image.levels.len > 1
	texture_options.srgb = ktx2_is_srgb(image.format)
	format := texture_format(texture_options)
	layout := TextureLayout{
		format:     format
		mip_levels: u32(image.levels.len)
	}
	mut texture := create_texture_resources(r.device, r.descriptor_layout, image.width,
		image.height, layout, texture_options, true)!
	mut ok := false
	defer {
		if !ok {
			texture.destroy(r.device)
		}
	}
	upload_ktx2_levels(r.device, r.command_pool, mut r.staging, texture.image, image.levels,
		layout.format)!
	r.track_texture(mut texture)
	debug_log('KTX2 ${label} · ${image.width}x${image.height} · ${image.format} · ${image.levels.len} levels · ${data.len / 1024} KiB · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	debug_log('KTX2 ${label} · src ${data.len} bytes · filter=${options.filter}')
	ok = true
	return texture
}

// Uploads KTX2 mip level data directly through the staging ring. Large levels use block-row bands,
// and each band waits before the next band reuses the current staging slot.
fn upload_ktx2_levels(device &GpuDevice, command_pool vulkan.CommandPool, mut staging StagingRing,
	image vulkan.Image, levels []Ktx2Level, format vulkan.Format) ! {
	block_bytes := texture_format_block_bytes(format)
	if block_bytes == 0 {
		return error('KTX2 upload needs a block-compressed texture format')
	}
	chunk_limit := staging.chunk_limit(texture_staging_chunk_bytes)
	total_levels := u32(levels.len)
	for level_index, level in levels {
		row_bytes := u64((level.width + 3) / 4) * block_bytes
		block_rows := (level.height + 3) / 4
		if row_bytes > chunk_limit {
			return error('KTX2 row of ${row_bytes} bytes exceeds the ${chunk_limit}-byte staging slot limit; raise max_staging_bytes')
		}
		rows_per_chunk := chunk_limit / row_bytes
		mut unit := u64(0)
		total := u64(block_rows)
		for unit < total {
			mut take := total - unit
			if take > rows_per_chunk {
				take = rows_per_chunk
			}
			band_bytes := take * row_bytes
			image_y := u32(unit * 4)
			mut image_height := u32(take * 4)
			if image_y + image_height > level.height {
				image_height = level.height - image_y
			}
			slice := staging.stage(device, voidptr(u64(level.data.data) + unit * row_bytes),
				band_bytes)!
			upload_ktx2_band(device, command_pool, slice.buffer, slice.offset, image,
				u32(level_index), level.width, image_y, image_height, total_levels,
				unit == 0 && level_index == 0, unit + take >= total
					&& level_index == levels.len - 1)!
			unit += take
		}
	}
}

// Blocking upload for one KTX2 band. The first band transitions every level to transfer-dst layout;
// the final band transitions the whole chain to shader-read layout.
fn upload_ktx2_band(device &GpuDevice, command_pool vulkan.CommandPool, source vulkan.Buffer,
	source_offset u64, image vulkan.Image, mip_level u32, width u32, y u32, band_height u32,
	total_levels u32, first bool, last bool) ! {
	allocate := vulkan.CommandBufferAllocateInfo{
		s_type:               .command_buffer_allocate_info
		command_pool:         command_pool
		level:                .primary
		command_buffer_count: 1
	}
	mut cmd := vulkan.CommandBuffer(0)
	if vulkan.allocate_command_buffers(device.handle, &allocate, &cmd) != .success {
		return error('vkAllocateCommandBuffers (ktx2) failed')
	}
	defer {
		vulkan.free_command_buffers(device.handle, command_pool, 1, &cmd)
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (ktx2) failed')
	}
	range := vulkan.ImageSubresourceRange{
		aspect_mask:      vulkan.image_aspect_color_bit
		base_mip_level:   0
		level_count:      total_levels
		base_array_layer: 0
		layer_count:      1
	}
	if first {
		to_transfer := vulkan.ImageMemoryBarrier{
			s_type:            .image_memory_barrier
			dst_access_mask:   vulkan.access_transfer_write_bit
			old_layout:        .undefined
			new_layout:        .transfer_dst_optimal
			image:             image
			subresource_range: range
		}
		vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_top_of_pipe_bit,
			vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil }, 0,
			unsafe { nil }, 1, &to_transfer)
	}
	region := vulkan.BufferImageCopy{
		buffer_offset:     source_offset
		image_subresource: vulkan.ImageSubresourceLayers{
			aspect_mask: vulkan.image_aspect_color_bit
			mip_level:   mip_level
			layer_count: 1
		}
		image_offset:      vulkan.Offset3D{
			y: i32(y)
		}
		image_extent:      vulkan.Extent3D{
			width:  width
			height: band_height
			depth:  1
		}
	}
	vulkan.cmd_copy_buffer_to_image(cmd, source, image, .transfer_dst_optimal, 1, &region)
	if last {
		to_shader := vulkan.ImageMemoryBarrier{
			s_type:            .image_memory_barrier
			src_access_mask:   vulkan.access_transfer_write_bit
			dst_access_mask:   vulkan.access_shader_read_bit
			old_layout:        .transfer_dst_optimal
			new_layout:        .shader_read_only_optimal
			image:             image
			subresource_range: range
		}
		vulkan.cmd_pipeline_barrier(cmd, vulkan.pipeline_stage_transfer_bit,
			vulkan.pipeline_stage_fragment_shader_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
			0, unsafe { nil }, 1, &to_shader)
	}
	if vulkan.end_command_buffer(cmd) != .success {
		return error('vkEndCommandBuffer (ktx2) failed')
	}
	device.submit_and_wait(cmd, 'ktx2')!
}
