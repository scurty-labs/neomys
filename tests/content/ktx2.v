module main

import neomys

// KTX2 with a BC1 sRGB 4x4 red level and a 2x2 red mip. The container has an 80-byte header
// (sgdByteOffset/Length are u64), a 44-byte structural DFD and no supercompression.
const header_size = 80
const level_index_size = 24
const dfd_size = 44

fn put_u16(mut data []u8, value u16) {
	for shift in 0 .. 2 {
		data << u8((value >> (u16(shift) * 8)) & 0xFF)
	}
}

fn put_u32(mut data []u8, value u32) {
	for shift in 0 .. 4 {
		data << u8((value >> (u32(shift) * 8)) & 0xFF)
	}
}

fn put_u64(mut data []u8, value u64) {
	for shift in 0 .. 8 {
		data << u8((value >> (u64(shift) * 8)) & 0xFF)
	}
}

fn write_u32(mut data []u8, offset int, value u32) {
	for i in 0 .. 4 {
		data[offset + i] = u8((value >> (u32(i) * 8)) & 0xFF)
	}
}

fn read_u32(data []u8, offset int) u32 {
	mut value := u32(0)
	for i in 0 .. 4 {
		value |= u32(data[offset + i]) << (u32(i) * 8)
	}
	return value
}

// A structural basic DFD for one BC texel block; the loader checks only its total size and range.
fn block_dfd(block_bytes int, color_model u8) []u8 {
	mut dfd := []u8{}
	put_u32(mut dfd, dfd_size) // totalSize
	put_u16(mut dfd, 0) // vendorId
	put_u16(mut dfd, 0) // descriptorType: basic
	put_u16(mut dfd, 2) // versionNumber
	put_u16(mut dfd, 40) // descriptorBlockSize: 24 + one 16-byte sample
	transfer := if color_model == 128 { u8(2) } else { u8(1) } // sRGB for BC1, linear for BC5/BC7
	dfd << [color_model, 1, transfer, 0] // BC model, BT709 primaries, transfer, no flags
	dfd << [u8(3), 3, 0, 0] // texel block dimensions: 4x4
	dfd << [u8(block_bytes), 0, 0, 0, 0, 0, 0, 0] // bytesPlane
	put_u16(mut dfd, 0) // sample bitOffset
	bit_length := if color_model == 134 { u8(127) } else { u8(7) }
	dfd << [bit_length, 0] // sample bitLength minus one
	dfd << [u8(0), 0, 0, 0] // samplePosition
	put_u32(mut dfd, 0) // sampleLower
	put_u32(mut dfd, 1) // sampleUpper
	return dfd
}

