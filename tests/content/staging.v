module main

import neomys

// Staging must grow only when an upload exceeds the slot capacity, then reuse that capacity for later
// uploads. The two slots each hold one large texture, so two 1 MiB uploads grow, and the third reuses.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }
	base := renderer.staging_stats()
	if base.buffers != 2 {
		return error('renderer should start with two staging slots, got ${base.buffers}')
	}

	size := 512
	mut rgba := []u8{len: size * size * 4, init: u8(127)}
	for _ in 0 .. 3 {
		mut texture := renderer.create_texture(u32(size), u32(size), rgba)!
		renderer.destroy_texture(mut texture)!
	}
	large := renderer.staging_stats()
	if large.grows != base.grows + 2 {
		return error('expected two capacity grows for two slots, got ${large.grows - base.grows}')
	}
	if large.buffers != 2 {
		return error('large uploads allocated ${large.buffers} staging buffers, want 2')
	}
	if large.capacity_bytes < u64(size * size * 4) * 2 {
		return error('staging capacity ${large.capacity_bytes} is below two large uploads')
	}
	if large.reuses <= base.reuses {
		return error('third large upload did not reuse a staging slot')
	}

	small_grows := large.grows
	small_reuses := large.reuses
	for _ in 0 .. 16 {
		mut texture := renderer.create_texture(4, 4, []u8{len: 64, init: u8(9)})!
		renderer.update_texture(mut texture, []u8{len: 64, init: u8(10)})!
		renderer.destroy_texture(mut texture)!
	}
	small := renderer.staging_stats()
	if small.grows != small_grows {
		return error('small textures grew staging after large capacity was allocated')
	}
	if small.reuses <= small_reuses {
		return error('small textures did not reuse staging capacity')
	}

	// A small staging policy must shrink existing slots immediately. A 32x32 texture is 4096 bytes,
	// which is larger than the 512-byte slot share under a 1024-byte budget, so it must upload in
	// row bands and keep one slot inside the policy.
	renderer.set_memory_policy(neomys.MemoryPolicy{
		max_staging_bytes: 1024
	})!
	shrunk := renderer.staging_stats()
	if shrunk.capacity_bytes > 1024 {
		return error('policy change left ${shrunk.capacity_bytes} staging bytes, want at most 1024')
	}
	before_chunked := renderer.staging_stats()
	mut banded := []u8{len: 32 * 32 * 4}
	for y in 0 .. 32 {
		for x in 0 .. 32 {
			index := (y * 32 + x) * 4
			if y < 16 {
				banded[index] = 255
			} else {
				banded[index + 2] = 255
			}
			banded[index + 3] = 255
		}
	}
	mut banded_texture := renderer.create_texture_with_options(32, 32, banded,
		neomys.TextureOptions{
			filter:  .nearest
			mipmaps: true
		})!
	defer {
		renderer.destroy_texture(mut banded_texture) or {}
	}
	chunked := renderer.staging_stats()
	if chunked.capacity_bytes > 1024 {
		return error('chunked texture staging ${chunked.capacity_bytes} exceeds the 1024-byte policy')
	}
	if chunked.allocations - before_chunked.allocations < 8 {
		return error('32x32 texture did not stage in row bands: ${chunked.allocations - before_chunked.allocations} allocations')
	}
	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut target_view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1]!
	})!
	renderer.begin_view(mut target_view)!
	renderer.set_texture(&banded_texture)!
	renderer.draw_rect(0, 0, f32(32), f32(32), [f32(1), 1, 1, 1]!)!
	renderer.end_view(mut target_view)!
	drawn := target_view.pixels()
	top_index := (4 * 32 + 16) * 4
	bottom_index := (28 * 32 + 16) * 4
	if drawn[top_index] < 200 || drawn[top_index + 2] > 50 {
		return error('chunked texture top band sampled (${drawn[top_index]}, ${drawn[top_index + 2]})')
	}
	if drawn[bottom_index + 2] < 200 || drawn[bottom_index] > 50 {
		return error('chunked texture bottom band sampled (${drawn[bottom_index]}, ${drawn[bottom_index + 2]})')
	}

	// Updating the pixels must use the same chunked path under the small policy.
	before_update := renderer.staging_stats()
	mut updated := []u8{len: 32 * 32 * 4}
	for i in 0 .. updated.len {
		updated[i] = 255
	}
	renderer.update_texture(mut banded_texture, updated)!
	updated_stats := renderer.staging_stats()
	if updated_stats.capacity_bytes > 1024 {
		return error('chunked update staging ${updated_stats.capacity_bytes} exceeds the 1024-byte policy')
	}
	if updated_stats.allocations - before_update.allocations < 8 {
		return error('texture update did not stage in row bands')
	}
	target_view.clear = [f32(0), 0, 0, 1]!
	renderer.begin_view(mut target_view)!
	renderer.set_texture(&banded_texture)!
	renderer.draw_rect(0, 0, f32(32), f32(32), [f32(1), 1, 1, 1]!)!
	renderer.end_view(mut target_view)!
	updated_pixels := target_view.pixels()
	if updated_pixels[bottom_index] < 200 || updated_pixels[bottom_index + 1] < 200
		|| updated_pixels[bottom_index + 2] < 200 {
		return error('chunked texture update did not reach the bottom band')
	}

	// Compressed uploads use block rows in the same chunking path.
	if renderer.caps().texture_compression_bc {
		renderer.set_memory_policy(neomys.MemoryPolicy{
			max_staging_bytes: 64
		})!
		before_bc1 := renderer.staging_stats()
		mut bc1 := renderer.create_texture_with_options(16, 16, []u8{len: 128},
			neomys.TextureOptions{
				format: .bc1_rgba_unorm
			})!
		bc1_stats := renderer.staging_stats()
		if bc1_stats.capacity_bytes > 64 {
			return error('compressed chunked staging ${bc1_stats.capacity_bytes} exceeds the 64-byte policy')
		}
		if bc1_stats.allocations - before_bc1.allocations < 4 {
			return error('compressed texture did not stage in block-row bands')
		}
		renderer.destroy_texture(mut bc1)!
	}

	// Even a one-byte policy must keep combined capacity exact across the two slots.
	renderer.set_memory_policy(neomys.MemoryPolicy{
		max_staging_bytes: 1
	})!
	mut tiny_a := renderer.create_texture_with_options(1, 1, [u8(7)], neomys.TextureOptions{
		format: .r8_unorm
	})!
	mut tiny_b := renderer.create_texture_with_options(1, 1, [u8(8)], neomys.TextureOptions{
		format: .r8_unorm
	})!
	if renderer.staging_stats().capacity_bytes > 1 {
		return error('one-byte policy let staging grow to ${renderer.staging_stats().capacity_bytes} bytes')
	}
	renderer.destroy_texture(mut tiny_a)!
	renderer.destroy_texture(mut tiny_b)!

	// A large buffer upload stages in bounded chunks instead of growing one slot to the whole
	// buffer. After load, release_staging frees the reusable slots and the next upload regrows them.
	renderer.set_memory_policy(neomys.MemoryPolicy{})!
	before_buffer := renderer.staging_stats()
	payload_size := 5 * 1024 * 1024
	mut payload := []u8{len: payload_size}
	for i in 0 .. payload.len {
		payload[i] = u8((i * 31 + 7) & 0xff)
	}
	mut buffer := renderer.create_storage_buffer(u64(payload.len))!
	renderer.update_storage_buffer(buffer, payload)!
	buffer_stats := renderer.staging_stats()
	if buffer_stats.capacity_bytes > 8 * 1024 * 1024 {
		return error('5 MiB buffer upload grew staging to ${buffer_stats.capacity_bytes} bytes')
	}
	if buffer_stats.allocations - before_buffer.allocations < 2 {
		return error('5 MiB buffer did not stage in chunks')
	}
	readback := renderer.read_buffer(buffer, u64(payload.len))!
	for index in [0, 4 * 1024 * 1024 - 1, 4 * 1024 * 1024, payload.len - 1] {
		if readback[index] != payload[index] {
			return error('chunked buffer upload changed byte ${index}')
		}
	}
	released := renderer.release_staging()!
	if released < u64(payload_size) || renderer.staging_stats().capacity_bytes != 0 {
		return error('release_staging freed ${released} bytes, left ${renderer.staging_stats().capacity_bytes}')
	}
	mut after_release := renderer.create_storage_buffer(16)!
	renderer.update_storage_buffer(after_release, []u8{len: 16, init: u8(42)})!
	if renderer.staging_stats().capacity_bytes == 0 {
		return error('staging did not regrow after release_staging')
	}
	renderer.destroy_buffer(mut after_release)!
	renderer.destroy_buffer(mut buffer)!
	println('ok: staging reused ${small.buffers} buffers, ${small.capacity_bytes} capacity, ${small.grows} grows; chunked textures and buffers stayed under their policies; released ${released} bytes')
}
