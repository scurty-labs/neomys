# 09 — Streaming and async uploads

> **What it is.** Two ways to get data to the GPU without a visible hitch. **Streaming** is a
> budgeted queue: you enqueue meshes, textures or buffer bytes, and each `stream_tick()` moves a
> slice of them through one of three transfer slots, never blocking. **Async mesh upload** is a
> single-asset fence: submit a mesh, poll or wait for it, get its handle.

## What it does

### The streaming queue

The renderer keeps:

* a priority queue of jobs (higher priority first, then enqueue order);
* **three** transfer slots, each with its own staging buffer, command buffer and fence;
* a byte budget per tick (default **512 KiB**, configurable).

`stream_tick()`:

1. reaps slots whose fences have signalled and moves their assets to the ready queues;
2. picks jobs until the byte budget is spent (a job larger than the budget is submitted alone so the
   queue always progresses);
3. copies payloads into a free slot's staging buffer, records the copies, submits without waiting;
4. returns what happened: `completed`, `submitted`, `submitted_bytes`, `queued`, `in_flight`,
   `saturated`.

`saturated` means all three slots were still busy and nothing was submitted — the caller is
producing faster than the GPU drains, and the right response is to keep drawing.

```mermaid
sequenceDiagram
  box rgba(224, 242, 254, 0.45) Game
    participant G as frame loop
  end
  box rgba(245, 243, 255, 0.55) Neomys
    participant Q as stream queue
    participant S as 3 slots
  end
  box rgba(220, 252, 231, 0.55) GPU
    participant T as transfer queue
  end
  G->>Q: stream_mesh / stream_texture / stream_buffer
  G->>S: stream_tick() (budget)
  S->>T: submit copies (no wait)
  T-->>S: fence signals
  G->>S: next stream_tick() reaps
  S-->>G: pop_streamed_mesh/texture/buffer
```

### Enqueueing

```v
id := renderer.stream_mesh(mesh)!                    // copied; caller keeps its slices
id := renderer.stream_mesh_with_priority(mesh, 10)!  // higher first
id := renderer.stream_texture(w, h, rgba)!
id := renderer.stream_texture_options(w, h, rgba, options, priority)!
id := renderer.stream_buffer(&buffer, bytes)!        // buffer must have transfer_dst usage
```

Validation happens **at enqueue**, not mid-tick: a wrong pixel count, a degenerate mesh, a buffer
too small — each fails on the call that made the mistake.

`stream_buffer` copies into a buffer you already own. It is how you fill a large storage buffer
without one giant blocking `update_storage_buffer`: enqueue chunks with priorities, and wait for
`pop_streamed_buffer` before the first dispatch that reads it.

### Collecting completed assets

```v
for {
	entry := renderer.pop_streamed_mesh() or { break }
	stalls << entry.handle
	models << id_to_model[entry.id]
}
for {
	tex := renderer.pop_streamed_texture() or { break }
	...
}
for {
	_ := renderer.pop_streamed_buffer() or { break }
	// the buffer's bytes are now safe to read on the GPU
}
```

The queues are FIFO of completion. Drain them every frame; each `pop` is `?T`, so an `or { break }`
loop drains without a count.

### Progress and control

```v
stats := renderer.stream_stats()
println('${stats.completed}/${stats.total}  ${stats.progress() * 100:.0f}%  '
	+ '${stats.bytes_uploaded} bytes, ${stats.in_flight} in flight')
if renderer.stream_idle() {
	// everything enqueued has landed
}
renderer.cancel_stream(id)   // false if unknown or already delivered
```

`StreamStats.progress()` divides completed by total-ever-enqueued, so cancelling a job moves
progress forward, never backwards. `renderer.set_stream_budget(bytes)` changes the per-tick budget
(0 is rejected; use the default by not calling it).

### Async mesh upload

For one asset where you want a handle later, without the queue:

```v
mut upload := renderer.begin_async_mesh_upload(mesh)!
// ... frames pass; the mesh is copied to staging and submitted immediately ...
if upload.pending() {
	// not done yet
}
if handle := upload.completed_handle() {
	// ready without waiting: the fence has signalled
	scene << handle
}
// or block until it is ready:
handle := renderer.finish_async_mesh_upload(mut upload)!
// or abandon it (waits, then frees staging and device buffers):
renderer.cancel_async_mesh_upload(mut upload)!
```

`finish_async_mesh_upload` waits up to five seconds on the copy fence, then registers the handle.
The renderer owns the staging state, so dropping a pending upload cannot leak; cancel still cleans
up eagerly.

## The API

