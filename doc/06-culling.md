# 06 — GPU culling

> **What it is.** A `CullSystem` keeps a mesh's instances in GPU memory and runs a compute pass that
> tests each instance against the camera frustum. Visible instances become indirect draw commands;
> invisible ones become commands with `instanceCount = 0`. The CPU never sees a per-object decision.

## What it does

A cull system owns three buffers:

| Buffer | Contents |
| --- | --- |
| instances | one `Instance` (80 bytes: 4×4 matrix + tint) per object, device-local |
| commands | one `IndirectCommand` (20 bytes) per instance |
| visible | a single `u32` counter the shader increments |

The cull shader (`shaders/cull.comp`) runs one invocation per instance:

1. read the instance's transform;
2. compute its centre (the matrix translation) and radius
   (`mesh.bounds_radius × largest matrix column length`);
3. test the bounding sphere against the six clip planes;
4. if visible, write `{index_count, instanceCount = 1, firstIndex = 0, vertexOffset = 0,
   firstInstance = i}` and bump the counter; otherwise return early and leave the command at zero.
   The command and visible buffers are zero-filled at creation and before every dispatch, so drawing
   before the first dispatch submits only empty commands.

`draw_culled` then issues a counter-limited indirect draw: `vkCmdDrawIndexedIndirectCount` where the
device supports it, a multi-draw over every command where it does not, and a per-command loop as the
last resort. With indirect-count or multi-draw support, ten thousand objects cost one compute
dispatch and one draw call; the portable fallback costs one call per instance.

```mermaid
flowchart LR
  subgraph CPU["CPU"]
    I["instances<br/>(update_cull_instances)"]
    D["draw_culled(mesh, vp)"]
  end
  subgraph GPU["GPU"]
    B["instance buffer"]
    C["cull.comp<br/>sphere vs 6 planes"]
    K["indirect commands"]
    V["visible counter"]
    R["counter-limited<br/>indirect draw"]
  end
  I --> B --> C
  C --> K
  C --> V
  D --> R
  V --> R
  K --> R

  classDef actor fill:#E0F2FE,stroke:#0369A1,color:#0C4A6E;
  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef runtime fill:#DCFCE7,stroke:#16A34A,color:#14532D;
  classDef data fill:#FEF3C7,stroke:#D97706,color:#78350F;
  class I,D actor;
  class K,V data;
  class B,C,R runtime;
```

### Creating one

```v
mut pipeline := renderer.create_cull_pipeline()!
mut cull := renderer.create_cull_system(cube, instances)!
defer {
	renderer.destroy_cull_system(mut cull) or {}
	renderer.destroy_compute_pipeline(mut pipeline) or {}
}
```

`create_cull_system` records the mesh's `index_count` and `bounds_radius` and refuses:

* a destroyed or stale mesh handle;
* a mesh whose `bounds_radius` is zero (degenerate geometry has no volume to test);
* zero instances.

The instance count is set at creation and has no fixed upper limit; the system allocates its buffers
for the count you pass. To change which objects exist, rewrite the instance data with
`update_cull_instances` (same length), not by creating a new system. Destroy the system with
`destroy_cull_system` before destroying the renderer; live cull systems are caller-owned.

### Dispatching

```v
// Blocks until the GPU finishes the cull pass.
renderer.dispatch_cull(pipeline, mut cull, view_projection)!

// Returns immediately; the draw in this frame is ordered after it on the queue.
renderer.dispatch_cull_async(pipeline, mut cull, view_projection)!

frame_view.clear = clear
renderer.begin_view(mut frame_view)!      // frame_view: created once with create_window_view
renderer.draw_culled(cube, view_projection, cull)!
renderer.end_view(mut frame_view)!
```

`dispatch_cull_async` submits its own command buffer with a reusable fence and returns. Because the
graphics submission happens later on the same queue, the indirect commands are complete by the time
the draw executes — no CPU wait, no `wait_idle`.

`read_cull_visible(mut cull) !u32` waits on the ring fence and returns how many instances were
visible. The cull comment calls it *conservative*: the ring may have recycled its slot for later work,
so a satisfied fence only proves the dispatch finished, which is all a diagnostic count needs.

### Updating instances

```v
renderer.update_cull_instances(mut cull, new_instances)!
```

Replaces every transform. The copy is staged, queued behind any in-flight dispatch and waited on, so
it is safe but blocking. Use it when the object set or transforms change — for example when a chunk
streams in, or when a simulation tick moves units. For animation that changes every frame, prefer
writing the instance buffer through compute or reusing the same transforms.

### The shader contract

| Constant | Value |
| --- | --- |
| instance struct | `mat4 rows; vec4 tint;` (std430 stride 80) |
| push constants | `mat4 view_projection; uint count; uint index_count; float radius; float pad;` (80 bytes) |
| bindings | 0 = instances, 1 = commands, 2 = visible counter |
| workgroup | 64 invocations, one per instance |

