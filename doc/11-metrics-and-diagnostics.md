# 11 — Metrics and diagnostics

> **What it is.** A built-in frame meter (interval, CPU, GPU, percentiles, slow frames), per-frame
> counters (draws, instances, uploads, binds), device memory accounting, resource and staging stats,
> custom application metrics, and a trace channel. Enough to answer "why is it slow" without a
> profiler attached.

## What it does

### `StartupStats` — creation cost and cache key

`Renderer.startup_stats()` reports the stages of renderer creation: `instance_ms`, `device_ms`,
`swapchain_ms`, `pipelines_ms`, `resources_ms`, `total_ms`, plus the persisted pipeline-cache path and
the bytes loaded from it. It is captured once, so reading it later is free.

The default pipeline cache is keyed by executable name, GPU name, driver version and device id under
the system temp directory, so two applications or two GPUs cannot overwrite each other's cache. It is
written through a temporary file and renamed, so an interrupted process cannot leave a half-written
cache. Set `NEOMYS_PIPELINE_CACHE` for an explicit path (CI, packaged tools); a cold cache makes the
next run slower, never wrong.

### `PassTiming` — named GPU phases

`Renderer.pass_timings()` returns the timestamp pairs recorded for the last completed frame in the
current frame slot. The renderer names its fixed phases: `scene` (world and overlay geometry), `ssao`
when the SSAO path runs, `overlay` for the PBR tonemap/overlay pass, and `post` for a target post view.
The values are read after the slot's fence signals, so they arrive with the same one-slot delay as
`gpu_time_ms`; an empty list means the device has no timestamp bits or no pass was recorded.

Use this to attribute a frame-time regression to a phase before reaching for a capture tool. The
`NEOMYS_FRAME_BUDGET_MS` test hook turns a p95 overrun into a failure on the real-GPU gate; it is
empty by default, so the software suite only reports the numbers.

### `FrameTiming` — the rolling window

Every presented window frame and every target frame feeds one meter. It keeps **240 samples** (about
four seconds at 60 Hz) and reports:

| Field | Meaning |
| --- | --- |
| `fps` | 1000 / average frame **cost** — the uncapped rate the work allows |
| `presented_fps` | 1000 / average interval between frame starts — the rate the display shows |
| `cost_avg_ms`, `cost_p95_ms` | frame work without pacing or present waiting |
| `avg_ms`, `min_ms`, `max_ms` | interval statistics over the window |
| `p50_ms`, `p95_ms`, `p99_ms` | percentiles of the displayed interval — the honest latency numbers |
| `cpu_avg_ms`, `cpu_p95_ms` | time spent building and recording the frame, before submit |
| `gpu_avg_ms`, `gpu_p95_ms` | previous frame's timestamp pair, when supported |
| `gpu_available` | false when the device lacks timestamp support |
| `budget_ms` | slow-frame threshold, default 16.67 |
| `slow_frames` | frames whose work cost was over budget in the window |
| `total_frames`, `total_slow_frames` | cumulative since creation/reset |

A frame's cost is the larger of its CPU record time and its GPU time, so `fps` reports headroom even
when the application paces itself: an example that sleeps to 60 Hz, or a window on vsync, shows
`presented_fps` around 60 while `fps` shows what the renderer could sustain. The interval includes
present waiting, so `presented_fps` and the `avg_ms` family match what a player sees. The CPU value is
recorded around the frame build; the GPU value arrives one frame late because timestamps are read
after the submission finishes. When the device has no timestamp support the cost is the CPU record
time alone, so treat `fps` as an upper bound there; `gpu_available` says which case you are in.

```mermaid
flowchart LR
  subgraph Frame["Frame N"]
    A["begin_view<br/>timestamp A"] --> B["record draws"]
    B --> C["end_view<br/>submit + present"]
  end
  subgraph Meter["FrameMeter (240 slots)"]
    I["interval N-1→N<br/>→ fps, p95"]
    C2["cpu build time<br/>→ cpu_avg/p95"]
    G["GPU timestamps<br/>→ gpu_avg/p95<br/>(read next frame)"]
  end
  C --> I
  B --> C2
  C --> G

  classDef actor fill:#E0F2FE,stroke:#0369A1,color:#0C4A6E;
  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef data fill:#FEF3C7,stroke:#D97706,color:#78350F;
  class A,B,C actor;
  class I,C2,G data;
```

