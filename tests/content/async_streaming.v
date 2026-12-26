module main

import time
import neomys

// Budgeted streaming: a small transfer budget must pace uploads instead of blocking, priority must
// decide what goes first, and delivered assets must be drawable. Also covers cancellation and renderer
// destruction with work still queued or in flight.

const target_width = 64
const target_height = 48
const budget = u64(40 * 1024)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn solid(width int, height int, red u8, green u8, blue u8) []u8 {
	mut pixels := []u8{len: width * height * 4}
	for i in 0 .. width * height {
		pixels[i * 4] = red
		pixels[i * 4 + 1] = green
		pixels[i * 4 + 2] = blue
		pixels[i * 4 + 3] = 255
	}
	return pixels
}

fn drain(mut renderer neomys.Renderer, limit int) ! {
	mut ticks := 0
	for !renderer.stream_idle() && ticks < limit {
		renderer.stream_tick()!
		ticks++
		time.sleep(1 * time.millisecond)
	}
	if !renderer.stream_idle() {
		return error('streamer did not drain within ${limit} ticks')
	}
}

fn pop_textures(mut renderer neomys.Renderer, limit int) []neomys.StreamedTexture {
	mut textures := []neomys.StreamedTexture{}
	for _ in 0 .. limit {
		if entry := renderer.pop_streamed_texture() {
			textures << entry
		} else {
			break
		}
	}
	return textures
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	renderer.set_stream_budget(budget)!
	if renderer.stream_budget() != budget {
		return error('stream budget was not stored')
	}

	// A 96x96 texture is 36 KiB, so only one fits the 40 KiB budget per tick.
	red := solid(96, 96, u8(255), 0, 0)
	green := solid(96, 96, u8(0), 255, 0)
	_ := renderer.stream_texture(96, 96, red)!
	high := renderer.stream_texture_options(96, 96, green, neomys.TextureOptions{}, 5)!
	first := renderer.stream_tick()!
	if first.submitted != 1 {
		return error('first tick submitted ${first.submitted} jobs; the budget should allow one')
	}
	if first.submitted_bytes > budget {
		return error('first tick staged ${first.submitted_bytes} bytes over the ${budget}-byte budget')
	}
	stats := renderer.stream_stats()
	if stats.queued != 1 || stats.in_flight != 1 {
		return error('after one tick: queued=${stats.queued} in_flight=${stats.in_flight}, want 1/1')
	}
	if stats.total != 2 || stats.completed != 0 {
		return error('stats counted ${stats.completed}/${stats.total}, want 0/2')
	}

	// The priority-5 job was queued second and must be the one delivered first.
	drain(mut renderer, 100)!
	mut textures := pop_textures(mut renderer, 8)
	if textures.len != 2 {
		return error('streamed ${textures.len} textures, want 2')
	}
	if textures[0].id != high {
		return error('priority was ignored: first delivered id ${textures[0].id}, want ${high}')
	}
	if textures[0].texture.width != 96 || textures[0].texture.height != 96 {
		return error('delivered texture is ${textures[0].texture.width}x${textures[0].texture.height}')
	}
	after := renderer.stream_stats()
	if after.completed != 2 || after.bytes_uploaded != 2 * 96 * 96 * 4 {
		return error('after drain: completed=${after.completed} bytes=${after.bytes_uploaded}')
	}
	if after.progress() != 1.0 {
		return error('progress is ${after.progress()}, want 1.0')
	}

	// A streamed texture has to be usable exactly like create_texture's result.
	mut target := renderer.create_render_target(target_width, target_height)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.set_texture(textures[0].texture)!
	renderer.draw_rect(0, 0, f32(target_width), f32(target_height), [f32(1.0), 1.0, 1.0, 1.0]!)!
	renderer.end_view(mut view_target)!
	pixels := view_target.pixels()
	centre := ((target_height / 2) * target_width + target_width / 2) * 4
	if pixels[centre] > 8 || pixels[centre + 1] < 247 || pixels[centre + 2] > 8 {
		return error('streamed texture sampled as (${pixels[centre]}, ${pixels[centre + 1]}, ${pixels[centre + 2]}), want green')
	}
	mut first_texture := textures[0].texture
	mut second_texture := textures[1].texture
	renderer.destroy_texture(mut first_texture)!
	renderer.destroy_texture(mut second_texture)!

	// Meshes go through the same queue and come back as ordinary MeshHandles.
	cube_id := renderer.stream_mesh(neomys.cube_mesh())!
	drain(mut renderer, 100)!
	mut cube := neomys.MeshHandle{}
	mut delivered := false
	for _ in 0 .. 8 {
		if entry := renderer.pop_streamed_mesh() {
			if entry.id != cube_id {
				return error('streamed mesh id ${entry.id}, want ${cube_id}')
			}
			cube = entry.handle
			delivered = true
			break
		}
	}
	if !delivered {
		return error('streamed mesh never arrived')
	}
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_mesh_handle(cube, neomys.mat4_identity())!
	renderer.end_view(mut view_target)!
	_ := view_target.pixels()
	renderer.destroy_mesh(mut cube)!

	// A job larger than the whole budget still goes out on its own, so a queue cannot wedge.
	_ := renderer.stream_texture_options(128, 128, solid(128, 128, u8(255), 0, 0),
		neomys.TextureOptions{}, 0)!
	oversize := renderer.stream_tick_budget(8 * 1024)!
	if oversize.submitted != 1 || oversize.submitted_bytes != 128 * 128 * 4 {
		return error('oversized job: submitted=${oversize.submitted} bytes=${oversize.submitted_bytes}')
	}
	drain(mut renderer, 100)!
	extra := pop_textures(mut renderer, 8)
	if extra.len != 1 {
		return error('oversized job delivered ${extra.len} textures, want 1')
	}
	mut oversized := extra[0].texture
	renderer.destroy_texture(mut oversized)!

	// A texture larger than one stream slot's staging share uploads in row bands across ticks.
	renderer.set_memory_policy(neomys.MemoryPolicy{
		max_staging_bytes: 1024
	})!
	before_chunked_stream := renderer.stream_stats()
	chunked_id := renderer.stream_texture_options(32, 32, solid(32, 32, u8(0), 255, 0),
		neomys.TextureOptions{
			filter: .nearest
		}, 0)!
	first_chunk_tick := renderer.stream_tick()!
	if first_chunk_tick.submitted != 1
		|| first_chunk_tick.submitted_bytes != 32 * 32 * 4 {
		return error('chunked stream start: submitted=${first_chunk_tick.submitted} bytes=${first_chunk_tick.submitted_bytes}')
	}
	if renderer.stream_stats().in_flight != 1 {
		return error('chunked stream texture left the transfer slot early')
	}
	drain(mut renderer, 200)!
	chunked_extra := pop_textures(mut renderer, 8)
	if chunked_extra.len != 1 || chunked_extra[0].id != chunked_id
		|| chunked_extra[0].texture.width != 32 || chunked_extra[0].texture.height != 32 {
		return error('chunked stream delivered ${chunked_extra.len} wrong textures')
	}
	mut chunked_streamed := chunked_extra[0].texture
	after_chunked_stream := renderer.stream_stats()
	if after_chunked_stream.bytes_uploaded - before_chunked_stream.bytes_uploaded != 32 * 32 * 4 {
		return error('chunked stream counted ${after_chunked_stream.bytes_uploaded - before_chunked_stream.bytes_uploaded} bytes')
	}
	view_target.clear = [f32(0), 0, 0, 1]!
	renderer.begin_view(mut view_target)!
	renderer.set_texture(&chunked_streamed)!
	renderer.draw_rect(0, 0, f32(target_width), f32(target_height), [f32(1), 1, 1, 1]!)!
	renderer.end_view(mut view_target)!
	chunked_pixels := view_target.pixels()
	chunked_centre := ((target_height / 2) * target_width + target_width / 2) * 4
	if chunked_pixels[chunked_centre] > 8 || chunked_pixels[chunked_centre + 1] < 247
		|| chunked_pixels[chunked_centre + 2] > 8 {
		return error('chunked stream texture sampled wrong: (${chunked_pixels[chunked_centre]}, ${chunked_pixels[chunked_centre + 1]}, ${chunked_pixels[chunked_centre + 2]})')
	}
	renderer.destroy_texture(mut chunked_streamed)!
	renderer.set_memory_policy(neomys.MemoryPolicy{})!

	// Cancelling a queued job never creates GPU objects.
	cancelled := renderer.stream_texture(96, 96, red)!
	if !renderer.cancel_stream(cancelled) {
		return error('cancel_stream refused a queued job')
	}
	if renderer.stream_stats().queued != 0 {
		return error('cancelled job stayed on the queue')
	}
	if renderer.cancel_stream(cancelled) {
		return error('cancel_stream accepted the same id twice')
	}

	// Cancelling in flight is deferred to the reap, and the job is never delivered.
	in_flight := renderer.stream_texture(96, 96, green)!
	tick := renderer.stream_tick()!
	if tick.submitted != 1 {
		return error('expected one in-flight job, submitted ${tick.submitted}')
	}
	if !renderer.cancel_stream(in_flight) {
		return error('cancel_stream refused an in-flight job')
	}
	before := renderer.stream_stats()
	drain(mut renderer, 100)!
	after_cancel := renderer.stream_stats()
	if after_cancel.cancelled != before.cancelled + 1 {
		return error('cancelled ${after_cancel.cancelled - before.cancelled} in-flight jobs, want 1')
	}
	if pop_textures(mut renderer, 8).len != 0 {
		return error('a cancelled job was delivered')
	}

	// A whole batch must be able to stay live together: every uploaded texture owns a descriptor set,
	// so a pool sized for a static scene would fail partway through this drain.
	bulk_count := 80
	for _ in 0 .. bulk_count {
		_ := renderer.stream_texture(4, 4, solid(4, 4, u8(40), 128, 200))!
	}
	drain(mut renderer, 100)!
	mut bulk := pop_textures(mut renderer, bulk_count + 8)
	if bulk.len != bulk_count {
		return error('bulk stream delivered ${bulk.len} textures, want ${bulk_count}')
	}
	for mut texture in bulk {
		renderer.destroy_texture(mut texture.texture)!
	}

	// Destroying with queued and in-flight work must reclaim everything (validation stays silent).
	mut pending := neomys.create_headless_renderer()!
	_ := pending.stream_texture(64, 64, solid(64, 64, u8(0), 0, 255))!
	_ := pending.stream_mesh(neomys.cube_mesh())!
	_ = pending.stream_tick()!
	_ = pending.stream_texture(64, 64, solid(64, 64, u8(255), 255, 0))!
	pending.destroy()

	println('ok: streaming paced by budget and priority, delivered usable textures and meshes, cancelled cleanly')
}
