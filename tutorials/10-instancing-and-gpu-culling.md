# 10 — Instancing and GPU culling

![Tutorial 10 preview: instanced cubes and culled field](files/10-culling/preview.png)

> **What you will build.** One window with two groups of cubes. A compact group of 64 cubes spins
> in the centre and uses direct instancing. A wide field of 252 cubes uses a GPU culling pass, so
> only the cubes inside the camera view become draw work. The console prints the visible count and
> the draw-call count.

**Before you start:** finish [Chapter 09](09-compute-shaders.md). You should know how to create a
window, upload a mesh, draw a mesh handle and read renderer statistics.
The complete program for this chapter is
[`files/10-culling/main.v`](files/10-culling/main.v).

## What you will learn

- What an `Instance` holds and why instancing reduces CPU work.
- How `draw_mesh_instanced_handle` draws many copies of one mesh in one call.
- How a `CullSystem` keeps instance data on the GPU.
- How `dispatch_cull_async` and `draw_culled` remove objects outside the camera frustum.
- When to update cull instances and when to leave them alone.

## Three ways to draw many copies

Neomys has three paths for repeated geometry. They share the same idea: upload one mesh once, then
give each copy its own transform and tint.

| Path | You provide | Best for |
| --- | --- | --- |
| Direct instancing: `draw_mesh_instanced_handle` | A `[]Instance` slice each frame | Small or medium groups whose transforms change every frame |
| Indirect instancing: `draw_mesh_instanced_indirect` | A `[]Instance` slice plus `[]IndirectCommand` records | Several independent draw ranges in one call |
| GPU culling: `CullSystem` + `draw_culled` | One `[]Instance` slice at creation or update time | Large sets that mostly stay still, where many copies are off screen |

From the API reference, an `Instance` is a 16-float model matrix plus a 4-float colour tint:

```v
pub struct Instance {
pub:
	transform Mat4
	tint      [4]f32
}
```

This chapter uses direct instancing for the moving group and GPU culling for the static field. The
[`indirect_cubes.v`](../examples/rendering/indirect_cubes.v) example shows the indirect path.

## Step 1: Set up the window, view and shared cube

Start with one window, one renderer, one window view and one uploaded cube. The cleanup `defer`
calls `destroy()` on the renderer before the window because the surface belongs to the window.
`upload_mesh` also computes the cube's bounds radius. The cull pass needs that radius later.

```v
module main

import math
import os
import time
import neomys

// Tutorial 10: GPU instancing and culling.
// Build: v -d x11 -o /tmp/tutorial_10_culling shrew/neomys/tutorials/files/10-culling/main.v
// Run:   /tmp/tutorial_10_culling 2        (or pass another frame count; close the window to quit)
//
// The small cube group in the middle uses draw_mesh_instanced_handle. Its transforms change every
// frame, so the renderer copies them into the frame buffer. The wide field of cubes uses a
// CullSystem: the transforms stay on the GPU, a compute pass tests them against the camera
// frustum, and draw_culled issues only the visible instances.

const direct_side = 4 // 4 x 4 x 4 = 64 cubes drawn with direct instancing
const field_side = 16 // 16 x 16 ground field, minus the clear centre
const field_spacing = 2.4
```

Inside `run`, after parsing the optional frame count, create the window objects and the cube mesh:

```v
	// Create the window and the renderer that owns the Vulkan device and swapchain.
	mut window := neomys.create_window('neomys instancing and culling tutorial', 1000, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}

	// One view owns the clear colour for every frame.
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.012), 0.018, 0.035, 1.0]!
	})!

	// One cube mesh is shared by both groups. upload_mesh computes its bounds radius, which the
	// cull pass uses to test each instance against the frustum.
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
```

## Step 2: Build the static culling field

The field is a 16×16 grid of small cubes on the ground plane. The centre 2×2 cells are empty so
the spinning group in the middle stays easy to see. That leaves 252 instances.

Each `Instance` stores a transform and a tint. The transform places the cube and scales it to
0.3 units. The tint varies slightly across the grid, so the field has depth even with one material.

