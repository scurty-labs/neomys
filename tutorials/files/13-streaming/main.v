module main

import neomys
import time

// Streamed assets without a window. The example queues one mesh and three textures, uploads
// them under a small byte budget, and draws them into an offscreen target when they arrive.
// It also shows priority, cancellation and one async mesh upload.
// Build: v -o /tmp/streaming shrew/neomys/tutorials/files/13-streaming/main.v
// Run:   /tmp/streaming

const target_width = 160
const target_height = 120
const tile_size = 64
const stream_budget = u64(24 * 1024)

// Entry point. Errors print a message and return a non-zero exit code.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Builds one solid RGBA texture. Streaming copies these bytes, so the caller keeps ownership.
fn solid_pixels(width int, height int, red u8, green u8, blue u8) []u8 {
	mut pixels := []u8{len: width * height * 4}
	for i in 0 .. width * height {
		pixels[i * 4] = red
		pixels[i * 4 + 1] = green
		pixels[i * 4 + 2] = blue
		pixels[i * 4 + 3] = 255
	}
	return pixels
}

// Pixel-space orthographic matrix: x grows right, y grows down, matching the 2D batch.
fn pixel_ortho(width f32, height f32) neomys.Mat4 {
	return [
		[f32(2) / width, 0, 0, -1]!,
		[0, f32(2) / height, 0, -1]!,
		[0, 0, 1, 0]!,
		[0, 0, 0, 1]!,
	]!
}