The `radius` is the mesh's bounding radius scaled by the largest column length of the instance
matrix. That is a conservative bound for translate/rotate/uniform or non-uniform scale (TRS), so
such objects cull correctly, and it is why a mesh's bounds must be computed from its own vertices
(`upload_mesh` does it). A general affine matrix with shear can need a larger radius than the
largest column length; keep sheared transforms out of culled instances or bake the shear into the
mesh.

## The API

| Function | Purpose |
| --- | --- |
| `create_cull_pipeline() !ComputePipeline` | load `cull.comp.spv` |
| `create_cull_system(mesh &MeshHandle, instances []Instance) !CullSystem` | bind one mesh |
| `dispatch_cull(pipeline, mut system, view_projection) !` | blocking |
| `dispatch_cull_async(pipeline, mut system, view_projection) !` | returns immediately |
| `read_cull_visible(mut system) !u32` | wait and read the counter |
| `update_cull_instances(mut system, instances) !` | replace transforms |
| `draw_culled(mesh, view_projection, &system) !` | counter-limited indirect draw |
| `destroy_cull_system(mut system) !` | |

Fields: `CullSystem.count`, `.index_count`, `.radius`, `.visible`.

## A real-world example: a forest of 20,000 trees

A tree line around a clearing. Each tree is the same trunk mesh with its own transform; the camera
moves, and only the trees inside the view are drawn. The HUD shows the visible count, read back once
every 30 frames.

```v
const tree_count = 20000

fn run() ! {
	mut window := neomys.create_window('treeline', 1100, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.55), 0.66, 0.8, 1.0]!
	})!

	mut trunk := renderer.upload_mesh(neomys.cube_mesh())!
	mut cull_pipeline := renderer.create_cull_pipeline()!

	mut trees := []neomys.Instance{cap: tree_count}
	for i in 0 .. tree_count {
		angle := f32(i) * 0.618 * math.pi * 2.0
		radius := 8.0 + f32(i % 97) * 0.6
		height := 1.2 + f32(i % 11) * 0.15
		trees << neomys.Instance{
			transform: neomys.mat4_mul(
				neomys.mat4_translate(f32(math.cos(angle)) * radius, height * 0.5,
					f32(math.sin(angle)) * radius),
				neomys.mat4_mul(neomys.mat4_rotate_y(angle),
					neomys.mat4_scale(0.28, height, 0.28)))
			tint: [f32(0.25) + f32(i % 7) * 0.03, 0.38, 0.22, 1.0]!
		}
	}
	mut cull := renderer.create_cull_system(trunk, trees)!
	defer {
		renderer.destroy_cull_system(mut cull) or {}
		renderer.destroy_compute_pipeline(mut cull_pipeline) or {}
		renderer.destroy_mesh(mut trunk) or {}
	}

	mut frame := 0
	for {
		if !window.poll() {
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		angle := f32(frame) * 0.006
		eye := [f32(math.cos(angle) * 26.0), 9.0, f32(math.sin(angle) * 26.0)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 1.0, 0.0]!, [f32(0.0), 1.0, 0.0]!)
		vp := neomys.mat4_mul(neomys.mat4_perspective(f32(math.radians(55)),
			f32(renderer.width) / f32(renderer.height), 0.1, 200.0), view)

		renderer.dispatch_cull_async(cull_pipeline, mut cull, vp)!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_culled(trunk, vp, cull)!
		if frame % 30 == 0 {
			renderer.set_metric('trees_visible', f64(renderer.read_cull_visible(mut cull)!))
		}
		renderer.end_view(mut frame_view)!
		frame++
	}
}
```

Expected: 20,000 trees in a ring; turning the camera changes how many are submitted, and the HUD
metric settles at the few thousand inside the frustum. The frame costs one dispatch and, on
indirect-count or multi-draw hardware, one draw.

To move trees, call `update_cull_instances(mut cull, trees)!` after editing the slice. Remember it
blocks; do it on the frames where the forest actually changes.

## Rules and gotchas

* **Draw the mesh the system was created for.** `draw_culled` compares handle generations and errors
  otherwise.
* **Dispatch before draw, in the same frame.** `dispatch_cull_async` then `draw_culled` inside one
  `begin_view` is the intended order; the queue orders them.
* **The instance count is fixed.** `update_cull_instances` requires exactly `system.count` entries.
* **`update_cull_instances` blocks.** It waits for the queue, so per-frame calls at high frequency
  are a CPU stall (still cheaper than uploading 20k transforms every draw).
* **`visible` is diagnostic.** Drawing uses the GPU counter, not `system.visible`.
* **Zero-radius meshes are rejected.** If you build geometry procedurally, `upload_mesh` computes the
  radius for you; a mesh with all vertices at the origin has none.
* **Culling is frustum-only.** There is no occlusion culling and no LOD; both would be new compute
  passes over the same buffers.

Next: [Compute](07-compute.md) — the general compute pipeline that this cull pass is built on, plus
particles and GPU-driven instancing.