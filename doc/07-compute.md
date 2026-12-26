# 07 — Compute

> **What it is.** A compute pipeline runs SPIR-V over buffers without a render pass. Neomys has two
> layers: a **generic job** API (`create_compute_pipeline_from_spv` + `create_compute_job` +
> `dispatch_compute`) for your own shaders, and **built-in particle** helpers for the common
> instance-buffer simulation, plus the cull pipeline from [chapter 06](06-culling.md).

## What it does

### The dispatch shape

```v
pipeline := renderer.create_compute_pipeline_from_spv(words, neomys.ComputePipelineOptions{
	bindings:            [neomys.ComputeBindingKind.storage, .uniform]
	push_constant_size:  16
})!
job := renderer.create_compute_job(pipeline, [
	neomys.ComputeBinding{ kind: .storage, buffer: positions },
	neomys.ComputeBinding{ kind: .uniform, buffer: params },
])!
defer {
	renderer.destroy_compute_job(mut job) or {}
}
renderer.dispatch_compute(job, push_bytes, [u32(positions.len / 64), 1, 1])!
```

A dispatch:

1. validates push-constant length against the pipeline;
2. records `bind pipeline → bind descriptor set → pushConstants → dispatch`;
3. records a **barrier** after the dispatch so the next dispatch or draw on the same queue sees the
   writes;
4. submits on its own command buffer (not waited on).

The job is a *binding set*, created once: the buffers keep their identity, and only their contents
change between dispatches. Reusing one job avoids re-allocating a descriptor set per frame.

```mermaid
sequenceDiagram
  box rgba(224, 242, 254, 0.45) Setup
    participant J as create_compute_job
  end
  box rgba(245, 243, 255, 0.55) Neomys
    participant D as dispatch_compute
    participant Q as Queue
  end
  box rgba(220, 252, 231, 0.55) GPU
    participant C as compute shader
  end
  J->>D: job + push constants + groups
  D->>Q: bind, push, dispatch, barrier
  Q->>C: run invocations
  C-->>Q: storage writes
  Note over D,Q: later draw sees the writes, no caller barrier
```

### Buffers

| Call | Memory | Use |
| --- | --- | --- |
| `create_storage_buffer(size) !Buffer` | device-local | shader read/write |
| `create_uniform_buffer(size) !Buffer` | device-local, updated through staging | small per-dispatch params |
| `update_storage_buffer(&buffer, bytes) !` | stages and waits | initial data, occasional edits |
| `clear_buffer(&buffer, value) !` | fills every byte | zeroing counters/state |
| `read_buffer(&buffer, size) ![]u8` | waits | diagnostics, CPU feedback |
| `destroy_buffer(mut buffer) !` | | |

`update_storage_buffer` and `read_buffer` are **blocking** by design: they are setup and diagnostic
paths, not per-frame traffic. The per-frame path is "dispatch reads and writes buffers on the GPU,
draw consumes them".

### The built-in particle path

```v
mut pipeline := renderer.create_compute_pipeline()!
mut particles := renderer.create_compute_buffer(50_000)!   // 50k particles, one instance each
defer {
	renderer.destroy_compute_buffer(mut particles) or {}
	renderer.destroy_compute_pipeline(mut pipeline) or {}
}

// frame_view: the window view, created once with create_window_view.
// per frame, before begin_view:
renderer.dispatch_particles(pipeline, particles, elapsed_seconds)!

frame_view.clear = clear
renderer.begin_view(mut frame_view)!
renderer.draw_mesh_instanced_gpu(small_cube, vp, particles, 50_000)!
renderer.end_view(mut frame_view)!
```

`create_compute_buffer(count)` allocates `count × sizeof(Instance)` (80 bytes) with
`storage | vertex | transfer_dst` usage and a descriptor set over the whole range — which is why the
same buffer is both a compute output and a vertex binding. `dispatch_particles` writes a matrix and
tint per particle; `draw_mesh_instanced_gpu` binds the buffer as instance data and draws `count`
instances with the mesh.

The built-in **seed** shader is time-driven: it reads `time` and `count` as push constants and
computes each particle's transform analytically, so re-dispatching it is idempotent and there is
nothing to clear. `create_particles_update_pipeline()` is the stateful counterpart: it reads the
seeded transforms and nudges them in place, which is what the render graph example chains for a
read-after-write dependency.

### Custom instance simulation

For your own storage output, the contract is the same 80-byte layout:

```v
struct Particle {
	transform [16]f32   // column-major mat4, std430, 64 bytes
	tint      [4]f32    // 16 bytes
}
```

`create_compute_buffer(count)` already allocates that exact stride with storage, vertex and
transfer usage, so the simplest custom simulation is: keep the built-in `ComputeBuffer`, bind it to
*your* pipeline's storage binding at binding 0, and dispatch your shader. `draw_mesh_instanced_gpu`
then consumes it unchanged. `create_storage_buffer` is for plain storage (and is not vertex-usable);
to draw from arbitrary buffers, use `draw_mesh_instanced_indirect` with commands your shader wrote.

## The API

