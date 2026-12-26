# 04 — Textures, render targets and readback

> **What it is.** A `Texture` is an image, a view, a sampler and a descriptor set — everything a
> shader needs to sample it. A `RenderTarget` is a texture you can draw into instead of presenting it
> to the window.

## What it does

### Creating a texture

```v
mut pixels := []u8{len: 64 * 64 * 4, init: u8(255)}
mut tex := renderer.create_texture(64, 64, pixels)!              // linear, clamp, no mips
mut pixel_art := renderer.create_texture_with_options(64, 64, pixels, neomys.TextureOptions{
	filter:  .nearest      // crisp pixels
	wrap:    .repeat       // tileable
	mipmaps: true          // generate mip chain
	srgb:    true          // sample as sRGB
})!
```

Pixels are RGBA8, **top row first**. The upload stages the data, transitions the image to
`shader_read_only_optimal` and copies every mip.

| Option | Default | Values | Notes |
| --- | --- | --- | --- |
| `filter` | `.linear` | `.nearest`, `.linear` | affects magnification and minification |
| `wrap` | `.clamp` | `.clamp`, `.repeat`, `.mirror` | all three axes |
| `mipmaps` | false | | generated with `vkCmdBlitImage` at creation |
| `srgb` | false | | format becomes `rgba8_srgb` |
| `format` | `.rgba8_unorm` | `rgba8_unorm`, `rgba8_srgb`, `r8_unorm`, `bc1_rgb_unorm`, `bc1_rgb_srgb`, `bc1_rgba_unorm`, `bc1_rgba_srgb`, `bc5_unorm`, `bc7_rgba_unorm`, `bc7_rgba_srgb` | `r8` is single channel (fonts, masks); BC1/BC5/BC7 need `caps.texture_compression_bc` |

### Loading a file

```v
mut texture := renderer.load_texture_file('assets/bark.png', neomys.TextureOptions{
	filter:  .linear
	mipmaps: true
})!
```

PNG, JPEG, TGA and BMP through `stb_image`, decoded to RGBA, blocked. Do it during setup, not in the
frame loop. The path is relative to the process working directory.

### Loading a KTX2 texture

```v
mut hull := renderer.load_texture_ktx2(ktx2_bytes, 'hull', neomys.TextureOptions{
	filter: .linear
	wrap:   .repeat
})!
```

KTX2 supplies the BC1/BC5/BC7 format and every mip level, so `TextureOptions` only chooses
filtering and wrapping. The parser requires the standard 80-byte header (the SGD offset and length
are u64), a DFD block (presence and range are checked) and consistent level data; the level index
starts at byte 80. Uncompressed BC1/BC5/BC7 files load directly. Basis Universal files (ETC1S/BasisLZ
and UASTC) run through the vendored Basis transcoder and arrive as BC7, using the DFD sRGB flag to
pick `bc7_rgba_srgb` or `bc7_rgba_unorm`. Zstd and zlib supercompression still need their own
decompressors and are rejected with a clear error. BC1 is for cheap colour, BC5 for normal maps and
BC7 for base colour, ORM and emissive maps. glTF `KHR_texture_basisu` textures expose their KTX2
image through `GltfTexture.basisu`; upload it with this function instead of `load_texture_memory`.

### Updating a texture

```v
renderer.update_texture(mut texture, new_rgba_bytes)!
```

The size and format are fixed. Blocking, and it must be called outside a view frame
(`begin_view` … `end_view`) — any open frame is rejected, even one that never bound the texture. Textures owned by a render target
are read-only.

### Binding a texture

Most draw calls take one explicitly (`draw_mesh_textured`, `draw_mesh_handle_textured`,
`draw_lit_handle_textured`, `draw_sprites`). The 2D batch uses the *active* texture:

```v
renderer.set_texture(&atlas)!
renderer.draw_rect(10, 10, 128, 128, [f32(1), 1, 1, 1]!)!   // samples the atlas with uv 0..1
```

`draw_text` sets the font atlas itself, so re-bind your own texture afterwards.

### Render targets

```v
mut target := renderer.create_render_target(512, 512)!
// or 4x MSAA resolved into the same sampleable image:
mut target := renderer.create_render_target_samples(512, 512, 4)!

mut scene_view := renderer.create_target_view(target, neomys.ViewDesc{
	clear: [f32(0.02), 0.02, 0.03, 1.0]!
})!
renderer.begin_view(mut scene_view)!
renderer.draw_mesh_handle(scene_mesh, mvp)!
renderer.end_view(mut scene_view)!
pixels := scene_view.pixels()                   // 512*512*4 bytes, RGBA, top row first
```

The target owns:

* a resolved colour image (`target.texture` — a normal `Texture` you can sample);
* single-sample depth when enabled (`target.depth_texture`);
* optionally MSAA colour + depth attachments, resolved at the end of the pass;
* a pipeline cache, a readback buffer, and stable target/pass identities used to validate custom
  pipelines.