```v
	// Build the static culling field once. The centre is left empty so the directly instanced
	// group is easy to see.
	mut field := []neomys.Instance{cap: field_side * field_side}
	field_half := f32(field_side - 1) * 0.5
	for z in 0 .. field_side {
		for x in 0 .. field_side {
			if x >= field_side / 2 - 1 && x <= field_side / 2 && z >= field_side / 2 - 1
				&& z <= field_side / 2 {
				continue
			}
			px := (f32(x) - field_half) * field_spacing
			pz := (f32(z) - field_half) * field_spacing
			shade := f32((x * 7 + z * 13) % 11) / 10.0
			tint := [f32(0.1) + shade * 0.18, 0.3 + shade * 0.24, 0.55 + shade * 0.3, 1.0]!
			field << neomys.Instance{
				transform: neomys.mat4_mul(neomys.mat4_translate(px, 0.2, pz),
					neomys.mat4_scale(0.3, 0.3, 0.3))
				tint:      tint
			}
		}
	}
```

Now give the field to a `CullSystem`. The system copies the instances into device-local buffers and
creates one indirect command for each instance. `create_cull_pipeline()` loads the built-in culling
compute shader. Both objects must be destroyed before the mesh and the renderer.

```v
	// create_cull_system copies the field into device-local buffers and keeps one indirect
	// command per instance. Destroy it before the mesh, the pipelines and the renderer.
	mut cull := renderer.create_cull_system(cube, field)!
	mut cull_pipeline := renderer.create_cull_pipeline()!
	defer {
		renderer.destroy_cull_system(mut cull) or {}
		renderer.destroy_compute_pipeline(mut cull_pipeline) or {}
	}
```

`create_cull_system` rejects a destroyed mesh, a mesh with zero bounds radius and an empty instance
slice. The instance count is fixed after creation. If you need to move the field or change which
objects exist, call `renderer.update_cull_instances(mut cull, field)!` with the same number of
instances. That call waits for the GPU, so do not call it every frame for small motion.

## Step 3: Orbit the camera and dispatch the cull pass

On each frame, compute one view-projection matrix and use it for both the cull pass and the draw
calls. If the two matrices differ, the cull pass can remove objects that are actually visible.

`dispatch_cull_async` submits the cull compute work and returns at once. Its indirect commands are
ready before the later graphics submission on the same queue. You do not need to wait on the CPU
before opening the frame.

```v
		// Orbit the camera around the field. The same view-projection goes to the cull pass and
		// to both draw calls, so the visible test always matches the image.
		t := f32(frame) * 0.012
		eye := [f32(math.cos(f64(t) * 0.45) * 16.5), 8.5, f32(math.sin(f64(t) * 0.45) * 16.5)]!
		target := [f32(0.0), 1.4, 0.0]!
		up := [f32(0.0), 1.0, 0.0]!
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55.0)), aspect, 0.1, 120.0)
		look := neomys.mat4_look_at(eye, target, up)
		vp := neomys.mat4_mul(projection, look)

		// Submit the cull dispatch before the frame opens. dispatch_cull_async returns at once;
		// the later draw reads the commands on the same queue, so no CPU wait is needed.
		renderer.dispatch_cull_async(cull_pipeline, mut cull, vp)!

		if !renderer.begin_view(mut view)! {
			continue // swapchain out of date: try again next iteration
		}
```

Frames that fail `begin_view` are normal when the swapchain is out of date. Skip the frame. The
next iteration dispatches the cull pass again for its own view-projection.

## Step 4: Draw direct instances and the culled field

The centre group rebuilds its `[]Instance` slice every frame. Each cube gets a translation, a spin
around two axes and a scale. The tint changes with the grid axis so the orientation is easy to see.
`draw_mesh_instanced_handle` uploads those 64 instances with the frame and records one instanced
draw call.

The field needs no per-frame CPU work. `draw_culled` reads the indirect commands that the compute
pass wrote and issues one counter-limited indirect draw. On devices without indirect-count or
multi-draw support, the renderer falls back to a portable path, but the API call stays the same.

