# 13 — Streaming and async uploads

![Tutorial 13 preview: streamed mesh and texture in offscreen target](files/13-streaming/preview.png)

> **What you will build.** A headless program that streams one mesh and three textures under a small
> byte budget, shows priority and cancellation, draws the delivered assets into a render target, and
> then does one asynchronous mesh upload.

In previous chapters you uploaded assets in one blocking call. Large textures and meshes can cause a
visible hitch when you do that during play. This chapter shows two smoother tools:

- **Streaming** queues many jobs. Each `stream_tick()` moves a limited number of bytes and never
  waits for the GPU. Finished assets arrive through `pop_streamed_*`.
- **Async mesh upload** starts one mesh copy and returns immediately. You finish it later, when you
  need the mesh handle.

**Before you start:** finish [12 — Diagnostics and metrics](12-diagnostics-and-metrics.md). The
complete matching file is [`files/13-streaming/main.v`](files/13-streaming/main.v). Every snippet
below comes from that file.

---

## Step 1 — Start with an offscreen target

This example is headless. It needs no display, window or swapchain. A target view is still a real
frame: you can draw into it and read the pixels back.

```v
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
```

The file defines the size at the top:

```v
const target_width = 160
const target_height = 120
const tile_size = 64
const stream_budget = u64(24 * 1024)
```

`stream_budget` is 24 KiB. One 64×64 RGBA texture is 16 KiB, so the budget can hold only one texture
with a small mesh. This makes the budget and priority easy to see.

## Step 2 — Make small CPU assets

Streaming takes CPU data and copies it. You do not create a GPU object first.

```v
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
```

The mesh is a flat orange quad. Its vertices use pixel coordinates, so the shader needs a
pixel-space orthographic matrix.

```v
// Pixel-space orthographic matrix: x grows right, y grows down, matching the 2D batch.
fn pixel_ortho(width f32, height f32) neomys.Mat4 {
	return [
		[f32(2) / width, 0, 0, -1]!,
		[0, f32(2) / height, 0, -1]!,
		[0, 0, 1, 0]!,
		[0, 0, 0, 1]!,
	]!
}
```

The quad's triangle order matters. The 3D pipeline culls back faces. The vertices in
[`banner_mesh()`](files/13-streaming/main.v) run top-left, bottom-left, bottom-right, top-right.
That is the counter-clockwise winding the unlit 3D pipeline expects.

## Step 3 — Set the budget and queue jobs

Set the byte budget before you queue work. The default is 512 KiB. `set_stream_budget(0)` is
rejected; keep the default by not calling it.

```v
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
```

Each call returns a `u64` job id. Save the id if you need to match a completed asset or cancel
the job later. Higher priority goes first. Jobs with the same priority keep their queue order.
A job larger than the budget still goes out alone, so the queue cannot get stuck.

`stream_texture_options` takes `TextureOptions` and a priority. Plain `stream_texture` uses the
default options and priority 0. For meshes, use `stream_mesh` or `stream_mesh_with_priority`.
The streamer copies the mesh slices and texture bytes at enqueue time. You can drop the CPU
values after the call.

## Step 4 — Cancel a queued job

Cancel a job that you no longer need. A queued job is removed at once and never creates GPU
objects.

```v
// Queue a fourth texture, then cancel it while it is still waiting in the queue.
// A cancelled job never allocates GPU objects and is never delivered.
cancelled_id := renderer.stream_texture(tile_size, tile_size, solid_pixels(tile_size,
	tile_size, 10, 10, 10))!
if !renderer.cancel_stream(cancelled_id) {
	return error('cancel_stream refused a queued texture')
}
```

`cancel_stream` returns `false` for an unknown id, an id already delivered, or an id cancelled
before. Cancelling an in-flight job is deferred: its GPU objects are freed when its fence
signals. It is never delivered.

## Step 5 — Pump the queue once per frame

`stream_tick()` is the pump. It reaps finished slots, picks jobs up to the budget, stages them,
and submits copies without waiting. Call it **outside** `begin_view` / `end_view`.

Drain the completion queues on every frame. Each `pop_streamed_*` takes one finished asset, or
returns none when no asset is ready.

```v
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
```

A `StreamTick` reports one step:

| Field | Meaning |
| --- | --- |
| `submitted` | number of jobs sent in this tick |
| `submitted_bytes` | bytes staged in this tick |
| `completed` | jobs delivered in this tick |
| `queued` | jobs still waiting |
| `in_flight` | jobs waiting in transfer slots |
| `saturated` | all three transfer slots were busy; keep drawing |

Three transfer slots exist. If all are busy, `submitted` is 0 and `saturated` is true. The right
response is to keep drawing and try again next frame. A real window loop calls `stream_tick()`
once per frame, before `begin_view`, and drains completions in the same frame.

Drain the completion queues after the loop too:

```v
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
```

Check counts and ids. `textures.len` must be 3 because one texture was cancelled.

```v
if meshes.len != 1 || meshes[0].id != mesh_id {
	return error('streamed mesh was not delivered')
}
if textures.len != 3 {
	return error('streamed ${textures.len} textures, want 3 (the cancelled job must not arrive)')
}
stats := renderer.stream_stats()
println('stream complete in ${ticks} ticks: ${stats.completed}/${stats.total} delivered, ${stats.cancelled} cancelled, ${stats.bytes_uploaded} bytes staged')
```