```v
timing := renderer.frame_timing()
println('${timing.fps:.0f} fps  avg ${timing.avg_ms:.2f} ms  p95 ${timing.p95_ms:.2f} ms  '
	+ 'cpu ${timing.cpu_avg_ms:.2f}  gpu ${timing.gpu_avg_ms:.2f}')
renderer.set_slow_frame_threshold(20.0)!   // flags frames over 20 ms
renderer.reset_frame_timing()              // between benchmark phases
```

`set_frame_budget` is the old name and does the same thing. Neither paces the frame rate; use
`RendererOptions.target_fps` or `set_target_fps` for that.

### `FrameStats` — what the last frame recorded

A view resets these counters when it starts, so in a frame batch (`begin_frame`/`end_frame`) they
describe the last view recorded into the batch, not the sum of its views. The batch's submission and
fence-wait counts are available as `Renderer.frame_submit_count` and `Renderer.frame_wait_count`; the
wait count includes a slot wait whose fence was already signalled, because it is the wait the frame
owed rather than the time the CPU blocked on it.

```v
pub struct FrameStats {
pub mut:
	draw_calls     int
	instance_count int
	index_count    int
	vertex_count   int
	uploaded_bytes int
	pipeline_binds int
	pbr_material_bind_ns u64
	pbr_draw_record_ns   u64
	record_ns            u64
	render_submit_wait_ns   u64
	readback_submit_wait_ns u64
	readback_cpu_ns         u64
	tonemap_cpu_ns          u64
}
```

`renderer.stats()` returns the counters for the **last completed frame**; they reset at the start of
the next one. Use them to verify batching: `draw_calls` should not grow with object count when you
instance, and `uploaded_bytes` should be zero for cached meshes. The `pbr_*` sub-timings are collected
only while `NEOMYS_PBR_PROFILE` is set. A target view's `end_view` and `tonemap_pixels` record
CPU command recording (`record_ns`), a render submit/fence wait (`render_submit_wait_ns`), a separate
image-to-buffer submit/fence wait (`readback_submit_wait_ns`), the CPU `readback_cpu_ns` memcpy, and
the CPU `tonemap_cpu_ns` helper. The submit/wait fields include CPU submission overhead and GPU
completion, not pure GPU execution time; the post-pass readback path does not record these fields.

### `MemoryPolicy` — ceilings and empty-block reclamation

`set_memory_policy` puts application-level limits on the three transient allocation paths. A zero
field means unlimited, which is the default:

```v
renderer.set_memory_policy(neomys.MemoryPolicy{
	max_buffer_bytes:  64 * 1024 * 1024
	max_staging_bytes: 8 * 1024 * 1024
	max_graph_bytes:   32 * 1024 * 1024
})!
```

`max_buffer_bytes` rejects a single buffer allocation, including compute buffers and frame-geometry
growth. On a borrowed Device it also limits the Device frame allocator, so the same check covers the
frame-slot geometry and scene buffers. `max_staging_bytes` caps combined staging capacity, divided
across the staging ring's slots. Large textures upload in row bands and large buffers upload in
chunks sized to fit one slot; a request that cannot fit a slot is rejected. Lowering the limit
shrinks oversized staging slots immediately. `max_graph_bytes` rejects a render-graph
arena before it is allocated. The checks happen before Vulkan allocation, so a rejected request does
not leave a handle behind. Limits apply to future allocations; lowering a limit does not evict live
storage. `release_staging()` waits for the device and frees the live staging slot buffers after a
load burst; the next upload grows them again. `trim_memory()` waits for the device, reaps retired
buffers and frees allocator blocks that have no live allocation; it returns the number of blocks
freed. On a borrowed Device it also covers the Device allocator that owns the frame-slot geometry
and scene buffers, and `buffer_allocator_stats()` reports that allocator together with the
renderer's own counters.

### `RendererMetrics` — one snapshot