// One flat orange quad in pixel coordinates. It fills the top part of the target.
fn banner_mesh() neomys.Mesh {
	color := [f32(1.0), 0.55, 0.1, 1.0]!
	return neomys.Mesh{
		// Winding matches the 3D pipeline's counter-clockwise front faces.
		vertices: [
			neomys.Vertex{
				pos:   [f32(20), 10, 0]!
				color: color
				uv:    [f32(0), 0]!
			},
			neomys.Vertex{
				pos:   [f32(20), 50, 0]!
				color: color
				uv:    [f32(0), 1]!
			},
			neomys.Vertex{
				pos:   [f32(140), 50, 0]!
				color: color
				uv:    [f32(1), 1]!
			},
			neomys.Vertex{
				pos:   [f32(140), 10, 0]!
				color: color
				uv:    [f32(1), 0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn run() ! {
	// Headless rendering needs no display or swapchain. Every frame is a target view.
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(target_width, target_height)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!

	// The budget caps how many bytes one stream_tick may stage. Set it once, before queuing.
	renderer.set_stream_budget(stream_budget)!
	println('stream budget: ${renderer.stream_budget() / 1024} KiB per tick')

	// The mesh gets priority 10, so it is chosen before the normal-priority textures.
	mesh_id := renderer.stream_mesh_with_priority(banner_mesh(), 10)!
	// Queue three textures. Each 64x64 RGBA image is 16 KiB. Green has priority 5, so when
	// the budget cannot fit all jobs in one tick, green moves ahead of the other textures.
	red_id := renderer.stream_texture(tile_size, tile_size, solid_pixels(tile_size, tile_size,
		220, 50, 50))!
	green_id := renderer.stream_texture_options(tile_size, tile_size, solid_pixels(tile_size,
		tile_size, 40, 210, 90), neomys.TextureOptions{}, 5)!
	blue_id := renderer.stream_texture(tile_size, tile_size, solid_pixels(tile_size, tile_size,
		60, 110, 230))!

	// Queue a fourth texture, then cancel it while it is still waiting in the queue.
	// A cancelled job never allocates GPU objects and is never delivered.
	cancelled_id := renderer.stream_texture(tile_size, tile_size, solid_pixels(tile_size,
		tile_size, 10, 10, 10))!
	if !renderer.cancel_stream(cancelled_id) {
		return error('cancel_stream refused a queued texture')
	}

	mut meshes := []neomys.StreamedMesh{}
	mut textures := []neomys.StreamedTexture{}
	mut ticks := 0
	// Pump the streamer once per frame until nothing is queued or in flight.
	for ticks < 100 && !renderer.stream_idle() {
		tick := renderer.stream_tick()!
		// Drain both completion queues on every frame. Each pop takes one finished asset.
		for {
			if entry := renderer.pop_streamed_mesh() {
				meshes << entry
			} else {
				break
			}
		}
		for {
			if entry := renderer.pop_streamed_texture() {
				textures << entry
			} else {
				break
			}
		}
		if tick.submitted > 0 || tick.completed > 0 {
			println('tick ${ticks + 1}: submitted ${tick.submitted} (${tick.submitted_bytes} B), completed ${tick.completed}, queued ${tick.queued}, in flight ${tick.in_flight}, saturated ${tick.saturated}')
		}
		ticks++
		if !renderer.stream_idle() {
			time.sleep(1 * time.millisecond)
		}
	}
	if !renderer.stream_idle() {
		return error('streamer did not finish within 100 ticks')
	}
	// Reap anything that completed during the final tick.
	for {
		if entry := renderer.pop_streamed_mesh() {
			meshes << entry
		} else {
			break
		}
	}
	for {
		if entry := renderer.pop_streamed_texture() {
			textures << entry
		} else {
			break
		}
	}
	if meshes.len != 1 || meshes[0].id != mesh_id {
		return error('streamed mesh was not delivered')
	}
	if textures.len != 3 {
		return error('streamed ${textures.len} textures, want 3 (the cancelled job must not arrive)')
	}
	stats := renderer.stream_stats()
	println('stream complete in ${ticks} ticks: ${stats.completed}/${stats.total} delivered, ${stats.cancelled} cancelled, ${stats.bytes_uploaded} bytes staged')

	// Find each texture by id. Completed assets arrive in completion order, not enqueue
	// order, so match the id you stored when you queued the job.
	mut green_index := -1
	mut got_red := false
	mut got_blue := false
	for i, entry in textures {
		if entry.id == green_id {
			green_index = i
		}
		if entry.id == red_id {
			got_red = true
		}
		if entry.id == blue_id {
			got_blue = true
		}
	}
	if green_index < 0 || !got_red || !got_blue {
		return error('a queued texture was not delivered')
	}

	// Draw the streamed mesh in the top half and the green texture in the bottom half.
	mut mesh_handle := meshes[0].handle
	view.clear = [f32(0.02), 0.03, 0.05, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_mesh_handle(mesh_handle, pixel_ortho(f32(target_width), f32(target_height)))!
	renderer.set_texture(textures[green_index].texture)!
	renderer.draw_rect(0, 60, f32(target_width), f32(target_height - 60),
		[f32(1.0), 1.0, 1.0, 1.0]!)!
	renderer.end_view(mut view)!

	// Check that both streamed assets reached the target. Pixels are RGBA8, top row first.
	pixels := view.pixels()
	banner_at := (30 * target_width + 80) * 4
	if pixels[banner_at] < 180 || pixels[banner_at + 1] < 80 || pixels[banner_at + 2] > 90 {
		return error('streamed mesh did not draw its orange banner')
	}
	texture_at := (90 * target_width + 80) * 4
	if pixels[texture_at] > 100 || pixels[texture_at + 1] < 150 || pixels[texture_at + 2] > 150 {
		return error('streamed green texture did not draw in the lower half')
	}

	// Streamed handles are ordinary handles. Release them before destroying the renderer.
	for mut entry in textures {
		renderer.destroy_texture(mut entry.texture)!
	}
	renderer.destroy_mesh(mut mesh_handle)!
	println('drew streamed mesh and texture; released their handles')

	// For one mesh, an async upload submits a copy without waiting. Check pending while the
	// asset is not needed yet, then finish it when you need the handle.
	mut upload := renderer.begin_async_mesh_upload(banner_mesh())!
	if upload.pending() {
		println('async mesh upload is pending')
	}
	mut async_mesh := renderer.finish_async_mesh_upload(mut upload)!
	if upload.pending() {
		return error('finished async upload is still pending')
	}
	if _ := upload.completed_handle() {
		println('async mesh upload finished and exposes its handle')
	} else {
		return error('finished async upload has no handle')
	}
	renderer.destroy_mesh(mut async_mesh)!

	// An async upload that is no longer needed can be cancelled; it waits for its fence and
	// frees its staging and GPU buffers.
	mut unused := renderer.begin_async_mesh_upload(neomys.cube_mesh())!
	renderer.cancel_async_mesh_upload(mut unused)!
	println('ok: streamed ${textures.len} textures and one mesh, plus one async mesh upload')
}
