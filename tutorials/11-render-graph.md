# 11 — The render graph

![Tutorial 11 preview: render graph terminal output](files/11-render-graph/preview.png)

> **What you will build.** A headless program that declares four transient buffers and four passes.
> The passes fill a short-lived scratch buffer, seed eight particle instances with compute, update
> them in place, and copy one snapshot. The graph plans the arena, inserts barriers, submits the
> work and reads the snapshot back to prove the bytes are correct.

**Before you start:** finish [Chapter 10](10-instancing-and-gpu-culling.md). You should know what a
compute buffer is and how compute dispatches are ordered.
The complete program for this chapter is
[`files/11-render-graph/main.v`](files/11-render-graph/main.v).

## What you will learn

- How to declare buffer resources and passes with reads and writes.
- How the graph orders passes from dependencies.
- How non-overlapping resources share one transient arena.
- How `mark_usage` tells the graph where barriers are needed.
- How to execute a graph, inspect the schedule and read a result back to the CPU.

## What the render graph is for

A chain of compute passes usually needs a scratch buffer, a long-lived result buffer, a copy between
them and correct Vulkan barriers between writes and reads. Doing that by hand means tracking offsets,
memory aliases and stage masks.

`RenderGraph` does that bookkeeping from declarations:

1. You add named buffer resources with a byte size.
2. You add passes with callback functions and list what each pass reads and writes.
3. `compile()` chooses a pass order and plans offsets in one arena. Buffers whose lifetimes do not
   overlap can share bytes.
4. `allocate_transients` creates that one device-local buffer.
5. `execute` records every pass into one command buffer, inserts barriers where you declare a
   usage change, submits and waits.

The graph is for pre-frame compute and transfer work. Put normal draw calls after `execute` in the
frame that follows, as Chapter 10 does with `draw_mesh_instanced_gpu` in the full example.

## Step 1: Create a headless renderer

This example does not open a window. A headless renderer owns a Vulkan device and all compute
resources, but has no surface or swapchain. That makes it easy to run on a build machine or without
a display.

```v
module main

import neomys

// Tutorial 11: the render graph.
// Build: v -o /tmp/tutorial_11_render_graph shrew/neomys/tutorials/files/11-render-graph/main.v
// Run:   /tmp/tutorial_11_render_graph
//
// The graph declares four transient buffers, orders four passes and records the barriers. The
// built-in particle compute shaders seed and update eight Instance records in the particle
// buffer. A copy pass takes one snapshot, and the CPU reads the snapshot to prove the bytes came
// back. This example is headless: no window and no display are needed.

const particle_count = 8
const scratch_bytes = u64(64)
```

A pass callback reads its state from `GraphPass.user_data`. In this tutorial, a single callback
function serves every pass. The state holds the compute pipelines, the particle buffer and a clock
value for the shader push constants.

```v
// GraphState is the data every pass callback reads. Each pass gets this pointer through
// GraphPass.user_data.
struct GraphState {
mut:
	seed_pipeline   neomys.ComputePipeline
	update_pipeline neomys.ComputePipeline
	particles       neomys.ComputeBuffer
	clock           f32
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
```

## Step 2: Declare resources and passes

Inside `run`, create the renderer first and add the three resources. `particles` holds
`particle_count` copies of `Instance` (80 bytes each). `snapshot` holds one `Instance`, and
`scratch` is a 64-byte buffer used only by the first pass.

```v
	// A headless renderer owns a Vulkan device but no window or swapchain.
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}

	// Declare every transient resource by name and size before allocating the arena.
	mut graph := neomys.RenderGraph{}
	graph.add_resource('scratch', scratch_bytes)!
	graph.add_resource('particles', u64(particle_count) * u64(sizeof(neomys.Instance)))!
	graph.add_resource('snapshot', u64(sizeof(neomys.Instance)))!
```

Add the passes. The `reads` and `writes` lists define the dependency edges. A pass that reads a
resource waits for the latest write to that resource. A pass that writes a resource waits for
earlier readers. Here `seed scratch` writes `scratch`, `seed particles` writes `particles`,
`update particles` reads and writes `particles`, and `copy snapshot` reads `particles` and writes
`snapshot`.

```v
	// Declare the passes with their reads and writes. The graph uses these edges to order the
	// passes and to alias non-overlapping buffer lifetimes into one arena.
	graph.add_pass('seed scratch', [], ['scratch'], graph_pass)
	graph.add_pass('seed particles', [], ['particles'], graph_pass)
	graph.add_pass('update particles', ['particles'], ['particles'], graph_pass)
	graph.add_pass('copy snapshot', ['particles'], ['snapshot'], graph_pass)
```

Because `scratch` is dead before `particles` is first written, the planner can give them the same
offset in the arena. Buffers that overlap in time, such as `particles` and `snapshot`, get separate
offsets.

## Step 3: Allocate the arena and create the GPU objects