fn ktx2_bytes(vk_format u32, block_bytes int, color_model u8, blocks [][]u8) []u8 {
	mut data := []u8{}
	data << [u8(0xAB), 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
	put_u32(mut data, vk_format)
	put_u32(mut data, 1) // typeSize
	put_u32(mut data, 4) // width
	put_u32(mut data, 4) // height
	put_u32(mut data, 0) // depth
	put_u32(mut data, 0) // layers
	put_u32(mut data, 1) // faces
	put_u32(mut data, u32(blocks.len)) // levels
	put_u32(mut data, 0) // supercompression
	level_count := blocks.len
	dfd_offset := header_size + level_count * level_index_size
	put_u32(mut data, u32(dfd_offset)) // dfdByteOffset
	put_u32(mut data, dfd_size) // dfdByteLength
	put_u32(mut data, 0) // kvdByteOffset
	put_u32(mut data, 0) // kvdByteLength
	put_u64(mut data, 0) // sgdByteOffset (u64)
	put_u64(mut data, 0) // sgdByteLength (u64)
	// The level index starts at byte 80, after the two u64 SGD fields.
	level_data := dfd_offset + dfd_size + 4
	for level, block in blocks {
		assert block.len == block_bytes, 'KTX2 fixture block size'
		put_u64(mut data, u64(level_data + level * block_bytes))
		put_u64(mut data, u64(block_bytes))
		put_u64(mut data, u64(block_bytes))
	}
	data << block_dfd(block_bytes, color_model)
	for data.len % 8 != 0 {
		data << u8(0)
	}
	for block in blocks {
		data << block
	}
	return data
}

// RGB565 red endpoints with all-zero BC1 indices.
fn bc1_red() []u8 {
	return [u8(0x00), 0xF8, 0x00, 0xF8, 0x00, 0x00, 0x00, 0x00]
}

// Two BC4 blocks with 255 endpoints, so BC5 samples to full red and green.
fn bc5_white() []u8 {
	mut block := []u8{len: 16}
	block[0] = 255
	block[1] = 255
	block[8] = 255
	block[9] = 255
	return block
}

fn put_bits(mut block []u8, bit int, value u32, count int) int {
	mut next := bit
	for i in 0 .. count {
		if (value >> u32(i)) & 1 == 1 {
			block[next / 8] |= u8(1 << (next % 8))
		}
		next++
	}
	return next
}

// BC7 mode 6, one subset, endpoints (0, 0, 0, 254), all indices zero.
fn bc7_black() []u8 {
	mut block := []u8{len: 16}
	mut bit := 0
	bit = put_bits(mut block, bit, 0x40, 7) // mode 6
	for _ in 0 .. 3 {
		bit = put_bits(mut block, bit, 0, 7) // endpoint 0 and 1 colour
		bit = put_bits(mut block, bit, 0, 7)
	}
	bit = put_bits(mut block, bit, 127, 7) // endpoint 0 alpha: 254
	bit = put_bits(mut block, bit, 127, 7) // endpoint 1 alpha: 254
	bit = put_bits(mut block, bit, 0, 1) // endpoint 0 parity
	bit = put_bits(mut block, bit, 0, 1) // endpoint 1 parity
	bit = put_bits(mut block, bit, 0, 3) // anchor index
	for _ in 0 .. 15 {
		bit = put_bits(mut block, bit, 0, 4)
	}
	assert bit == 128, 'BC7 block bit count'
	return block
}

fn expect(ok bool, what string) ! {
	if !ok {
		return error(what)
	}
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	bytes := ktx2_bytes(132, 8, 128, [bc1_red(), bc1_red()])
	image := neomys.parse_ktx2(bytes)!
	expect(image.format == .bc1_rgb_srgb, 'KTX2 format')!
	expect(image.width == 4 && image.height == 4, 'KTX2 dimensions')!
	expect(image.levels.len == 2, 'KTX2 level count')!
	expect(image.levels[0].data.len == 8 && image.levels[1].data.len == 8,
		'KTX2 BC1 block bytes')!
	expect(image.levels[1].width == 2 && image.levels[1].height == 2, 'KTX2 mip dimensions')!

	bc7_bytes := ktx2_bytes(145, 16, 134, [bc7_black()])
	bc7 := neomys.parse_ktx2(bc7_bytes)!
	expect(bc7.format == .bc7_rgba_unorm && bc7.levels[0].data.len == 16, 'KTX2 BC7 format')!
	bc5_bytes := ktx2_bytes(141, 16, 132, [bc5_white()])
	bc5 := neomys.parse_ktx2(bc5_bytes)!
	expect(bc5.format == .bc5_unorm && bc5.levels[0].data.len == 16, 'KTX2 BC5 format')!

	mut unsupported := bytes.clone()
	write_u32(mut unsupported, 12, 999)
	mut error_text := ''
	neomys.parse_ktx2(unsupported) or { error_text = err.str() }
	expect(error_text.contains('unsupported vkFormat'), 'KTX2 rejects unknown formats')!

	mut no_dfd := bytes.clone()
	write_u32(mut no_dfd, 52, 0)
	error_text = ''
	neomys.parse_ktx2(no_dfd) or { error_text = err.str() }
	expect(error_text.contains('DFD'), 'KTX2 requires a DFD')!

	// A real BasisLZ-supercompressed KTX2 image transcodes to BC7 with its full mip chain.
	basis_file := $embed_file('../assets/basis_sample.ktx2')
	mut basis_bytes := []u8{len: basis_file.len}
	unsafe {
		vmemcpy(basis_bytes.data, basis_file.data(), basis_file.len)
	}
	basis := neomys.parse_ktx2(basis_bytes)!
	expect(basis.format == .bc7_rgba_srgb && basis.width == 768 && basis.height == 512,
		'BasisLZ KTX2 transcodes to BC7 sRGB')!
	expect(basis.levels.len == 1
		&& basis.levels[0].data.len == ((768 + 3) / 4) * ((512 + 3) / 4) * 16,
		'BasisLZ KTX2 transcodes one BC7 level')!

	// A real UASTC KTX2 generated with the official Basis Universal encoder: 64x64 RGBA test
	// quadrants, seven mip levels, sRGB, no KTX2 supercompression. See assets/uastc_sample.md.
	uastc_file := $embed_file('../assets/uastc_sample.ktx2')
	mut uastc_bytes := []u8{len: uastc_file.len}
	unsafe {
		vmemcpy(uastc_bytes.data, uastc_file.data(), uastc_file.len)
	}
	// Header byte 44 is supercompressionScheme; DFD byte 12 is colorModel (166 = UASTC).
	uastc_dfd := int(read_u32(uastc_bytes, 48))
	expect(read_u32(uastc_bytes, 44) == 0 && uastc_dfd + 12 < uastc_bytes.len
		&& uastc_bytes[uastc_dfd + 12] == 166, 'UASTC fixture has no supercompression and a UASTC DFD')!
	uastc := neomys.parse_ktx2(uastc_bytes)!
	expect(uastc.format == .bc7_rgba_srgb && uastc.width == 64 && uastc.height == 64,
		'UASTC KTX2 transcodes to BC7 sRGB')!
	expect(uastc.levels.len == 7, 'UASTC KTX2 keeps its seven mip levels')!
	uastc_dims := [64, 32, 16, 8, 4, 2, 1]
	for level in 0 .. uastc_dims.len {
		dim := uastc_dims[level]
		blocks := ((dim + 3) / 4) * ((dim + 3) / 4)
		expect(uastc.levels[level].width == dim && uastc.levels[level].height == dim
			&& uastc.levels[level].data.len == blocks * 16,
			'UASTC KTX2 mip ${level} dimensions and BC7 blocks')!
	}

	mut zstd := bytes.clone()
	write_u32(mut zstd, 44, 2)
	error_text = ''
	neomys.parse_ktx2(zstd) or { error_text = err.str() }
	expect(error_text.contains('zstd') && error_text.contains('decompression'),
		'KTX2 separates zstd decompression from transcoding')!

	mut truncated := bytes[0..header_size].clone()
	error_text = ''
	neomys.parse_ktx2(truncated) or { error_text = err.str() }
	expect(error_text.contains('DFD'), 'KTX2 rejects a header without its DFD')!

	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	expect(renderer.caps().texture_compression_bc, 'KTX2 test needs BC texture support')!
	mut texture := renderer.load_texture_ktx2(bytes, 'red-ktx2', neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut texture) or {}
	}
	mut bc7_texture := renderer.load_texture_ktx2(bc7_bytes, 'bc7-ktx2', neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut bc7_texture) or {}
	}
	mut bc5_texture := renderer.load_texture_ktx2(bc5_bytes, 'bc5-ktx2', neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut bc5_texture) or {}
	}
	expect(texture.mip_levels == 2, 'KTX2 upload keeps the BC1 mip chain')!
	expect(bc7_texture.mip_levels == 1 && bc5_texture.mip_levels == 1,
		'KTX2 uploads BC7 and BC5')!
	mut basis_texture := renderer.load_texture_ktx2(basis_bytes, 'basis-ktx2', neomys.TextureOptions{
		filter: .linear
	})!
	defer {
		renderer.destroy_texture(mut basis_texture) or {}
	}
	expect(basis_texture.mip_levels == 1, 'KTX2 uploads transcoded BasisLZ texture')!
	// A small staging policy forces the UASTC mip levels through block-row bands.
	renderer.set_memory_policy(neomys.MemoryPolicy{
		max_staging_bytes: 1024
	})!
	mut uastc_texture := renderer.load_texture_ktx2(uastc_bytes, 'uastc-ktx2', neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut uastc_texture) or {}
	}
	expect(uastc_texture.mip_levels == 7, 'KTX2 uploads transcoded UASTC mip chain')!
	expect(renderer.staging_stats().capacity_bytes <= 1024,
		'chunked KTX2 upload stayed within the 1024-byte staging policy')!

	mut target := renderer.create_render_target(8, 8)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	center := (4 * 8 + 4) * 4
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0), 0, 0, 1]!
	renderer.begin_view(mut view_target)!
	renderer.set_texture(&texture)!
	renderer.draw_rect(0, 0, 8, 8, [f32(1), 1, 1, 1]!)!
	renderer.end_view(mut view_target)!
	pixels := view_target.pixels()
	expect(int(pixels[center]) > 200 && int(pixels[center + 1]) < 40
		&& int(pixels[center + 2]) < 40, 'KTX2 BC1 texture samples red')!

	view_target.clear = [f32(1), 1, 1, 1]!
	renderer.begin_view(mut view_target)!
	renderer.set_texture(&bc7_texture)!
	renderer.draw_rect(0, 0, 8, 8, [f32(1), 1, 1, 1]!)!
	renderer.end_view(mut view_target)!
	bc7_pixels := view_target.pixels()
	expect(int(bc7_pixels[center]) < 40 && int(bc7_pixels[center + 1]) < 40
		&& int(bc7_pixels[center + 2]) < 40, 'KTX2 BC7 texture samples')!

	view_target.clear = [f32(0), 0, 0, 1]!
	renderer.begin_view(mut view_target)!
	renderer.set_texture(&bc5_texture)!
	renderer.draw_rect(0, 0, 8, 8, [f32(1), 1, 1, 1]!)!
	renderer.end_view(mut view_target)!
	bc5_pixels := view_target.pixels()
	expect(int(bc5_pixels[center]) > 30 && int(bc5_pixels[center + 1]) > 30,
		'KTX2 BC5 texture samples')!

	view_target.clear = [f32(0), 0, 0, 1]!
	renderer.begin_view(mut view_target)!
	renderer.set_texture(&basis_texture)!
	renderer.draw_rect(0, 0, 8, 8, [f32(1), 1, 1, 1]!)!
	renderer.end_view(mut view_target)!
	basis_pixels := view_target.pixels()
	mut basis_brightness := 0
	for pixel in 0 .. 8 * 8 {
		basis_brightness += int(basis_pixels[pixel * 4]) + int(basis_pixels[pixel * 4 + 1]) +
			int(basis_pixels[pixel * 4 + 2])
	}
	expect(basis_brightness > 1000, 'transcoded BasisLZ texture samples on screen')!

	mut uastc_target := renderer.create_render_target(64, 64)!
	defer {
		renderer.destroy_render_target(mut uastc_target) or {}
	}
	mut uastc_view := renderer.create_target_view(uastc_target, neomys.ViewDesc{})!
	uastc_view.clear = [f32(0), 0, 0, 1]!
	renderer.begin_view(mut uastc_view)!
	renderer.set_texture(&uastc_texture)!
	renderer.draw_rect(0, 0, 64, 64, [f32(1), 1, 1, 1]!)!
	renderer.end_view(mut uastc_view)!
	uastc_pixels := uastc_view.pixels()
	mut found := [false, false, false, false] // red, green, blue, white
	for sample in [[16, 16]!, [48, 16]!, [16, 48]!, [48, 48]!] {
		base := (sample[1] * 64 + sample[0]) * 4
		r := int(uastc_pixels[base])
		g := int(uastc_pixels[base + 1])
		b := int(uastc_pixels[base + 2])
		if r > 120 && r > g + 40 && r > b + 40 {
			found[0] = true
		}
		if g > 100 && g > r + 40 && g > b + 40 {
			found[1] = true
		}
		if b > 120 && b > r + 40 && b > g + 20 {
			found[2] = true
		}
		if r > 150 && g > 150 && b > 150 {
			found[3] = true
		}
	}
	expect(found == [true, true, true, true]!,
		'UASTC transcode preserves all four quadrant colours')!

	println('ok: KTX2 BC1/BC5/BC7, BasisLZ/UASTC transcoding, upload, mip sampling and error cases')
}