| Function | Purpose |
| --- | --- |
| `create_compute_pipeline() !ComputePipeline` | built-in particle seed (analytic) |
| `create_particles_update_pipeline() !ComputePipeline` | stateful in-place particle update |
| `create_compute_pipeline_from_spv(words, options) !ComputePipeline` | your SPIR-V |
| `destroy_compute_pipeline(mut pipeline) !` | |
| `create_compute_job(&pipeline, bindings) !ComputeJob` | bind buffers once |
| `dispatch_compute(&job, push_bytes, groups) !` | record + submit + barrier |
| `destroy_compute_job(mut job) !` | |
| `create_storage_buffer(size) !Buffer` | |
| `create_uniform_buffer(size) !Buffer` | |
| `update_storage_buffer(&buffer, bytes) !` | blocking |
| `clear_buffer(&buffer, value) !` | |
| `read_buffer(&buffer, size) ![]u8` | blocking |
| `destroy_buffer(mut buffer) !` | |
| `create_compute_buffer(count) !ComputeBuffer` | instance-shaped storage |
| `dispatch_particles(&pipeline, &buffer, time) !` | |
| `draw_mesh_instanced_gpu(&mesh, vp, &buffer, count) !` | GPU instance draw |
| `destroy_compute_buffer(mut buffer) !` | |

Types: `ComputePipeline`, `ComputePipelineOptions`, `ComputeBinding`, `ComputeBindingKind`,
`ComputeJob`, `ComputeBuffer`, `Buffer`.

## A real-world example: fireflies over a pond

30,000 fireflies, each a 3 cm cube, animated entirely on the GPU. The CPU uploads nothing per frame
and issues one dispatch plus one instanced draw. A HUD readout shows the particle count.

```v
module main

import math
import neomys
import time

const fireflies = 30000

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('fireflies', 1100, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.015), 0.02, 0.03, 1.0]!
	})!

	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	mut seed := renderer.create_compute_pipeline()!   // analytic seed pass
	mut swarm := renderer.create_compute_buffer(fireflies)!
	defer {
		renderer.destroy_compute_buffer(mut swarm) or {}
		renderer.destroy_compute_pipeline(mut seed) or {}
		renderer.destroy_mesh(mut cube) or {}
	}

	mut frame := 0
	for {
		if !window.poll() {
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		t := f32(frame) * 0.016
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 60.0)
		eye := [f32(math.cos(t * 0.05) * 9.0), 3.4, f32(math.sin(t * 0.05) * 9.0)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 1.6, 0.0]!, [f32(0.0), 1.0, 0.0]!)
		vp := neomys.mat4_mul(projection, view)

		renderer.dispatch_particles(seed, swarm, t)!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_mesh_instanced_gpu(cube, vp, swarm, fireflies)!
		renderer.set_metric('fireflies', f64(fireflies))
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(16 * time.millisecond)
	}
	println('rendered ${frame} frames, ${fireflies} fireflies')
}
```

Expected: a slowly swirling cloud of tiny lit cubes over a dark surface, at a steady frame rate; the
CPU cost is independent of `fireflies`. The seed shader's analytic motion means no buffers are
cleared and no state is kept between frames.

Note the mesh's colour: instances' `tint` comes from the compute output, so a plain white cube picks
up each particle's colour.

## Rules and gotchas

* **Push-constant bytes must match exactly.** `dispatch_compute` errors when the slice length differs
  from `ComputePipelineOptions.push_constant_size`.
* **Group counts are in workgroups, not invocations.** One invocation per element means
  `ceil(count / workgroup_size)` groups.
* **Zero on any axis is rejected.** Dispatch is always 3D; use 1 for unused axes.
* **The job's buffer set is fixed.** `create_compute_job` validates kind, offset and size once;
  change contents, not bindings.
* **`read_buffer` and `update_storage_buffer` stall the queue.** They stage, copy and wait. Once
  per frame for parameters is tolerable; inside a draw loop it is not.
* **Instance buffers grow.** Instanced and sprite draws and compute buffers have no fixed 4,096
  ceiling: the per-frame geometry buffers double when a frame needs more
  (`renderer.limits().max_instances` reports the current size, and `FrameLimits.grows_on_demand`
  says it is a size, not a ceiling), shadow maps and shadow atlases grow their host instance buffers
  on demand, and `create_compute_buffer` accepts any non-zero count. GPU culling also accepts any
  non-zero instance count; its buffers are sized at creation.
* **Descriptor pools grow with content.** Textures, materials, compute buffers, compute jobs, cull
  systems and environments each own their descriptor pool, so live counts have no shared 1,024-set
  ceiling.
* **Destroy compute handles before the renderer.** Compute buffers, jobs and pipelines are
  caller-owned; renderer teardown does not reclaim live compute handles.
* **No compute-to-graphics overlap.** Dispatches submit on the same queue as draws, so a heavy
  dispatch delays the frame; budget it like any other GPU pass.
* **SPIR-V loading is yours.** `create_compute_pipeline_from_spv` takes `[]u32` words; read the file
  as 32-bit words (`os.read_file_array<u32>(path)`), not bytes.

Next: [Custom pipelines](08-custom-pipelines.md) — your own vertex and fragment shaders, with the
same caching, instancing and target support as the built-ins.