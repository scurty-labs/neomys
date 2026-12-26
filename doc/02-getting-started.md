# 02 — Getting started: the renderer, frames, and output

> **What it is.** `Renderer` is the object every other system hangs from. Creating one opens no
> window of its own: it takes a window that can provide a Vulkan surface, or it runs fully headless
> for tests, tools and thumbnail generation.

## What it does

A renderer:

1. picks a physical device and creates a logical device and one graphics/transfer/compute queue;
2. creates the surface, swapchain and depth image for a window (or skips all of that when headless);
3. asks the public Device to allocate its frame slots, including command buffers from the Device frame
   pool, geometry and scene buffers from the Device allocator, scene descriptor sets from the Device
   descriptor pool, and fences and semaphores;
4. creates the built-in pipelines (2D, unlit 3D, instanced, transparent, lit, sprites, sky);
5. owns its texture allocator, descriptor pool, staging ring and resource registry;
6. exposes `begin_view` / `end_view` over window and target views, and every draw,
   compute and streaming entry point.

### Creating one

```v
// X11 window (Linux, compile with -d x11). The window is yours; the renderer only borrows its surface.
mut window := neomys.create_window('my game', 1280, 720)!
mut renderer := neomys.create_renderer(window)!

// Same, with explicit policy.
mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
	frames_in_flight: 3
	sample_count:     4
	present_mode:     .mailbox
	target_fps:       60
	ssao:             false
})!

// SDL3 window: any SurfaceProvider works, so the backend does not change the renderer.
mut sdl_window := neomys.create_sdl_window('my game', 1280, 720)!
mut renderer := neomys.create_renderer_from_provider(sdl_window)!

// Headless: no surface, no swapchain, render targets only.
mut renderer := neomys.create_headless_renderer()!
```

The X11 window needs `-d x11` and `libX11` at build time. X11 is off by default; in the default
build `create_window` returns an error, so use `create_sdl_window` or `create_headless_renderer`.

### Options and what they cost

| Field | Default | Meaning |
| --- | --- | --- |
| `frames_in_flight` | 2 | how many frames the CPU may record ahead; 1–3. More hides GPU latency, costs one fence/command buffer/upload buffer per slot. |
| `sample_count` | 1 | MSAA for the window swapchain; the renderer picks the closest supported value and logs the fallback. |
| `present_mode` | `.fifo` | vsync policy. Falls back to FIFO when the surface lacks the mode. Can be changed at runtime. |
| `target_fps` | 0 | sleeps inside `begin_view` to cap presentation; 0 disables. |
| `pbr` | false | renders the window through an HDR scene target and tonemap, and enables PBR draws. |
| `hdr` | false | renders the window through an RGBA16F scene target and tonemap. `pbr` enables it automatically; HDR without PBR uses the legacy world pipelines. |
| `depth` | true | allocates the window depth image. False skips it for 2D-only frames; PBR and HDR still require depth. |
| `precompile_pipelines` | true | builds the legacy world pipelines at creation. False builds them on the first window view. |
| `ssao` | false | adds the window SSAO pass (half resolution by default, full resolution with `SsaoSettings.full_resolution`; needs 4x MSAA and depth, and falls back without the pass when 4x is unavailable). |

`caps()` reports the device's capabilities; `limits()` reports the recorder's current growth
capacities:

```v
caps := renderer.caps()
println('${caps.device_name} api=${caps.api_version} type=${caps.device_type}')
println('msaa=${caps.sample_counts} present=${caps.present_modes}')
println('timestamps=${caps.timestamp_supported} indirect_count=${caps.draw_indirect_count}')
println('bc=${caps.texture_compression_bc} debug_utils=${caps.debug_utils}')
limits := renderer.limits()
println('limits: ${limits.max_vertices}v ${limits.max_indices}i ${limits.max_instances} instances, ${limits.max_lights} lights')
```

Every field reports a capacity that grows on demand and `grows_on_demand` is true. `max_vertices`,
`max_indices` and `max_instances` are the current size of the per-frame upload buffers, which double
when a frame needs more. `max_lights` is the current scene light storage capacity (initially 16),
which doubles as the light list grows. `material_descriptors` and `texture_descriptors` are growth budgets estimated from the live count
and their initial 256 and 1,024 sizes, not actual pool sizes. Each material and texture owns its
descriptor pool, so those counts have no fixed ceiling. Read `limits()` again after a heavy frame or
after creating more resources to see the new budgets.