Allocate the transient arena after all resources are declared. The arena stays live until
`release_transients` waits for the GPU and frees it. This example releases it at the end of the
program, after destroying the wrappers that point into it.

```v
	// Allocate the single device-local arena for every transient buffer.
	graph.allocate_transients(mut renderer)!
	defer {
		graph.release_transients(mut renderer)
	}
```

Wrap the `particles` slice as a `ComputeBuffer` so compute dispatch and readback can use it. The
buffer view only owns its descriptor set; the graph arena owns the memory.

```v
	// Wrap the graph's particle slice as a compute buffer. The particle shaders write and update
	// the slice directly; the data never leaves the GPU.
	mut particles := renderer.create_graph_compute_buffer(&graph, 'particles', particle_count)!
	defer {
		renderer.destroy_compute_buffer(mut particles) or {}
	}
```

The example uses the built-in particle compute pipelines from Chapter 09. They take one storage
buffer and the same small push-constant block, so they fit the graph slice without custom shaders.

```v
	// The built-in particle pipelines seed and update Instance records. Chapter 09 showed how to
	// build a custom compute pipeline; this chapter keeps the focus on the graph.
	mut seed_pipeline := renderer.create_compute_pipeline()!
	defer {
		renderer.destroy_compute_pipeline(mut seed_pipeline) or {}
	}
	mut update_pipeline := renderer.create_particles_update_pipeline()!
	defer {
		renderer.destroy_compute_pipeline(mut update_pipeline) or {}
	}

	// Attach the shared state to every pass. The state must outlive every execute() call.
	mut state := GraphState{
		seed_pipeline:   seed_pipeline
		update_pipeline: update_pipeline
		particles:       particles
		clock:           0.5
	}
	for name in ['seed scratch', 'seed particles', 'update particles', 'copy snapshot'] {
		graph.set_pass_user_data(name, voidptr(&state))!
	}
```

Keep `state` alive until the graph is done. The graph stores the pointer in `GraphPass.user_data`
and never frees it.

## Step 4: Write the pass callback

Every pass calls the same `graph_pass` function. It switches on `pass.name`, casts
`pass.user_data` back to `*GraphState`, and records the work.

`mark_usage` is the barrier declaration. It tells the graph which stage will use the buffer next.
Without it, a compute pass can read stale data. The copy helper records its own transfer barriers,
so `copy_buffer` does not need extra `mark_usage` calls.

```v
// graph_pass is the single callback for all four passes. It switches on the pass name and
// declares each resource usage with mark_usage before touching the resource.
fn graph_pass(mut _r neomys.Renderer, pass &neomys.GraphPass, mut graph &neomys.RenderGraph) ! {
	if pass.user_data == unsafe { nil } {
		return error('graph pass ${pass.name} has no user data')
	}
	mut state := unsafe { &GraphState(pass.user_data) }
	match pass.name {
		'seed scratch' {
			// A transfer fill writes the short-lived scratch buffer.
			graph.fill_buffer('scratch', 0x5eed_2026)!
		}
		'seed particles' {
			// The seed shader writes fresh Instance records into the particle buffer.
			graph.mark_usage('particles', .shader_write)!
			graph.dispatch_particles(state.seed_pipeline, state.particles, state.clock)!
		}
		'update particles' {
			// The update shader reads the records, then writes them back in place. The two
			// declarations give the graph the read-after-write and write-after-read barriers.
			graph.mark_usage('particles', .shader_read)!
			graph.dispatch_particles(state.update_pipeline, state.particles, state.clock)!
			graph.mark_usage('particles', .shader_write)!
		}
		'copy snapshot' {
			// copy_buffer records its own transfer_read and transfer_write barriers.
			graph.copy_buffer('particles', 'snapshot')!
		}
		else {
			return error('unknown graph pass ${pass.name}')
		}
	}
}
```

The graph records buffer and image barriers with usage values. The common buffer values are:

| Usage | Meaning |
| --- | --- |
| `.transfer_write` | A fill or copy writes the buffer |
| `.transfer_read` | A copy reads the buffer |
| `.shader_read` | A compute or graphics shader reads the buffer |
| `.shader_write` | A compute shader writes the buffer |
| `.vertex_read` | A vertex shader fetches from the buffer |
| `.index_read` | A draw reads indices from the buffer |
| `.indirect_read` | A draw reads indirect commands from the buffer |
| `.uniform_read` | A shader reads a uniform buffer |

The callback gets `mut _r` because a real pass may need the renderer for extra work. This example
keeps all work in the graph calls.

## Step 5: Execute the graph

`execute` compiles the plan, records the passes in order, submits one command buffer, waits for the
queue to go idle and returns the schedule. The schedule lists the pass order, each resource's arena
alias, the peak arena size and the alignment.