```v
		// Build 64 fresh transforms for the centre group. The transform places and spins each
		// cube; the tint makes the grid axes readable.
		direct_half := f32(direct_side - 1) * 0.5
		direct_last := f32(direct_side - 1)
		mut direct := []neomys.Instance{cap: direct_side * direct_side * direct_side}
		for z in 0 .. direct_side {
			for y in 0 .. direct_side {
				for x in 0 .. direct_side {
					px := (f32(x) - direct_half) * 0.34
					py := (f32(y) - direct_half) * 0.34 + 1.7
					pz := (f32(z) - direct_half) * 0.34
					spin := t * 0.8 + f32(x + y * direct_side + z * direct_side * direct_side) * 0.12
					model := neomys.mat4_mul(neomys.mat4_translate(px, py, pz),
						neomys.mat4_mul(neomys.mat4_rotate_y(spin), neomys.mat4_mul(neomys.mat4_rotate_x(spin *
							0.6), neomys.mat4_scale(0.17, 0.17, 0.17))))
					tint := [f32(0.5) + 0.5 * f32(x) / direct_last, 0.45 + 0.5 * f32(y) / direct_last,
						0.4 + 0.5 * f32(z) / direct_last, 1.0]!
					direct << neomys.Instance{
						transform: model
						tint:      tint
					}
				}
			}
		}

		// One instanced draw call covers all 64 direct instances.
		renderer.draw_mesh_instanced_handle(cube, vp, direct)!
		// One indirect draw call covers the visible part of the 252-instance field.
		renderer.draw_culled(cube, vp, cull)!

		renderer.end_view(mut view)!
```

`draw_culled` checks that you pass the same mesh handle that the cull system was created for. A
destroyed handle or a handle from another mesh returns an error.

## Step 5: Read the visible count

`read_cull_visible` waits for the cull fence and reads the GPU counter. That wait can stall the
CPU, so use it for a diagnostic print or a HUD that updates now and then. Do not call it every
frame when frame time matters.

```v
		// Reading the GPU counter waits for the dispatch. Print it now and then, not every frame.
		if frame == 0 || frame % 120 == 0 {
			visible := renderer.read_cull_visible(mut cull)!
			stats := renderer.stats()
			println('frame ${frame}: ${direct.len} direct instances; ${visible} of ${cull.count} field instances visible; draw calls ${stats.draw_calls}')
		}
		frame++
		time.sleep(neomys.example_frame_delay())
```

`cull.count` is the total number of instances in the system. The returned `visible` count is
diagnostic only. The draw uses the GPU's visible counter directly, not the CPU copy.

The loop also handles the usual window rules from earlier chapters: check `window.poll()`, skip
zero-size minimized windows, call `renderer.resize` on a resize, and stop when `renderer.is_lost()`
reports a lost device.

## Step 6: Run it

Build and run from the repository root:

```sh
v -d x11 -o /tmp/tutorial_10_culling shrew/neomys/tutorials/files/10-culling/main.v
/tmp/tutorial_10_culling 2
```

This chapter opens an X11 window. Compile with `-d x11` on a desktop with X11 development files.
Pass a frame count to exit by itself, or close the window.

Expected output:

```text
window open: close it to quit, or run this program with a frame count
252 field instances are resident in the cull system; 64 cubes use direct instancing
frame 0: 64 direct instances; 162 of 252 field instances visible; draw calls 2
rendered 2 frames
```

The exact visible count can differ slightly with the window aspect ratio. The draw-call count stays
at 2: one direct instanced call and one culled indirect call. The visible count changes as the
camera orbits and the frustum covers a different part of the field.

## Rules and gotchas

- **Dispatch before draw, in the same frame.** `dispatch_cull_async` and `draw_culled` are ordered
  on the same queue. That ordering is what makes the async path safe.
- **Use the same view-projection.** A different matrix in the cull pass and the draw gives wrong
  visibility.
- **Use the mesh the system was built for.** `draw_culled` rejects a stale or different handle.
- **The instance count is fixed.** `update_cull_instances` needs exactly `cull.count` instances and
  blocks until the GPU accepts the copy.
- **Culling is frustum-only.** Neomys does not do occlusion culling or level-of-detail in this
  system. You can add a compute pass for those later.
- **Read the counter rarely.** `read_cull_visible` waits for the GPU fence.

Next: [Chapter 11](11-render-graph.md) — declare compute and transfer passes in a render graph.
Previous: [Chapter 09](09-compute-shaders.md) · [Tutorial index](README.md)