A fresh target is cleared once at creation (transparent black colour, depth 1.0) and left sampleable,
so a post view (`create_target_post_view`) works on a target that has never been rendered into.

`RenderTargetOptions` also carries `depth` and `readback`. `depth: false` skips the depth image and
`depth_texture`; 3D draws then run without depth testing, and SSAO rejects the target. `readback: false`
allocates the CPU readback buffer on the first readback, so a sampled-only target never pays for it.

Reading the colour image back to the CPU is optional and can be switched off. `ViewDesc.readback:
false` (or `view.set_readback(false)!` before `begin_view`) skips the readback submission, its fence
wait and the image copy, which is what a target that is only sampled as `target.texture` wants. The
copy itself is cheap now that readbacks use cached host memory - the same path used to cost about
7 ms for a 960x540 frame - but the skipped submit and wait still matter for a small target. Such a view has no CPU image until readback is switched back on, so
`pixels()` and `tonemap_pixels()` return an empty slice. `post_view.set_readback(false)` does the same for a post pass; such a
view's `pixels()` is empty.

A view that is only sampled by a later pass can also stop waiting for the GPU. `ViewDesc.defer_wait:
true` (or `view.set_defer_wait(true)!`) submits the target frame, moves to the next frame slot and
returns: the submission stays in flight while the next view records, and the queue orders the pass
that samples `target.texture` after it. The slot's fence is waited when the ring comes back to it, and
`wait_idle()` (or destroying the target) waits for anything still in flight. A readback view ignores
the flag, because the CPU copy needs the finished image. This applies to a target view recorded on its
own; inside a frame batch the view does not submit at all.

A frame that renders several targets and then presents can share one submission instead. Wrap it in
`begin_frame()` and `end_frame()`: every view in between records into one command buffer, the window
pass appends to that same buffer, and `end_frame` submits it once and presents. Each view in a batch
gets its own scene uniform and its own region of the frame's upload buffers, so a target pass keeps
the camera, lights and geometry it recorded with instead of reading the last view's; a batch records at
most eight views. A readback view inside a batch still returns its pixels: it submits what is recorded
so far and reopens the command buffer for the rest of the frame, so readback views go before the
window view. Destroy resources outside a batch; creating a mesh, texture or target between views is
accepted. The split-view, MSAA and render-to-texture examples record each whole frame this way.

Pipelines created *for* a target are tied to its pass identity and sample count; destroy the target or
create a new one and they must be rebuilt. The renderer builds a target pass's PBR pipelines on the
first PBR draw in that pass and caches them, so switching between two targets reuses them instead of
rebuilding four variants per switch, a pass that only draws legacy or 2D geometry never builds any,
and a destroyed target releases only its own cache. `create_custom_pipeline_for_target` and
`create_custom_pipeline_for_target_post` create dynamic-rendering pipelines for the two scopes.

```mermaid
flowchart LR
  subgraph Target["RenderTarget"]
    C["colour image<br/>(sampleable)"]
    D["depth image<br/>(sampleable, 1 sample)"]
    M["MSAA colour+depth<br/>optional"]
  end
  A["scene view"] --> M
  M -->|resolve| C
  B["post view"] -->|LOAD colour| C
  C -->|sampler| Later["later pass / HUD"]
  D -->|sampler| Post["post effect"]

  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef runtime fill:#DCFCE7,stroke:#16A34A,color:#14532D;
  classDef data fill:#FEF3C7,stroke:#D97706,color:#78350F;
  class A,B,Post control;
  class M,Target runtime;
  class C,D,Later data;
```

### The post pass

`create_target_post_view` builds a view whose single pass **loads** the colour already in the image and
binds the target's single-sample depth for sampling. This is how SSAO, vignette, colour grading or a
depth-of-field pass is written without a second target:

```v
post := renderer.create_custom_pipeline_for_target_post(target, vert_words, frag_words,
	neomys.CustomPipelineOptions{ blend: true, blend_mode: .multiply })!
mut post_view := renderer.create_target_post_view(target)!
renderer.begin_view(mut post_view)!
// quad: a MeshHandle for a fullscreen triangle, uploaded once with upload_mesh.
renderer.draw_custom_textured_handle(quad, neomys.mat4_identity(),
	&target.depth_texture, post)!
renderer.end_view(mut post_view)!
pixels := post_view.pixels()
```