`StreamStats.progress()` returns `completed / total`. `total` includes cancelled jobs, so
`progress()` never moves backwards. `bytes_pending` counts queued bytes only. Use
`stream_idle()` to ask “is all work finished?”. `set_stream_budget(bytes)` changes the limit at
runtime.

## Step 6 — Draw the delivered assets

Completed assets arrive in completion order, not queue order. Find the one you want by the id you
saved. Do not assume the first pop is the first job you queued.

```v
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
```

A streamed mesh gives you an ordinary `MeshHandle`. A streamed texture gives you an ordinary
`Texture`. Draw them like assets you uploaded directly:

```v
// Draw the streamed mesh in the top half and the green texture in the bottom half.
mut mesh_handle := meshes[0].handle
view.clear = [f32(0.02), 0.03, 0.05, 1.0]!
renderer.begin_view(mut view)!
renderer.draw_mesh_handle(mesh_handle, pixel_ortho(f32(target_width), f32(target_height)))!
renderer.set_texture(textures[green_index].texture)!
renderer.draw_rect(0, 60, f32(target_width), f32(target_height - 60),
	[f32(1.0), 1.0, 1.0, 1.0]!)!
renderer.end_view(mut view)!
```

Read the target pixels back to prove both assets landed:

```v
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
```

Streamed handles are owned by your scene, just like normal handles. Destroy every one of them:

```v
// Streamed handles are ordinary handles. Release them before destroying the renderer.
for mut entry in textures {
	renderer.destroy_texture(mut entry.texture)!
}
renderer.destroy_mesh(mut mesh_handle)!
println('drew streamed mesh and texture; released their handles')
```

## Step 7 — Upload one mesh asynchronously

For one mesh, use an async upload instead of the streaming queue. `begin_async_mesh_upload`
submits the copy and returns. The copy may still run while your game continues.

```v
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
```

`pending()` returns true until you wait on the copy fence. `completed_handle()` returns the
`MeshHandle` only after `finish_async_mesh_upload` has waited. `finish_async_mesh_upload` waits up
to five seconds. Do not draw with the handle before you finish or cancel the upload.

To abandon an upload, cancel it. Cancel waits for the fence, then frees the staging and GPU
buffers.

```v
// An async upload that is no longer needed can be cancelled; it waits for its fence and
// frees its staging and GPU buffers.
mut unused := renderer.begin_async_mesh_upload(neomys.cube_mesh())!
renderer.cancel_async_mesh_upload(mut unused)!
println('ok: streamed ${textures.len} textures and one mesh, plus one async mesh upload')
```

If you drop a pending upload without finishing or cancelling it, `renderer.destroy` still
reclaims its GPU objects. Cancel it yourself when you want to reclaim memory earlier.

## Also available: streamed buffers

The same queue can fill a `Buffer` you already own. Create a buffer with transfer-destination
usage, then call `stream_buffer(&buffer, bytes)` or
`stream_buffer_with_priority(&buffer, bytes, priority)`. Wait for its id from
`pop_streamed_buffer()` before a dispatch or draw reads the buffer. `stream_buffer` does not
allocate the buffer, so keep it alive until the job lands.

## Build and run

From the repository root:

```sh
v -o /tmp/streaming shrew/neomys/tutorials/files/13-streaming/main.v
/tmp/streaming
```

Expected output (the exact tick numbers can vary by GPU and timing):

```text
stream budget: 24 KiB per tick
tick 1: submitted 2 (16552 B), completed 0, queued 2, in flight 2, saturated false
tick 2: submitted 1 (16384 B), completed 2, queued 1, in flight 1, saturated false
tick 3: submitted 1 (16384 B), completed 1, queued 0, in flight 1, saturated false
tick 4: submitted 0 (0 B), completed 1, queued 0, in flight 0, saturated false
stream complete in 4 ticks: 4/5 delivered, 1 cancelled, 49320 bytes staged
drew streamed mesh and texture; released their handles
async mesh upload is pending
async mesh upload finished and exposes its handle
ok: streamed 3 textures and one mesh, plus one async mesh upload
```

The program exits with status 0. A failed pixel check or a missing asset returns an error and
status 1.

## Rules and gotchas

- **Call `stream_tick()` outside a frame.** Inside `begin_view` / `end_view` it returns an error.
- **Drain the completion queues every frame.** They grow without bound otherwise.
- **Store job ids.** Delivery order is completion order, not queue order.
- **`saturated` is normal.** Keep drawing and try again next frame.
- **One budget, three slots.** The default budget is 512 KiB; `set_stream_budget(0)` is an error.
- **A large job still goes alone.** It cannot block the queue forever.
- **Streamed handles need cleanup.** Call `destroy_mesh` and `destroy_texture` as usual.
- **A cancelled job is never delivered.** Cancelling an in-flight job frees its GPU objects when
  its fence signals.
- **Async upload is for one mesh.** Use streaming for many assets.
- **Use a target or window frame to read pixels.** `pixels()` works on target views; window
  capture is different.

Prev: [12 — Diagnostics and metrics](12-diagnostics-and-metrics.md).
Next: [14 — Windows, SDL and input](14-windows-sdl-and-input.md).
Back to the [tutorial index](README.md).