```v
m := renderer.metrics()
println('resources ${m.resources}  live buffers ${m.deferred_buffers}')
println('allocator ${m.buffers.live}/${m.buffers.allocations} blocks, ${m.buffers.used_bytes} B')
println('staging ${m.staging.buffers} buffers, ${m.staging.capacity_bytes} B, '
	+ '${m.staging.grows} grows')
println('vram ${m.memory.live_bytes} B live, peak ${m.memory.peak_bytes} B, '
	+ '${m.memory.live_allocations} allocations')
```

Fields:

| Member | Type | Contents |
| --- | --- | --- |
| `timing` | `FrameTiming` | the rolling window above |
| `memory` | `DeviceMemoryStats` | live/peak/total allocations and bytes, freed count |
| `buffers` | `BufferAllocatorStats` | sub-allocator blocks, live allocations, used bytes |
| `staging` | `StagingStats` | staging allocations, grows, reuses, capacity |
| `frame` | `FrameStats` | last frame's counters |
| `resources` | `int` | live registered handles (meshes, textures, targets, pipelines, jobs) |
| `deferred_buffers` | `int` | buffers waiting for the GPU before free |
| `stream_enqueued/completed/cancelled/bytes` | | streamer totals |
| `custom` | `[]CustomMetric` | your metrics, sorted by name |

Every device memory allocation in Neomys goes through one tracked path, so a leak shows up as
`live_bytes` / `live_allocations` that never return to their baseline after teardown. That is the
intended use: record the baseline after setup, compare after a scene unload.

### Custom metrics

```v
renderer.set_metric('visible_units', 1280)     // gauge: replaces
renderer.add_metric('chunks_loaded', 1)        // counter: increments
println(renderer.metric('visible_units'))
for metric in renderer.metrics().custom {
	println('${metric.name} = ${metric.value}')
}
```

Names are stable strings; the snapshot sorts them, so HUDs and CSV logs do not reorder between
frames.

### Traces and validation

Neomys prints lifecycle and load diagnostics to stdout through `debug_log`. Each line starts with
`Neomys: `. It has no external logger dependency or log-level configuration. Vulkan validation is
enabled the usual way, before the process starts:

```sh
VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation VK_LOADER_DEBUG=error ./my_app
```

`validation_messages()` returns structured `ValidationMessage` values: `severity`, the layer's
stable `id_name`, `id_number`, and the prose `message`. The id stays stable when driver wording
changes, so tests and logs can match it. The sink keeps the most recent 256 messages.

Errors from the renderer itself are `IError` values with a specific message — a destroyed handle, a
stale generation, a draw outside a frame — so `or { eprintln(err); exit(1) }` is a complete
diagnostic path. The harness runs every example under validation and treats any layer message as a
failure.

## The API

| Function | Purpose |
| --- | --- |
| `frame_timing() FrameTiming` | rolling stats |
| `stats() FrameStats` | last frame's counters |
| `metrics() RendererMetrics` | everything at once |
| `memory_stats() DeviceMemoryStats` | device memory |
| `set_memory_policy(policy) !` / `memory_policy()` | allocation ceilings |
| `release_staging() !u64` | free reusable staging slot buffers |
| `trim_memory() !int` | release empty allocator blocks |
| `set_slow_frame_threshold(ms) !` | slow-frame cutoff |
| `set_frame_budget(ms) !` | alias |
| `reset_frame_timing()` | clear window and totals |
| `set_metric(name, value)` | gauge |
| `add_metric(name, delta)` | counter |
| `metric(name) f64` | read one |

Types: `FrameTiming`, `FrameStats`, `RendererMetrics`, `DeviceMemoryStats`, `BufferAllocatorStats`,
`StagingStats`, `CustomMetric`.

## A real-world example: a benchmark overlay

A spinning scene with a HUD that reports fps, frame percentiles, CPU/GPU split, draw calls and live
VRAM, plus a one-line CSV record every 60 frames. When p95 crosses 20 ms the numbers turn red and the
line is marked `SLOW`.