Custom draws never take a streamed `Mesh`; `quad` must be an uploaded `MeshHandle` from
[chapter 03](03-meshes-and-instances.md#caching-geometry-on-the-gpu).

### Reading pixels back directly

`read_buffer` reads any GPU buffer, including a target's internal readback buffer, but a target view
already stores its pixels on the view (`view.pixels()`). For a presented frame use `request_capture` +
`capture` (see [chapter 02](02-getting-started.md#capturing-a-presented-frame)).

## The API

| Function | Purpose |
| --- | --- |
| `create_texture(w, h, rgba) !Texture` | defaults |
| `create_texture_with_options(w, h, rgba, options) !Texture` | filter/wrap/mips/srgb/format |
| `load_texture_file(path, options) !Texture` | PNG/JPEG/TGA/BMP |
| `load_texture_ktx2(bytes, label, options) !Texture` | uncompressed BC1/BC5/BC7 KTX2 with mips |
| `update_texture(mut tex, rgba) !` | replace contents, same size |
| `set_texture(&tex) !` | active texture for the 2D batch |
| `destroy_texture(mut tex) !` | waits for the GPU |
| `create_render_target(w, h) !RenderTarget` | colour + depth |
| `create_render_target_samples(w, h, samples) !RenderTarget` | + MSAA resolve |
| `create_target_view(target, desc) !View` | a scene view into the target |
| `create_target_post_view(target) !View` | colour-loading post view |
| `begin_view(mut view) !bool` | start the view's frame |
| `end_view(mut view) !` | submit, wait, store pixels on the view |
| `View.pixels() []u8` | the last readback (RGBA8, top row first) |
| `tonemap_pixels(view, ev100) []u8` | RGBA16F readback as tonemapped RGBA8 |
| `destroy_render_target(mut target) !` | frees images and its textures |

Types: `Texture`, `TextureOptions`, `TextureFilter`, `TextureWrap`, `TextureFormat`, `RenderTarget`.

## A real-world example: a minimap

A top-down view of the scene rendered into a 256×256 target, then drawn as a HUD panel in the corner
of the window. The target's colour image is a normal sampler, so the window pass reads it directly.

The two views cannot overlap: `begin_view` rejects a frame that is already active, and a target view
waits for the GPU because a previous window frame may still be sampling the same image. Render the
target first, then the window frame.

```v
// Pass 1 of each frame: the world seen from above, 256x256.
fn draw_minimap(mut renderer neomys.Renderer, mut minimap_view neomys.View,
	world &neomys.MeshHandle, unit &neomys.MeshHandle, units []neomys.Instance,
	top_down_vp neomys.Mat4) ! {
	minimap_view.clear = [f32(0.05), 0.07, 0.05, 1.0]!
	renderer.begin_view(mut minimap_view)!
	renderer.draw_mesh_handle(world, top_down_vp)!
	renderer.draw_mesh_instanced_handle(unit, top_down_vp, units)!
	renderer.end_view(mut minimap_view)!
}

fn run() ! {
	mut window := neomys.create_window('minimap', 960, 540)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut minimap := renderer.create_render_target(256, 256)!
	defer {
		renderer.destroy_render_target(mut minimap) or {}
	}
	mut minimap_view := renderer.create_target_view(minimap, neomys.ViewDesc{})!
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.4), 0.55, 0.72, 1.0]!
	})!
	// world, unit and units come from setup; top_down_vp is an orthographic-ish view from above.
	for {
		if !window.poll() {
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		draw_minimap(mut renderer, mut minimap_view, world, unit, units, top_down_vp)!

		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// ... the main 3D view ...
		renderer.set_texture(&minimap.texture)!
		renderer.draw_rect(f32(renderer.width) - 216, 16, 200, 200, [f32(1), 1, 1, 1]!)!
		renderer.end_view(mut frame_view)!
	}
}
```

`draw_rect` samples the whole active texture with UV 0..1, which is exactly what a minimap needs — no
quad mesh and no matrix. Neomys transitions the colour image to `shader_read_only_optimal` at the end
of the target pass, so no barrier appears in user code.

Expected result: a small top-down view in the top-right corner, redrawn every frame, and only 256²
of extra rasterisation. Because the target pass synchronises with the queue, prefer small targets and
refreshing them every few frames over one per frame at high resolution.

## Rules and gotchas

* **Do not copy a `Texture` value.** It owns handles; copy the struct and you will double-free or
  sample a freed view. Pass `&texture`.
* **Never destroy a texture while a frame is recording.** It may already be bound.
* **`target.texture` and `target.depth_texture` are borrowed.** Destroy the target, not them.
* **MSAA samples are per target.** A target with `samples = 4` needs custom pipelines built with
  `samples = 4`; `create_custom_pipeline_for_target` handles that.
* **A frame batch is one submission.** Destroy resources (and create materials or environments)
  outside `begin_frame`/`end_frame`; a batch records at most eight views, and only one of them can be
  the window view.
* **Post passes require a single-sample target** (`create_custom_pipeline_for_target_post` rejects
  anything else). Render your effect into a separate single-sample target if the main one is MSAA.
* **Mipmaps cost a blit at creation**, not per frame; enable them for anything minified.
* **Compressed formats need `caps.texture_compression_bc` and 4×4-aligned dimensions.**
  `create_texture_with_options` does not generate mips for compressed data; use `load_texture_ktx2`,
  which uploads the mip chain from the KTX2 file. Compressed textures are immutable, so
  `update_texture` rejects them.

Next: [Lighting and shadows](05-lighting-and-shadows.md) — normals, materials, typed lights, and a
shadow pass that stays off the CPU's critical path.