# 10 — The render graph

> **What it is.** A small compute/transfer frame graph. You declare named buffer resources by size
> and external images by handle, declare passes with what they read and write, and give each pass a
> callback. The graph plans one transient arena, aliases non-overlapping lifetimes into the same
> bytes, records your passes into one command buffer, inserts buffer or image barriers where
> `mark_usage`/`mark_image_usage` says the hazard is, submits, and waits.

## What it does

### Why it exists

A particle pipeline wants a scratch buffer for seeding, a long-lived instance buffer for the
simulation, a copy between them, and correct barriers between compute writes and the vertex fetch.
Doing that by hand means tracking memory, offsets, and access masks across stages. The graph does
the offsets and the barriers from declarations.

```mermaid
flowchart LR
  subgraph Decl["Declarations"]
    R1["resource 'scratch' 64 B"]
    R2["resource 'blades' 80 B × N"]
    P1["pass seed<br/>writes scratch"]
    P2["pass seed blades<br/>writes blades"]
    P3["pass update<br/>r+w blades"]
    P4["pass draw<br/>reads blades"]
  end
  subgraph Plan["compile()"]
    A["single arena<br/>aliased offsets"]
    O["pass order"]
    B["barrier plan<br/>from mark_usage"]
  end
  R1 --> A
  R2 --> A
  P1 --> O
  P2 --> O
  P3 --> O
  P4 --> O
  O --> B
  A --> B

  classDef actor fill:#E0F2FE,stroke:#0369A1,color:#0C4A6E;
  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef runtime fill:#DCFCE7,stroke:#16A34A,color:#14532D;
  classDef data fill:#FEF3C7,stroke:#D97706,color:#78350F;
  class R1,R2 actor;
  class P1,P2,P3,P4 control;
  class A,O,B runtime;
```

### Declaring

```v
mut graph := neomys.RenderGraph{}
graph.add_resource('scratch', 64)!
graph.add_resource('blades', u64(count) * u64(sizeof(neomys.Instance)))!
graph.add_pass('seed scratch', [], ['scratch'], graph_pass)
graph.add_pass('seed blades', [], ['blades'], graph_pass)
graph.add_pass('update blades', ['blades'], ['blades'], graph_pass)
graph.add_pass('draw blades', ['blades'], [], graph_pass)
graph.allocate_transients(mut renderer)!
defer {
	graph.release_transients(mut renderer)
}
```

* `add_resource(name, bytes)!` reserves a slice. Names are unique across buffers and images.
* `add_pass(name, reads, writes, callback)` records intent. Passes run in the compiled dependency
  order: a read consumes the latest preceding write, and a write starts a new version, so read-before-
  write and ping-pong resource use keep their declared dependencies even when independent passes are
  reordered.
* `allocate_transients` materialises **one** device-local buffer big enough for the peak plan, at the
  device's required alignment, and exposes each resource as a `GraphBuffer{handle, offset, size}`.
* `release_transients` waits for the device and frees the arena.

`compile()` alone returns the `GraphSchedule` without allocating:

```v
pub struct GraphSchedule {
pub:
	order      []string      // pass order
	aliases    []GraphAlias  // {name, offset, bytes} — non-overlapping names share offsets
	peak_bytes u64
	alignment  u64
}
```

`scratch` (64 B) and `blades` can share the same offset if their lifetimes do not overlap; the schedule
shows it, `peak_bytes` proves it.

### Images

An image is an external resource: the graph does not allocate it, but it does order versions and
insert layout transitions. Register a texture or a render target's resolved colour image, then mark
how a pass uses it:

```v
image := neomys.graph_image_from_texture(texture)!
graph.add_image('colour', image)
graph.add_pass('sample colour', ['colour'], [], sample_pass)
graph.mark_image_usage('colour', .shader_read)
```