```v
module main

import math
import neomys
import neomys.font as nfont
import time

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('benchmark overlay', 1100, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.04), 0.05, 0.08, 1.0]!
	})!
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
	mut font := nfont.create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut font.texture) or {}
	}
	renderer.set_slow_frame_threshold(20.0)!

	mut instances := []neomys.Instance{cap: 2048}
	for i in 0 .. 2048 {
		angle := f32(i) * 0.618 * math.pi * 2.0
		radius := 2.0 + f32(i % 23) * 0.35
		instances << neomys.Instance{
			transform: neomys.mat4_translate(f32(math.cos(angle)) * radius,
				f32(i % 17) * 0.18, f32(math.sin(angle)) * radius)
			tint:      [f32(0.5) + f32(i % 5) * 0.1, 0.65, 0.9, 1.0]!
		}
	}

	mut frame := 0
	for {
		if !window.poll() {
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		eye := [f32(math.cos(f32(frame) * 0.006) * 14.0), 7.0,
			f32(math.sin(f32(frame) * 0.006) * 14.0)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 1.5, 0.0]!, [f32(0.0), 1.0, 0.0]!)
		vp := neomys.mat4_mul(projection, view)

		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_mesh_instanced_handle(cube, vp, instances)!
		renderer.set_metric('spinning_cubes', f64(instances.len))

		timing := renderer.frame_timing()
		frame_stats := renderer.stats()
		memory := renderer.memory_stats()
		over := timing.p95_ms > 20.0
		status := if over { 'SLOW' } else { 'OK' }
		tint := if over {
			[f32(1.0), 0.35, 0.3, 1.0]!
		} else {
			[f32(0.75), 0.9, 1.0, 1.0]!
		}
		renderer.draw_rect(20, 18, 470, 150, [f32(0.0), 0.0, 0.0, 0.55]!)!
		font.draw_text(mut renderer, 32, 28, 2.0, 'BENCHMARK  ${status}', tint)!
		font.draw_text(mut renderer, 32, 50, 2.0, 'FPS ${timing.fps:.0f}  AVG ${timing.avg_ms:.2f} ms  '
			+ 'P95 ${timing.p95_ms:.2f} ms  P99 ${timing.p99_ms:.2f} ms', tint)!
		font.draw_text(mut renderer, 32, 72, 2.0, 'CPU ${timing.cpu_avg_ms:.2f} ms  '
			+ 'GPU ${timing.gpu_avg_ms:.2f} ms  SLOW ${timing.slow_frames}/${timing.total_frames}', tint)!
		font.draw_text(mut renderer, 32, 94, 2.0, 'DRAWS ${frame_stats.draw_calls}  '
			+ 'INSTANCES ${frame_stats.instance_count}  VRAM ${memory.live_bytes / u64(1024)} KB', tint)!

		if frame % 60 == 0 {
			println('frame,${frame},fps,${timing.fps:.1f},avg,${timing.avg_ms:.3f},'
				+ 'p95,${timing.p95_ms:.3f},cpu,${timing.cpu_avg_ms:.3f},'
				+ 'gpu,${timing.gpu_avg_ms:.3f},draws,${frame_stats.draw_calls},'
				+ 'vram,${memory.live_bytes}')
		}
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(16 * time.millisecond)
	}
}
```

Expected: a HUD with a steady 60 fps line, one draw call for 2,048 cubes, and CSV lines every second.
Raising the instance count until p95 crosses 20 ms turns the text red — that is the whole feedback
loop.

## Rules and gotchas

* **`stats()` is last frame, not cumulative.** For trends use `frame_timing()` counters.
* **`fps` is uncapped, `presented_fps` is not.** The interval (and `avg_ms`) includes present waiting
  and any pacing the application applies; `fps` and `cost_*` come from the frame's own work, so a
  60 Hz app still shows the headroom it has.
* **GPU timing is one frame late and optional.** Check `gpu_available` before displaying it.
* **The window is 240 frames, not all history.** Slow frames older than ~4 s at 60 Hz are gone;
  `total_slow_frames` keeps the long count.
* **`set_metric` re-sorts the snapshot.** Sort order is by name, not insertion.
* **`live_bytes` includes staging and shadow maps.** It is a footprint gauge, not just mesh memory.
* **Logging goes to stdout.** Validation and loader errors also go to stderr; keep them separate
  in CI.
* **Diagnostics are printed unconditionally.** Neomys has no configurable logger or compile-time
  log level. Every `debug_log` call prints to stdout with a `Neomys:` prefix. Shrew's own framework
  logs still use `Config.log_profile` and `v -g`.

Next: [Windows and input](12-windows-and-input.md) — the three window backends, resize, keyboard and
mouse.