```v
	// execute compiles the plan, records every callback in order, submits and waits.
	schedule := graph.execute(mut renderer)!
	println('pass order: ${schedule.order.join(' -> ')}')
	println('arena: ${schedule.peak_bytes} peak bytes for ${graph.transient_bytes()} bytes live; barriers: ${graph.barriers_recorded()}')
	for alias in schedule.aliases {
		println('  alias ${alias.name}: offset ${alias.offset}, ${alias.bytes} bytes')
	}
```

The alignment is raised to the device's storage-buffer offset requirement. That is why a 64-byte
scratch buffer and a 640-byte particle buffer can share offset 0, while a 80-byte snapshot starts
at a later aligned offset.

`execute` waits for the queue on purpose. Treat the graph as a pre-frame compute and transfer
stage. Do not use it to wrap the presented frame. If the graph has not allocated its arena,
`execute` allocates it for you; here we allocated it early so the compute buffer wrapper can exist
before execution.

## Step 6: Read a snapshot back to the CPU

`read_buffer` submits a staging copy and waits for it. That is fine for diagnostics and examples,
but it is a stall in a hot loop. The snapshot is one `Instance`, so the returned slice has 80 bytes.

```v
	// read_buffer submits a staging copy and waits. Copying one Instance lets us decode the
	// translation without reading the whole particle buffer.
	bytes := graph.read_buffer(mut renderer, 'snapshot')!
	if bytes.len != int(sizeof(neomys.Instance)) {
		return error('snapshot has ${bytes.len} bytes, expected ${sizeof(neomys.Instance)}')
	}
	mut first := neomys.Instance{}
	unsafe {
		vmemcpy(&first, bytes.data, int(sizeof(neomys.Instance)))
	}
	// Mat4 is a row-major [4][4]f32 array. Translation lives in column 3 of rows 0..2.
	println('first particle translation: ${first.transform[0][3]:.3f}, ${first.transform[1][3]:.3f}, ${first.transform[2][3]:.3f}')
	println('first particle tint: ${first.tint[0]:.3f}, ${first.tint[1]:.3f}, ${first.tint[2]:.3f}')
	println('read snapshot: ${bytes.len} bytes; usage(particles)=${graph.usage('particles')}; usage(snapshot)=${graph.usage('snapshot')}')
```

`compute_buffer` stores an `Instance` as a row-major `Mat4` followed by `tint`. The translation is
at `transform[0][3]`, `transform[1][3]` and `transform[2][3]`. The seed shader writes valid values,
and the update shader nudges them slightly at `clock = 0.5`, so the numbers are not zero.

## Step 7: Run it

Build and run from the repository root. It needs no display or window.

```sh
v -o /tmp/tutorial_11_render_graph shrew/neomys/tutorials/files/11-render-graph/main.v
/tmp/tutorial_11_render_graph
```

Expected output:

```text
pass order: seed scratch -> seed particles -> update particles -> copy snapshot
arena: 848 peak bytes for 848 bytes live; barriers: 5
  alias particles: offset 0, 640 bytes
  alias scratch: offset 0, 64 bytes
  alias snapshot: offset 768, 80 bytes
first particle translation: 1.143, -0.420, -1.218
first particle tint: 0.400, 0.408, 0.400
read snapshot: 80 bytes; usage(particles)=transfer_read; usage(snapshot)=transfer_read
```

The exact float values are deterministic for the built-in shaders and this clock value. `scratch`
and `particles` share offset 0 because `scratch` is dead before any pass reads or writes particles.
`snapshot` starts at 768 because offsets use the device alignment and `particles` ends at 640.

The full interactive version is
[`shrew/neomys/examples/compute/graph_particles.v`](../examples/compute/graph_particles.v). It executes the same
graph each frame, draws the particle buffer with `draw_mesh_instanced_gpu`, and shows the pass order
and barrier count in a HUD.

## Rules and gotchas

- **`execute` waits for the queue.** Use it before the presented frame, not as a replacement for
  frame recording.
- **Barriers come from `mark_usage`.** If a shader touches a buffer without a declared usage, its
  data may be stale.
- **Passes run in dependency order.** The graph compiles reads and writes into versions, so a pass
  that reads before a writer stays before that writer. Declare every read and write.
- **Aliasing follows declared lifetimes.** If you touch a buffer in a pass without declaring it,
  the planner may reuse its bytes for another buffer.
- **`user_data` is borrowed.** Keep the pointed-to state alive until every `execute` is done.
- **`read_buffer` stalls.** Use it for diagnostics, snapshots and tests, not per-frame traffic.
- **Graphics draws stay in the normal frame.** After `execute` finishes the compute passes, open
  the view and draw the graph buffer with `draw_mesh_instanced_gpu` or an indirect draw.
- **Images are external resources.** For textures and render targets, declare them with `add_image`
  and transition or mark them with `mark_image_usage` or `transition_image`. The graph tracks their
  layout and rejects an image whose owner was destroyed.

Previous: [Chapter 10](10-instancing-and-gpu-culling.md) · Next: [Chapter 12](12-diagnostics-and-metrics.md) · [Tutorial index](README.md)