| Function | Purpose |
| --- | --- |
| `stream_mesh(mesh) !u64` | queue geometry |
| `stream_mesh_with_priority(mesh, priority) !u64` | |
| `stream_texture(w, h, rgba) !u64` | queue pixels |
| `stream_texture_options(w, h, rgba, options, priority) !u64` | |
| `stream_buffer(&buffer, bytes) !u64` | queue a copy into your buffer |
| `stream_buffer_with_priority(&buffer, bytes, priority) !u64` | |
| `stream_tick() !StreamTick` | one budgeted step, outside a frame |
| `stream_tick_budget(budget) !StreamTick` | |
| `pop_streamed_mesh() ?StreamedMesh` | completed geometry |
| `pop_streamed_texture() ?StreamedTexture` | |
| `pop_streamed_buffer() ?StreamedBuffer` | |
| `stream_stats() StreamStats` | |
| `stream_idle() bool` | |
| `cancel_stream(id) bool` | |
| `set_stream_budget(bytes) !` | |
| `stream_budget() u64` | |
| `begin_async_mesh_upload(mesh) !AsyncMeshUpload` | |
| `pending() bool` / `completed_handle() ?MeshHandle` | on the upload |
| `finish_async_mesh_upload(mut upload) !MeshHandle` | |
| `cancel_async_mesh_upload(mut upload) !` | |

Types: `StreamKind`, `StreamedMesh`, `StreamedTexture`, `StreamedBuffer`, `StreamStats`,
`StreamTick`, `AsyncMeshUpload`.

## A real-world example: a night market that fills in

Sixty stalls, each a differently proportioned box, streamed in over the first seconds while the
camera already orbits. High priority for the ten nearest stalls, low for the rest. The frame loop
drains completions, draws everything that has landed, and prints progress.

```v
module main

import math
import neomys
import time

const stall_count = 60

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('night market', 1100, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.025, 0.04, 1.0]!
	})!

	mut models := map[u64]neomys.Mat4{}
	for i in 0 .. stall_count {
		angle := f32(i) * 0.618 * math.pi * 2.0
		radius := 4.0 + f32(i % 13) * 0.55
		w := 0.6 + f32(i % 5) * 0.12
		h := 0.5 + f32(i % 7) * 0.1
		d := 0.7 + f32(i % 3) * 0.15
		// One cube, proportioned per stall by the model matrix.
		model := neomys.mat4_mul(
			neomys.mat4_translate(f32(math.cos(angle)) * radius, h * 0.5,
				f32(math.sin(angle)) * radius),
			neomys.mat4_scale(w, h, d))
		priority := if radius < 10.0 { 10 } else { 0 }
		id := renderer.stream_mesh_with_priority(neomys.cube_mesh(), priority)!
		models[id] = model
	}

	mut handles := []neomys.MeshHandle{cap: stall_count}
	mut transforms := []neomys.Mat4{cap: stall_count}
	mut drained := 0
	mut frame := 0
	for {
		if !window.poll() {
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		tick := renderer.stream_tick()!
		for {
			entry := renderer.pop_streamed_mesh() or { break }
			handles << entry.handle
			transforms << models[entry.id]
			drained++
		}
		if tick.saturated && frame % 120 == 0 {
			println('transfer slots busy: ${tick.in_flight} in flight, ${tick.queued} queued')
		}

		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 60.0)
		eye := [f32(math.cos(f32(frame) * 0.003) * 14.0), 6.0,
			f32(math.sin(f32(frame) * 0.003) * 14.0)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 0.5, 0.0]!, [f32(0.0), 1.0, 0.0]!)
		vp := neomys.mat4_mul(projection, view)

		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		for i, handle in handles {
			renderer.draw_mesh_handle(handle, neomys.mat4_mul(transforms[i], vp))!
		}
		renderer.end_view(mut frame_view)!
		frame++
		if drained == stall_count && frame % 60 == 0 {
			stats := renderer.stream_stats()
			println('all ${stall_count} stalls resident after ${frame} frames '
				+ '(${stats.bytes_uploaded} bytes streamed)')
		}
		time.sleep(16 * time.millisecond)
	}
	for mut handle in handles {
		renderer.destroy_mesh(mut handle) or {}
	}
}
```

Expected: an empty plaza that fills with stalls over the first seconds, nearest ones appearing
first. Frame time stays flat because each `stream_tick` stages a bounded number of bytes and never
waits.

## Rules and gotchas

* **`stream_tick` must be outside a view frame** (`begin_view` … `end_view`). It allocates and submits
  its own command buffer.
* **Enqueued meshes are copied.** You can drop the CPU `Mesh` immediately; the queue owns the data.
* **Streamed handles are ordinary handles.** Destroy them with `destroy_mesh` / `destroy_texture`
  like anything else.
* **Drain the completion queues every frame.** They grow unbounded otherwise, and the assets never
  reach your scene.
* **`bytes_pending` includes queued bytes, not in-flight.** Use `stream_idle()` for "all landed".
* **`stream_buffer` does not allocate.** The destination must already exist with transfer-dst usage
  and must outlive the job.
* **Async mesh uploads are one asset at a time.** For many, use the streamer; for one, the fence.
* **Cancelling an in-flight job is deferred.** Its GPU objects are freed when its fence signals, not
  on the cancel call.

Next: [The render graph](10-render-graph.md) — declaring passes and transient resources instead of
hand-ordering every barrier.