### The frame contract

```v
mut view := renderer.create_window_view(neomys.ViewDesc{
	clear: [f32(0.02), 0.02, 0.05, 1.0]!
})!
for {
	if !window.poll() {
		break
	}
	if window.width == 0 || window.height == 0 {
		time.sleep(16 * time.millisecond) // minimized
		continue
	}
	if window.take_resize() {
		renderer.resize(window.width, window.height)!
	}
	if !renderer.begin_view(mut view)! {
		continue // out of date or acquire timeout: try again
	}
	// ... draw_* calls, all recorded only ...
	renderer.end_view(mut view)!
}
```

The view is created once and reused; its size, sample count and pass scope follow the renderer at
each begin, so a resize does not invalidate it. `begin_view` does, in order:

1. apply frame pacing (`target_fps`);
2. wait for this slot's previous fence (5 s timeout);
3. retire deferred buffers (freed handles whose GPU work has finished);
4. read the previous frame's timestamp pair, if the device supports timestamps;
5. acquire the next swapchain image — out-of-date recreates the swapchain and returns `false`;
6. reset and begin the command buffer, write the top-of-pipe timestamp;
7. begin dynamic rendering with your clear colour and depth 1.0;
8. clear every frame array and reset `FrameStats`, the sky flag and the active texture.