`GraphImage` stores the image, view, extent, mip/layer counts, the current `layout`
(`GraphImageLayout`) and `usage` (`GraphUsage`), and the lifetime token of the resource that owns it
(`graph_image_from_render_target` does the same for a target's resolved colour image). The graph
validates that token against the renderer's registry before recording a barrier, so destroying the
owning texture or target makes the graph reject the image with an error instead of transitioning a
recycled handle; `add_image` also refuses an image with no token or an undefined layout.
`mark_image_usage` transitions `.transfer_read`, `.transfer_write`, `.shader_read`,
`.shader_write` (and the read-only shader usages) to the matching `GraphImageLayout` value; it
records an image barrier whenever layout or usage changes. Do not transition the same image outside
the graph while the graph still tracks it. If another command buffer must do it, call
`set_image_layout` only after that transition is complete, or use `transition_image` to record the
barrier in the graph itself. Both calls take a `GraphImageLayout` and reject `.undefined`; the
generated [API reference](15-api-reference.md) lists the supported layouts. `GraphUsage.color_attachment`
and `.depth_attachment` map to the corresponding attachment layouts for dynamic-rendering
attachments.

### Dynamic rendering

The target, window, PBR scene, overlay, target-post, shadow-map and shadow-atlas paths record through
`vkCmdBeginRendering`/`vkCmdEndRendering`. Their pipelines are created with
`VkPipelineRenderingCreateInfo` and `renderPass = VK_NULL_HANDLE`, so attachment formats and sample
counts come from the pipeline contract rather than a render-pass object. Multisampled targets use
`VkRenderingAttachmentInfo` resolve attachments.

The frame recorder transitions colour, resolve and depth images into attachment layouts before the
scope and back to sampleable or present layouts afterwards. Target/window ownership checks use a
renderer-local `PassIdentity` token; no target, window, overlay, post, SSAO or shadow `VkRenderPass`
or `VkFramebuffer` is created.

### The pass callback

A pass callback reads its state from `GraphPass.user_data`. One function can serve every pass:

```v
struct FieldState {
mut:
	seed_pipeline   neomys.ComputePipeline
	update_pipeline neomys.ComputePipeline
	blades          neomys.ComputeBuffer
	clock           f32
}

fn graph_pass(mut _r neomys.Renderer, pass &neomys.GraphPass,
	mut graph &neomys.RenderGraph) ! {
	if pass.user_data == unsafe { nil } {
		return error('pass ${pass.name} has no user data')
	}
	mut state := unsafe { &FieldState(pass.user_data) }
	match pass.name {
		'seed scratch' { graph.fill_buffer('scratch', 0x5eed_2026)! }
		'seed blades' {
			graph.mark_usage('blades', .shader_write)!
			graph.dispatch_particles(state.seed_pipeline, state.blades, state.clock)!
		}
		'update blades' {
			graph.mark_usage('blades', .shader_read)!
			graph.dispatch_particles(state.update_pipeline, state.blades, state.clock)!
			graph.mark_usage('blades', .shader_write)!
		}
		'draw blades' { graph.mark_usage('blades', .vertex_read)! }
		else { return error('unknown pass ${pass.name}') }
	}
}
```

`graph.mark_usage(name, usage)` is the barrier declaration: it records a buffer memory barrier in the
graph's command buffer when the usage changes, with the access and stage masks derived from
`GraphUsage`:

| Usage | Access | Stages |
| --- | --- | --- |
| `.transfer_read` / `.transfer_write` | transfer | transfer |
| `.shader_read` / `.shader_write` | shader | vertex + fragment + compute |
| `.vertex_read` | vertex attribute read | vertex input |
| `.index_read` | index read | vertex input |
| `.indirect_read` | indirect command read | draw indirect |
| `.uniform_read` | uniform read | vertex + fragment |
| `.unused` | no barrier | — |

### Running

```v
schedule := graph.execute(mut renderer)!
println('${schedule.order.len} passes, peak ${schedule.peak_bytes} bytes, '
	+ '${graph.barriers_recorded()} barriers')
```

`execute`:

1. compiles (or reuses an already allocated arena);
2. begins one command buffer, resets the barrier count and usage map;
3. runs each pass callback in order;
4. submits and **waits for the queue to idle**;
5. returns the schedule.

That wait is deliberate: the graph is a pre-frame compute/transfer pass, not a way to overlap with
the main render. The arena stays live after `execute`, so draw calls in the following frame can
still reference its slices.

### Reading back and inspecting

```v
pixels := graph.read_buffer(mut renderer, 'blades')!   // blocking staging copy
println('${graph.transient_bytes()} bytes of arena, ${graph.barriers_recorded()} barriers')
println('usage of blades: ${graph.usage('blades')}')
```

## The API

| Function | Purpose |
| --- | --- |
| `add_resource(name, bytes)!` | declare a slice |
| `add_pass(name, reads, writes, callback)` | declare a pass |
| `set_pass_user_data(name, voidptr) !` | attach callback state |
| `compile() !GraphSchedule` | plan without allocating |
| `allocate_transients(mut r) !GraphSchedule` | one arena, slices live |
| `release_transients(mut r)` | wait and free |
| `execute(mut r) !GraphSchedule` | record, submit, wait |
| `begin_recording(mut r) !` / `submit(mut r) !` | manual recording |
| `fill_buffer(name, value) !` | transfer fill |
| `copy_buffer(source, dest) !` | transfer copy |
| `dispatch_particles(pipeline, buffer, time) !` | compute pass inside the graph |
| `read_buffer(mut r, name) ![]u8` | blocking readback |
| `mark_usage(name, usage) !` | buffer barrier declaration |
| `add_image(name, image) !` | register an external image |
| `mark_image_usage(name, usage) !` | image layout/access barrier |
| `transition_image(name, layout, usage) !` | explicit image layout transition using `GraphImageLayout` |
| `set_image_layout(name, layout, usage) !` | state-only correction after an external transition |
| `image(name) ?GraphImage` / `image_usage(name) GraphUsage` | image state |
| `buffer(name) ?GraphBuffer` | slice view |
| `usage(name) GraphUsage` / `barriers_recorded() int` / `transient_bytes() u64` | diagnostics |

Types: `RenderGraph`, `GraphPass`, `GraphUsage`, `GraphImageLayout`, `GraphAlias`, `GraphBuffer`,
`GraphImage`, `GraphSchedule`.

## A real-world example: a wind field of 40,000 grass blades

Two compute passes and one draw: seed the blades once, update their sway every frame, draw them
instanced. `scratch` is a temporary buffer that aliases the blade arena because it is only alive
before the blades are written.

```v
module main

import math
import neomys
import time

const blade_count = 40000
const scratch_bytes = u64(64)

struct FieldState {
mut:
	seed_pipeline   neomys.ComputePipeline
	update_pipeline neomys.ComputePipeline
	blades          neomys.ComputeBuffer
	clock           f32
}

fn graph_pass(mut _r neomys.Renderer, pass &neomys.GraphPass,
	mut graph &neomys.RenderGraph) ! {
	if pass.user_data == unsafe { nil } {
		return error('graph pass ${pass.name} has no user data')
	}
	mut state := unsafe { &FieldState(pass.user_data) }
	match pass.name {
		'seed scratch' {
			graph.fill_buffer('scratch', 0x5eed_2026)!
		}
		'seed blades' {
			graph.mark_usage('blades', .shader_write)!
			graph.dispatch_particles(state.seed_pipeline, state.blades, state.clock)!
		}
		'update blades' {
			graph.mark_usage('blades', .shader_read)!
			graph.dispatch_particles(state.update_pipeline, state.blades, state.clock)!
			graph.mark_usage('blades', .shader_write)!
		}
		'draw blades' {
			graph.mark_usage('blades', .vertex_read)!
		}
		else {
			return error('unknown graph pass ${pass.name}')
		}
	}
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('grass field', 1100, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.5), 0.62, 0.78, 1.0]!
	})!
	mut blade := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut blade) or {}
	}

	mut graph := neomys.RenderGraph{}
	graph.add_resource('scratch', scratch_bytes)!
	graph.add_resource('blades', u64(blade_count) * u64(sizeof(neomys.Instance)))!
	graph.add_pass('seed scratch', [], ['scratch'], graph_pass)
	graph.add_pass('seed blades', [], ['blades'], graph_pass)
	graph.add_pass('update blades', ['blades'], ['blades'], graph_pass)
	graph.add_pass('draw blades', ['blades'], [], graph_pass)
	graph.allocate_transients(mut renderer)!
	defer {
		graph.release_transients(mut renderer)
	}

	mut blades := renderer.create_graph_compute_buffer(&graph, 'blades', blade_count)!
	defer {
		renderer.destroy_compute_buffer(mut blades) or {}
	}
	mut state := FieldState{
		seed_pipeline:   renderer.create_compute_pipeline()!
		update_pipeline: renderer.create_particles_update_pipeline()!
		blades:          blades
		clock:           0
	}
	defer {
		renderer.destroy_compute_pipeline(mut state.seed_pipeline) or {}
		renderer.destroy_compute_pipeline(mut state.update_pipeline) or {}
	}
	for name in ['seed scratch', 'seed blades', 'update blades', 'draw blades'] {
		graph.set_pass_user_data(name, voidptr(&state))!
	}

	mut frame := 0
	for {
		if !window.poll() {
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		state.clock = f32(frame) * 0.016
		schedule := graph.execute(mut renderer)!
		if frame == 0 {
			println('${schedule.order.join(' -> ')}  peak ${schedule.peak_bytes} bytes')
		}

		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 120.0)
		eye := [f32(math.cos(f32(frame) * 0.0025) * 18.0), 8.0,
			f32(math.sin(f32(frame) * 0.0025) * 18.0)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 1.0, 0.0]!, [f32(0.0), 1.0, 0.0]!)
		vp := neomys.mat4_mul(projection, view)

		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_mesh_instanced_gpu(blade, vp, state.blades, blade_count)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(16 * time.millisecond)
	}
}
```

Expected: a field of 40,000 blades swaying in a wind pattern, with one dispatch per pass and one
instanced draw. `graph.barriers_recorded()` tells you what the declarations cost; `scratch` shares
bytes with the blade arena because it is dead before blades are first written.

The dependency detail matters: seed writes, update reads and writes the same resource, draw reads —
each transition is a barrier the pass declares with `mark_usage`.

## Rules and gotchas

* **`execute` waits for the queue.** It is a pre-frame pass; do not use it to wrap the presented
  frame or you serialise CPU and GPU.
* **Barriers come only from `mark_usage`.** A resource touched without a declaration has no barrier
  and may be read stale.
* **Passes run in compiled dependency order.** `compile` topologically sorts from `reads`/`writes`, so
  independent passes may be reordered. A write declared after its read does not repair a missing edge.
* **`user_data` is borrowed, never freed by the graph.** Keep the pointed-to state alive across every
  `execute`, and clear callbacks before freeing it.
* **Aliasing is based on declared lifetimes.** If two resources with different lifetimes get the
  same offset, a pass is touching one without declaring it.
* **The arena must outlive draw calls that sample it.** `release_transients` waits for idle; do not
  call it while a frame referencing graph slices is recording.
* **Graphics passes are not recordable through the graph.** It records fills, copies and particle
  dispatches; the draw happens in the normal frame with `draw_mesh_instanced_gpu` or an indirect
  draw.
* **`read_buffer` stalls.** Diagnostics, not per-frame traffic.

Next: [Metrics and diagnostics](11-metrics-and-diagnostics.md) — frame stats, timings, debug names
and the HUD.