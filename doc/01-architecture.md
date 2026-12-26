# 01 — Architecture

> **What it is.** Neomys is the layer between a game and Vulkan. It owns the device, the swapchain,
> the frame, and every GPU object. Game code calls `draw_mesh`, `draw_lit_handle`, `dispatch_compute`
> and never sees a `VkBuffer`, a barrier, or a render pass.

Read this chapter once. Every later chapter assumes the four ideas below.

## What it does

### 1. It records, then submits

A draw call in Neomys does **not** touch the GPU immediately. It appends a small record to a slice:

```
draw_mesh(mesh, mvp)        ->  r.mesh_vertices += mesh.vertices
                                r.mesh_indices  += mesh.indices
                                r.mesh_draws    += {first_index, count, base, mvp}
```

At `end_view` the renderer uploads the frame's arrays once and replays the records into a single
command buffer. That is why:

* `draw_mesh` never allocates GPU memory;
* the cost of ten thousand draws is one upload plus ten thousand `vkCmdDrawIndexed`;
* a draw that is rejected by a validation error costs nothing and leaves no partial state.

### 2. It has fixed phases, and you fill them

`begin_view` clears the frame arrays. Every `draw_*` call you make lands in **one** of those arrays,
and `end_view` replays them in a fixed order. You do not sort opaque geometry; the renderer does.
You *do* choose the phase by choosing the call:

| Phase (recording order) | Filled by | Depth | Blend |
| --- | --- | --- | --- |
| Sky | `draw_sky` | no test, no write | no |
| Opaque 3D | `draw_mesh`, `draw_mesh_handle` | test + write | no |
| Instanced | `draw_mesh_instanced`, `_handle`, `_indirect` | test + write | no |
| GPU-driven | `draw_mesh_instanced_gpu` | test + write | no |
| Indirect | `draw_mesh_instanced_indirect` | test + write | no |
| Culled | `draw_culled` | test + write | no |
| Lit | `draw_lit_handle*` | test + write | no |
| Lit instanced / masked | `draw_lit_instanced_*` | test + write | alpha test |
| Custom | `draw_custom_*` | per pipeline options | per pipeline options |
| Transparent | `draw_mesh_transparent*` | test, no write | alpha/additive/multiply/screen, sorted far→near |
| Sprites | `draw_sprites*`, `draw_sprites_material*` | none | alpha/additive/multiply/screen, depth-less overlay; optional custom fragment |
| 2D overlay | `draw_rect`, `draw_triangle`, `draw_text` | none | alpha, in call order |

Two consequences worth memorising:

* **2D always draws last.** A `draw_rect` called before a `draw_mesh` still appears on top.
* **Transparent draws are sorted by the `depth` argument you pass**, not by the matrix. See
  [chapter 03](03-meshes-and-instances.md#transparency).

### 3. GPU work is explicit, and lifetimes are checked

Every object you create returns a handle. Handles are values, but the GPU resource behind them is
owned by the renderer. A handle records an id and a generation, so these all fail cleanly instead of
crashing:

```v
renderer.destroy_mesh(mut mesh) or {}
renderer.draw_mesh_handle(mesh, mvp)          // error: mesh handle was destroyed
other_renderer.draw_mesh_handle(mesh, mvp)    // error: mesh handle is stale
```

Handles also travel well: `MeshHandle` is copied into a cull system at creation and compared again at
draw time, which is how `draw_culled` knows you passed the mesh the system was built for.

### 4. One frame, many submission points

By default every view submits its own graphics command buffer. A frame that renders several targets and
then presents can record all of them into one buffer with `begin_frame`/`end_frame`, which submits and
presents once (`doc/04`). Compute work is submitted **separately and earlier** through a small ring of
fences either way. A compute dispatch (`dispatch_particles`, `dispatch_cull_async`,
`dispatch_compute`) submits its own command buffer immediately with a reusable fence. Graphics waits
for those writes through the barriers the dispatch records. That is what makes asynchronous culling
possible: the cull dispatch for frame N runs while frame N−1 is still presenting.

## The systems

| File | System | Chapter |
| --- | --- | --- |
| `renderer.v` | device, swapchain, frame, draw recording, capture | 02 |
| `mesh.v`, `cache.v` | vertices, meshes, instances, cached handles | 03 |
| `texture.v`, `image.v` | sampling, formats, loading pixels | 04 |
| `target.v` | offscreen colour+depth, MSAA, post pass, readback | 04 |
| `lit.v`, `lighting.v` | normals, materials, typed lights | 05 |
| `shadow.v` | shadow map rendering and sampling | 05 |
| `sky.v` | procedural sky pass | 05 |
| `ssao.v` | screen-space ambient occlusion | 05 |
| `cull.v` | GPU frustum culling into indirect commands | 06 |
| `compute.v`, `compute_job.v` | compute pipelines, particle buffers, generic jobs | 07 |
| `custom_pipeline.v` | user SPIR-V pipelines and instanced custom draws | 08 |
| `stream.v`, `upload_async.v` | budgeted streaming, async mesh upload | 09 |
| `graph.v` | pass graph with automatic aliasing and declared (`mark_usage`) barriers | 10 |
| `metrics.v`, `diagnostics.v` | timing, memory, custom metrics, timers, validation | 11 |
| `window_x11.v`, `sdl3_window.v`, `input.v` | windows, input, cameras (X11 opt-in with `-d x11`) | 12 |
| `mathx.v` | row-major matrices and `Camera` (re-exported from the bundled `mathx` submodule) | 13 |
| `obj.v`, `model.v`, `font.v` | geometry/material files, bitmap text | 14 |

`vulkan/` is likewise a bundled submodule (`import neomys.vulkan`): the generated bindings and
their helpers sit inside `neomys/` at `neomys/vulkan`.

## What one frame looks like

```mermaid
sequenceDiagram
  box rgba(224, 242, 254, 0.45) Game
    actor Game as Game loop
  end
  box rgba(245, 243, 255, 0.55) Neomys control
    participant R as Renderer
    participant Rec as Command buffer
  end
  box rgba(220, 252, 231, 0.55) GPU
    participant Q as Queue
    participant SC as Swapchain image
  end

  Game->>R: begin_view(mut view)
  R->>Q: wait previous frame fence
  R->>Q: acquire next image
  R->>Rec: begin dynamic rendering, sky
  Game->>R: draw_* (recorded only)
  Game->>R: end_view(mut view)
  R->>Rec: replay phases, end dynamic rendering
  R->>Q: submit (wait image, signal render_done)
  Q->>SC: present
  R-->>Game: returns, frame_index advances
```

Inside `end_view` the phases are replayed in the order of the table above, the final dynamic-rendering
scope and image transitions end, the capture (if requested) is encoded, the command buffer is
submitted, and the image is presented.

### The frame in ASCII

```
begin_view
   │  wait fence ── acquire image ── begin cmd + dynamic rendering ── clear arrays
   ▼
your draw calls            sky | mesh | instanced | lit | custom | transparent | sprites | 2D
   │
   ▼
end_view
   │  upload frame arrays + view state ── replay phases ── end pass ── capture?
   │  submit ── present ── advance frame_index
   ▼
next begin_view (waits on this frame's fence two frames later)
```

## Ownership and lifetime rules

| Class | Created by | Freed by | Rule |
| --- | --- | --- | --- |
| Renderer | `create_renderer*` | `destroy()` | destroys every object it owns |
| GPU handle | `upload_mesh`, `upload_lit_mesh`, `create_cull_system`, … | matching `destroy_*` | waits for the GPU before freeing |
| Frame copy | `draw_mesh`, `draw_rect`, `draw_sprites`, `draw_mesh_instanced` | `begin_view` | lives one frame, never freed by you |
| Borrowed view | `RenderTarget.texture`, `RenderTarget.depth_texture` | owner only | do not `destroy_texture` these |

`destroy_*` on a handle is idempotent: a second call returns without touching the GPU, so a double
destroy is a no-op rather than a double free. Destruction that touches GPU memory waits for the GPU
(`wait_idle` or a deferred buffer retire at the next `begin_view`); destroying a mesh or texture
while a frame is recording is rejected. Drawing with a destroyed or stale handle still returns an
error.

### Thread ownership and shutdown

A renderer belongs to the thread that created it. Every mutating call — frame recording, resource
creation and destruction, streaming ticks, compute dispatches, graph execution and `destroy()` — must
come from that thread. The owner is fixed at creation; `owner_thread_id()` reports it and
`is_owner_thread()` answers the checked query. The renderer asserts the contract at its frame,
resource, streaming, compute, graph, target and destroy entry points, panicking with both thread ids
rather than letting two threads corrupt Vulkan state silently.

This matters when asset loading is parallel. Generate pixels, meshes and model data on your workers,
but hand the finished CPU payloads back to the render thread for `upload_*`, `create_*`, `stream_*`
and every draw call. Neomys cannot join or cancel a host-owned worker pool, so **join your workers
before `destroy()`**. `destroy()` then drains what neomys itself owns: it waits for the device,
releases deferred submissions, closes async uploads and the stream ring (waiting for their fences),
destroys frames and resources, and finally destroys the device. Calls after `destroy()` are rejected
by the existing lifetime checks. Ending the process while host workers are still generating is a
process-exit decision, not a neomys teardown path.

### Views own the frame

A frame is recorded through a `View` (`view.v`). A view owns the target it renders into, the clear
colour the frame starts with, the ordered pass scope it records and, for an offscreen target, the
readback. `begin_view` opens the frame and records the first pass; `end_view` walks the pass scope,
records the readback and submits. A window view renders into the swapchain image the frame acquires; a
target view renders into an `RenderTarget` that it borrows, and the view must not outlive that target
(the borrow is checked every frame against the target's destroyed flag, registry token and id).

The pass scope is what makes a view more than a camera: a window view scopes `scene → overlay` (PBR)
or `scene → ssao` (legacy), a target view scopes `scene`, and a target post view scopes `post`. The
renderer dispatches on that scope instead of on renderer options.

```v
module main

import neomys

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(64, 64)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}

	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.05), 0.07, 0.1, 1.0]!
	})!
	view.set_ambient([f32(0.1), 0.12, 0.18]!)
	renderer.begin_view(mut view)!
	renderer.draw_rect(8, 8, 24, 24, [f32(0.95), 0.45, 0.1, 1.0]!)!
	renderer.end_view(mut view)!

	println('passes ${view.pass_names()}, aspect ${view.aspect()}')
	println('readback ${view.pixels().len} bytes')
}
```

A window view swaps the target for the swapchain: `create_window_view(ViewDesc{...})` followed by the
same `begin_view`/`end_view` pair, where `begin_view` returns `false` on an out-of-date swapchain.
`tests/window/views.v` is the runnable coverage for both kinds.

Camera, light, ambient, fog, sky, alpha-cutoff and shadow-bias state lives on the view
(`view.set_light`, `view.set_lights`, `view.set_ambient`, `view.set_fog`, `view.set_camera_position`,
`view.set_alpha_cutoff`, `view.set_sky_*`, `view.set_shadow_options`), and the renderer uploads it at
begin and again before submit, so a setter called mid-frame applies to the whole frame. The same
renderer can therefore record two views with different lights; to give a second view the same scene,
call `view.use_scene(other_view)` instead of repeating the setters, which also copies the view's
environment and shadow bindings. Operations that also bind GPU resources are renderer methods that
take the view they configure: `set_environment`, `clear_environment`, `create_environment_from_sky`,
`use_shadow_map`, `render_shadow_map(_batch)`, `use_shadow_atlas`, `render_shadow_atlas`. The binding
is stored on that view, so two views in one renderer can sample different shadow maps and different
environments.

### Device loss

Device loss is sticky. When a command buffer, submit, acquire or present reports
`VK_ERROR_DEVICE_LOST`, the renderer sets `lost = true`; `is_lost()` reports it. Frame and resource
creation calls reject from then on, while `destroy()` still waits for the device and releases every
handle the renderer owns. A lost device cannot be recovered in place: destroy the renderer and create
a new one after the host has resolved the cause. Tests use `simulate_device_lost()` to pin down the
contract without provoking a real driver reset.

## Synchronization model

You never write a barrier. Here is who does, and when:

| Producer | Barrier |
| --- | --- |
| Mesh/texture/buffer upload | transfer write → vertex/index/shader read (+ shader write for storage buffers) |
| Compute job dispatch | compute write → compute/vertex/indirect/transfer read, per bound buffer |
| `clear_buffer` | transfer write → shader/indirect/transfer read |
| Render graph | inserted by `mark_usage`; `reads`/`writes` order passes and drive aliasing |
| Shadow pass | depth write → sampled depth |
| Frame upload | host-visible buffer is written before submit; the queue ordering covers it |

Between frames, semaphores (`image_available`, `render_done`) and one fence per frame slot provide
ordering. `frames_in_flight` (1–3) decides how far the CPU may run ahead.

## Conventions you must not fight

* **Matrices are row-major `[4][4]f32`** and shaders multiply `vec4 * mat4`. `mat4_mul(a, b)` applies
  `b` first, then `a` (standard matrix product `a · b`). Transformation order in practice:
  `mvp = mat4_mul(model, mat4_mul(view, projection))`, so the model is applied first.
* **Winding is counter-clockwise seen from outside** for 3D; back faces are culled except for
  alpha-tested pipelines.
* **Depth is 0..1**, cleared to 1.0, compared with `less`.
* **Textures are top-row-first**; UV `(0,0)` is the top-left of the image you uploaded. OBJ files
  use bottom-left UVs, and the loader passes them through unchanged — expect a vertical flip unless
  the asset or the shader compensates.
* **2D coordinates are pixels, origin top-left**, y down.
* **Colours are linear floats 0..1** unless a texture is created with `srgb: true`.

## A real-world example: the annotated frame

Adapted from `shrew/neomys/examples/basics/triangle.v`, the smallest complete program (argument parsing and zero-size
window guards removed). The comments mark which system each line exercises. It uses the X11 window
provider, so compile it with `-d x11`; without `-d x11`, use `create_sdl_window` or a headless
renderer.

```v
module main

import time
import neomys

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('neomys triangle', 640, 360)!   // 12: X11 window
	mut renderer := neomys.create_renderer(window)!                    // 01/02: device, swapchain, frames
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut view := renderer.create_window_view(neomys.ViewDesc{          // 01: frame boundary
		clear: [f32(0.02), 0.02, 0.05, 1.0]!
	})!

	for frame := 0; frame < 600; frame++ {
		if !window.poll() {                                            // 12: input, close, resize
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!               // 02: swapchain recreation
		}
		if !renderer.begin_view(mut view)! {                            // 01: acquire + begin pass
			continue                                                   // out-of-date: retry next loop
		}
		w := f32(renderer.width)
		h := f32(renderer.height)
		renderer.draw_rect(w * 0.04, h * 0.06, w * 0.28, h * 0.08,     // 03: 2D overlay batch
			[f32(0.12), 0.4, 0.85, 0.65]!)!
		renderer.draw_triangle(w * 0.5, h * 0.15, w * 0.85, h * 0.85,  // 03: 2D, same batch
			w * 0.15, h * 0.85, [f32(1.0), 0.45, 0.12, 1.0]!)!
		renderer.end_view(mut view)!                                   // 01: replay, submit, present
		time.sleep(16 * time.millisecond)
	}
}
```

Expected result: a dark window with a translucent blue rectangle top-left and an orange triangle
filling the lower half. Nothing 3D happened, so the 3D phases were empty and skipped.

## Rules and gotchas

* **`begin_view` returning `false` is not an error.** The swapchain was out of date, the window is
  minimized, or the acquire timed out. `continue` and try next iteration.
* **Every successful `begin_view` needs exactly one `end_view`**, even if you drew nothing.
* **`end_view` may fail**, leaving `frame_active = false`. Do not ignore the error: it means the
  command buffer or submit failed, and the renderer marks `lost` for device loss.
* **Do not destroy anything while a frame is open.** The frame references the resource in records
  not yet replayed.
* **A swapchain resize invalidates custom pipelines** built for the old target/pass identity. Recreate them.
* **`draw_*` outside a frame always errors**, so a misplaced call cannot corrupt the command stream.
* **The renderer never silently ignores an error.** If a call returns `!`, handle it; the message
  names the system and the actual value.

Next: [Getting started](02-getting-started.md) walks through creating a renderer, choosing options,
rendering offscreen, capturing a frame, and the complete lifecycle.