`end_view` walks the view's pass scope, replays the phases from
[chapter 01](01-architecture.md#2-it-has-fixed-phases-and-you-fill-them), uploads the view's scene
(the view's scene), ends the pass, records the capture if one was requested, submits, presents, advances
the frame index and returns. A present result of out-of-date recreates the swapchain for the next
frame. The pass scope is view state, as [chapter 01](01-architecture.md#views-own-the-frame) shows,
and the camera/light/fog state lives on the view too.

```mermaid
stateDiagram-v2
  [*] --> Idle
  Idle --> Recording: begin_view returns true
  Idle --> Idle: begin_view returns false
  Recording --> Recording: draw_* / compute dispatch
  Recording --> Submitted: end_view
  Submitted --> Idle
  Idle --> Lost: device lost
  Lost --> [*]: destroy
```

### Rendering offscreen instead of to the window

`RenderTarget` is an RGBA8 colour image (+ depth, + MSAA attachments) that never touches the
swapchain. It is the same frame path, minus acquire and present, and it hands you the pixels back.

```v
mut target := renderer.create_render_target(320, 180)!
defer {
	renderer.destroy_render_target(mut target) or {}
}

mut view := renderer.create_target_view(target, neomys.ViewDesc{
	clear: [f32(0.05), 0.07, 0.1, 1.0]!
})!
renderer.begin_view(mut view)!
renderer.draw_mesh_handle(cube, mvp)!
renderer.end_view(mut view)!
pixels := view.pixels()   // RGBA8, top row first, w*h*4 bytes
```

`begin_view` records into the target with dynamic rendering and binds its own pipeline cache;
`end_view` waits for the GPU, copies the resolved colour image into host memory and stores it on the
view, where `pixels()` returns it. Nothing is presented. A view borrows its target, so destroy the
target after the view is no longer used. Creating a target with `create_render_target_samples(w, h, 4)` adds MSAA
and resolves into the same image.

That copy is optional. Pass `readback: false` in `ViewDesc` (or call `view.set_readback(false)!`
before `begin_view`) when a later pass samples `target.texture` instead of the CPU: the frame then
skips a second submission, its fence wait and the full-image copy, and `pixels()` stays empty. A
full-screen target is megabytes, so this is the difference between a small offscreen pass and a
blocking multi-millisecond one.

`defer_wait: true` goes one step further and lets `end_view` return without waiting for the GPU at
all: the frame slot's fence covers the submission when the ring reuses that slot, and the queue orders
a later pass that samples the target after it. Use it for a target that the same frame composites;
`wait_idle()` still waits for everything before a frame is presented or a resource is released.

A frame that renders several targets and then presents can record all of it into one command buffer and
submit it once:

```v
renderer.begin_frame()!
draw_scene(mut renderer, mut left_view)
draw_scene(mut renderer, mut right_view)
if renderer.begin_view(mut window_view)! {
	renderer.draw_rect(0, 0, 512, 512, [f32(1.0), 1.0, 1.0, 1.0]!)
	renderer.end_view(mut window_view)!
}
renderer.end_frame()!   // one submit and one present; the fence is waited at the next begin_frame
```

Every view between `begin_frame` and `end_frame` records into one command buffer, and the window pass
appends to the same one. Each view still keeps its own scene uniform and its own region of the upload
buffers, so a target pass reads the camera and lights it recorded with, and a batch records at most
eight views. A readback view inside a batch returns its pixels as usual: it submits what is recorded so
far and reopens the command buffer for the rest of the frame, so record readback views before the
window view - a readback after it is rejected because the copy cannot wait for the acquired image.
Destroy resources outside a batch; creating a mesh, texture or target between views is accepted.

`target.texture` is a normal sampler bound to that colour image, so a target can feed a later pass;
`target.depth_texture` exposes single-sample depth for post effects. Neither may be destroyed by you.

### The post pass

A post pass reloads the already-rendered colour and lets you sample depth. It exists for effects
such as SSAO:

```v
post := renderer.create_custom_pipeline_for_target_post(target, vert_words, frag_words,
	neomys.CustomPipelineOptions{
	blend:      true
	blend_mode: .multiply
})!

mut post_view := renderer.create_target_post_view(target)!
renderer.begin_view(mut post_view)!
renderer.draw_custom_textured_handle(fullscreen, neomys.mat4_identity(), &target.depth_texture,
	post)!
renderer.end_view(mut post_view)!
pixels := post_view.pixels()
```

The post scope uses `LOAD` for colour, so whatever the first pass wrote is still there. The pipeline
carries that target's post-pass identity: destroy it before destroying or recreating the target.

### Capturing a presented frame

```v
renderer.request_capture()!            // before begin_view
if renderer.begin_view(mut view)! {
	// draws
	renderer.end_view(mut view)!
}
pixels := renderer.capture()!          // RGBA8 of the frame just presented
```

Capturing needs swapchain images created with transfer-source usage; `caps.swapchain_capture` says
whether this surface supports it. For anything that must be reproducible — golden images, thumbnails,
documentation — prefer an offscreen target: it is deterministic, has no window manager involvement,
and does not need a display.

### Changing policy at runtime

```v
renderer.set_target_fps(144)          // 0 disables pacing
renderer.set_present_mode(.immediate) // validates against caps, recreates the swapchain
renderer.resize(1920, 1080)
```

`set_present_mode` and `resize` recreate the swapchain, which invalidates custom pipelines made for
the old target/pass identity. Rebuild them after the call.

A process started with `NEOMYS_PRESENT_MODE=immediate` (or `mailbox`, `fifo`) asks every windowed
renderer it creates for that mode instead of the one in its options, which is how the performance
collector times examples without the display's vsync cap. Unset, the options decide; an unsupported
mode still falls back to FIFO, and `present_mode()` reports what the swapchain actually uses.

The bundled examples pause 16 ms after each presented frame to keep a demo near 60 FPS. That pause is
`example_frame_delay()`, and `NEOMYS_FRAME_DELAY_MS` overrides it: `NEOMYS_FRAME_DELAY_MS=0` lets a
benchmark time the render loop itself. Unset, the examples pace exactly as before. The pause is not
counted as rendering: `FrameTiming.fps` comes from the frame's own work, so a paced example's HUD shows
the headroom it has, while `presented_fps` shows the ~60 Hz the display gets.

### Headless rendering

`create_headless_renderer()` has no surface and no swapchain: `create_window_view` is an error, every
frame is a target view. This is how the test suite runs on a machine with no display, and how
a build server can render icons:

```v
mut renderer := neomys.create_headless_renderer()!
// ... upload meshes, create targets, render ...
renderer.destroy()
```

## The API

| Function | Purpose |
| --- | --- |
| `create_renderer(window &Window) !&Renderer` | defaults |
| `create_renderer_with_options(window &Window, options RendererOptions) !&Renderer` | explicit policy |
| `create_renderer_from_provider(provider SurfaceProvider) !&Renderer` | SDL or any other backend |
| `create_renderer_from_provider_with_options(provider, options) !&Renderer` | both |
| `create_headless_renderer() !&Renderer` | tests and offline rendering |
| `create_headless_renderer_with_options(options) !&Renderer` | |
| `create_window_view(desc) !View` | window view over the swapchain |
| `begin_view(mut view) !bool` | start a frame; `false` = retry |
| `end_view(mut view) !` | finish, submit, present (window) |
| `create_render_target(w, h) !RenderTarget` | offscreen colour+depth |
| `create_render_target_samples(w, h, samples) !RenderTarget` | + MSAA resolve |
| `create_target_view(target, desc) !View` | offscreen scene view; `desc.readback: false` skips the CPU copy when the target is only sampled, `desc.defer_wait: true` also skips the blocking fence wait |
| `begin_frame() !`, `end_frame() !` | record every view between them into one command buffer, submitted and presented once; a readback view submits mid-batch and must come before the window view |
| `create_target_post_view(target) !View` | colour-loading post view |
| `View.pixels() []u8` | last target readback |
| `Renderer.tonemap_pixels(view, ev100) []u8` | HDR readback as RGBA8 |
| `View.set_light(...)`, `View.set_lights(...)`, `View.set_ambient(...)` | scene state on the view |
| `request_capture() !` / `capture() ![]u8` | presented frame readback |
| `resize(w, h) !` | recreate the swapchain |
| `set_target_fps(fps u32)` / `target_fps() u32` | pacing |
| `set_present_mode(mode) !` / `present_mode()` | vsync policy |
| `caps() Caps` | device capabilities |
| `stats() FrameStats` | counters for the last frame |
| `wait_idle() !` | block until the queue is empty |
| `destroy()` | release everything |

## A real-world example: a thumbnail renderer

A tool that renders a 256×256 icon of a mesh for an asset browser, with no window and no display:

```v
module main

import math
import neomys
import os

fn render_icon(mesh_file string, out_file string) ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}

	geometry := neomys.load_obj(mesh_file)!
	mut handle := renderer.upload_lit_mesh(geometry)!
	defer {
		renderer.destroy_lit_mesh(mut handle) or {}
	}
	mut target := renderer.create_render_target(256, 256)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut icon_view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 0.0]!
	})!

	icon_view.set_lights([
		neomys.directional_light([f32(-0.4), -1.0, -0.3]!, [f32(1.0), 0.95, 0.85]!, 1.2),
		neomys.point_light([f32(2.0), 2.0, 2.0]!, [f32(0.4), 0.6, 1.0]!, 2.0, 8.0),
	])!
	icon_view.set_ambient([f32(0.1), 0.12, 0.18]!)

	projection := neomys.mat4_perspective(f32(math.radians(40)), 1.0, 0.1, 100.0)
	view := neomys.mat4_look_at([f32(2.4), 1.8, 2.4]!, [f32(0.0), 0.0, 0.0]!,
		[f32(0.0), 1.0, 0.0]!)
	vp := neomys.mat4_mul(projection, view)

	renderer.begin_view(mut icon_view)!
	// The model matrix is identity: the mesh is already centred at the origin.
	renderer.draw_lit_handle(handle, neomys.mat4_identity(), vp)!
	renderer.end_view(mut icon_view)!
	pixels := icon_view.pixels()

	mut ppm := []u8{cap: 256 * 256 * 3 + 32}
	ppm << 'P6\n256 256\n255\n'.bytes()
	for i in 0 .. 256 * 256 {
		ppm << pixels[i * 4]
		ppm << pixels[i * 4 + 1]
		ppm << pixels[i * 4 + 2]
	}
	os.write_file_array(out_file, ppm)!
	println('wrote ${out_file}')
}
```

Expected result: a 256×256 PPM with the mesh lit by a warm key light and a cool fill, transparent
clear colour turned black by the file format. Swap `create_headless_renderer` for a window renderer
and the same drawing code produces an interactive preview.

## Rules and gotchas

* **`begin_view` false is normal.** Handle it with `continue`, not with an error.
* **A minimized window reports 0×0.** Skip the frame instead of calling `resize(0, 0)`.
* **`end_view` must be called for every successful `begin_view`**, including empty frames.
* **One frame at a time.** Beginning a view while another frame is open is an error; finish one first.
* **Scene state is per-view.** A new view starts from defaults, so set lights, fog, sky and the camera
  position on the view that renders them; `view.use_scene(other_view)` copies a configured scene into
  another view.
* **`capture()` only works after `request_capture()` and a presented frame.**
* **`destroy()` on a renderer with an open frame or unpopped streams is still safe** — it waits for
  the queue and reclaims queued work — but you lose the chance to handle errors from those objects.
* **Device loss is sticky.** After `is_lost()` returns true, frame and resource calls fail;
  `destroy()` still releases handles. Recreate the renderer rather than retrying the lost device.

Next: [Meshes and instances](03-meshes-and-instances.md) covers the fastest path from vertices to
pixels, and when to cache geometry on the GPU.