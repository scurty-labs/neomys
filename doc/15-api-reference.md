# Neomys API reference

Every public function, struct, enum, interface, constant and type alias in the module,
grouped by subsystem. Signatures and public fields are copied from the sources and keep
the doc comments that sit above them, so this page doubles as the fastest way to check an
argument order or a default value. Private struct fields and the test-only hooks in
`testing.v` are left out.

This file is generated from `neomys/*.v`, `neomys/font/*.v`, `neomys/font/core/*.v` and the `neomys.mathx` submodule. The
hand-written chapters explain the ideas; this page is the lookup table.

## Contents

- [Core lifecycle](#core-lifecycle)
  - [`renderer.v`](#rendererv)
  - [`view.v`](#viewv)
  - [`options.v`](#optionsv)
  - [`memory.v`](#memoryv)
  - [`neomys.v`](#neomysv)
- [Device, surfaces and frames](#device-surfaces-and-frames)
  - [`device.v`](#devicev)
  - [`null_backend.v`](#null-backendv)
  - [`surface_provider.v`](#surface-providerv)
- [Buffers, memory and staging](#buffers-memory-and-staging)
  - [`buffer.v`](#bufferv)
  - [`buffer_allocator.v`](#buffer-allocatorv)
  - [`staging.v`](#stagingv)
  - [`resource.v`](#resourcev)
- [Geometry](#geometry)
  - [`mesh.v`](#meshv)
  - [`cache.v`](#cachev)
  - [`lit.v`](#litv)
  - [`obj.v`](#objv)
  - [`model.v`](#modelv)
  - [`gltf.v`](#gltfv)
  - [`meshopt.v`](#meshoptv)
  - [`sprite.v`](#spritev)
  - [`fracture.v`](#fracturev)
  - [`clip.v`](#clipv)
- [2D blending](#2d-blending)
  - [`blend.v`](#blendv)
- [Textures, images and targets](#textures-images-and-targets)
  - [`texture.v`](#texturev)
  - [`image.v`](#imagev)
  - [`target.v`](#targetv)
  - [`ktx2.v`](#ktx2v)
- [Fonts](#fonts)
  - [`font/font.v`](#font/fontv)
  - [`font/bitmap.v`](#font/bitmapv)
  - [`font/font_atlas.v`](#font/font-atlasv)
  - [`font/text_font.v`](#font/text-fontv)
  - [`font/core/font.v`](#font/core/fontv)
- [Lighting, shadows, sky and SSAO](#lighting-shadows-sky-and-ssao)
  - [`lighting.v`](#lightingv)
  - [`glow.v`](#glowv)
  - [`shadow.v`](#shadowv)
  - [`shadow_atlas.v`](#shadow-atlasv)
  - [`sky.v`](#skyv)
  - [`ssao.v`](#ssaov)
- [Global illumination](#global-illumination)
  - [`gi.v`](#giv)
- [Post processing](#post-processing)
  - [`postfx.v`](#postfxv)
- [Compute, culling and the render graph](#compute-culling-and-the-render-graph)
  - [`compute.v`](#computev)
  - [`compute_job.v`](#compute-jobv)
  - [`cull.v`](#cullv)
  - [`graph.v`](#graphv)
  - [`frame_recorder.v`](#frame-recorderv)
- [PBR materials and environments](#pbr-materials-and-environments)
  - [`material.v`](#materialv)
  - [`pbr.v`](#pbrv)
  - [`environment.v`](#environmentv)
- [Custom shaders and reflection](#custom-shaders-and-reflection)
  - [`custom_pipeline.v`](#custom-pipelinev)
  - [`spirv_reflect.v`](#spirv-reflectv)
  - [`pipeline.v`](#pipelinev)
- [Streaming and asynchronous uploads](#streaming-and-asynchronous-uploads)
  - [`stream.v`](#streamv)
  - [`upload_async.v`](#upload-asyncv)
- [Windows, input and cameras](#windows-input-and-cameras)
  - [`window_x11.v`](#window-x11v)
  - [`sdl3_window.v`](#sdl3-windowv)
  - [`input.v`](#inputv)
  - [`camera_controller.v`](#camera-controllerv)
- [Math](#math)
  - [`mathx.v`](#mathxv)
- [Metrics and diagnostics](#metrics-and-diagnostics)
  - [`metrics.v`](#metricsv)
  - [`diagnostics.v`](#diagnosticsv)

## Core lifecycle

### renderer.v

StartupStats reports where renderer creation spent its time. It is measured once at creation and
kept for diagnostics; pipeline_cache_loaded_bytes is the data read from the on-disk cache (0 on a
cold start or when the driver returned no cache).

```v
pub struct StartupStats {
pub mut:
	device_name                 string
	instance_ms                 f32
	device_ms                   f32
	swapchain_ms                f32
	pipelines_ms                f32
	resources_ms                f32
	total_ms                    f32
	pipeline_cache_path         string
	pipeline_cache_loaded_bytes u64
}
```

PassTiming is one named GPU phase measured by a begin/end timestamp pair. Names come from the
renderer's fixed phases (`scene`, `ssao`, `overlay`, `post`). GPU times are read after the frame's
fence signals, so pass_timings() describes the last completed frame.

```v
pub struct PassTiming {
pub:
	name   string
	gpu_ms f32
}
```

Per-frame work counters, reset by begin_view. uploaded_bytes counts geometry
copied into the frame's host-visible buffers; cached MeshHandle draws upload nothing.

```v
pub struct FrameStats {
pub mut:
	draw_calls     int
	instance_count int
	index_count    int
	vertex_count   int
	uploaded_bytes int
	pipeline_binds int
	// Real 2D work for the frame. batch_* cover the 2D batch; sprite_* cover instanced sprite
	// draws. texture_binds counts the descriptor binds issued by those two paths.
	batch_quads    int
	batch_vertices int
	batch_draws    int
	batch_flushes  int
	texture_binds  int
	sprite_draws   int
	sprite_quads   int
	// PBR sub-timings are CPU command recording and are collected only while NEOMYS_PBR_PROFILE is
	// set. Frame phase timings are always collected for target readbacks: record and the CPU copies
	// are CPU work; submit/wait timings include CPU submission plus GPU completion.
	pbr_material_bind_ns    u64
	pbr_draw_record_ns      u64
	record_ns               u64
	render_submit_wait_ns   u64
	readback_submit_wait_ns u64
	readback_cpu_ns         u64
	tonemap_cpu_ns          u64
}
```

Renderer is the public rendering facade. It owns pipelines, caches, buffers and the per-frame
draw lists, and records each view through the active Device. 3D draws are depth-tested, back-face
culled and opaque; 2D draws sample the active texture, ignore the depth buffer and are always
recorded after the 3D draws, so they behave as an overlay.

```v
pub struct Renderer {
pub mut:
	width  u32
	height u32
	// lost becomes true after the driver reports VK_ERROR_DEVICE_LOST. Further frame recording is
	// rejected; destroy() still releases the handles the application owns.
	lost bool
}
```

create_renderer creates a windowed renderer with the default options. It is the shortest path for
examples and apps that do not need to tune frame pacing, MSAA or present mode.

```v
pub fn create_renderer(window &Window) !&Renderer
```

create_renderer_with_options creates a windowed renderer with explicit frames-in-flight, sample
count and present-mode policy. Use it when the defaults do not fit the display or the performance
target.

```v
pub fn create_renderer_with_options(window &Window, options RendererOptions) !&Renderer
```

Creates a windowed renderer from any backend that can provide a Vulkan surface. The X11 Window
and SdlWindow both satisfy SurfaceProvider, so changing the window backend does not change the
renderer, swapchain or draw paths.

```v
pub fn create_renderer_from_provider(provider SurfaceProvider) !&Renderer
```

Creates a windowed renderer with explicit options for any SurfaceProvider backend. The X11 Window
and SdlWindow both satisfy the interface; options are copied so resize and recreation keep the
same policy. The renderer owns the Device it creates and destroys it after its own resources.

```v
pub fn create_renderer_from_provider_with_options(provider SurfaceProvider, options RendererOptions) !&Renderer
```

Creates a renderer that borrows an existing public Device and Surface. The device is shared by all
renderers created from it; the surface must come from that device and outlive this renderer. The
caller must destroy every renderer before Device.destroy.

```v
pub fn create_renderer_on_device(device &Device, surface &Surface, options RendererOptions) !&Renderer
```

A renderer with no window, surface or swapchain. It can sample textures and render into offscreen
targets exactly like a window renderer, but begin_view, resize and capture() report that
they need a swapchain. This is what lets tests render without X11 or a driver surface.

```v
pub fn create_headless_renderer() !&Renderer
```

Headless creation keeps the same draw paths and options, but has no surface or swapchain. The
renderer owns the headless Device it creates and destroys it with the rest of its resources.

```v
pub fn create_headless_renderer_with_options(options RendererOptions) !&Renderer
```

create_headless_renderer_on_device creates a renderer that borrows a public headless Device. The
caller must destroy every renderer before Device.destroy.

```v
pub fn create_headless_renderer_on_device(device &Device, options RendererOptions) !&Renderer
```

startup_stats reports the creation-stage timings and the persisted pipeline-cache file that was
used. It is captured once and does not change during the renderer's life.

```v
pub fn (r &Renderer) startup_stats() StartupStats
```

pass_timings returns the named GPU phases measured in the last completed frame in this renderer's
frame slot. It is empty when the device has no timestamp support or no named pass was recorded.

```v
pub fn (r &Renderer) pass_timings() []PassTiming
```

uses_dynamic_rendering reports whether the device uses Vulkan 1.3 dynamic rendering. Every
rendering path, including shadow submissions, records that way.

```v
pub fn (r &Renderer) uses_dynamic_rendering() bool
```

is_lost reports whether the renderer has seen VK_ERROR_DEVICE_LOST. Loss is sticky: frame and
resource calls reject from then on, and destroy() remains the only useful operation.

```v
pub fn (r &Renderer) is_lost() bool
```

owner_thread_id reports the thread that created the renderer. is_owner_thread is the checked
query; mutating calls assert it and panic with this id in the message when used from elsewhere.

```v
pub fn (r &Renderer) owner_thread_id() u64
```

is_owner_thread reports whether the calling thread may mutate the renderer. A zero-value Renderer
has no owner and answers true; renderers from every create_* function always have one.

```v
pub fn (r &Renderer) is_owner_thread() bool
```

create_render_target creates an RGBA8 offscreen target with one sample, depth and readback. Use
create_render_target_with_options for HDR formats, MSAA or lighter targets.

```v
pub fn (mut r Renderer) create_render_target(width u32, height u32) !RenderTarget
```

samples = 4 gives a 4x MSAA colour/depth pair that resolves into a sampleable, readback-able image.

```v
pub fn (mut r Renderer) create_render_target_samples(width u32, height u32, samples u32) !RenderTarget
```

Creates an offscreen target with an explicit colour format and sample count. RGBA16F targets are
linear HDR: use tonemap_pixels to read them back.

```v
pub fn (mut r Renderer) create_render_target_with_options(width u32, height u32, options RenderTargetOptions) !RenderTarget
```

destroy_render_target releases an offscreen target after checking that no material still references
its colour or depth texture. It waits for the GPU before freeing images and buffers.

```v
pub fn (mut r Renderer) destroy_render_target(mut target RenderTarget) !
```

begin_frame starts a batched frame: every view recorded until end_frame goes into one command buffer,
which end_frame submits once, so the target passes and the window pass cost one submit and one fence
wait per frame instead of one submit per view. The one fence wait is the slot wait here, which covers
the frame that used this slot two frames ago; the batch never blocks on what it just submitted.

A batch records at most frame_scene_capacity views. Target and post views come first and at most one
window view ends the batch; a readback view must come before it. A readback view still returns its
pixels: it submits what is recorded so far, copies them and reopens the command buffer for the rest
of the frame.

Destroying, resizing or re-uploading a resource is not allowed inside a batch, and neither is
creating a material or an environment: the open command buffer may reference what they change. New
meshes, textures and render targets between views are fine.

```v
pub fn (mut r Renderer) begin_frame() !
```

end_frame finishes the batched command buffer and submits it once. When a window view acquired an
image during the batch the submission waits for it and presents; otherwise it is a plain submit. The
fence wait for this submission happens at the next begin_frame on the same slot.

```v
pub fn (mut r Renderer) end_frame() !
```

Readback for RGBA16F views: exposure EV100, ACES fitted tonemap, then explicit sRGB encoding.
This is a CPU helper for tests and tools; the PBR window path does the same on the GPU. A non-HDR
view returns its readback unchanged, a view with readback off returns an empty slice, and the CPU
time lands in frame_stats.tonemap_cpu_ns.

```v
pub fn (mut r Renderer) tonemap_pixels(view &View, ev100 f32) []u8
```

notify_surface_lost marks the window surface as lost without touching Vulkan. The next window
frame rebuilds the surface and swapchain before it acquires an image. Platforms call this when
the native window is destroyed, such as when an Android activity is backgrounded.

```v
pub fn (mut r Renderer) notify_surface_lost()
```

Changes the frame-rate cap used by begin_view. Zero removes the cap. Pacing sleeps between frames,
so it smooths frame time without changing how fast a frame is recorded.

```v
pub fn (mut r Renderer) set_target_fps(fps u32)
```

The frame-rate cap currently in effect; 0 means begin_view does not pace.

```v
pub fn (r &Renderer) target_fps() u32
```

The wall-clock pause the bundled examples put after each presented frame to keep a demo near 60 FPS.
NEOMYS_FRAME_DELAY_MS overrides it, and 0 removes the pause, so a performance run can time the render
loop instead of the demo pacing. Unset, the pause is 16 ms.

```v
pub fn example_frame_delay() time.Duration
```

The present mode currently in effect. When the surface does not offer the requested mode the
swapchain uses FIFO, and this reports FIFO.

```v
pub fn (r &Renderer) present_mode() PresentMode
```

window_samples reports the effective MSAA count for the HDR scene target or the legacy swapchain.
A headless renderer reports 1 because it has no window attachments.

```v
pub fn (r &Renderer) window_samples() u32
```

Switches presentation at runtime, for a settings menu's vsync toggle. This recreates the swapchain,
so it waits for the GPU and invalidates custom pipelines built for the old target/pass identity.

```v
pub fn (mut r Renderer) set_present_mode(mode PresentMode) !
```

Switches MSAA at runtime, for a settings menu's sample count toggle. The requested count is
clamped to the highest supported count at or below it, and an unchanged effective count is a
no-op. The HDR window path keeps the swapchain alive and rebuilds only the window scene,
pipelines, tonemap bindings and SSAO pass, so an MSAA switch does not flash the present chain.
The legacy and direct-LDR swapchain paths still recreate the swapchain because their pass
attachments own the sample count.

```v
pub fn (mut r Renderer) set_sample_count(samples u32) !
```

set_low_shading switches standard PBR materials between the full shading model and the cheap
Lambert + Blinn-Phong LOW response on the next recorded frame. Custom material shaders ignore it.

```v
pub fn (mut r Renderer) set_low_shading(enabled bool)
```

low_shading_enabled reports whether the cheap PBR shading path is active.

```v
pub fn (r &Renderer) low_shading_enabled() bool
```

mobile_shading_enabled reports whether the mobile GPU shader profile is active.

```v
pub fn (r &Renderer) mobile_shading_enabled() bool
```

set_render_scale scales the HDR/PBR window scene target at runtime for a quality menu. Values
must be in (0, 1]; a lower scale rebuilds the scene target without recreating the swapchain. The
2D overlay stays at full swapchain resolution.

```v
pub fn (mut r Renderer) set_render_scale(scale f32) !
```

set_content_rect limits the HDR window resolve and 2D overlay to a rectangle inside the
swapchain, in pixels from the top-left corner. The rest of the swapchain is cleared black, which
lets a mobile build present a centered window without resizing the native surface. Width or
height of zero restores the full swapchain. The rectangle applies to the next recorded frame;
the 2D camera fit and input mapping are the caller's responsibility (gfx.Draw.set_content_rect
does both).

```v
pub fn (mut r Renderer) set_content_rect(x u32, y u32, width u32, height u32) !
```

content_rect returns the active presentation rectangle in pixels. A full-swapchain or headless
renderer returns 0, 0, 0, 0.

```v
pub fn (r &Renderer) content_rect() (u32, u32, u32, u32)
```

resize changes the window renderer's size and recreates the swapchain and dependent attachments. A
zero size or the current size is a no-op.

```v
pub fn (mut r Renderer) resize(width u32, height u32) !
```

frame_submit_count reports how many graphics frame submissions the renderer has made.

```v
pub fn (r &Renderer) frame_submit_count() u64
```

frame_wait_count reports how many fence waits the renderer performed. A frame-slot wait counts even
when its fence was already signalled: it is the wait the frame owed, not the time the CPU blocked.

```v
pub fn (r &Renderer) frame_wait_count() u64
```

exposure returns the EV100 value currently applied by the HDR tonemap.

```v
pub fn (r &Renderer) exposure() f32
```

set_exposure changes the EV100 exposure used by the HDR tonemap. The new value applies to the next
recorded window frame.

```v
pub fn (mut r Renderer) set_exposure(ev100 f32)
```

light_tile_stats reports the tile list built for the last recorded view: total tiles, lights in
the fullest tile and an overflow count kept at zero because per-tile lists have no cap.

```v
pub fn (r &Renderer) light_tile_stats() (int, int, int)
```

set_clip_rect intersects following 2D batch draws (draw_rect, draw_triangle, draw_textured_quad and
font glyphs) with a pixel rectangle measured from the top-left of the active view. The rectangle
is clamped to the view's render area; a zero or negative width or height clips everything. A
change splits the 2D batch so every run records its own scissor. The clip resets at the start of
every view, and it applies only to batch draws recorded after this call.

```v
pub fn (mut r Renderer) set_clip_rect(x int, y int, width int, height int) !
```

clear_clip_rect restores the full render area for following 2D batch draws. The next view also
starts with no clip.

```v
pub fn (mut r Renderer) clear_clip_rect() !
```

Pixels, origin top-left. 2D draws sample the active texture (white unless set_texture was called),
ignore the depth buffer and act as an overlay over the frame's 3D draws.

```v
pub fn (mut r Renderer) draw_rect(x f32, y f32, width f32, height f32, color [4]f32) !
```

Draws one rotated, tinted quad with a texture and an explicit blend mode through the 2D batch.
centre_x and centre_y are in pixels; half_width and half_height are half extents. rotation is in
radians and turns clockwise, because screen y points down. uv is (u0, v0, u1, v1); the full image
is (0, 0, 1, 1). Draw order is preserved with draw_rect and draw_triangle, so a caller can paint a
background and then layer additive or multiply particles over it in the same frame.

The quad is four vertices and six indices, so a field of textured quads stays one draw per texture
and blend run. Use .alpha for normal translucency, .additive for light, .multiply for a shadow or
decal that darkens what is behind it, and .screen for soft projected light.

```v
pub fn (mut r Renderer) draw_textured_quad(texture &Texture, centre_x f32, centre_y f32, half_width f32, half_height f32, rotation f32, uv [4]f32, color [4]f32, blend BlendMode) !
```

Draws one rotated quad that samples a signed-distance field texture, such as a dynamic font
atlas. It uses the same 2D batch and draw order as draw_textured_quad, but the fragment shader
turns the stored distance into antialiased coverage with screen-space derivatives. This keeps
glyph edges one pixel wide and sharp at any runtime scale without rebaking the atlas.

```v
pub fn (mut r Renderer) draw_sdf_quad(texture &Texture, centre_x f32, centre_y f32, half_width f32, half_height f32, rotation f32, uv [4]f32, color [4]f32) !
```

Draws a device-owned shared texture into the 2D overlay. The texture is created on the public
Device, so several renderers on that device can sample the same image and descriptor set.

```v
pub fn (mut r Renderer) draw_shared_texture(texture &SharedTexture, x f32, y f32, width f32, height f32, color [4]f32) !
```

draw_triangle queues a 2D triangle in the frame's overlay batch. Coordinates are pixels with the
origin at the top-left.

```v
pub fn (mut r Renderer) draw_triangle(x1 f32, y1 f32, x2 f32, y2 f32, x3 f32, y3 f32, color [4]f32) !
```

draw_triangle_blend queues a 2D triangle with an explicit blend mode. Use .multiply for shadow
geometry: unlike alpha, it can only darken the frame, so a shadow never brightens a black floor.
Multiply and screen expect premultiplied colour; the 2D shader does that for these modes.

```v
pub fn (mut r Renderer) draw_triangle_blend(x1 f32, y1 f32, x2 f32, y2 f32, x3 f32, y3 f32, color [4]f32, blend BlendMode) !
```

Draws a mesh with the white texture, i.e. vertex colours only. See draw_mesh_textured for the full
contract (winding, opacity, per-frame upload).

```v
pub fn (mut r Renderer) draw_mesh(mesh Mesh, mvp Mat4) !
```

Draws a mesh through mvp (model-view-projection, see the mathx module) with texture sampled by uv,
depth-tested and depth-written against the other 3D draws in the frame.

Winding: triangles must be counter-clockwise seen from outside the surface. The 3D pipeline culls
back faces, and Vulkan's framebuffer-area test makes counter-clockwise the front face under the
y-flipping projection, so a reversed face disappears instead of covering the object.

Meshes are opaque: the 3D pipeline does not blend, so colour alpha is ignored. Indices are checked
against the vertex count on every call, and the mesh is re-uploaded per call, so prefer fewer large
draws over many small ones.

```v
pub fn (mut r Renderer) draw_mesh_textured(mesh Mesh, mvp Mat4, texture &Texture) !
```

Draws an alpha-blended 3D mesh. depth is the camera distance (larger = farther); the renderer sorts
these draws back to front and records them after the opaque meshes, so alpha layers correctly. They
test against opaque depth but write none; vertex alpha (and texture alpha) drive the blend.

```v
pub fn (mut r Renderer) draw_mesh_transparent(mesh Mesh, mvp Mat4, depth f32) !
```

draw_mesh_transparent with an explicit blend mode. The draw keeps the transparent depth state
(test against opaque geometry, write no depth) and is sorted with the other transparent draws by
depth, so alpha, additive, multiply and screen surfaces can share one scene.

```v
pub fn (mut r Renderer) draw_mesh_transparent_blend(mesh Mesh, mvp Mat4, depth f32, blend BlendMode) !
```

draw_mesh_transparent with a texture sampled by uv.

```v
pub fn (mut r Renderer) draw_mesh_transparent_textured(mesh Mesh, mvp Mat4, depth f32, texture &Texture) !
```

draw_mesh_transparent_textured with an explicit blend mode. This is the path behind textured 3D
billboards, so a particle texture can add, multiply or screen against the scene.

```v
pub fn (mut r Renderer) draw_mesh_transparent_textured_blend(mesh Mesh, mvp Mat4, depth f32, texture &Texture, blend BlendMode) !
```

draw_mesh_transparent_textured_soft_blend draws a textured transparent mesh that fades where it
meets opaque geometry. On the single-sample HDR window path the draw is deferred to a pass after
the scene, where it samples the scene depth. Other paths (targets, MSAA window scenes, orthographic
callers) fall back to the ordinary transparent draw, so the mesh is never lost.

```v
pub fn (mut r Renderer) draw_mesh_transparent_textured_soft_blend(mesh Mesh, mvp Mat4, depth f32, texture &Texture, blend BlendMode, near f32, far f32, soft_distance f32) !
```

Draws one mesh once per instance: the geometry is uploaded a single time, the model matrices and
colour tints travel in the frame's instance buffer, and the whole set is one instanced draw_indexed.
view_projection is projection * view (see the mathx module); every Instance.transform is the model.

```v
pub fn (mut r Renderer) draw_mesh_instanced(mesh Mesh, view_projection Mat4, instances []Instance) !
```

Counters for the frame most recently begun. Cached MeshHandle draws report no uploaded bytes.

```v
pub fn (r &Renderer) stats() FrameStats
```

GPU time of the previous window frame in milliseconds, or -1 when the device exposes no timestamps.

```v
pub fn (r &Renderer) gpu_time_ms() f32
```

GPU time of the scene phase in the last completed frame, in milliseconds, or -1 when the device
exposes no timestamps or the frame recorded no scene pass. The scene phase holds the world and PBR
draws, so a lighting benchmark reports this number instead of the whole frame. Like gpu_time_ms, it
describes the frame that already finished, so reading it never stalls the current frame.

```v
pub fn (r &Renderer) gpu_scene_ms() f32
```

Immutable feature report sampled at creation time. Callers can use it to choose between optional
paths without importing Vulkan or querying an extension themselves.

```v
pub fn (r &Renderer) caps() Caps
```

Recorder capacities and reported budgets. Caps reports device/surface capabilities; this reports
policy. Every field is a current capacity that grows on demand: geometry buffers grow per frame,
the SceneLights buffer grows with the light list, and the descriptor budgets double as live
textures and materials pass the reported size. Read limits() again after a heavy frame or after
creating more resources to see the new capacity.

```v
pub fn (r &Renderer) limits() FrameLimits
```

Returns the recorded binding contract for a built-in pipeline variant.

```v
pub fn (r &Renderer) pipeline_reflection(kind PipelineKind) ?PipelineReflection
```

Creates an RGBA8 texture from width*height*4 bytes, top row first. The default is linear filtering,
clamp-to-edge and no mipmaps; use create_texture_with_options for pixel-art or tiled textures.

```v
pub fn (mut r Renderer) create_texture(width u32, height u32, rgba []u8) !Texture
```

create_texture_with_options creates a tracked texture with an explicit format, filtering, address
mode and mipmap policy. It rejects creation after device loss or renderer destruction.

```v
pub fn (mut r Renderer) create_texture_with_options(width u32, height u32, rgba []u8, options TextureOptions) !Texture
```

Replaces the pixels of an owned texture. Recreating the image would invalidate descriptor sets held
by earlier frames, so the existing image is reused and returned to shader-read layout. The source
must have the same dimensions as the original texture.

```v
pub fn (mut r Renderer) update_texture(mut texture Texture, rgba []u8) !
```

set_white_texture binds the renderer's 1x1 white texture for the 2D batch. Use it before an
untextured rectangle or triangle that follows text or a textured draw.

```v
pub fn (mut r Renderer) set_white_texture()
```

2D draws sample this texture until set_texture is called again or the next frame begins. The texture
must stay alive until the frames that bound it have finished; destroy_texture waits for that.

```v
pub fn (mut r Renderer) set_texture(texture &Texture) !
```

Waits for the GPU, then frees the image, view, sampler and descriptor set (returning the set to the
pool). Call it outside begin_view/end_view: a texture bound by a recording frame cannot be freed
until that frame is submitted and finished.

```v
pub fn (mut r Renderer) destroy_texture(mut texture Texture) !
```

Exposes staging allocation counters for tests and diagnostics. It never exposes Vulkan handles.

```v
pub fn (r &Renderer) staging_stats() StagingStats
```

Asks the next end_view to copy its colour attachment out. Call capture() afterwards; the pixels
arrive as RGBA8, origin top-left, one row per width.

```v
pub fn (mut r Renderer) request_capture() !
```

capture returns the last requested swapchain frame as tightly packed RGBA8 pixels. It waits for the
GPU, converts BGRA when needed and writes the test capture file when the environment asks for one.

```v
pub fn (mut r Renderer) capture() ![]u8
```

Waits for all submitted GPU work. Use it before releasing resources that a frame may still be
reading, such as RenderGraph transient slices.

```v
pub fn (mut r Renderer) wait_idle() !
```

destroy releases the renderer's GPU resources and frame slots, waits for the device and destroys
its hidden Device when it owns one. It is idempotent and remains safe after device loss.

```v
pub fn (mut r Renderer) destroy()
```

### view.v

ViewKind selects whether a view renders into the swapchain window or into an offscreen
RenderTarget.

```v
pub enum ViewKind {
	window
	target
}
```

FramePassKind names the work one pass does and the marker the recorder writes for it. The renderer
dispatches on it when it walks a view's pass scope at the end of the frame.

```v
pub enum FramePassKind {
	scene
	overlay
	ssao
	post
}
```

PassScope is the ordered pass list one view records. The view owns it: the renderer walks it to
decide what to finish, and the recorder writes each pass marker from the entry, so pass order is
view state instead of a branch in the renderer.

```v
pub struct PassScope {
pub mut:
	passes []FramePassKind
}
```

ViewDesc configures a view created by create_window_view or create_target_view: the first clear
colour and the target readback and deferred-wait flags. Window views ignore readback and
defer_wait.

```v
pub struct ViewDesc {
pub mut:
	clear [4]f32
	// readback asks a target view to copy its colour image to CPU memory on end_view. It is on by
	// default so pixels() works; a target that a later pass samples as a texture can turn it off and
	// skip the submit, wait and copy, which dominate a small offscreen frame. create_target_view
	// takes the flag from this desc; a post view starts with it on and switches with set_readback.
	// Window views never read back.
	readback bool = true
	// defer_wait asks a target view to hand its frame to the GPU without waiting for it. The next
	// view records into another frame slot, so this submission stays in flight and its fence is
	// waited only when the slot is reused. Use it when a later pass samples this target as a
	// texture; a readback needs the pixels on the CPU and always waits, ignoring this flag. Window
	// views present and never defer.
	defer_wait bool
}
```

View is one frame boundary: it records a target or window pass scope, owns the clear value and
scene state, and borrows its RenderTarget when it renders offscreen. Open it with
Renderer.begin_view and finish it with end_view.

```v
pub struct View {
pub mut:
	kind    ViewKind
	width   u32
	height  u32
	samples u32
	// clear is the colour the first pass clears with.
	clear [4]f32
}
```

is_active reports whether begin_view opened this view and end_view has not closed it.

```v
pub fn (v &View) is_active() bool
```

pass_names lists the view's pass scope in recording order.

```v
pub fn (v &View) pass_names() []string
```

set_readback turns the CPU readback of a target view on or off. It must be called before
begin_view, and does nothing for a window view, which never reads back. A target whose result a
later pass samples as a texture can switch it off to skip a submit, a wait and a full-image copy.

```v
pub fn (mut v View) set_readback(enabled bool) !
```

set_defer_wait turns off the blocking fence wait in a target view's end_view. It must be called
before begin_view, and does nothing for a window view. A readback view ignores the flag, because
the CPU copy needs the finished image.

```v
pub fn (mut v View) set_defer_wait(enabled bool) !
```

pixels is the last readback of a target view. It is empty for a window view, before the first
end_view, and for a view whose readback is off. The next target frame replaces the slice, so copy
it to keep it longer.

```v
pub fn (v &View) pixels() []u8
```

tonemap_pixels converts the last HDR readback to RGBA8 with the ACES curve at this exposure. A
non-HDR view returns its readback unchanged, and a view with readback off (no image) returns an
empty slice.

```v
pub fn (v &View) tonemap_pixels(ev100 f32) []u8
```

set_light_culling turns on 2D tiled light lists for the next recorded frame. A 128 px tile lists
the sun and every local light whose range reaches it, with no per-tile entry cap. Off by default,
which keeps the plain loop over every light.

```v
pub fn (mut v View) set_light_culling(enabled bool)
```

use_scene copies other's scene, light list and environment/shadow bindings into this view, so a
second view renders the same scene without repeating the setter and resource calls. The copy is a
snapshot: later setter calls on either view do not affect the other, and the other view's target is
not read, so its target may already be gone. The shadow binding keeps the other view's token, so a
shadow map destroyed later still falls back to the default instead of a freed descriptor set.

```v
pub fn (mut v View) use_scene(other &View)
```

aspect is the render area's width/height ratio, for callers that build their projection from the
view instead of the renderer.

```v
pub fn (v &View) aspect() f32
```

create_window_view builds a view over the swapchain. Its size, sample count and pass scope follow
the renderer each time it begins, so a resize or a pass-timing change does not invalidate it.

```v
pub fn (mut r Renderer) create_window_view(desc ViewDesc) !View
```

create_target_view builds a view over an offscreen target. The target remains the owner: the view
borrows it and must not outlive it, and begin_view/end_view reject the view once the target is
destroyed or its stack slot names a different target.

```v
pub fn (mut r Renderer) create_target_view(target &RenderTarget, desc ViewDesc) !View
```

create_target_post_view builds a view that records only a post pass into the target's colour image:
the image is loaded, not cleared, and custom fullscreen draws run against the target's depth. It
reads back by default; call set_readback(false) before begin_view when a later pass samples the
result instead.

```v
pub fn (mut r Renderer) create_target_post_view(target &RenderTarget) !View
```

begin_view starts this view's frame: it records the first pass into the frame recorder and makes
any later draw call in this renderer belong to the view. A window view returns false when the
frame could not start (out-of-date swapchain or acquire timeout).

```v
pub fn (mut r Renderer) begin_view(mut view View) !bool
```

end_view finishes the view's frame: it walks the view's pass scope, records the readback and
submits. A target view stores its pixels on the view; pixels() and tonemap_pixels() return them.

```v
pub fn (mut r Renderer) end_view(mut view View) !
```

Sets the first directional light, preserving any additional point/spot lights. direction is the
direction the light travels. Kept as the single-light convenience API; new code can use set_lights.

```v
pub fn (mut v View) set_light(direction [3]f32, color [3]f32) !
```

Replaces every light used by the lit shader. The list grows as large as the caller needs.

```v
pub fn (mut v View) set_lights(lights []Light) !
```

Appends one light. This is convenient for point/spot lights added while keeping the sun first.

```v
pub fn (mut v View) add_light(light Light) !
```

clear_lights removes every light from this view and resets its light count. It is useful when a
view is reused for a new scene.

```v
pub fn (mut v View) clear_lights()
```

Selects the indirect-only GI debug output for this view's PBR draws. When enabled, PBR writes
only the GI diffuse bounce (still tonemapped on direct-LDR windows); direct, IBL and emission
are hidden. GI strength and the bound GI volume still apply.

```v
pub fn (mut v View) set_gi_debug(enabled bool)
```

Scales the GI diffuse contribution for this view's PBR draws. The default is 1.0; zero disables
the indirect term while keeping the bound volume. The value must be finite and non-negative.

```v
pub fn (mut v View) set_gi_strength(strength f32) !
```

Ambient fill used by the lit shader. The default is a cool indoor fill; outdoor scenes usually
want a stronger sky-coloured value.

```v
pub fn (mut v View) set_ambient(color [3]f32)
```

World-space camera position for distance fog. Call it before begin_view, or while the view's frame
is open; defaults to the origin with fog density zero.

```v
pub fn (mut v View) set_camera_position(position [3]f32)
```

Exponential distance fog for the lit pipeline. density 0 disables it; start_distance keeps nearby
geometry clear. The fog colour is separate from the renderer clear colour so a sky dome can blend
into the horizon.

```v
pub fn (mut v View) set_fog(color [3]f32, density f32, start_distance f32) !
```

Alpha-test threshold for the lit shader, 0..1. Opaque textures are unaffected (their alpha is 1);
foliage pipelines use it to discard the transparent parts of leaf and flower atlases.

```v
pub fn (mut v View) set_alpha_cutoff(cutoff f32) !
```

Shadow receiver offset and comparison bias for the lit shader. The defaults are tuned for a
distant sun shadow map: normal offset removes most acne and the small depth bias keeps contact
shadows attached instead of pushing them metres away.

```v
pub fn (mut v View) set_shadow_options(depth_bias f32, normal_offset f32, darkness f32) !
```

Shadow edge softness, 0..1. Zero keeps the 3x3 PCF footprint; higher values use a wider
Gaussian-weighted filter across the shadow tile, so the penumbra grows without a second blur pass.

```v
pub fn (mut v View) set_shadow_softness(softness f32) !
```

Colored shadow strength, 0..1. A shadow keeps this fraction of the casting light's color in its
darkest part, so a warm lamp casts a warm shadow and a blue lamp a blue one. Zero is neutral black.

```v
pub fn (mut v View) set_shadow_color_strength(strength f32) !
```

forward and up are world-space camera axes. tan_half_fov is tan(fov_y / 2); aspect widens the
horizontal ray. The scene's existing camera code already has all of these values. Invalid input
leaves the previous sky basis unchanged, so a NaN or zero camera can never poison the shader.

```v
pub fn (mut v View) set_sky_camera(forward [3]f32, up [3]f32, tan_half_fov f32, aspect f32)
```

set_sky_colors sets the zenith, horizon and ground colours used by the procedural sky. The
defaults give a cool daytime gradient.

```v
pub fn (mut v View) set_sky_colors(zenith [3]f32, horizon [3]f32, ground [3]f32)
```

glow controls the sun halo, stars the night star field, night the moon and sky darkness, and
clouds the procedural cloud coverage. Each is in 0..1.

```v
pub fn (mut v View) set_sky_params(glow f32, stars f32, night f32, clouds f32)
```

### options.v

PresentMode is the application-facing vsync/present policy. The renderer falls back to FIFO when
the surface does not advertise the requested mode.

```v
pub enum PresentMode {
	fifo
	mailbox
	immediate
}
```

RendererOptions configures the parts of renderer creation that used to be fixed in code.
Defaults preserve the original renderer: two frames in flight, no window MSAA and FIFO present.

```v
pub struct RendererOptions {
pub mut:
	frames_in_flight int = 2
	sample_count     u32 = 1
	// FIFO is used when the surface does not offer the requested mode; present_mode() reports the
	// mode in effect.
	present_mode PresentMode = .fifo
	// target_fps paces begin_view with a sleep; 0 disables pacing.
	target_fps u32
	// ssao adds a window AO pass that samples the 4x MSAA depth image. The legacy path multiplies AO
	// into the resolved swapchain image. The HDR/PBR path records a current-frame PBR depth prepass,
	// then AO, then the scene, so the PBR shader multiplies current-frame AO into IBL only. The
	// non-PBR HDR path runs AO after the scene and the tonemap samples it. AO runs at half resolution
	// by default and at the swapchain size with SsaoSettings.full_resolution; it costs no CPU
	// readback. Without 4x MSAA the renderer logs it and runs without the pass.
	ssao bool
	// pbr renders the window through an internal RGBA16F scene target, an exposure/ACES tonemap into
	// a UNORM swapchain image, and a separate 2D/sprites overlay pass. sample_count applies to the
	// scene target, which resolves to a single-sample image before tonemap; the overlay stays
	// single-sample. Without pbr, sample_count applies to the legacy swapchain. When false the legacy
	// swapchain path is byte-for-byte unchanged.
	pbr bool
	// pbr_ldr renders pbr window frames directly into the LDR swapchain target, with exposure, ACES
	// and sRGB encoding applied in the built-in PBR fragment shader. It keeps the swapchain depth
	// attachment and skips the RGBA16F scene target and fullscreen tonemap pass. It requires pbr, rejects
	// hdr and ssao, and does not support custom PBR material shaders. Post effects are ignored on this
	// path. View.clear is treated as linear scene-referred colour and tonemapped like the HDR path.
	// Only the built-in PBR shader is tonemapped: sky, legacy world draws and custom shaders write
	// linear colours and should not be mixed into a pbr_ldr frame.
	pbr_ldr bool
	// hdr renders the window through an RGBA16F scene target and tonemaps it. pbr enables hdr for
	// compatibility unless pbr_ldr is set; hdr without pbr uses the legacy world pipelines in the
	// same HDR scene.
	hdr bool
	// depth allocates the window depth image. False skips it for 2D-only frames; 3D draws then run
	// without depth testing, and PBR/HDR still require depth.
	depth bool = true
	// precompile_pipelines builds the legacy world pipelines at creation. False builds them on the
	// first window view instead, which trades a first-frame hitch for a faster start.
	precompile_pipelines bool = true
	// render_scale scales the HDR/PBR window scene target in (0, 1]. The resolve pass upscales it
	// to the swapchain, while the 2D overlay stays at full output resolution. It requires hdr or pbr
	// and cannot be combined with ssao or pbr_ldr.
	render_scale f32 = 1.0
	// low_shading selects the cheap Lambert plus multiply-only highlight PBR response for standard
	// materials: vertex normals (no normal map), simple range falloff, no clearcoat, no GI and
	// diffuse-only IBL. Custom material shaders keep their own response.
	low_shading bool
	// mobile enables the mobile GPU profile: standard PBR materials use the dedicated mobile shader
	// variant, and mobile custom-shader variants are selected when available. Desktop output stays
	// unchanged when this is false (the default).
	mobile bool
}
```

Caps reports what the selected physical device and surface actually support. Values are sampled once
at renderer creation; they never require a native Vulkan type at the call site. Recorder ceilings and
pool capacities are reported separately by Renderer.limits().

```v
pub struct Caps {
pub:
	device_name            string
	api_version            u32
	device_type            string
	sample_counts          []u32
	present_modes          []PresentMode
	timestamp_supported    bool
	multi_draw_indirect    bool
	draw_indirect_count    bool
	texture_compression_bc bool
	debug_utils            bool
	pipeline_cache_bytes   u64
	swapchain_capture      bool
}
```

FrameLimits reports current capacities, not fixed ceilings. Geometry buffers double when a frame
needs more, the scene light storage buffer doubles with the light list, and the material and
texture descriptor budgets double as live counts pass the reported size. Read limits() again after
adding content or rendering a heavy frame to see the new capacities.

```v
pub struct FrameLimits {
pub:
	grows_on_demand      bool
	max_vertices         int
	max_indices          int
	max_instances        int
	max_lights           int
	material_descriptors int
	texture_descriptors  int
}
```

### memory.v

MemoryPolicy puts application-level ceilings on the three paths that allocate transient GPU memory.
A zero field means unlimited, preserving the original renderer behavior. Limits are checked before
a Vulkan allocation is made, so a rejected request does not leave a partially created handle.

```v
pub struct MemoryPolicy {
pub:
	// Largest single buffer allocation, including compute storage and frame geometry growth.
	max_buffer_bytes u64
	// Total staging memory ceiling shared by the upload ring's slots. Large textures upload in
	// row-band chunks sized to fit one slot, so they still load under a small budget.
	max_staging_bytes u64
	// Largest render-graph transient arena that allocate_transients may create.
	max_graph_bytes u64
}
```

set_memory_policy applies limits to future allocations and immediately shrinks reusable staging
slots that exceed the new staging budget. It does not retroactively free storage that is already
live; call trim_memory() to return empty allocator blocks. On a renderer that borrows a Device,
max_buffer_bytes also limits the Device frame allocator, which holds frame-slot geometry and scene
buffers and is shared by every renderer on that Device.

```v
pub fn (mut r Renderer) set_memory_policy(policy MemoryPolicy) !
```

memory_policy returns the active allocation ceilings. Use it to report or compare limits without
reaching into the renderer's private state.

```v
pub fn (r &Renderer) memory_policy() MemoryPolicy
```

release_staging waits for the device and frees the reusable host-visible staging slot buffers
created by uploads. Large mesh and texture uploads use bounded chunks, so the ring stays small;
call this after a load burst to return its host memory to the allocator. The next upload grows a
slot again. Returns the number of staging bytes released. It refuses an open frame and does not
evict live resources.

```v
pub fn (mut r Renderer) release_staging() !u64
```

trim_memory waits for the device, reaps buffers whose handles are already retired, and frees
allocator blocks that have no live allocation. It covers the renderer allocator and, when the
renderer borrows a Device, the Device allocator that owns its frame-slot geometry and scene
buffers. It never frees a block another live buffer still uses; this is reclamation of empty
capacity, not an eviction of live resources. Use release_staging() to free the live staging
slots themselves after a load burst.

```v
pub fn (mut r Renderer) trim_memory() !int
```

### neomys.v

_No public declarations._

## Device, surfaces and frames

### device.v

DeviceBackend selects the implementation behind the public Device contract.

```v
pub enum DeviceBackend {
	vulkan
	null
}
```

DeviceOptions configures a public Device. The first SurfaceProvider supplies the instance
extensions and the surface that selects a present-capable physical device. Additional surfaces on
the same device must use the same platform extension set.

```v
pub struct DeviceOptions {
pub mut:
	app_name string = 'neomys device'
}
```

Device owns one backend: a Vulkan instance, logical device and queue, or a null command recorder.
Renderers created with create_renderer_on_device borrow a Vulkan device, so several windows can
share one device and one set of device-owned resources. The caller destroys every renderer before
Device.destroy.

```v
pub struct Device {
pub mut:
	name string
}
```

Surface is an owned window surface on a Vulkan Device, or a named null surface. It keeps the
provider that owns the native window alive; the window must outlive the Device.

```v
pub struct Surface {
pub mut:
	width  u32
	height u32
	title  string
}
```

SharedTexture is a device-owned texture. On Vulkan it owns an image, view, sampler and descriptor
set; on the null backend it carries an id so frames can prove they bind the same texture.

```v
pub struct SharedTexture {
pub mut:
	id     u64
	width  u32
	height u32
}
```

Frame is a public recording scope. On Vulkan it wraps a renderer window view and borrows a
Device-owned frame slot through that renderer; on the null backend it records commands in order.
The renderer must outlive a Vulkan Frame. Both backends start closed and use the same begin/end
contract.

```v
pub struct Frame {
}
```

backend reports which implementation owns this device.

```v
pub fn (d &Device) backend() DeviceBackend
```

presented reports the number of null frames that ended successfully.

```v
pub fn (d &Device) presented() int
```

is_headless reports whether this Vulkan device was created without a surface.

```v
pub fn (d &Device) is_headless() bool
```

backend reports the surface backend.

```v
pub fn (s &Surface) backend() DeviceBackend
```

backend reports the texture backend.

```v
pub fn (t &SharedTexture) backend() DeviceBackend
```

owner_device reports the Device that owns this texture.

```v
pub fn (t &SharedTexture) owner_device() ?&Device
```

backend reports the frame backend.

```v
pub fn (f &Frame) backend() DeviceBackend
```

commands reports the commands recorded by a null frame.

```v
pub fn (f &Frame) commands() []string
```

clear_color reports the clear colour stored for a null frame.

```v
pub fn (f &Frame) clear_color() [4]f32
```

is_submitted reports whether a frame ended successfully on either backend.

```v
pub fn (f &Frame) is_submitted() bool
```

create_device creates the public Vulkan instance and device for the first window. The first window
is stored as the primary surface. The caller must keep every window alive until Device.destroy.

```v
pub fn create_device(provider SurfaceProvider, options DeviceOptions) !&Device
```

create_headless_device creates a Vulkan Device with no surface or swapchain. Renderers created
with create_headless_renderer_on_device borrow it.

```v
pub fn create_headless_device(options DeviceOptions) !&Device
```

primary_surface is the surface created with a windowed Device from the first provider. A
headless Device has no primary surface.

```v
pub fn (d &Device) primary_surface() &Surface
```

create_surface adds another window surface to a Vulkan device. The provider's platform extensions
must already be enabled by the first provider.

```v
pub fn (mut d Device) create_surface(provider SurfaceProvider) !&Surface
```

create_shared_texture uploads pixels once and returns a texture that every renderer on this device
can sample. The null backend records the same id without allocating GPU memory.

```v
pub fn (mut d Device) create_shared_texture(width u32, height u32, pixels []u8, options TextureOptions) !&SharedTexture
```

begin opens a frame. Both backends start closed: begin records the first pass for Vulkan or opens
command recording for null. A window frame can return false when the swapchain needs recreation.

```v
pub fn (mut f Frame) begin() !bool
```

end finishes the frame and presents it.

```v
pub fn (mut f Frame) end() !
```

draw_texture records a shared-texture draw. The null backend records bind and draw commands; Vulkan
delegates to the renderer's 2D overlay.

```v
pub fn (mut f Frame) draw_texture(texture &SharedTexture, x f32, y f32, width f32, height f32, color [4]f32) !
```

pixels is the last target readback. Window and null frames have no CPU readback.

```v
pub fn (f &Frame) pixels() []u8
```

size reports the recording extent.

```v
pub fn (f &Frame) size() (u32, u32)
```

create_frame builds a public Vulkan Frame over a window view.

```v
pub fn (mut r Renderer) create_frame(desc ViewDesc) !Frame
```

begin_frame starts a frame on either backend with the same contract: the returned Frame is closed
until Frame.begin, then draws are recorded, then Frame.end submits and presents. A null frame
records commands. A Vulkan frame is the renderer frame for this surface, so its draws use the
renderer pipelines and its end presents the swapchain image.

```v
pub fn (mut d Device) begin_frame(surface &Surface, clear [4]f32) !Frame
```

destroy releases the device, its surfaces and its shared textures. Every renderer on the device
must already be destroyed.

```v
pub fn (mut d Device) destroy() !
```

### null_backend.v

create_null_device returns the public Device backed by the command recorder. The same Device,
Surface and Frame types are used as on Vulkan; only the implementation behind them differs.

```v
pub fn create_null_device() !&Device
```

create_null_surface adds a named offscreen surface to a null device.

```v
pub fn (mut d Device) create_null_surface(name string, width u32, height u32) !&Surface
```

### surface_provider.v

SurfaceProvider is the window-side contract needed to create a windowed renderer. It deliberately
contains no input or event methods: rendering only needs a title, a pixel size, the instance
extensions required by the platform, and a Vulkan surface.

Implementations own their native window and the surface they create. Renderer calls
destroy_surface before it destroys the Vulkan instance; the implementation must keep the native
window alive until after that call.

```v
pub interface SurfaceProvider {
	title() string
	size() (u32, u32)
	surface_extensions() []string
	create_surface(instance vulkan.Instance) !vulkan.SurfaceKHR
	destroy_surface(instance vulkan.Instance, surface vulkan.SurfaceKHR)
}
```

## Buffers, memory and staging

### buffer.v

Buffer is an opaque GPU buffer. Create storage and uniform buffers with create_storage_buffer /
create_uniform_buffer, fill them with update_storage_buffer, and read results back with read_buffer.
Handles are only valid with the renderer that created them.

```v
pub struct Buffer {
}
```

Copies bytes out of a buffer after waiting for the GPU. Blocking, so call it outside a frame and
only when the CPU genuinely needs the result (a test, a screenshot, a one-off GPU solve). Reads from
the start of the buffer.

```v
pub fn (mut r Renderer) read_buffer(buffer &Buffer, size u64) ![]u8
```

### buffer_allocator.v

BufferAllocatorStats reports buffer allocator use: block count, allocation count, live
sub-allocations, total block bytes and used bytes.

```v
pub struct BufferAllocatorStats {
pub:
	blocks      int
	allocations int
	live        int
	block_bytes u64
	used_bytes  u64
}
```

A live sub-allocation, exposed for diagnostics and tests that need to verify block remapping
without touching Vulkan handles. block_id is stable across trim_empty; block is the current index.

```v
pub struct BufferAllocationInfo {
pub:
	id       u64
	block    int
	block_id u64
	offset   u64
	size     u64
}
```

Exposes live allocation ids, offsets and stable block ids without handing out Vulkan handles.

```v
pub fn (r &Renderer) live_buffer_allocations() []BufferAllocationInfo
```

Exposes allocator counters without handing out Vulkan handles. A renderer on a public Device also
reports the Device allocator that owns its frame-slot geometry and scene buffers, so frame payload
stays visible after that move.

```v
pub fn (r &Renderer) buffer_allocator_stats() BufferAllocatorStats
```

Number of buffers waiting for a safe point before their handles and ranges are released.

```v
pub fn (r &Renderer) deferred_buffer_count() int
```

### staging.v

Statistics are deliberately small and stable so tests can prove that repeated uploads reuse
staging memory rather than allocating a new host buffer every time.

```v
pub struct StagingStats {
pub:
	allocations    int
	grows          int
	reuses         int
	buffers        int
	capacity_bytes u64
}
```

### resource.v

_No public declarations._

## Geometry

### mesh.v

Largest distance from the model origin to any vertex, used as a bounding sphere for GPU culling
and frustum-style checks. Returns zero for an empty mesh.

```v
pub fn mesh_bounds_radius(vertices []Vertex) f32
```

One vertex layout for both paths: 3D meshes use xyz directly, the 2D batch writes z = 0 and multiplies
by an orthographic matrix. Sharing the layout keeps a frame's mesh and 2D vertices in one buffer.

```v
pub struct Vertex {
pub:
	pos   [3]f32
	color [4]f32
	uv    [2]f32
}
```

CPU-side geometry. draw_mesh copies it into the frame's vertex/index buffer, so a mesh can be shared
by any number of draws and never needs to be destroyed.

```v
pub struct Mesh {
pub:
	vertices []Vertex
	indices  []u32
}
```

A 24-vertex cube with one colour and full-texture UVs per face, counter-clockwise seen from outside
(the winding the 3D pipeline expects). Examples use it instead of repeating the geometry.

```v
pub fn cube_mesh() Mesh
```

A copy of the mesh with every vertex colour replaced, for solid or translucent objects.

```v
pub fn (m &Mesh) with_color(color [4]f32) Mesh
```

One instance of an instanced draw: a row-major model matrix and a tint multiplied into the vertex
colour. This is exactly the shader's vertex binding 1 (four vec4 rows plus a vec4 tint).

```v
pub struct Instance {
pub:
	transform Mat4
	tint      [4]f32
}
```

### cache.v

A mesh uploaded once into device-local vertex and index buffers. Drawing it does not copy geometry
into the frame buffer, so static meshes cost no per-frame upload at all.

```v
pub struct MeshHandle {
pub:
	index_count  u32
	vertex_count u32
	// bounds_radius is the largest vertex distance from the model origin. GPU culling scales it by
	// each instance's axis scale, so a culled mesh is tested against its real bounds.
	bounds_radius f32
}
```

Matches VkDrawIndexedIndirectCommand exactly (20 bytes).

```v
pub struct IndirectCommand {
pub:
	index_count    u32
	instance_count u32
	first_index    u32
	vertex_offset  i32
	first_instance u32
}
```

Uploads one mesh through the shared staging path. The handle stays valid until destroy_mesh;
renderer destroy frees anything left. Blocking, so call it at setup, not per frame.

```v
pub fn (mut r Renderer) upload_mesh(mesh Mesh) !MeshHandle
```

Uploads several meshes through one staging allocation and one command submission. Use this instead
of calling upload_mesh in a loop for asset batches; each mesh still gets its own device-local vertex
and index buffers. Blocking, like upload_mesh.

```v
pub fn (mut r Renderer) upload_meshes(meshes []Mesh) ![]MeshHandle
```

destroy_mesh retires a cached mesh after its last submitted use. The vertex and index buffers go
through the deferred-buffer queue, so a frame still reading them is not disturbed.

```v
pub fn (mut r Renderer) destroy_mesh(mut handle MeshHandle) !
```

One draw of a cached mesh. mvp is model-view-projection, exactly like draw_mesh.

```v
pub fn (mut r Renderer) draw_mesh_handle(handle &MeshHandle, mvp Mat4) !
```

draw_mesh_handle_textured draws a cached mesh with an explicit texture instead of the white
fallback. Use it for static geometry that needs a different material per draw without re-uploading
the mesh.

```v
pub fn (mut r Renderer) draw_mesh_handle_textured(handle &MeshHandle, mvp Mat4, texture &Texture) !
```

One geometry upload and one draw for any number of instances, with the mesh resident in GPU memory.

```v
pub fn (mut r Renderer) draw_mesh_instanced_handle(handle &MeshHandle, view_projection Mat4, instances []Instance) !
```

Draws cached geometry with an indirect command buffer: one vkCmdDrawIndexedIndirect can cover many
instance ranges. Commands are relative to this call's instance slice; the base is added here.

```v
pub fn (mut r Renderer) draw_mesh_instanced_indirect(handle &MeshHandle, view_projection Mat4, instances []Instance, commands []IndirectCommand) !
```

### lit.v

2D light tiles: 128 px cells. Tiles and per-tile light lists grow without a fixed count: a
directional light enters every cell, and every local light whose range reaches a cell is listed.

```v
pub const light_tile_px = 128
```

Lit geometry: the unlit Vertex plus a normal. Kept as a separate layout so the existing unlit
pipelines, golden image and vertex literals stay untouched.

```v
pub struct LitVertex {
pub mut:
	pos    [3]f32
	color  [4]f32
	uv     [2]f32
	normal [3]f32
}
```

LitMesh is CPU-side lit geometry: vertices with normals and indices, ready for upload_lit_mesh.

```v
pub struct LitMesh {
pub:
	vertices []LitVertex
	indices  []u32
}
```

LitMeshHandle is an uploaded lit mesh on the GPU. Draw it with draw_lit_handle and release it
with destroy_lit_mesh before the renderer is destroyed.

```v
pub struct LitMeshHandle {
pub:
	index_count  u32
	vertex_count u32
}
```

A 24-vertex cube with per-face normals and colours, counter-clockwise from outside.

```v
pub fn cube_lit_mesh() LitMesh
```

Uploads vertices and indices into device-local buffers and returns a handle for repeated draws. It
validates the counts and indices before allocating anything.

```v
pub fn (mut r Renderer) upload_lit_mesh(mesh LitMesh) !LitMeshHandle
```

Releases a lit mesh after the GPU is done with its buffers. The handle becomes destroyed and cannot
be drawn again.

```v
pub fn (mut r Renderer) destroy_lit_mesh(mut handle LitMeshHandle) !
```

Queues a lit mesh draw with the white texture. Use it for vertex-coloured lit geometry; call it
inside begin_view and end_view.

```v
pub fn (mut r Renderer) draw_lit_handle(handle &LitMeshHandle, model Mat4, view_projection Mat4) !
```

Queues a lit mesh draw that samples one texture. Use it for a single textured lit mesh; it validates
the texture and mesh handles.

```v
pub fn (mut r Renderer) draw_lit_handle_textured(handle &LitMeshHandle, model Mat4, view_projection Mat4, texture &Texture) !
```

Queues one instanced lit draw with the white texture. Use it for many copies of a lit mesh in one
call.

```v
pub fn (mut r Renderer) draw_lit_instanced_handle(handle &LitMeshHandle, view_projection Mat4, instances []Instance) !
```

Instanced lit draws need one texture for the whole batch; this variant binds it per draw instead
of always using the white 1x1 texture.

```v
pub fn (mut r Renderer) draw_lit_instanced_handle_textured(handle &LitMeshHandle, view_projection Mat4, texture &Texture, instances []Instance) !
```

Alpha-tested instancing for foliage cards and flowers: the same lit shader with front-face
culling disabled, because leaf planes are visible from both sides.

```v
pub fn (mut r Renderer) draw_lit_instanced_handle_textured_masked(handle &LitMeshHandle, view_projection Mat4, texture &Texture, instances []Instance) !
```

Single-mesh alpha-tested draw, e.g. a fern placed by itself. Uses the global alpha cutoff set by
Renderer.set_alpha_cutoff and disables back-face culling.

```v
pub fn (mut r Renderer) draw_lit_handle_textured_masked(handle &LitMeshHandle, model Mat4, view_projection Mat4, texture &Texture) !
```

### obj.v

Minimal OBJ: positions, optional UVs and normals, polygonal faces triangulated as a fan. Material
names and other statements are ignored; vertices are emitted per face corner, so UV/normal seams
stay correct without deduplication.

```v
pub fn load_obj(path string) !LitMesh
```

Parses OBJ text into a LitMesh, triangulating polygonal faces as fans. It emits vertices per face
corner so UV and normal seams stay correct.

```v
pub fn parse_obj(text string) !LitMesh
```

### model.v

Material data parsed from an MTL file. Texture fields are basenames; resolve them against the OBJ
directory before loading. The map names are kept separate from the material factors so a caller
can bind combined ORM or neutral maps without re-parsing the MTL. metal_rough_map holds a single
combined ORM map when the MTL has one map or map_Pr and map_Pm name the same file. It is empty
when roughness_map and metallic_map name separate files to pack into ORM at load.

```v
pub struct ObjMaterial {
pub mut:
	base_color      [4]f32 = [f32(1), 1, 1, 1]!
	metallic        f32    = 0.0
	roughness       f32    = 1.0
	emissive        [3]f32 = [f32(0), 0, 0]!
	base_color_map  string
	normal_map      string
	metal_rough_map string
	roughness_map   string
	metallic_map    string
	occlusion_map   string
	emissive_map    string
}
```

One drawable material group of an OBJ. `texture` is the map_Kd basename from the MTL (empty when
the material has no diffuse map); `desc` carries the remaining PBR factors and map basenames.

```v
pub struct ObjPart {
pub:
	material string
	texture  string
	desc     ObjMaterial
	mesh     LitMesh
}
```

Converts this OBJ part's lit mesh to a PBR mesh. Use it before uploading the part through the
PBR path; tangents are derived in the shader.

```v
pub fn (part &ObjPart) pbr_mesh() PbrMesh
```

Builds a MaterialDesc from the OBJ material factors. Texture maps are resolved separately, so
callers can bind their own ORM or neutral maps.

```v
pub fn (material &ObjMaterial) material_desc() MaterialDesc
```

ObjModel is a parsed OBJ file as drawable material groups. Each ObjPart keeps its material
name, diffuse map basename and lit mesh.

```v
pub struct ObjModel {
pub:
	parts []ObjPart
}
```

Loads an OBJ and its mtllib MTL files, preserving usemtl groups. Unlike load_obj this keeps the
material names and diffuse texture basenames the scene needs to bind the right atlas.

```v
pub fn load_obj_model(path string) !ObjModel
```

Parses an OBJ plus the concatenated MTL text. Exposed for tests and for callers that already have
the material text; load_obj_model handles the file plumbing.

```v
pub fn parse_obj_model(text string, mtl_text string) !ObjModel
```

### gltf.v

GltfTextureInfo names a texture in GltfModel.textures and its optional KHR_texture_transform.
index -1 means the slot has no texture.

```v
pub struct GltfTextureInfo {
pub:
	index     int              = -1
	transform TextureTransform = identity_texture_transform
}
```

GltfMaterial is one parsed glTF PBR material: factors, texture slots, alpha settings and
extension values. material_desc copies these values into a MaterialDesc.

```v
pub struct GltfMaterial {
pub:
	name                        string
	base_color                  [4]f32            = [f32(1), 1, 1, 1]!
	metallic                    f32               = 1.0
	roughness                   f32               = 1.0
	emissive                    [3]f32            = [f32(0), 0, 0]!
	emissive_strength           f32               = 1.0
	transmission                f32               = 0.0
	ior                         f32               = 1.5
	clearcoat                   f32               = 0.0
	clearcoat_roughness         f32               = 0.0
	clearcoat_normal_scale      f32               = 1.0
	alpha_mode                  MaterialAlphaMode = .opaque
	alpha_cutoff                f32               = 0.5
	double_sided                bool
	base_color_texture          GltfTextureInfo
	metallic_roughness_texture  GltfTextureInfo
	normal_texture              GltfTextureInfo
	occlusion_texture           GltfTextureInfo
	emissive_texture            GltfTextureInfo
	clearcoat_texture           GltfTextureInfo
	clearcoat_roughness_texture GltfTextureInfo
	clearcoat_normal_texture    GltfTextureInfo
	normal_scale                f32 = 1.0
	occlusion_strength          f32 = 1.0
}
```

Copies the glTF factors, UV sets, texture transforms and render state into a MaterialDesc. Texture
handles are intentionally left unset because the loader returns image bytes and texture indices,
not renderer resources.

```v
pub fn (material &GltfMaterial) material_desc() MaterialDesc
```

GltfImage is one glTF image with its MIME type and raw encoded file bytes in data.
For an image loaded from a GLB bufferView, data is a slice of the loader's backing buffer and
owner keeps that buffer alive. Keep the GltfImage value or its GltfModel alive while data is
in use; do not keep a bare copy of data past the image's lifetime.

```v
pub struct GltfImage {
pub:
	name      string
	mime_type string
	data      []u8
}
```

GltfSampler describes the filtering and wrapping settings for one glTF texture sampler.

```v
pub struct GltfSampler {
pub:
	name       string
	mag_filter TextureFilter = .linear
	min_filter TextureFilter = .linear
	wrap_s     TextureWrap   = .repeat
	wrap_t     TextureWrap   = .repeat
}
```

GltfTexture links one image index and one sampler index. source -1 means no image; basisu marks a
KTX2 image selected through KHR_texture_basisu.

```v
pub struct GltfTexture {
pub:
	name    string
	source  int = -1
	sampler int = -1
	// True when KHR_texture_basisu provided the source; that image is expected to be KTX2.
	basisu bool
}
```

GltfMorphTarget is one morph target's dense vertex deltas, parallel to the primitive's
vertices. Targets only store POSITION, NORMAL and TANGENT deltas; missing semantics stay zero.

```v
pub struct GltfMorphTarget {
pub mut:
	positions [][3]f32
	normals   [][3]f32
	tangents  [][3]f32
}
```

GltfSkin is one skin: node indices for the joints, its optional skeleton root and one inverse
bind matrix per joint. Matrices use the same row-major layout as Mat4.

```v
pub struct GltfSkin {
pub:
	name                  string
	joints                []int
	skeleton              int = -1
	inverse_bind_matrices []Mat4
}
```

GltfPrimitive is one drawable primitive: a PBR mesh and its material index, or -1 when the
primitive has no material. targets holds morph targets, and joints/skin_weights hold JOINTS_0
and WEIGHTS_0 when the primitive is skinned.

```v
pub struct GltfPrimitive {
pub mut:
	material     int = -1
	mesh         PbrMesh
	targets      []GltfMorphTarget
	joints       [][4]u16
	skin_weights [][4]f32
}
```

GltfMesh is a named glTF mesh with one or more primitives and optional default morph weights.

```v
pub struct GltfMesh {
pub:
	name       string
	weights    []f32
	primitives []GltfPrimitive
}
```

GltfNode is one node in the scene hierarchy: an optional mesh index, optional skin index, child
node indices, a parent index, a local transform matrix and a world transform matrix. weights
overrides the mesh's default morph weights when non-empty.

```v
pub struct GltfNode {
pub:
	name      string
	mesh      int = -1
	skin      int = -1
	weights   []f32
	children  []int
	parent    int = -1
	local     Mat4
	transform Mat4
}
```

One animated target: `node` indexes GltfModel.nodes, `path` is the glTF
target string (translation/rotation/scale), and `times`/`values` are the
sampler's decoded keyframes. `interpolation` is kept verbatim so a caller can
tell LINEAR from STEP, and a CUBICSPLINE sampler stores three value rows per
key (in tangent, value, out tangent).

```v
pub struct GltfAnimationChannel {
pub:
	node          int
	path          string
	times         []f32
	values        [][]f32
	interpolation string
}
```

GltfAnimation is a named glTF animation clip with its duration and channels. to_clip converts it
to an AnimClip for playback.

```v
pub struct GltfAnimation {
pub:
	name     string
	duration f32
	channels []GltfAnimationChannel
}
```

Converts a glTF animation to the renderer's playback format. STEP channels
hold their previous key, CUBICSPLINE keys carry their Hermite tangents, and
everything else interpolates linearly (rotation is shortest-path slerp in
AnimClip.sample). A CUBICSPLINE sampler stores three output rows per key:
in tangent, value, out tangent. Morph weight channels map to AnimPath.weights and
keep every component in AnimKey.weights for AnimClip.sample_weights.

```v
pub fn (a &GltfAnimation) to_clip() AnimClip
```

GltfModel is the parsed contents of a glTF or GLB file: meshes, materials, images, textures,
samplers, nodes, scene roots and animations. buffers and primitives hold parsed counts.

```v
pub struct GltfModel {
pub:
	meshes     []GltfMesh
	materials  []GltfMaterial
	images     []GltfImage
	textures   []GltfTexture
	samplers   []GltfSampler
	skins      []GltfSkin
	nodes      []GltfNode
	roots      []int
	animations []GltfAnimation
	generator  string
	buffers    int
	primitives int
}
```

Loads a .gltf or .glb file. External buffers and images are resolved relative to the asset.

```v
pub fn load_gltf(path string) !GltfModel
```

Parses glTF or GLB bytes already in memory. base_dir resolves external buffers and images;
use an empty base_dir for a self-contained GLB or data-URI glTF. It does not touch the renderer.
The public entry point keeps one owned copy of GLB bytes so embedded image slices stay valid
after the caller reuses or drops the input. load_gltf passes its file buffer directly.

```v
pub fn parse_gltf_memory(bytes []u8, base_dir string) !GltfModel
```

Parses .gltf JSON with a caller-provided base directory for external buffers and images.

```v
pub fn parse_gltf(text string, base_dir string) !GltfModel
```

Parses a binary glTF container. Embedded GLB chunks are supported; external buffers are rejected
because there is no asset directory to resolve them from.

```v
pub fn parse_glb(bytes []u8) !GltfModel
```

Returns one world-space skinning matrix per joint (joint world transform * inverse bind
matrix). Joint matrices are ready for GltfPrimitive.skinned_mesh.

```v
pub fn (skin &GltfSkin) joint_matrices(world []Mat4) ![]Mat4
```

Applies this primitive's morph targets with the given target weights. Without targets it returns
a copy of the base mesh; an empty weights list means all target weights are zero.

```v
pub fn (primitive &GltfPrimitive) evaluated_mesh(weights []f32) !PbrMesh
```

Applies morph targets and then linear blend skinning with joint_matrices (as returned by
GltfSkin.joint_matrices). The result is in the space of those joint matrices: world space for
world matrices. Vertices without joints pass through unchanged.

```v
pub fn (primitive &GltfPrimitive) skinned_mesh(weights []f32, joint_matrices []Mat4) !PbrMesh
```

Deforms a copy of base with dense morph targets and target weights. Position and normal deltas
are summed, then normals are normalized when non-zero. Tangents are derived in the shader.

```v
pub fn morph_pbr_mesh(base PbrMesh, targets []GltfMorphTarget, weights []f32) !PbrMesh
```

### meshopt.v

Decodes one EXT_meshopt_compression buffer view. mode is ATTRIBUTES, TRIANGLES or INDICES;
filter is NONE or one of the four meshoptimizer attribute filters.

```v
pub fn meshopt_decode_buffer(mode string, filter string, count int, byte_stride int, source []u8) ![]u8
```

### sprite.v

One sprite: a pixel-space model matrix, a tint and a UV rectangle (u0, v0, u1, v1).

```v
pub struct SpriteInstance {
pub mut:
	transform Mat4
	tint      [4]f32
	uv        [4]f32
}
```

A fragment-only shader for sprite draws. The built-in sprite vertex shader supplies v_color
(vertex colour times the instance tint), v_uv and the pixel-space transform. The fragment must
sample set 0 binding 0, write location 0, and follow the sprite blend contract: multiply and screen
expect premultiplied colour. A shader that declares a push block with the projection first can read
the material params at offset 64 (threshold, edge width, two reserved values). Pipelines are built
for each target on first use, so one material works in the overlay and in the HDR scene.

```v
pub struct SpriteMaterial {
}
```

SpriteMaterialParams is the small per-material push block. threshold and edge_width are free for
effects such as a dissolve; the remaining two floats are reserved. edge_width defaults to 0.05.
The values are sent at push offset 64, after the projection matrix.

```v
pub struct SpriteMaterialParams {
pub mut:
	threshold  f32
	edge_width f32 = 0.05
}
```

Draws a cached quad once per sprite in one instanced call. The quad is expected in a unit square
around the origin with UV 0..1; each instance's transform maps it into pixels.
Sprites drawn with this land in the LDR overlay, after the resolve: HUD,
reticles, text decoration. They are recorded in the same pass as the 2D batch.

```v
pub fn (mut r Renderer) draw_sprites(texture &Texture, quad &MeshHandle, instances []SpriteInstance) !
```

draw_sprites with an explicit blend mode. Use .additive for sparks and light, .multiply for soft
shadows and decals, and .screen for soft light. One call is one instanced draw; consecutive calls
with the same blend share a pipeline bind.

```v
pub fn (mut r Renderer) draw_sprites_blend(texture &Texture, quad &MeshHandle, instances []SpriteInstance, blend BlendMode) !
```

Sprites drawn with this are recorded in the HDR scene pass, before the
resolve, so post processing (bloom, radial smear, shockwave) sees them. Use it
for anything meant to be light: fireballs, sparks, engine glow, tracers.

The sprite ortho matrix maps pixel coordinates to clip space, which does not
depend on the pass, so these land on exactly the same pixels as overlay
sprites would. The difference is that the resolve applies exposure and the
ACES curve to them, like every other lit thing in the frame.

```v
pub fn (mut r Renderer) draw_sprites_scene(texture &Texture, quad &MeshHandle, instances []SpriteInstance) !
```

draw_sprites_scene with an explicit blend mode. The sprites land in the HDR scene pass, so post
processing sees them; the blend mode works the same as in the overlay.

```v
pub fn (mut r Renderer) draw_sprites_scene_blend(texture &Texture, quad &MeshHandle, instances []SpriteInstance, blend BlendMode) !
```

Draws sprites with a custom fragment shader. The shader gets the same tint, UV and texture as the
built-in sprite material, so it can add effects such as a dissolve or outline. Use .alpha for
straight output; .multiply and .screen require premultiplied output from the custom shader.

```v
pub fn (mut r Renderer) draw_sprites_material(texture &Texture, quad &MeshHandle, instances []SpriteInstance, material &SpriteMaterial, blend BlendMode) !
```

draw_sprites_material in the HDR scene pass, so post processing sees the material sprites.

```v
pub fn (mut r Renderer) draw_sprites_scene_material(texture &Texture, quad &MeshHandle, instances []SpriteInstance, material &SpriteMaterial, blend BlendMode) !
```

Creates a sprite material from a fragment shader. The shader is plain SPIR-V words and is compiled
for a target the first time it is drawn there. Destroy the material outside a frame and after its
last recorded draw. Pipelines stay cached with their target, so destroying the material does not
wait for the GPU.

```v
pub fn (mut r Renderer) create_sprite_material(fragment_words []u32) !SpriteMaterial
```

create_sprite_material_with_params is create_sprite_material with initial push params. The default
create call uses the SpriteMaterialParams defaults, so existing shaders and calls do not change.

```v
pub fn (mut r Renderer) create_sprite_material_with_params(fragment_words []u32, params SpriteMaterialParams) !SpriteMaterial
```

set_sprite_material_params updates the push params of an existing material. Call it outside a frame;
the next draw uses the new values and no pipeline is rebuilt.

```v
pub fn (mut r Renderer) set_sprite_material_params(material &SpriteMaterial, params SpriteMaterialParams) !
```

Frees a sprite material. Draws already recorded in an open frame are not changed; the pipelines
remain cached by their targets until those targets are destroyed.

```v
pub fn (mut r Renderer) destroy_sprite_material(mut material SpriteMaterial) !
```

### fracture.v

Half-space used for a cut: the "front" side satisfies
dot(normal, point) >= offset.

```v
pub struct FracturePlane {
pub:
	normal [3]f32
	offset f32
}
```

SliceResult holds both halves of a sliced PBR mesh. The shell meshes use the source material and
the cap meshes close the interior with the interior material; each half also reports its volume.

```v
pub struct SliceResult {
pub:
	// Shell triangles only, ready to draw with the source material.
	front PbrMesh
	back  PbrMesh
	// Interior caps only, ready to draw with the interior material.
	front_cap PbrMesh
	back_cap  PbrMesh
	// Signed-closed volumes of each half (caps included), in mesh units cubed.
	front_volume f32
	back_volume  f32
}
```

FracturePiece is one shard from fracture_mesh: shell body, interior cap, volume centroid pivot,
bounding radius, volume and share of the source volume.

```v
pub struct FracturePiece {
pub:
	body        PbrMesh
	cap         PbrMesh
	pivot       [3]f32
	radius      f32
	volume      f32
	volume_frac f32
}
```

A plane through `point`. The normal is normalised; a zero normal is rejected
by slice_mesh. Keeping the normal unit means `offset` is a distance, not a
scale-dependent value.

```v
pub fn fracture_plane(normal [3]f32, point [3]f32) FracturePlane
```

Closed volume of a mesh, from the divergence theorem. Useful for tests and
for checking that caps actually close a piece.

```v
pub fn mesh_volume(mesh PbrMesh) f32
```

Returns the number of triangles in a PBR mesh. Useful for budgeting fracture work and for tests
that need to compare mesh complexity without walking the index buffer.

```v
pub fn mesh_triangle_count(mesh PbrMesh) int
```

Cuts `mesh` with `plane` and returns both halves with their caps. Fails when
the plane does not cross the mesh, which lets recursive callers retry with a
different plane instead of silently producing an empty piece.

```v
pub fn slice_mesh(mesh PbrMesh, plane FracturePlane) !SliceResult
```

Cuts an already-fractured piece with another plane. Unlike slice_mesh, this
keeps the piece's existing cut faces tagged as interior, so re-cutting a
fragment can never relabel an earlier cap as hull plating.

```v
pub fn slice_piece(piece FracturePiece, plane FracturePlane) !SliceResult
```

Splits a mesh into `cells` irregular pieces. Each piece carries its shell,
its interior cap, a volume centroid to tumble around, a bounding radius and
its share of the source volume. Convex input yields exactly `cells` pieces;
a plane that misses (possible on deeply concave input) is retried up to 16
times before the split is abandoned, so this never loops forever.

```v
pub fn fracture_mesh(mesh PbrMesh, cells int, seed u32) []FracturePiece
```

### clip.v

AnimPath selects which node value an animation channel drives: translation or scale in xyz,
rotation as an xyzw quaternion, a scalar hinge value in v[0], or a morph weight list.

```v
pub enum AnimPath {
	translation
	rotation
	scale
	scalar
	weights
}
```

AnimKey is one keyframe: time t, xyzw value v, and optional Hermite tangents for CUBICSPLINE
channels.

```v
pub struct AnimKey {
pub:
	t f32
	v [4]f32
	// Hermite tangents leaving and arriving at this key, in value units per second (the units glTF
	// CUBICSPLINE stores them in). LINEAR and STEP channels leave them zero.
	tangent_in  [4]f32
	tangent_out [4]f32
	// Morph weight values and tangents for AnimPath.weights channels.
	weights             []f32
	weights_tangent_in  []f32
	weights_tangent_out []f32
}
```

AnimChannel drives one node property with its keys and interpolation mode. Linear interpolation
is the default; cubic selects Hermite tangents and wins over linear.

```v
pub struct AnimChannel {
pub:
	node int
	path AnimPath
	keys []AnimKey
	// LINEAR interpolates; STEP holds the previous key until the next one. A
	// glTF sampler maps its `interpolation` string onto this flag.
	linear bool = true
	// cubic selects Hermite interpolation from each key's tangents (glTF CUBICSPLINE). It wins over
	// `linear` when both are set; a zero tangent degrades to the LINEAR span.
	cubic bool
}
```

AnimClip is a named animation clip: a duration in seconds and a list of channels. Use sample or a
AnimPlayer to evaluate it.

```v
pub struct AnimClip {
pub:
	name     string
	duration f32
	channels []AnimChannel
}
```

Samples one channel at an absolute clip time. Times outside the key range
clamp to the first/last key, so a caller can play a clip backwards without a
separate reverse path. An out-of-range channel is neutral rather than a
panic: scene code is allowed to probe a clip it did not build.

```v
pub fn (c &AnimClip) sample(channel int, time f32) [4]f32
```

The first scalar channel for `node`, or 0 when the clip has none. A node
with more than one scalar channel is ambiguous; the first one wins.

```v
pub fn (c &AnimClip) sample_scalar(node int, time f32) f32
```

Samples one morph weight channel at an absolute clip time and returns every target weight.
Times clamp outside the key range like sample; STEP, LINEAR and CUBICSPLINE all work per target.

```v
pub fn (c &AnimClip) sample_weights(channel int, time f32) []f32
```

AnimPlayer holds playback state for a borrowed AnimClip: current time, speed, looping and playing
flags. The caller must keep the clip alive for the player's lifetime.

```v
pub struct AnimPlayer {
pub mut:
	clip    &AnimClip
	time    f32
	speed   f32 = 1.0
	loop    bool
	playing bool = true
}
```

Creates a player for a clip. The player starts at time zero with normal speed, no looping and
playback enabled; the caller keeps the clip alive for the player's lifetime.

```v
pub fn new_anim_player(clip &AnimClip) AnimPlayer
```

Rebinds a player to another clip. The assignment needs the same unsafe block
as the constructor because V cannot prove the clip outlives the player; the
caller owns that lifetime.

```v
pub fn (mut p AnimPlayer) set_clip(clip &AnimClip)
```

Advances the clock and returns normalized progress. A looping clip wraps;
a one-shot clip clamps at its duration and stops, so `advance` cannot push a
finished animation past its last key. Negative speed is supported for
retraction; a looping clip wraps backwards too.

```v
pub fn (mut p AnimPlayer) advance(dt f32) f32
```

Returns normalized progress through the clip in 0..1. A zero-duration clip reports 0, which keeps
HUD and state code free of division-by-zero checks.

```v
pub fn (p &AnimPlayer) progress() f32
```

## 2D blending

### blend.v

BlendMode selects how a draw mixes with the pixels already in the frame. Every mode is a
fixed-function state on its own pipeline, so a batch can switch modes between draw runs without a
shader build. Multiply and screen also use a premultiplied fragment variant, because a transparent
texel must contribute no colour.

- alpha: normal translucency. A texel with alpha 0 leaves the frame untouched.
- additive: adds light. Overlapping particles accumulate and nothing behind them is replaced.
- multiply: darkens the frame like a soft shadow or a decal. A transparent texel changes nothing.
- screen: lightens the frame like projected light. It reaches white only where both the source and
  the frame are bright, so a soft mask keeps its shape instead of clipping.

```v
pub enum BlendMode {
	alpha
	additive
	multiply
	screen
}
```

## Textures, images and targets

### texture.v

TextureFilter selects nearest or linear sampling for a texture.

```v
pub enum TextureFilter {
	nearest
	linear
}
```

TextureWrap selects clamp, repeat or mirrored addressing for texture coordinates outside 0..1.

```v
pub enum TextureWrap {
	clamp
	repeat
	mirror
}
```

TextureFormat lists the renderer's colour and compressed texture formats. Formats with an srgb
suffix hold sRGB colour, and rgba16_sfloat is linear HDR; BC formats need caps.texture_compression_bc.

```v
pub enum TextureFormat {
	rgba8_unorm
	rgba8_srgb
	r8_unorm
	bc1_rgb_unorm
	bc1_rgb_srgb
	bc1_rgba_unorm
	bc1_rgba_srgb
	bc5_unorm
	bc7_rgba_unorm
	bc7_rgba_srgb
	rgba16_sfloat
}
```

TextureOptions controls sampling and storage. The defaults preserve the historical linear,
clamp-to-edge, single-level texture. Pixel-art callers should request nearest filtering.

```v
pub struct TextureOptions {
pub mut:
	filter  TextureFilter = .linear
	wrap    TextureWrap   = .clamp
	mipmaps bool
	srgb    bool
	format  TextureFormat = .rgba8_unorm
}
```

An RGBA8 texture: image, memory, view, sampler and the descriptor set the batch binds. Pixels arrive
top row first. Textures live until Renderer.destroy_texture, which waits for the GPU first; do not
copy a Texture value, and never destroy one while a frame is open (its descriptor is already bound).

A Texture created by a RenderTarget (`owned == false`) borrows that target's image and view: it owns
only its sampler and descriptor set, so sampling a target does not duplicate its pixels.

```v
pub struct Texture {
pub mut:
	width      u32
	height     u32
	mip_levels u32
	options    TextureOptions
}
```

A non-owning lease on a live Texture. Materials store handles instead of Texture values so they
never free the image, view or sampler they sample. Renderer-side use counts reject destroying a
texture while a material references it; copies of a handle do not keep the texture alive and become
stale as soon as it is destroyed.

```v
pub struct TextureHandle {
}
```

handle returns a lease on this texture, or none once it has been destroyed. The texture remains the
owner; the handle must not outlive it.

```v
pub fn (t &Texture) handle() ?TextureHandle
```

### image.v

Loads an image file (PNG, JPEG, TGA or BMP through stb_image) and uploads it as a texture. Pixels
arrive top row first, matching create_texture_with_options; OBJ loaders that use bottom-left UVs
must flip v, as load_obj_model does. Decoding is blocking: call it during setup, not per frame.

```v
pub fn (mut r Renderer) load_texture_file(path string, options TextureOptions) !Texture
```

Decodes an in-memory image and uploads it as a texture. Used for glTF images embedded in GLB
bufferViews or data URIs, where there is no file path to hand to load_texture_file.

```v
pub fn (mut r Renderer) load_texture_memory(data []u8, label string, options TextureOptions) !Texture
```

Decodes image bytes to tightly packed RGBA without touching the renderer. A loading worker can
call this off the main thread, then hand the pixels to stream_texture_options so the upload is
budgeted across frames instead of blocking one frame on decode, staging and a queue idle wait.

```v
pub struct DecodedImage {
pub:
	width  int
	height int
	rgba   []u8
}
```

Decodes image bytes to tightly packed RGBA without using the renderer. A worker thread can decode
off the main thread before a budgeted upload.

```v
pub fn decode_image_rgba(data []u8) !DecodedImage
```

### target.v

RenderTargetOptions configures an offscreen target: colour format, sample count, depth allocation
and preallocated CPU readback.

```v
pub struct RenderTargetOptions {
pub mut:
	color_format TextureFormat = .rgba8_unorm
	samples      u32           = 1
	// depth allocates the depth image and depth_texture. False skips both; 3D draws then run without
	// depth testing, and SSAO rejects the target.
	depth bool = true
	// readback preallocates the CPU readback buffer. False allocates it on the first readback, so a
	// target that is only sampled never pays for the buffer.
	readback bool = true
}
```

An offscreen colour + depth target. Rendering into one never acquires or presents a swapchain
image: a target view's end_view submits the frame, waits for it and stores its pixels. `texture`
exposes the resolved colour image as a regular sampler, so a target can be drawn into one pass and
sampled in a later one. `depth_texture` exposes the single-sample depth for post effects; a post
view (create_target_post_view) starts a colour-loading post pass that can sample it.

Creation clears the colour and depth images once and leaves them in their sampleable layouts, so a
target used only as a post destination is valid without an empty scene view first. The colour clear
is transparent black and depth clears to 1.0. With samples > 1, the target adds multisampled
colour and depth attachments and resolves into the sampled colour image.

```v
pub struct RenderTarget {
pub:
	width        u32
	height       u32
	samples      u32
	color_format TextureFormat
pub mut:
	// The resolved colour image as a sampler; use it with set_texture/draw_mesh_textured.
	texture Texture
	// Camera depth as a sampler for post effects. Owns only its sampler and descriptor; the image
	// belongs to this target and is valid until destroy_render_target.
	depth_texture Texture
}
```

EV100 exposure factor shared by readback and documentation. The GPU tonemap shader applies the
same formula: exposure = 1 / (1.2 * 2^EV100), where 1.2 is the middle-grey calibration constant.

```v
pub fn exposure_scale(ev100 f32) f32
```

### ktx2.v

Ktx2Level is one mip level of a KTX2 image: its dimensions and compressed byte slice.

```v
pub struct Ktx2Level {
pub:
	width  u32
	height u32
	data   []u8
}
```

Ktx2Image is a parsed KTX2 container: its dimensions, texture format and mip levels. The level
slices borrow the caller's bytes passed to parse_ktx2; keep that buffer alive and unchanged
until load_texture_ktx2 has uploaded it.

```v
pub struct Ktx2Image {
pub:
	width  u32
	height u32
	format TextureFormat
	levels []Ktx2Level
}
```

Parses a KTX2 container without uploading it. 2D, single-layer, single-face BC1/BC5/BC7 images
and Basis Universal files (transcoded to BC7) are accepted; every level must match its block
count. Zstd/zlib supercompression is rejected with an explicit error.

```v
pub fn parse_ktx2(data []u8) !Ktx2Image
```

Uploads a pre-compressed KTX2 texture and its full mip chain. `options` controls filtering and
wrapping; the storage format comes from the KTX2 header because it must match the encoded blocks.

```v
pub fn (mut r Renderer) load_texture_ktx2(data []u8, label string, options TextureOptions) !Texture
```

## Fonts

### font/font.v

FontMode selects how glyphs are stored and sampled. bitmap bakes coverage into an RGBA atlas at
face.pixel_size and scales the bitmap at draw time. dynamic builds a signed-distance field atlas
once from a larger source size and antialiases every glyph in the shader, so runtime scale
changes stay sharp without rebaking. BitmapFont and the BMFont atlas remain separate systems.

```v
pub enum FontMode {
	bitmap
	dynamic
}
```

Settings controls one loaded face and its atlas. face holds the TrueType settings; the remaining
fields belong to this renderer. supersample bakes glyphs at a larger size and scales them back,
so text keeps its design-space size and stays crisp when scaled up. mode selects the bitmap or
signed-distance dynamic path; dynamic ignores supersample and uses sdf_source_pixel_size.

```v
pub struct Settings {
pub mut:
	face          core.Settings
	atlas_size    int      = 1024
	atlas_padding int      = 2
	supersample   f32      = 1.0
	mode          FontMode = .bitmap
}
```

Font is a loaded TrueType face and its cached glyph atlas texture. Draw text through its methods
and release the atlas with Font.destroy before destroying the renderer.

```v
pub struct Font {
pub mut:
	texture neomys.Texture
}
```

load bakes a face and packs its glyphs into one padded atlas. Bitmap mode uploads RGBA coverage;
dynamic mode uploads a single-channel signed-distance field. Loading is blocking and meant for
setup.

```v
pub fn load(mut renderer neomys.Renderer, settings Settings) !Font
```

metrics returns the design-space size, line box and cap measurements.

```v
pub fn (f &Font) metrics() core.Metrics
```

line_height returns the scaled line advance.

```v
pub fn (f &Font) line_height(scale f32) f32
```

text_width returns the widest line at a scale.

```v
pub fn (f &Font) text_width(text string, scale f32) f32
```

text_ink_bounds returns the visible ink edges of the first line at a scale, relative to the
pen start. Use it to center display type by its ink instead of its advance width.

```v
pub fn (f &Font) text_ink_bounds(text string, scale f32) (f32, f32)
```

text_ink_vertical_bounds returns the visible ink top and bottom of the first line at a scale,
relative to the cap-top y used by text_scaled.

```v
pub fn (f &Font) text_ink_vertical_bounds(text string, scale f32) (f32, f32)
```

text_height returns the explicit-line block height.

```v
pub fn (f &Font) text_height(text string, scale f32) f32
```

wrapped_text_height returns the wrapped block height in a column.

```v
pub fn (f &Font) wrapped_text_height(text string, max_width f32, scale f32) f32
```

wrap_text breaks text to a column width.

```v
pub fn (f &Font) wrap_text(text string, max_width f32, scale f32) []string
```

draw_text places the top-left of the first line box at (x, y). Newlines advance by the scaled
line height; tabs use the face tab width.

```v
pub fn (f &Font) draw_text(mut r neomys.Renderer, x f32, y f32, scale f32, text string, color [4]f32) !
```

draw_text_tracking draws with an explicit letter spacing in design pixels.

```v
pub fn (f &Font) draw_text_tracking(mut r neomys.Renderer, x f32, y f32, scale f32, text string, color [4]f32, spacing f32) !
```

draw_text_aligned draws explicit lines inside a box.

```v
pub fn (f &Font) draw_text_aligned(mut r neomys.Renderer, x f32, y f32, width f32, height f32, scale f32, text string, color [4]f32, h_align core.HAlign, v_align core.VAlign) !
```

draw_text_wrapped wraps to max_width and draws from the top-left of the block.

```v
pub fn (f &Font) draw_text_wrapped(mut r neomys.Renderer, x f32, y f32, max_width f32, scale f32, text string, color [4]f32) !
```

draw_text_wrapped_aligned wraps to a box, aligns each line, and aligns the line block.

```v
pub fn (f &Font) draw_text_wrapped_aligned(mut r neomys.Renderer, x f32, y f32, width f32, height f32, scale f32, text string, color [4]f32, h_align core.HAlign, v_align core.VAlign) !
```

destroy releases the atlas and the TrueType face. Call it before renderer.destroy.

```v
pub fn (mut f Font) destroy(mut r neomys.Renderer) !
```

### font/bitmap.v

BitmapFont is the built-in 3x5 uppercase font: its atlas texture and the draw helpers for it.

```v
pub struct BitmapFont {
pub mut:
	texture neomys.Texture
}
```

Builds the built-in 3x5 font atlas and uploads it as a nearest-filtered texture. The returned font
draws uppercase text through the 2D batch.

```v
pub fn create_bitmap_font(mut renderer neomys.Renderer) !BitmapFont
```

Width of a string in pixels at the given scale; every glyph advances one 4-pixel cell.

```v
pub fn (f &BitmapFont) text_width(text string, scale f32) f32
```

Draws text with the top-left corner at (x, y). The font binds its own atlas as the 2D texture, so a
later rect needs set_texture again: bind a texture to sample it, or a white texture for a solid
rect/draw_rect.

```v
pub fn (f &BitmapFont) draw_text(mut r neomys.Renderer, x f32, y f32, scale f32, text string, color [4]f32) !
```

### font/font_atlas.v

FontChannel names the RGBA channel that holds a glyph's coverage in its page image.

```v
pub enum FontChannel {
	red
	green
	blue
	alpha
}
```

One glyph rectangle in the atlas page. Offsets are from the pen position (xoffset) and from
the top of the line (yoffset) in unscaled atlas pixels. Zero-size glyphs (space) carry only an
advance. channel is the resolved page channel that holds the glyph coverage.

```v
pub struct FontGlyph {
pub:
	id       int
	x        int
	y        int
	width    int
	height   int
	xoffset  int
	yoffset  int
	xadvance int
	page     int
	channel  FontChannel
}
```

Parsed `.fnt` contents. Kept separate from the textures so the atlas can be parsed and measured
without a neomys.Renderer (tests, tooling, pre-asset layout). page_files is indexed by page id.

```v
pub struct FontAtlasData {
pub mut:
	face        string
	size        f32
	line_height f32
	base        f32
	scale_w     int
	scale_h     int
	page_files  []string
	glyphs      map[int]FontGlyph
	kernings    map[u64]int
}
```

The vertical metrics a UI needs to align a line box and a capital letter. All values are in
unscaled atlas pixels: multiply by the draw scale.

```v
pub struct FontMetrics {
pub:
	line_height f32
	base        f32
	// Top of a capital letter, measured from the top of the line.
	cap_top f32
	// Height of a capital letter (the ink, not the line box).
	cap_height f32
}
```

FontAtlasTexture pairs one BMFont page and coverage channel with its uploaded texture. The
texture has white RGB and coverage in alpha so draw_text can tint glyphs. An atlas has one entry
per page/channel pair its glyphs use.

```v
pub struct FontAtlasTexture {
pub mut:
	page    int
	channel FontChannel
	texture neomys.Texture
}
```

FontAtlas pairs parsed BMFont data with its uploaded page textures. Draw text with draw_text and
release it with FontAtlas.destroy.

```v
pub struct FontAtlas {
pub mut:
	textures []FontAtlasTexture
	data     FontAtlasData
}
```

Parses a BMFont text file. The page image is not touched; see load_font_atlas for that.

```v
pub fn parse_font_atlas(text string) !FontAtlasData
```

Measures the widest line at the given scale, including kerning. Newlines split lines; control
characters are ignored. A missing glyph falls back to '?' so authored text never collapses.

```v
pub fn (d &FontAtlasData) text_width(text string, scale f32) f32
```

Line advance at the given scale.

```v
pub fn (d &FontAtlasData) line_advance(scale f32) f32
```

Returns the atlas cap height, cap top, base and line height, all in unscaled atlas pixels.

```v
pub fn (d &FontAtlasData) metrics() FontMetrics
```

Returns the glyph for a codepoint, falling back to the question mark.
Text drawing uses the fallback so unsupported characters still produce a visible mark.

```v
pub fn (d &FontAtlasData) glyph_for(codepoint int) ?FontGlyph
```

Measures the width of a string at a scale, including kerning and line breaks.
Use it to centre or wrap text before drawing.

```v
pub fn (f &FontAtlas) text_width(text string, scale f32) f32
```

Returns the scaled line advance of the atlas.
Multi-line layouts use it to move the pen between rows.

```v
pub fn (f &FontAtlas) line_height(scale f32) f32
```

Returns the atlas cap height, cap top, base and line height.
These values align bitmap text with the built-in 3x5 font and other UI rows.

```v
pub fn (f &FontAtlas) metrics() FontMetrics
```

Draws text with (x, y) at the top-left of the first line box. Each line advances by
`line_height * scale`; glyphs are placed by their baked offsets. The glyph's page texture is
bound as the active 2D texture, so re-bind your own texture after drawing.

```v
pub fn (f &FontAtlas) draw_text(mut r neomys.Renderer, x f32, y f32, scale f32, text string, color [4]f32) !
```

Loads a `.fnt` and the page PNGs beside it. Each page texture is linear-filtered with mipmaps
so the HUD can draw the same face at small and large scales; the bake tool pads cells to keep
mips from bleeding between glyphs.

```v
pub fn load_font_atlas(mut r neomys.Renderer, path string) !FontAtlas
```

In-memory variant for embedded single-page atlases and tests. The image bytes are decoded
through the same stb_image path as load_texture_memory.

```v
pub fn load_font_atlas_memory(mut r neomys.Renderer, fnt_text string, page []u8, label string) !FontAtlas
```

In-memory variant for embedded multi-page atlases. page_images is ordered by page id: index 0
holds page 0. The image bytes are decoded through the same stb_image path as
load_texture_memory.

```v
pub fn load_font_atlas_memory_pages(mut r neomys.Renderer, fnt_text string, page_images [][]u8, label string) !FontAtlas
```

Destroys all page textures through their renderer.
Call it during asset cleanup; the text data itself needs no GPU release.

```v
pub fn (mut f FontAtlas) destroy(mut r neomys.Renderer) !
```

### font/text_font.v

TextFont is the small HUD wrapper around a TrueType face. It keeps cap tops on the requested y
and a six design-pixel line step at scale 1, so the low-level renderer examples keep their
fixed panel layouts.

```v
pub struct TextFont {
}
```

load_text_font loads a face with the HUD metrics. Use it when a caller wants its own file.

```v
pub fn load_text_font(mut renderer neomys.Renderer, settings Settings) !TextFont
```

default_settings returns the bundled HUD face settings. It is DejaVu Sans at 7 px, with a
5 px cap and a 6 px line step.

```v
pub fn default_settings() Settings
```

default_dynamic_settings returns the bundled HUD face settings with dynamic signed-distance
scaling selected. It keeps the same 7 px design size and 6 px line step as default_settings;
the 64 px source bake measures a cap close to 5 px.

```v
pub fn default_dynamic_settings() Settings
```

load_default loads the bundled HUD face.

```v
pub fn load_default(mut renderer neomys.Renderer) !Font
```

load_default_dynamic loads the bundled HUD face with dynamic signed-distance scaling. The atlas
is built once and stays sharp at any runtime draw scale.

```v
pub fn load_default_dynamic(mut renderer neomys.Renderer) !Font
```

load_default_text_font loads the bundled sans face with the HUD wrapper.

```v
pub fn load_default_text_font(mut renderer neomys.Renderer) !TextFont
```

load_default_text_font_dynamic loads the bundled sans face with the HUD wrapper and dynamic
signed-distance scaling. Use this instead of load_default_text_font when text is drawn above
its design size and must stay sharp.

```v
pub fn load_default_text_font_dynamic(mut renderer neomys.Renderer) !TextFont
```

draw_text draws at the old bitmap font's top edge. Scale 1 has about a 5 px cap and a 6 px line
step.

```v
pub fn (f &TextFont) draw_text(mut renderer neomys.Renderer, x f32, y f32, scale f32, text string, color [4]f32) !
```

metrics returns the face measurements.

```v
pub fn (f &TextFont) metrics() core.Metrics
```

line_height returns the scaled line advance.

```v
pub fn (f &TextFont) line_height(scale f32) f32
```

text_width returns the design-unit width at a scale.

```v
pub fn (f &TextFont) text_width(text string, scale f32) f32
```

destroy releases the face and its atlas. Call it before renderer.destroy.

```v
pub fn (mut f TextFont) destroy(mut renderer neomys.Renderer) !
```

### font/core/font.v

The default charset covers printable ASCII plus common Latin and typographic characters.

```v
pub const default_charset = ' !"#$%&\'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~·…—°×ÀÉÎÕÜàéîõüçñß€•→★'
```

Hinting maps to FreeType load targets. none keeps the outline unhinted; light snaps only
vertically; normal uses the font's native hinter; mono uses one-bit coverage.

```v
pub enum Hinting {
	none
	light
	normal
	mono
}
```

HAlign places each line inside a box. VAlign places the whole line block inside a box.

```v
pub enum HAlign {
	left
	center
	right
}
```

```v
pub enum VAlign {
	top
	middle
	bottom
}
```

Settings controls one baked face. pixel_size is the rasterization size in pixels. charset is
baked at load. letter_spacing adds pixels after every glyph, line_spacing scales the face line
height, and line_height overrides the face line height in pixels. tab_width is in spaces.

```v
pub struct Settings {
pub mut:
	path           string
	pixel_size     f32     = 18.0
	hinting        Hinting = .normal
	charset        string  = default_charset
	letter_spacing f32
	line_spacing   f32 = 1.0
	line_height    f32
	tab_width      f32 = 4.0
}
```

Metrics are in pixels at the baked pixel size. cap_top is measured from the top of the line box.

```v
pub struct Metrics {
pub:
	pixel_size  f32
	line_height f32
	ascender    f32
	descender   f32
	cap_height  f32
	cap_top     f32
}
```

Glyph is one baked character. pixels holds width * height 8-bit coverage values, row by row.
left and top place the bitmap from the pen position and the ascender.

```v
pub struct Glyph {
pub:
	codepoint int
	width     int
	height    int
	left      int
	top       int
	advance   f32
	index     u32
	pixels    []u8
}
```

```v
pub struct Font {
pub:
	path string
}
```

measure returns size metrics without baking glyphs or creating a texture.

```v
pub fn measure(settings Settings) !Metrics
```

load opens a face and bakes the charset into coverage bitmaps. It does not touch the GPU.

```v
pub fn load(settings Settings) !Font
```

load_memory opens a face from a font file already in memory and bakes its charset. It does not
touch the GPU or the filesystem, so a worker thread or a pack-file loader can use it.

```v
pub fn load_memory(settings Settings, data []u8) !Font
```

byte_size estimates the source memory, baked glyphs and kerning storage the font holds. The
atlas manager and asset pipeline use it for memory budgets.

```v
pub fn (f &Font) byte_size() u64
```

metrics returns the baked size, line box and cap measurements.

```v
pub fn (f &Font) metrics() Metrics
```

line_height returns the scaled line advance. A positive line_height setting overrides the
face's line height; line_spacing then multiplies that value.

```v
pub fn (f &Font) line_height(scale f32) f32
```

glyph returns the baked glyph for a codepoint. Missing codepoints fall back to '?'.

```v
pub fn (f &Font) glyph(cp int) ?Glyph
```

glyphs_in_order returns every baked glyph in charset order. The atlas uses this order so a
packed texture is stable between loads.

```v
pub fn (f &Font) glyphs_in_order() []Glyph
```

kerning returns the cached advance adjustment for two glyph indices.

```v
pub fn (f &Font) kerning(first u32, second u32) f32
```

tab_advance returns the advance of one tab in unscaled pixels.

```v
pub fn (f &Font) tab_advance() f32
```

default_letter_spacing returns the face letter spacing in unscaled pixels.

```v
pub fn (f &Font) default_letter_spacing() f32
```

text_width returns the widest line at a scale, using advances, kerning and the tab setting.

```v
pub fn (f &Font) text_width(text string, scale f32) f32
```

text_width_tracking is text_width with an explicit letter spacing in pixels.

```v
pub fn (f &Font) text_width_tracking(text string, scale f32, spacing f32) f32
```

text_ink_bounds returns the left and right edges of the visible ink on the first line at a
scale, relative to the pen start. Side bearings and trailing letter spacing are excluded, so
display type can be centered by its ink instead of its advance width.

```v
pub fn (f &Font) text_ink_bounds(text string, scale f32) (f32, f32)
```

text_ink_vertical_bounds returns the visible ink top and bottom of the first line at a scale,
relative to the cap-top y used by text_scaled. It centers display type by its ink, not by the
font's full cap box.

```v
pub fn (f &Font) text_ink_vertical_bounds(text string, scale f32) (f32, f32)
```

text_height returns the line block height of explicit newlines, not wrapped lines.

```v
pub fn (f &Font) text_height(text string, scale f32) f32
```

wrapped_text_height returns the block height after wrapping to max_width.

```v
pub fn (f &Font) wrapped_text_height(text string, max_width f32, scale f32) f32
```

wrap_text breaks on spaces and tabs, keeps explicit newlines, and splits a word only when that
single word is wider than max_width. Runs of spaces and tabs become one separator; blank lines
from explicit newlines stay. It returns at least one line, including for empty text.

```v
pub fn (f &Font) wrap_text(text string, max_width f32, scale f32) []string
```

line_x returns the left edge of one line inside an aligned box.

```v
pub fn (h HAlign) line_x(x f32, width f32, line_width f32) f32
```

block_y returns the top edge of a line block inside an aligned box.

```v
pub fn (v VAlign) block_y(y f32, height f32, block_height f32) f32
```

destroy releases the FreeType face. Call it after every texture that uses the glyphs is gone.

```v
pub fn (mut f Font) destroy()
```

## Lighting, shadows, sky and SSAO

### lighting.v

The renderer's arbitrary scene scale is calibrated so a 100,000 lux sun and a 1,000 cd local light
both map to intensity 1.0. Exposure helpers use the same reference, so a physically lit scene at
EV100 0 matches the legacy arbitrary-unit examples.

```v
pub const lux_reference = 100000.0
```

candela_reference is the luminous intensity that maps to physical intensity 1.0. It uses the same
scale as lux_reference, so a 1,000 cd light matches a 100,000 lux sun.

```v
pub const candela_reference = 1000.0
```

LightKind selects the light type: directional, point or spot.

```v
pub enum LightKind {
	directional = 0
	point       = 1
	spot        = 2
}
```

Physical light units. Arbitrary keeps the original intensity scale used by existing examples;
lux applies to directional lights and candela to point/spot lights.

```v
pub enum LightUnits {
	arbitrary
	lux
	candela
}
```

Light describes one typed light: kind, direction or position, colour, intensity and units, range,
spot cone angles, and optional shadow and glow settings. Build one with directional_light,
point_light or spot_light.

```v
pub struct Light {
pub mut:
	kind LightKind = .directional
	// direction is the direction the light travels. Used by directional and spot lights.
	direction [3]f32
	position  [3]f32
	// color is the light's linear RGB tint, applied to every kind. It multiplies intensity, so it can
	// go above 1.0 for a brighter emitter; the diffuse and specular response are both tinted, which is
	// what makes a red lamp wash a wall red instead of only brightening it.
	color         [3]f32     = [f32(1.0), 1.0, 1.0]!
	intensity     f32        = 1.0
	units         LightUnits = .arbitrary
	range         f32        = 10.0
	inner_degrees f32        = 20.0
	outer_degrees f32        = 30.0
	casts_shadow  bool
	// glow draws a visible halo at the light's position, sized by glow_radius in world units, so the
	// light itself is part of the frame instead of only its effect. A directional light has no
	// position and never draws one. Draw them with renderer.draw_light_glows inside the frame.
	glow        bool
	glow_radius f32 = 0.5
	// The rest of the halo's look, per light: the same knobs GlowStyle exposes. Two sources can share
	// a color and still read apart, a marker square next to a soft bloom.
	glow_shape    GlowShape = .circle
	glow_falloff  f32       = 2.5
	glow_softness f32       = 0.35
	glow_core     f32       = 1.0
}
```

Builds a directional light from a direction, linear RGB colour and intensity. It is the concise
constructor for sun or moon lights.

```v
pub fn directional_light(direction [3]f32, color [3]f32, intensity f32) Light
```

Builds a point light at a position with a colour, intensity and falloff range. Use it for local
lamps, sparks and explosions.

```v
pub fn point_light(position [3]f32, color [3]f32, intensity f32, range f32) Light
```

Builds a spot light with a position, direction, colour, intensity, range and cone angles. Use it
for headlights, spotlights and focused beams.

```v
pub fn spot_light(position [3]f32, direction [3]f32, color [3]f32, intensity f32, range f32, inner_degrees f32, outer_degrees f32) Light
```

EV100 that keeps a lux-measured directional light at the same tonemapped brightness as the
arbitrary-unit reference. 100,000 lux is EV100 0; halving the illuminance lowers EV100 by one.

```v
pub fn ev100_for_lux(lux f32) f32
```

EV100 that keeps a candela-measured point/spot light at the same tonemapped brightness as the
arbitrary-unit reference. 1,000 cd is EV100 0; halving the intensity lowers EV100 by one.

```v
pub fn ev100_for_candela(candela f32) f32
```

### glow.v

The silhouette a glow's signed distance field describes. All three are evaluated per fragment from
the quad-local coordinate, so the shape stays sharp at any size and every style option applies to
all of them.

```v
pub enum GlowShape {
	circle
	square
	diamond
}
```

How a glow looks. Every field is independent, so a tight white bloom, a wide color haze, a solid
ball or a square marker are all the same shader with different numbers.

```v
pub struct GlowStyle {
pub mut:
	// color is the light the glow adds to the frame, in linear RGB; intensity multiplies it, so a
	// value above 1 is a brighter halo.
	color     [3]f32 = [f32(1.0), 1.0, 1.0]!
	intensity f32    = 1.0
	// radius is the glow's half-extent: world units for draw_glow, pixels for draw_glow_2d.
	radius f32 = 0.5
	// falloff is the exponent of the halo's decay: low values spread a wide haze, high values keep a
	// tight bloom around the silhouette.
	falloff f32 = 2.5
	// softness is how wide the core blends into the halo, as a fraction of the radius.
	softness f32 = 0.35
	// core is the solid centre's strength, 0..1. Zero leaves a hollow halo, one gives a solid bright
	// ball.
	core  f32       = 1.0
	shape GlowShape = .circle
}
```

Draws one camera-facing SDF glow at a world position. It lands in the scene pass, after the opaque
draws, so it is depth-tested against the scene and tonemapped with it; pass the same view-projection
the lit draws use.

```v
pub fn (mut r Renderer) draw_glow(center [3]f32, camera Camera, view_projection Mat4, style GlowStyle) !
```

Draws one SDF glow in pixel coordinates, over the finished frame (the HUD layer). This is the 2D
path: radius is in pixels, the shape is axis-aligned, and the glow adds light on top of everything
drawn so far. Use draw_glow_2d_scene for a 2D glow that should be tonemapped with the scene.

```v
pub fn (mut r Renderer) draw_glow_2d(x f32, y f32, style GlowStyle) !
```

The same pixel-space glow, recorded into the HDR scene pass instead of the overlay: it is exposed
and tonemapped with the lit frame and any post processing sees it.

```v
pub fn (mut r Renderer) draw_glow_2d_scene(x f32, y f32, style GlowStyle) !
```

Draws a visible halo for every light with `Light.glow` set, tinted with the light's `color` and
styled by its own `glow_radius`, `glow_shape`, `glow_falloff`, `glow_softness` and `glow_core`, so
every source keeps its own look instead of sharing one. The source becomes part of the picture
instead of only its effect on the scene.

Call it inside begin_view/end_view after the opaque geometry, with the same camera and aspect the
lit draws use. Directional lights have no position, so they never draw one. Returns how many halos
were recorded.

```v
pub fn (mut r Renderer) draw_light_glows(view &View, camera Camera, aspect f32) !int
```

### shadow.v

A sampleable depth map rendered from the light. render_shadow_map draws a cached lit mesh with
instancing into it and makes it the active shadow source for subsequent lit draws.

```v
pub struct ShadowMap {
pub:
	size u32
}
```

Creates a square single-sample depth map, its pipelines, sampler, descriptor, instance buffer and
fence. Use the batch or single-mesh render call to fill it.

```v
pub fn (mut r Renderer) create_shadow_map(size u32) !ShadowMap
```

One mesh and all of its instances for a batched shadow pass. The mesh handle is copied, not owned;
it must outlive the call, exactly like a normal draw handle. Opaque and masked casters name a lit
mesh (`mesh`); a sway caster names the lit wind path's plain-`Vertex` mesh (`sway`) instead.

```v
pub struct ShadowCaster {
pub:
	mesh      LitMeshHandle
	instances []Instance
	// Masked casting: the caster is drawn through the alpha-tested, two-sided shadow pipeline, so the
	// texture's alpha channel carves the shadow instead of its full quads (leaf cards cast leaf
	// shapes) and both faces of a single-sided card write depth. `texture` must be a texture of the
	// renderer that owns the map and must stay alive until the submitted pass has executed (destroying
	// a texture waits for the device, so keeping it for the frame is enough); `cutoff` is the alpha
	// threshold the lit masked pipeline uses for the same material (0 keeps every texel, so the card
	// casts as a two-sided solid). Leave `masked` false for opaque geometry.
	masked  bool
	texture ?&Texture
	cutoff  f32
	// Swaying foliage: the lit pass draws these parts through a vertex-swaying custom pipeline, so the
	// shadow has to replay the same bend or it lags the leaves. `sway` is that pipeline's mesh (plain
	// Vertex format, from the same upload); `mesh` is then unused and may stay zero. The instance's
	// last transform row must carry the wind globals the lit shader expects (x = seconds, y = day), as
	// the lit instance data already does, and the caster must be `masked` because the sway pipeline is
	// the alpha-tested two-sided one. Those instances cannot be shared with an opaque caster of the same
	// model: an opaque caster reads the whole matrix, so the globals become its last row and project
	// through a corrupted w. Split such a model per part.
	sway ?MeshHandle
}
```

True when this caster's geometry comes from its sway mesh (plain `Vertex` upload) instead of its
lit-format `mesh`. The dispatchers, validators and buffer selection all branch on this one rule.

```v
pub fn (c ShadowCaster) has_sway() bool
```

Renders several mesh types into one shadow map with a single dynamic-rendering scope and one
command buffer.
This is the multi-model form of render_shadow_map: a whole forest can cast into one map without
clearing it between models. The submission is not waited on; queue order makes the next frame sample
the finished map, and the command buffer is reaped on the following update.

```v
pub fn (mut r Renderer) render_shadow_map_batch(mut view View, mut sm ShadowMap, view_projection Mat4, casters []ShadowCaster) !
```

Renders the mesh once per instance into the shadow depth map, then makes that map and its light
matrix active for lit draws. Like the batch form it submits without waiting.

```v
pub fn (mut r Renderer) render_shadow_map(mut view View, mut sm ShadowMap, view_projection Mat4, mesh &LitMeshHandle, instances []Instance) !
```

Makes an already-rendered shadow map this view's shadow source without rendering it again. The
binding persists on this view across frames until it names another source.

```v
pub fn (mut r Renderer) use_shadow_map(mut view View, sm &ShadowMap) !
```

Waits for pending work and releases a shadow map and its Vulkan objects. Views that named it fall
back to the default shadow source.

```v
pub fn (mut r Renderer) destroy_shadow_map(mut sm ShadowMap) !
```

### shadow_atlas.v

ShadowAtlasOptions tunes the atlas layout and depth format. The zero value keeps the classic
layout: one full tile per slot and the renderer's window depth format.

```v
pub struct ShadowAtlasOptions {
pub mut:
	// half_point_faces renders each point-light cube face into a quarter of a cell (half the tile
	// width and height). Six faces then need two cells instead of six. The shader reads per-slot UV
	// rects, so tiles and matrices keep their meaning.
	half_point_faces bool
	// depth_16 asks for a 16-bit depth image, which halves the atlas memory. It falls back to the
	// renderer's window depth format when the device cannot render and sample D16.
	depth_16 bool
}
```

A depth atlas used by the lit and PBR paths for cascaded directional shadows and per-light
spot/point shadows. The first `cascades` slots are directional, followed by one slot per spot light
and six faces per point light. Each casting light reads its own slot, so several local lights can
shadow at once. The shader receives one sampler2D and a per-slot matrix plus UV rect, so the
existing shadow descriptor ABI stays unchanged. The grid uses up to 2 or 4 columns and only the
rows the slots need: two slots pack as 2x1, so a sun cascade plus one spot pays for a 4 MP image
at 2048 px tiles instead of an 8 MP one.

```v
pub struct ShadowAtlas {
pub mut:
	size      u32 // width in pixels
	height    u32 // height in pixels
	tile_size u32
	cascades  int
	spots     int
	points    int
	// slot_px is the pixel width and height each slot renders into. Point faces are half size when
	// the atlas was created with half_point_faces.
	slot_px            [16]u32
	splits             [4]f32
	matrices           [16]Mat4
	tiles              [16][4]f32
	light_shadow_tiles [][4]f32
}
```

shadow_atlas_slots is the tile count for a layout: one per cascade and spot, six per point light.

```v
pub fn shadow_atlas_slots(cascades int, spots int, points int) int
```

shadow_atlas_grid returns the tile grid a slot layout needs: up to 2 or 4 columns, and only the
rows the slots need. Two slots pack into a 2x1 grid, so a sun cascade plus one spot pays for two
tiles, not four. An empty layout takes one tile.

```v
pub fn shadow_atlas_grid(cascades int, spots int, points int) (int, int)
```

shadow_atlas_grid_with_options is shadow_atlas_grid for a layout with half point faces.

```v
pub fn shadow_atlas_grid_with_options(cascades int, spots int, points int, options ShadowAtlasOptions) (int, int)
```

depth_format_name is the exact depth format the device accepted, for reports and tests.

```v
pub fn (a &ShadowAtlas) depth_format_name() string
```

bytes_per_texel is the shadow image memory per texel for the chosen depth format.

```v
pub fn (a &ShadowAtlas) bytes_per_texel() u32
```

memory_bytes is the atlas depth image size in bytes, before driver allocation padding.

```v
pub fn (a &ShadowAtlas) memory_bytes() u64
```

allocation_bytes is the size the driver reserved for the image (vkGetImageMemoryRequirements).

```v
pub fn (a &ShadowAtlas) allocation_bytes() u64
```

Creates an atlas whose grid fits the used slots with as few tiles as possible: up to 2 or 4
columns, and only the rows the slots need. Two slots pack into a 2x1 atlas, so a sun cascade plus
one spot pays for two tiles, not four. A cascade count of 4 needs slots 0..3; each spot light
consumes one slot and each point light six. The total must fit in the sixteen slots. This is the
classic layout; create_shadow_atlas_with_options can halve point faces or use a 16-bit image.

```v
pub fn (mut r Renderer) create_shadow_atlas(tile_size u32, cascades int, spots int, points int) !ShadowAtlas
```

create_shadow_atlas_with_options is create_shadow_atlas with a layout and depth format choice.

```v
pub fn (mut r Renderer) create_shadow_atlas_with_options(tile_size u32, cascades int, spots int, points int, options ShadowAtlasOptions) !ShadowAtlas
```

Makes a rendered atlas this view's shadow source for subsequent lit and PBR draws. The atlas data
is uploaded to every in-flight scene descriptor by write_scene when a frame is open, and the
binding persists on this view across frames. Without an atlas the lit shader falls back to the
single shadow map, so only its first directional light is shadowed.

```v
pub fn (mut r Renderer) use_shadow_atlas(mut view View, atlas &ShadowAtlas) !
```

Renders the requested cascades, spot shadows and point-shadow faces from the current light list and
the supplied casters. The first directional light with casts_shadow supplies the cascades. Every
casts_shadow spot light consumes one slot; every casts_shadow point light consumes six. A casting
directional light needs at least one cascade slot.

```v
pub fn (mut r Renderer) render_shadow_atlas(mut view View, mut atlas ShadowAtlas, camera Camera, aspect f32, casters []ShadowCaster) !
```

Waits for any pending atlas update and destroys its Vulkan objects. Views that named the atlas keep
its token, so sampling one falls back to the renderer's default 1x1 white shadow source.

```v
pub fn (mut r Renderer) destroy_shadow_atlas(mut atlas ShadowAtlas) !
```

### sky.v

A procedural sky drawn as a fullscreen triangle before the scene. The camera basis is supplied by
the application so the same pass works for any view direction, and the sun/moon/stars are derived
from the first directional light. This replaces a static sky texture, so day/night can animate
without uploading pixels every frame.

```v
pub fn (mut r Renderer) draw_sky() !
```

### ssao.v

Screen-space ambient occlusion settings. Radius and bias are in view-space units; intensity scales
the darkening. `samples` is the tap count per pixel (1..max_window_ssao_samples): the window path
rotates the kernel per pixel and its composite filter averages the residual noise. `full_resolution`
computes AO at the swapchain's size instead of half of it, the HD mode for scenes whose contact
occlusion spans only a few screen pixels. Both apply to the window path only; the single-sample
target path runs its shader at the target's size.

```v
pub struct SsaoSettings {
pub mut:
	radius          f32 = 0.45
	bias            f32 = 0.025
	intensity       f32 = 0.85
	samples         int = 16
	full_resolution bool
}
```

AO image extent for a swapchain extent: the full size with `full_resolution`, half of it otherwise,
and never smaller than one texel per axis so a minimized window still has valid images.
window_ao_extent returns the AO image size for a window: half the extent by default, or the full
extent with full_resolution. It is pure, so tests can check the policy without a display.

```v
pub fn window_ao_extent(width u32, height u32, full_resolution bool) (u32, u32)
```

True when the renderer was created with RendererOptions.ssao and the swapchain could supply 4x
MSAA. When this is false the renderer still works; the window SSAO pass is simply not recorded.

```v
pub fn (r &Renderer) window_ssao_active() bool
```

Size of the window AO image the composite currently reads: the swapchain extent when
SsaoSettings.full_resolution is set, half of it otherwise, and 0x0 while the pass is inactive.

```v
pub fn (r &Renderer) window_ssao_ao_size() (u32, u32)
```

Sets the AO radius/bias/intensity for the window pass. The nature scene uses a larger radius than
the close-up target example because its trees and rocks are metre-scale. Calling this while the
pass is unavailable (4x MSAA missing) is a no-op, so scenes can keep one setup path.

```v
pub fn (mut r Renderer) set_window_ssao(settings SsaoSettings) !
```

Camera projection values used to reconstruct view-space positions from the depth image.

```v
pub fn (mut r Renderer) set_window_ssao_camera(tan_half_fov f32, aspect f32, near f32, far f32) !
```

Creates a post-pass pipeline that multiplies depth-derived AO into the loaded colour. It is built
for target.post_pass, so it must be recreated if the target is recreated.

```v
pub fn (mut r Renderer) create_ssao_pipeline(target &RenderTarget) !CustomPipeline
```

Records SSAO into a target after its scene view has ended, without reading anything back: the
target's colour is updated in place, so a later view can sample it as a texture. The caller
supplies a fullscreen triangle mesh (positions in clip space), the pipeline from
create_ssao_pipeline and the camera projection values used to render the scene.

```v
pub fn (mut r Renderer) record_ssao(mut target RenderTarget, mesh &MeshHandle, pipeline &CustomPipeline, settings SsaoSettings, tan_half f32, aspect f32, near f32, far f32) !
```

Applies SSAO to a target after its scene view has ended, like record_ssao, and also returns the
target's pixels. That readback adds a submit, a wait and a full-image CPU copy, so prefer
record_ssao when the result stays on the GPU.

```v
pub fn (mut r Renderer) apply_ssao(mut target RenderTarget, mesh &MeshHandle, pipeline &CustomPipeline, settings SsaoSettings, tan_half f32, aspect f32, near f32, far f32) ![]u8
```

## Global illumination

### gi.v

Width and height of one probe's octahedral direction map.

```v
pub const gi_map_size = 8
```

Number of texels and rays in one probe's direction map.

```v
pub const gi_probe_texels = 64
```

Maximum number of lights a GI update can push to the trace shader.

```v
pub const gi_max_lights = 2
```

One scene triangle for a GI volume. Triangles are two-sided. albedo is the diffuse albedo used
for the one diffuse bounce; emission is the radiance the triangle sends out without lighting.

```v
pub struct GiTriangle {
pub mut:
	a        [3]f32
	b        [3]f32
	c        [3]f32
	albedo   [3]f32
	emission [3]f32
}
```

GiVolumeDesc describes a GI probe volume: the world-space box the grid spans and the probe
counts along each axis. max_distance limits ray travel; 0 chooses twice the diagonal of the box
around the probe volume and all scene triangles, so an inset probe grid still reaches every
wall. The probe grid is centered in cells: probe (x, y, z) sits at bounds_min + (index + 0.5) *
cell size.

```v
pub struct GiVolumeDesc {
pub mut:
	bounds_min   [3]f32
	bounds_max   [3]f32
	grid_x       u32 = 8
	grid_y       u32 = 4
	grid_z       u32 = 6
	max_distance f32
}
```

GiVolume is a renderer-owned GI volume handle. It is safe to copy within the renderer that
created it; destroy it with destroy_gi_volume for deterministic cleanup. Renderer destruction
also releases a live volume, after which the handle is stale. The fields are a snapshot for
diagnostics; calls look the volume up by id so copied handles stay valid until destroyed.

```v
pub struct GiVolume {
pub:
	id             u64
	triangle_count u32
	node_count     u32
	probe_count    u32
	grid_x         u32
	grid_y         u32
	grid_z         u32
	bounds_min     [3]f32
	bounds_max     [3]f32
	max_distance   f32
}
```

GiProbe is one probe's readback: the 8x8 octahedral irradiance map and its distance statistics.
irradiance is indexed [texel_y * 8 + texel_x][rgb]. valid is false before the probe has been
evaluated and after reset_gi_volume; mean_distance and variance cover the 64 traced rays.

```v
pub struct GiProbe {
pub mut:
	irradiance    [64][3]f32
	mean_distance f32
	variance      f32
	valid         bool
}
```

Creates a static triangle/BVH scene and a probe grid in the renderer. The CPU builds the BVH and
uploads the triangle and node storage buffers; the probe, ray and metadata buffers start zeroed.
This is a setup call: it waits for uploads and is rejected while a frame is open.

```v
pub fn (mut r Renderer) create_gi_volume(triangles []GiTriangle, desc GiVolumeDesc) !GiVolume
```

Clears every probe map, metadata record and ray record, and resets the rolling update cursor so
the next partial update starts at probe 0. This is a blocking transfer fill and is rejected while
a frame is open.

```v
pub fn (mut r Renderer) reset_gi_volume(mut volume GiVolume) !
```

Updates probes starting at the volume's rolling cursor. probe_count 0 updates all probes;
a larger request is limited to the total probe count. Each updated probe traces its 64 fixed
rays and integrates its 8x8 map; untouched probes keep their last values. Returns the number of
probes updated. The dispatch is queued without blocking, so a following frame or readback sees
the result in queue order. Supports point and directional lights (up to gi_max_lights).

```v
pub fn (mut r Renderer) update_gi_volume(mut volume GiVolume, lights []Light, probe_count u32) !u32
```

Reads back every probe's irradiance map, mean distance, variance and valid flag. This is a
blocking staging read for tests and diagnostics; it is rejected while a frame is open. Probes
that were reset and not updated yet are zero and invalid.

```v
pub fn (mut r Renderer) read_gi_probes(volume &GiVolume) ![]GiProbe
```

Destroys one GI volume after waiting for the GPU. A second destroy of the same handle is a
no-op; a copied handle is stale after the original is destroyed and is rejected. Rejected while
a frame is open or after renderer destruction.

```v
pub fn (mut r Renderer) destroy_gi_volume(mut volume GiVolume) !
```

Binds a GI volume for this view's PBR draws. The binding is per-view and persists across frames:
another view keeps its own volume (or the zero fallback), and this view keeps the volume until
clear_gi_volume or until the volume is destroyed. The descriptor set is resolved when the frame
is recorded, so a view that still names a destroyed volume falls back to zero GI.

```v
pub fn (mut r Renderer) set_gi_volume(mut view View, volume &GiVolume) !
```

Restores the zero fallback GI set for this view and disables the indirect-only debug output.

```v
pub fn (mut r Renderer) clear_gi_volume(mut view View)
```

## Post processing

### postfx.v

Mirrors the push-constant block in shaders/tonemap.frag. Field order and
types are the ABI: all four-byte scalars, so there is no padding.

```v
pub struct PostFxPush {
}
```

PostFxShader is the pair of SPIR-V modules the HDR window resolve uses. A zero value uses the
built-in tonemap shader. The vertex shader must draw one fullscreen triangle from gl_VertexIndex;
the fragment shader must sample set 0 binding 0 and use the PostFxPush push block.

```v
pub struct PostFxShader {
pub:
	vertex   []u32
	fragment []u32
}
```

Neutral settings: every effect off, so the resolve is a single texture fetch.

```v
pub struct PostFxSettings {
pub mut:
	// Bright-pass bloom added after the scene, in scene-referred units.
	bloom f32
	// 0..1 radial smear toward `center`; 0 leaves the frame untouched.
	radial f32
	// 0..1 displacement of a ring around `center`; 0 leaves the frame untouched.
	distort f32
	// Blast centre in uv space (0,0 top-left).
	center [2]f32
	// Wave front radius and band half-width, in uv (x is aspect-corrected).
	ring_radius f32
	ring_width  f32 = 0.02
	// Luminance above which a sample feeds the bloom halo.
	threshold f32 = 1.0
}
```

Sets the post chain for the next recorded frame. Values persist until
changed, so a caller can leave a scene with the neutral default. RendererOptions.pbr_ldr has no
tonemap pass, so direct-LDR frames ignore these settings.

```v
pub fn (mut r Renderer) set_postfx(settings PostFxSettings)
```

set_postfx_shaders replaces the built-in HDR resolve shaders with a loaded vertex and fragment
pair. Words must be valid SPIR-V. The pair is copied, so the caller can free its arrays. A later
resize recreates the resolve pipeline with the same pair. Without an HDR window pass the pair is
stored for a later view.

```v
pub fn (mut r Renderer) set_postfx_shaders(shader PostFxShader) !
```

The post settings currently in effect.

```v
pub fn (r &Renderer) postfx() PostFxSettings
```

## Compute, culling and the render graph

### compute.v

ComputePipeline is a compiled compute shader with its descriptor-set layout and push-constant
contract. Create it through the renderer and release it with destroy_compute_pipeline.

```v
pub struct ComputePipeline {
pub:
	// The push-constant block size and binding kinds this pipeline's layout was built for.
	push_constant_size u32
	bindings           []ComputeBindingKind
}
```

A device-local storage buffer that can also be bound as the instance vertex stream. Compute writes
Instance records into it; the instanced pipeline reads them without a round trip through the CPU.

```v
pub struct ComputeBuffer {
pub:
	count u32
	// Byte offset of this view inside buffer. Graph-backed views start at their arena slice.
	offset u64
}
```

Builds the built-in particle seed pipeline from embedded SPIR-V. Use it with create_compute_buffer
and dispatch_particles.

```v
pub fn (mut r Renderer) create_compute_pipeline() !ComputePipeline
```

The update shader reads the instances the seed shader wrote and advances them in place. It is a
second compute pipeline over the same descriptor layout and push constants.

```v
pub fn (mut r Renderer) create_particles_update_pipeline() !ComputePipeline
```

Destroys a compute pipeline after waiting for the GPU. The wait makes it safe to release the
pipeline and its layout.

```v
pub fn (mut r Renderer) destroy_compute_pipeline(mut pipeline ComputePipeline) !
```

Allocates a device-local buffer sized for count Instance records. Compute can write it and the
instanced pipeline can read it as a vertex stream.

```v
pub fn (mut r Renderer) create_compute_buffer(count u32) !ComputeBuffer
```

Wraps an existing buffer slice in a compute descriptor set. The render graph uses this to expose
one of its transient arena resources to the particle shader and to the instanced draw path.
The returned view owns only its descriptor pool and set; destroy_compute_buffer does not free the
slice.

```v
pub fn (mut r Renderer) create_graph_compute_buffer(graph &RenderGraph, name string, count u32) !ComputeBuffer
```

Frees the descriptor set and, when owned, the buffer. It waits for the GPU, so call it outside a
frame.

```v
pub fn (mut r Renderer) destroy_compute_buffer(mut buffer ComputeBuffer) !
```

Runs the particle compute shader, then makes its writes visible to vertex fetch. The submission is
not waited on: the draw that reads the buffer is submitted later on the same queue.

```v
pub fn (mut r Renderer) dispatch_particles(pipeline &ComputePipeline, buffer &ComputeBuffer, time f32) !
```

Draws cached geometry with instances produced by compute. No instance data crosses the CPU.

```v
pub fn (mut r Renderer) draw_mesh_instanced_gpu(handle &MeshHandle, view_projection Mat4, buffer &ComputeBuffer, count u32) !
```

### compute_job.v

How a shader sees a bound buffer. Storage buffers can be written, read-only and uniform buffers
cannot; the shader's layout(set = 0, binding = N) must agree with the order passed to the pipeline.

```v
pub enum ComputeBindingKind {
	storage
	readonly
	uniform
}
```

The pipeline layout. push_constant_size 0 means the shader takes no push constants; bindings are
descriptor set 0 in order, starting at binding 0.

```v
pub struct ComputePipelineOptions {
pub mut:
	push_constant_size u32
	bindings           []ComputeBindingKind = [.storage]
}
```

One buffer visible to a compute shader. size 0 binds the rest of the buffer from offset, which is
what most passes want. A binding is a handle, not a copy, so contents can change every frame.

```v
pub struct ComputeBinding {
pub:
	kind   ComputeBindingKind = .storage
	buffer &Buffer
	offset u64
	size   u64
}
```

A pipeline plus the buffers it binds. Cheap to dispatch; holds one descriptor set for its lifetime.

```v
pub struct ComputeJob {
pub:
	pipeline ComputePipeline
}
```

Compiles user SPIR-V into a compute pipeline. words is the .spv file read as 32-bit words, the same
form the built-in shaders use. Destroy it with destroy_compute_pipeline.

```v
pub fn (mut r Renderer) create_compute_pipeline_from_spv(words []u32, options ComputePipelineOptions) !ComputePipeline
```

Binds buffers to a pipeline once. Buffers keep their identity: write new contents with
update_storage_buffer and dispatch the same job again.

```v
pub fn (mut r Renderer) create_compute_job(pipeline &ComputePipeline, bindings []ComputeBinding) !ComputeJob
```

Records and submits one dispatch without waiting. Push constants must be exactly the pipeline's
push_constant_size bytes (or empty when it takes none). A barrier is recorded after the dispatch so
the next dispatch or draw on the same queue sees the writes without the caller managing barriers.

```v
pub fn (mut r Renderer) dispatch_compute(job &ComputeJob, push_constants []u8, groups [3]u32) !
```

Frees a compute job's descriptor pool and set. The buffers stay alive and stay yours.

```v
pub fn (mut r Renderer) destroy_compute_job(mut job ComputeJob) !
```

Allocates a device-local buffer for compute to read and write. Fill it with update_storage_buffer
and read results with read_buffer.

```v
pub fn (mut r Renderer) create_storage_buffer(size u64) !Buffer
```

Allocates a device-local uniform buffer. Fill it with update_storage_buffer; the descriptor type is
chosen by the pipeline's binding list, not by the buffer.

```v
pub fn (mut r Renderer) create_uniform_buffer(size u64) !Buffer
```

Uploads bytes from the start of a buffer. Blocking: it stages, copies and waits, so use it for
per-frame parameters rather than inside a draw loop.

```v
pub fn (mut r Renderer) update_storage_buffer(buffer &Buffer, bytes []u8) !
```

Fills a whole buffer with one byte value. Shaders that append visible instances or compact work use
an atomic counter, so clear that counter before each dispatch. Blocking: it submits and waits.

```v
pub fn (mut r Renderer) clear_buffer(buffer &Buffer, value u8) !
```

Frees a buffer created with create_storage_buffer/create_uniform_buffer. Waits for the GPU first, so
destroy it outside a frame.

```v
pub fn (mut r Renderer) destroy_buffer(mut buffer Buffer) !
```

### cull.v

Instance buffers are sized from the requested count at creation; there is no fixed upper
instance count. Instances stay in a device-local vertex buffer. A compute pass writes one indexed indirect command
per instance (instanceCount 1 when visible, 0 otherwise), so culling never needs a CPU readback or
a compaction pass.

```v
pub struct CullSystem {
pub:
	count u32
	// index_count and radius are copied from the mesh the system was created for.
	index_count u32
	radius      f32
pub mut:
	// visible is the GPU-compacted count read back after dispatch_cull; it is diagnostic/test data,
	// not used to issue draws.
	visible u32
}
```

Builds the built-in compute pipeline that tests instance bounds against the view-projection. Use
it with create_cull_system and draw_culled for GPU-side culling.

```v
pub fn (mut r Renderer) create_cull_pipeline() !ComputePipeline
```

Builds a cull system for one mesh. The mesh's index count and bounds radius travel with the system,
so the GPU writes correct indirect commands for any geometry. Draw with draw_culled(handle, ...)
using that same mesh handle.

```v
pub fn (mut r Renderer) create_cull_system(handle &MeshHandle, instances []Instance) !CullSystem
```

Destroys a cull system and returns its descriptor set and buffers to the renderer. The call waits
for the GPU, so do it outside a frame.

```v
pub fn (mut r Renderer) destroy_cull_system(mut system CullSystem) !
```

Culls every instance against the view-projection and writes the indirect commands. The submission is
not waited on: draw_culled submits later on the same queue, so queue order guarantees the commands
are ready. This is the per-frame form.

```v
pub fn (mut r Renderer) dispatch_cull_async(pipeline &ComputePipeline, mut system CullSystem, view_projection Mat4) !
```

Waits for the pending dispatch and reads the visible count back. The wait normally returns at once
because a frame of GPU work has passed since the dispatch was submitted.

```v
pub fn (mut r Renderer) read_cull_visible(mut system CullSystem) !u32
```

Dispatch and read the visible count in one call. Blocks on the dispatch; prefer
dispatch_cull_async + draw_culled in a frame loop and read the count only when it is displayed.

```v
pub fn (mut r Renderer) dispatch_cull(pipeline &ComputePipeline, mut system CullSystem, view_projection Mat4) !
```

Replaces every instance transform. The copy is queued behind any in-flight dispatch and waited on, so
it is safe but blocking: call it when the set changes, not several times per frame.

```v
pub fn (mut r Renderer) update_cull_instances(mut system CullSystem, instances []Instance) !
```

Records a draw that uses the indirect commands produced by dispatch_cull_async. The mesh must be
the one the cull system was created for.

```v
pub fn (mut r Renderer) draw_culled(handle &MeshHandle, view_projection Mat4, system &CullSystem) !
```

### graph.v

A pass callback records the pass's work; the caller owns frame/target lifetimes. The graph's
transient slices are live from allocate_transients until release_transients.

```v
pub struct GraphPass {
pub:
	name     string
	reads    []string
	writes   []string
	callback fn (mut r Renderer, pass &GraphPass, mut graph &RenderGraph) ! = unsafe { nil }
	// A pass callback reads its state from this pointer. The caller owns it and must keep it alive
	// until the graph is done executing.
pub mut:
	user_data voidptr
}
```

GraphAlias records the arena slice planned for one transient graph resource: its name, byte
offset and size.

```v
pub struct GraphAlias {
pub:
	name   string
	offset u64
	bytes  u64
}
```

A non-owning slice of the graph's single transient arena buffer.

```v
pub struct GraphBuffer {
pub:
	handle vulkan.Buffer
	offset u64
	size   u64
}
```

GraphImageLayout is the image layout a graph tracks for an external image. Its variants match the
supported core Vulkan image layouts, and Neomys maps them to Vulkan only when it records a barrier.
`.undefined` is not a valid tracked layout and is rejected by the graph's image registration and
transition methods.

```v
pub enum GraphImageLayout {
	undefined
	general
	color_attachment_optimal
	depth_stencil_attachment_optimal
	depth_stencil_read_only_optimal
	shader_read_only_optimal
	transfer_src_optimal
	transfer_dst_optimal
}
```

A non-owning image resource tracked by the graph. Images are not allocated from the buffer arena;
the graph owns only their usage/layout state. The caller keeps the image and view alive until the
graph is done with them. `layout` and `usage` describe the state after the last graph operation.

```v
pub struct GraphImage {
pub:
	image       vulkan.Image
	view        vulkan.ImageView
	format      vulkan.Format
	width       u32
	height      u32
	depth       u32
	mip_levels  u32
	layers      u32
	aspect_mask u32
pub mut:
	layout GraphImageLayout
	usage  GraphUsage
}
```

GraphSchedule is the result of compiling a RenderGraph: pass order, transient aliases, total
arena bytes and alignment.

```v
pub struct GraphSchedule {
pub:
	order      []string
	aliases    []GraphAlias
	peak_bytes u64
	alignment  u64
}
```

RenderGraph plans transient buffer aliasing, orders passes and records barriers with explicit
resource usage. Add resources and passes, compile, allocate transients, then record the graph.

```v
pub struct RenderGraph {
pub mut:
	// Aliased slices must respect the device's storage-buffer offset alignment. Allocation raises
	// this to the device minimum before compiling, so 256 is a safe portable default for planning.
	alignment u64 = 256
}
```

Registers a named transient buffer of `bytes` in the graph. Passes can then declare reads and
writes, and compile plans an arena slice for it. Zero bytes makes an ordering-only resource.

```v
pub fn (mut g RenderGraph) add_resource(name string, bytes u64) !
```

add_image registers an external image (usually a texture or render target) so passes can declare
reads and writes on it and mark_image_usage can transition its layout. Passing an image several
times is rejected: one name is one live resource version. An image with an undefined layout is
rejected too.

```v
pub fn (mut g RenderGraph) add_image(name string, image GraphImage) !
```

graph_image_from_texture snapshots the handles and current layout a graph needs from a texture.
The texture remains the owner; do not destroy it while the graph still references it.

```v
pub fn graph_image_from_texture(texture &Texture) !GraphImage
```

graph_image_from_render_target snapshots a target's resolved colour image and its current sampled
layout. The target remains the owner; depth is not exposed as a graph image.

```v
pub fn graph_image_from_render_target(target &RenderTarget) !GraphImage
```

Passes are added in recording order. A read consumes the latest preceding write (or the initial
contents); a write starts a new version, so read-before-write and ping-pong resource use keep
their declared order.

```v
pub fn (mut g RenderGraph) add_pass(name string, reads []string, writes []string, callback fn (mut r Renderer, pass &GraphPass, mut graph &RenderGraph) !)
```

Attaches callback state to a pass after add_pass. The graph never frees user_data.

```v
pub fn (mut g RenderGraph) set_pass_user_data(name string, user_data voidptr) !
```

Plans pass order and arena aliases with the graph's alignment. It rejects duplicate pass names and
cycles before anything is allocated.

```v
pub fn (mut g RenderGraph) compile() !GraphSchedule
```

Allocates one real device-local arena and exposes each resource as a slice at its planned offset.
Call release_transients after the GPU work using those slices has completed.

```v
pub fn (mut g RenderGraph) allocate_transients(mut r Renderer) !GraphSchedule
```

Waits for GPU work, frees the transient arena and command buffer, and clears usage state. Call it
after all recorded draws that reference the slices have finished.

```v
pub fn (mut g RenderGraph) release_transients(mut r Renderer)
```

The slice planned for a graph resource. It is available between allocate_transients and
release_transients, and during execute callbacks.

```v
pub fn (g &RenderGraph) buffer(name string) ?GraphBuffer
```

The image state planned for a graph image. It is available after add_image and during recording;
the returned value is a snapshot, not a handle by which the graph can be mutated.

```v
pub fn (g &RenderGraph) image(name string) ?GraphImage
```

Current usage of an image, or .unused when the name is not an image.

```v
pub fn (g &RenderGraph) image_usage(name string) GraphUsage
```

set_image_layout is a state-only correction for an image transitioned by another command buffer.
It does not record a barrier. The caller must have already transitioned the image to exactly this
layout; prefer transition_image when the graph's command buffer can perform the transition. Rejects
`.undefined`.

```v
pub fn (mut g RenderGraph) set_image_layout(name string, layout GraphImageLayout, usage GraphUsage) !
```

transition_image records an explicit image layout barrier into the graph's command buffer and
updates its tracked state. Use it when a pass needs a layout the GraphUsage mapping does not cover,
or when the owner hands an image to the graph in a new layout. Rejects `.undefined`. The graph
must be recording.

```v
pub fn (mut g RenderGraph) transition_image(name string, layout GraphImageLayout, usage GraphUsage) !
```

Size of the allocated arena, or zero when transients are not live.

```v
pub fn (g &RenderGraph) transient_bytes() u64
```

Returns the last access declared for a buffer, or .unused when the graph has not seen it. Use it to
inspect barrier state in tests or diagnostics.

```v
pub fn (g &RenderGraph) usage(name string) GraphUsage
```

Returns how many barriers the graph recorded in the current execution. Useful for checking that
aliasing and usage changes produce only the needed transitions.

```v
pub fn (g &RenderGraph) barriers_recorded() int
```

Declares the access a pass is about to perform on a graph image. Unlike a buffer, an image needs a
layout transition as well as an access barrier; this records one when either changes. The caller
must not transition the same image outside the graph while the graph still tracks it.

```v
pub fn (mut g RenderGraph) mark_image_usage(name string, usage GraphUsage) !
```

Declares the access a pass is about to perform on a resource. Use this before binding an arena
slice to a descriptor or vertex/indirect slot so the next graph operation gets the right barrier.

```v
pub fn (mut g RenderGraph) mark_usage(name string, usage GraphUsage) !
```

Starts recording graph operations (fill/copy) into the graph's own command buffer.

```v
pub fn (mut g RenderGraph) begin_recording(mut r Renderer) !
```

Fills a named graph buffer with a 32-bit value. Use it to clear or initialize transient storage
without a separate command buffer.

```v
pub fn (mut g RenderGraph) fill_buffer(name string, value u32) !
```

Copies the smaller of two graph buffers from source to destination. Use it for moves between
transient slices while the graph is recording.

```v
pub fn (mut g RenderGraph) copy_buffer(source string, destination string) !
```

Ends and submits the current graph recording, then waits for it to finish. The arena stays live.

```v
pub fn (mut g RenderGraph) submit(mut r Renderer) !
```

Records a particle dispatch into the graph's command buffer. The caller declares the resource
usage with mark_usage before and after the dispatch so the arena's barriers match the shader
stages. The graph is submitted when execute returns.

```v
pub fn (mut g RenderGraph) dispatch_particles(pipeline &ComputePipeline, buffer &ComputeBuffer, time f32) !
```

Copies a graph resource to host memory. This submits any open recording first, then records and
submits a separate readback pass with its own transfer/read barriers.

```v
pub fn (mut g RenderGraph) read_buffer(mut r Renderer, name string) ![]u8
```

Runs each pass callback in dependency order in one recorded command buffer. Callbacks must call
mark_usage before the work that touches a resource; execute records those barriers, submits the
graph and waits. The arena stays live after callbacks return: callers must call release_transients
only after all GPU work that references the slices has completed.

```v
pub fn (mut g RenderGraph) execute(mut r Renderer) !GraphSchedule
```

### frame_recorder.v

GraphUsage is the access vocabulary the recorder and the render graph share. A frame pass or a
graph pass names the access it makes on an image or a buffer range; only the recorder maps that to
a layout, pipeline stage and access mask and records the barrier. The graph keeps the tracked
layout and usage of its images, but no second copy of the barrier rules.

```v
pub enum GraphUsage {
	unused
	transfer_read
	transfer_write
	shader_read
	shader_write
	vertex_read
	index_read
	indirect_read
	uniform_read
	color_attachment
	depth_attachment
}
```

## PBR materials and environments

### material.v

MaterialAlphaMode selects how a PBR material handles alpha: opaque ignores it, mask discards
fragments below alpha_cutoff, and blend draws the material in the blended pass.

```v
pub enum MaterialAlphaMode {
	opaque
	mask
	blend
}
```

Per-map UV selection and KHR_texture_transform values. The standard PBR shader samples the chosen
TEXCOORD set and applies uv' = rotate(uv * scale) + offset, matching the extension's matrix order.

```v
pub struct TextureTransform {
pub mut:
	uv_set   u8
	offset   [2]f32
	rotation f32
	scale    [2]f32 = [f32(1), 1]!
}
```

MaterialDesc is the plain-data description of a PBR material: colour and scalar factors,
optional texture leases, texture transforms, alpha settings and an optional fragment shader.

```v
pub struct MaterialDesc {
pub mut:
	base_color            [4]f32 = [f32(1), 1, 1, 1]!
	base_color_map        ?TextureHandle
	base_color_transform  TextureTransform = identity_texture_transform
	metallic              f32              = 0.0
	roughness             f32              = 1.0
	metal_rough_map       ?TextureHandle // glTF: G = roughness, B = metallic
	metal_rough_transform TextureTransform = identity_texture_transform
	normal_map            ?TextureHandle
	normal_scale          f32              = 1.0
	normal_transform      TextureTransform = identity_texture_transform
	occlusion_map         ?TextureHandle
	occlusion_strength    f32              = 1.0
	occlusion_transform   TextureTransform = identity_texture_transform
	emissive              [3]f32           = [f32(0), 0, 0]!
	emissive_strength     f32              = 1.0
	emissive_map          ?TextureHandle
	emissive_transform    TextureTransform = identity_texture_transform
	// KHR_materials_transmission: 0 is opaque, 1 is fully transmissive. Values above 0 select the
	// blended PBR pipeline; the glass is alpha-blended over the opaque pass.
	transmission f32 = 0.0
	// KHR_materials_ior: dielectric index of refraction, used for the specular F0.
	ior f32 = 1.5
	// KHR_materials_clearcoat: dielectric coat layer and its optional maps.
	clearcoat                     f32 = 0.0
	clearcoat_roughness           f32 = 0.0
	clearcoat_map                 ?TextureHandle
	clearcoat_transform           TextureTransform = identity_texture_transform
	clearcoat_roughness_map       ?TextureHandle
	clearcoat_roughness_transform TextureTransform = identity_texture_transform
	clearcoat_normal_map          ?TextureHandle
	clearcoat_normal_scale        f32               = 1.0
	clearcoat_normal_transform    TextureTransform  = identity_texture_transform
	alpha_mode                    MaterialAlphaMode = .opaque
	alpha_cutoff                  f32               = 0.5
	double_sided                  bool
	// front_face_cull rasterizes only back faces. Mobile outline glow shells use it so the hidden
	// front half of the enlarged shell never reaches the fragment shader.
	front_face_cull bool
	// none selects the built-in standard PBR shader.
	shader ?MaterialShader
}
```

A material handle. It keeps the caller's description, owns its uniform buffer, descriptor pool and set,
and holds the usage locks on every texture and material shader it references.

```v
pub struct Material {
pub:
	// Read-only outside the module: changing the maps after creation would invalidate the locks.
	desc MaterialDesc
}
```

MaterialCache is a caller-owned cache of materials shared by repeated OBJ parts. Keys should
include the material name, source file and texture set. Do not call destroy_material on a cached
copy; destroy the cache with MaterialCache.destroy before its textures and shaders.

```v
pub struct MaterialCache {
pub mut:
	materials map[string]Material
}
```

Returns the cached material for a key, creating and storing it on first use. Use it to share one
material across repeated OBJ parts.

```v
pub fn (mut cache MaterialCache) get_or_create(mut r Renderer, key string, desc MaterialDesc) !Material
```

Destroys every material in the cache and clears the map. Call it before the textures and shaders
those materials borrow.

```v
pub fn (mut cache MaterialCache) destroy(mut r Renderer) !
```

MaterialShaderOptions configures a custom fragment material shader. entry_point names the
fragment entry point to run.

```v
pub struct MaterialShaderOptions {
pub mut:
	entry_point string = 'main'
}
```

A fragment-only material shader. v1 uses the standard PBR vertex shader; replacing vertex
deformation stays on the CustomPipeline path. The module is owned here and reused by every
pipeline/material that references this shader.

```v
pub struct MaterialShader {
pub:
	entry_point string
}
```

```v
pub fn (mut r Renderer) create_material(desc MaterialDesc) !Material
```

Waits for the GPU, frees the material's descriptor and uniform buffer, releases its texture and
shader locks, and marks the handle destroyed.

```v
pub fn (mut r Renderer) destroy_material(mut material Material) !
```

Registers a fragment shader for material use. The SPIR-V becomes a Vulkan shader module that is
reused by every material referencing this shader; destruction is rejected while any material still
holds it.

```v
pub fn (mut r Renderer) create_material_shader(fragment_words []u32, options MaterialShaderOptions) !MaterialShader
```

Destroys a material shader after checking that no material still uses it. It removes cached
pipelines and the shader module.

```v
pub fn (mut r Renderer) destroy_material_shader(mut shader MaterialShader) !
```

### pbr.v

PBR geometry: position, colour, UV0, normal and UV1. Tangents are derived in the fragment shader
from world-position and normal-map UV derivatives, so no per-vertex tangent is stored. Kept
separate from LitVertex so the lit path, golden images and shadow pipeline keep their 48-byte
vertex stride.

```v
pub struct PbrVertex {
pub mut:
	pos    [3]f32
	color  [4]f32
	uv     [2]f32
	normal [3]f32
	uv1    [2]f32 // TEXCOORD_1; maps can select it with MaterialDesc.*_transform.uv_set
}
```

PbrMesh is CPU-side PBR geometry: vertices with normals and UVs plus triangle indices, ready
for upload_pbr_mesh.

```v
pub struct PbrMesh {
pub mut:
	vertices []PbrVertex
	indices  []u32
}
```

PbrMeshHandle is an uploaded PBR mesh: vertex and index counts plus the GPU buffers. Draw it with
draw_pbr_handle and release it with destroy_pbr_mesh.

```v
pub struct PbrMeshHandle {
pub:
	index_count  u32
	vertex_count u32
}
```

Converts legacy geometry into a PBR mesh. Normals, colours and UVs are preserved. Tangents are
derived per pixel in the fragment shader, so no CPU tangent pass is needed.

```v
pub fn pbr_mesh_from_lit(mesh LitMesh) PbrMesh
```

Kept as a source-compatible no-op. PBR shading derives the tangent basis per pixel from world
position and normal-map UV derivatives, so geometry no longer carries or generates tangents.

```v
pub fn generate_tangents(mut mesh PbrMesh)
```

upload_pbr_mesh validates a PBR mesh, uploads its vertices and indices once, and returns a handle.
Use it at asset setup; every later draw reuses the resident GPU buffers.

```v
pub fn (mut r Renderer) upload_pbr_mesh(mesh PbrMesh) !PbrMeshHandle
```

destroy_pbr_mesh retires a PBR mesh after its last submitted draw. The buffers go through the
deferred queue, so an in-flight frame can finish reading them.

```v
pub fn (mut r Renderer) destroy_pbr_mesh(mut handle PbrMeshHandle) !
```

Draws PBR geometry into the active colour pass: an offscreen target, or the internal HDR scene
pass when RendererOptions.pbr is enabled. Legacy window mode still rejects it.

```v
pub fn (mut r Renderer) draw_pbr_handle(handle &PbrMeshHandle, model Mat4, view_projection Mat4, material &Material) !
```

Draws one shared PBR mesh with an instance range. The instance rows carry each
model, so the vertex shader needs only the view-projection push constant. This
is the batched path for repeated bodies (lasers, debris) that share a mesh and
material. Opaque, blended and transmissive standard materials are supported;
blended batches are recorded after opaque geometry in instance-row order, so
sort the rows far to near when they overlap. Instanced masked variants and
custom shaders use the per-draw path; an opaque double-sided material uses the
lazy cull-none instanced variant.

```v
pub fn (mut r Renderer) draw_pbr_instanced_handle(handle &PbrMeshHandle, view_projection Mat4, material &Material, instances []Instance) !
```

Number of cached visible shader pipelines across every pass set: standard opaque/masked/blend
plus custom-shader variants. The separate instanced pipelines and the depth-only prepass variants
are not in this cache and are not counted. Only passes that drew PBR have a set, so this also
proves that beginning a view creates nothing.
Diagnostics and tests use it to prove the cache is bounded by drawing passes and shaders rather
than by materials, draws or view switches.

```v
pub fn (r &Renderer) pbr_pipeline_count() int
```

Number of PBR instanced body groups recorded for the frame. The game uses
this in --drawstats to prove the four-body budget rather than trusting it.

```v
pub fn (r &Renderer) pbr_instanced_draw_count() int
```

### environment.v

Settings for generating an environment from the renderer's current sky or a loaded HDR source.
Generation dispatches one GPU prefilter pass; the visible sky and the sky-generated environment
radiance include the same GLSL function.

```v
pub struct EnvironmentSettings {
pub mut:
	width     u32 = 64
	height    u32 = 32
	intensity f32 = 1.0
	rotation  f32 = 0.0
}
```

A handle to environment resources owned by the renderer. It is safe to copy within that renderer;
destroy it with destroy_environment for deterministic cleanup. A handle is rejected by any other
renderer. Renderer destruction also releases a live environment, but the handle becomes stale. The
handle carries the SH9 irradiance so set_environment does not need to read GPU state.

```v
pub struct Environment {
pub:
	id         u64
	intensity  f32
	rotation   f32
	max_lod    f32
	irradiance [9][3]f32
}
```

Generates a GGX-prefiltered equirectangular environment from the view's sky and sun and returns a
renderer-owned handle. This is a setup operation: it waits for the GPU and is rejected while a
frame is open.

```v
pub fn (mut r Renderer) create_environment_from_sky(view &View, settings EnvironmentSettings) !Environment
```

Loads a Radiance RGBE (.hdr) equirectangular image and generates a GGX-prefiltered environment
from its radiance. The decoded pixels are uploaded as RGBA16F and never exposed as a texture; only
the environment handle is retained. This is a setup operation and is rejected while a frame is open.

```v
pub fn (mut r Renderer) load_environment_hdr(path string, settings EnvironmentSettings) !Environment
```

Binds an environment for this view's PBR draws. The binding is per-view and persists across frames:
another view keeps its own environment (or the black fallback), and this view keeps the environment
until clear_environment or until the environment is destroyed. The handle stays valid until
destroy_environment; the renderer owns the textures, descriptor pool and set.

```v
pub fn (mut r Renderer) set_environment(mut view View, environment &Environment) !
```

Restores the black fallback environment and disables the IBL terms in the PBR shader.

```v
pub fn (mut r Renderer) clear_environment(mut view View)
```

Releases the renderer-owned textures, descriptor pool and set for an environment. It waits for the GPU
and is rejected while a frame is open or after renderer destruction. Views that still name the
environment fall back to the black environment on their next frame instead of binding the freed set.

```v
pub fn (mut r Renderer) destroy_environment(mut environment Environment) !
```

## Custom shaders and reflection

### custom_pipeline.v

CustomBlendMode selects how a custom pipeline combines with the target: alpha for standard
transparency or multiply for a multiply composite.

```v
pub enum CustomBlendMode {
	alpha
	multiply
}
```

CustomPipelineOptions describes the fixed-function state around user SPIR-V. With
reflect_vertex_layout (the default), the vertex attributes come from the vertex entry point's
Input locations and float/int scalar/vector types. Locations 0-2 use the Vertex binding (position,
colour, uv payload layout), and 3-7 use the Instance binding (matrix rows and tint). A shader with
only built-ins falls back to the fixed Vertex/Instance contract. Set 0 is the normal texture
descriptor set, so a custom fragment shader can sample the active texture. The only push constant is
one Mat4 at offset 0, visible to both stages. blend_mode selects ordinary alpha blending or a
multiply composite (used by the SSAO post pass).

```v
pub struct CustomPipelineOptions {
pub mut:
	blend       bool = true
	depth_test  bool
	depth_write bool
	cull_back   bool
	blend_mode  CustomBlendMode = .alpha
	// reflect_vertex_layout reads the vertex entry point's Input variables and builds the pipeline's
	// vertex attributes from them. If the shader uses only built-ins or cannot be reflected, the
	// fixed Vertex/Instance contract is used as a fallback.
	reflect_vertex_layout bool = true
}
```

A user-owned graphics pipeline. Destroy it with destroy_custom_pipeline outside a frame. It records
the PassIdentity it was built for, so a draw after automatic swapchain recreation is rejected; build
a new pipeline for the new pass.

```v
pub struct CustomPipeline {
pub mut:
	destroyed bool
}
```

The reflected vertex layout and fixed descriptor/push-constant contract, for shader/tooling checks.

```v
pub fn (p &CustomPipeline) reflection() PipelineReflection
```

Creates a custom pipeline for the renderer's world pass. In legacy and direct-LDR PBR modes that
is the swapchain pass; HDR PBR mode points it at the RGBA16F scene pass, so world shaders keep one
API. Destroy it before resize/recreate, because a custom pipeline is tied to the target/pass
identity it was built with.

```v
pub fn (mut r Renderer) create_custom_pipeline(vertex_words []u32, fragment_words []u32, options CustomPipelineOptions) !CustomPipeline
```

Creates a custom pipeline for one offscreen target. It can only be recorded while that target is
active, because a custom pipeline is tied to its target format and sample count. Destroy it before
destroying or recreating the target.

```v
pub fn (mut r Renderer) create_custom_pipeline_for_target(target &RenderTarget, vertex_words []u32, fragment_words []u32, options CustomPipelineOptions) !CustomPipeline
```

Creates a pipeline for the target's post pass. Use it with create_target_post_view and draw a
fullscreen mesh sampling target.depth_texture; the post pass loads the already-rendered colour.

```v
pub fn (mut r Renderer) create_custom_pipeline_for_target_post(target &RenderTarget, vertex_words []u32, fragment_words []u32, options CustomPipelineOptions) !CustomPipeline
```

Queues a custom draw using the renderer's white texture. The pipeline must have been made for the
active dynamic-rendering scope. Drawing is recorded with the other 3D work.

```v
pub fn (mut r Renderer) draw_custom_handle(handle &MeshHandle, mvp Mat4, pipeline &CustomPipeline) !
```

Draws handle once per instance. The vertex shader can read the instance rows at locations 3-6 and
the tint at 7; view_projection is pushed as the usual Mat4, so a shader using both multiplies the
instance rows by it the same way batch_instanced.vert does. Instances are copied into this frame.

```v
pub fn (mut r Renderer) draw_custom_instanced_handle(handle &MeshHandle, view_projection Mat4, instances []Instance, pipeline &CustomPipeline) !
```

draw_custom_instanced_handle with an explicit texture for descriptor set 0.

```v
pub fn (mut r Renderer) draw_custom_instanced_textured_handle(handle &MeshHandle, view_projection Mat4, instances []Instance, texture &Texture, pipeline &CustomPipeline) !
```

Queues a custom draw sampling texture from descriptor set 0.

```v
pub fn (mut r Renderer) draw_custom_textured_handle(handle &MeshHandle, mvp Mat4, texture &Texture, pipeline &CustomPipeline) !
```

Waits for the GPU before freeing a user-owned custom pipeline.

```v
pub fn (mut r Renderer) destroy_custom_pipeline(mut pipeline CustomPipeline) !
```

### spirv_reflect.v

reflect_vertex_inputs reads the vertex entry point's Input variables, their Location decorations
and scalar/vector types. It is intentionally small: the custom-pipeline contract supports float or
int scalars/vectors at locations 0..7, which covers the supplied vertex layouts. Built-ins and
fragment inputs are ignored. The returned attributes are sorted by location.

```v
pub fn reflect_vertex_inputs(words []u32) ![]PipelineAttribute
```

### pipeline.v

PipelineKind names a pipeline family. The blend mode is part of the cache key, not the kind, so
the 2D batch, transparent 3D and sprites build one pipeline per mode from the same family.

```v
pub enum PipelineKind {
	two_d
	three_d
	transparent
	instanced
	lit
	lit_instanced
	// Alpha-tested variants: same shader, but no back-face culling for leaf cards and flowers.
	lit_masked
	lit_instanced_masked
	sprites
	// SDF glows: additive, no culling, no vertex buffer. `glow` draws world-space billboards in the
	// scene pass, `glow_2d` draws pixel-space ones in the overlay (or scene) pass.
	glow
	glow_2d
	// SDF text: the 2D batch vertex layout and texture binding, with a fragment shader that turns a
	// signed-distance field into sharp antialiased coverage at runtime scale.
	sdf_text
}
```

PipelineAttribute is one reflected vertex attribute: its shader location, vertex binding, format
name and byte offset.

```v
pub struct PipelineAttribute {
pub:
	location u32
	binding  u32
	format   string
	offset   u32
}
```

PipelineReflection is the binding contract a built-in pipeline was created with. It is useful for
tooling and for checking shader/layout drift without exposing Vulkan handles.

```v
pub struct PipelineReflection {
pub:
	kind                PipelineKind
	vertex_bindings     int
	vertex_attributes   []PipelineAttribute
	descriptor_sets     int
	push_constant_bytes u32
}
```

## Streaming and asynchronous uploads

### stream.v

StreamKind names the asset type of a stream job: mesh, texture or buffer.

```v
pub enum StreamKind {
	mesh
	texture
	buffer
}
```

A mesh that finished streaming. Treat it exactly like a MeshHandle: draw with draw_mesh_handle and
release with destroy_mesh.

```v
pub struct StreamedMesh {
pub:
	id     u64
	handle MeshHandle
}
```

A texture that finished streaming. Sample it with set_texture/draw_*_textured and release it with
destroy_texture.

```v
pub struct StreamedTexture {
pub:
	id      u64
	texture Texture
}
```

A buffer whose streamed bytes are on the GPU. The buffer itself was yours already; this only says
the contents are ready, so it is safe to dispatch compute or draw with them.

```v
pub struct StreamedBuffer {
pub:
	id u64
}
```

Progress of the streamer. total counts every job ever enqueued (including cancelled ones), so
progress never runs backwards when a job is dropped.

```v
pub struct StreamStats {
pub:
	queued         int
	in_flight      int
	completed      int
	cancelled      int
	total          int
	ticks          int
	slots_busy     int
	budget_bytes   u64
	bytes_pending  u64
	bytes_uploaded u64
}
```

Returns completed jobs as a fraction of every job ever queued. A fresh streamer reports 1.0, so a
loading bar starts full instead of showing an empty flash.

```v
pub fn (s &StreamStats) progress() f32
```

Reports whether the streamer has nothing queued and nothing in flight. Use it to close a loading
screen or decide that a streaming phase is finished.

```v
pub fn (s &StreamStats) idle() bool
```

What one stream_tick() did. saturated means all three transfer slots were still busy, so the tick
submitted nothing: the caller is uploading faster than the GPU drains and should keep drawing.

```v
pub struct StreamTick {
pub mut:
	completed       int
	submitted       int
	submitted_bytes u64
	queued          int
	in_flight       int
	saturated       bool
}
```

set_stream_budget sets the number of bytes one stream_tick() may stage. Zero selects the
renderer's default budget.

```v
pub fn (mut r Renderer) set_stream_budget(bytes u64) !
```

Returns the byte budget one stream_tick may stage. A zero option means the renderer's default is
in effect, so callers see the real value rather than the raw setting.

```v
pub fn (r &Renderer) stream_budget() u64
```

Queues a mesh for streaming at normal priority. It is the short form of
stream_mesh_with_priority for callers that do not need to reorder assets.

```v
pub fn (mut r Renderer) stream_mesh(mesh Mesh) !u64
```

Queues CPU geometry for a later upload. The mesh is copied, so the caller keeps ownership of its
slices. Returns the stream id used by cancel_stream.

```v
pub fn (mut r Renderer) stream_mesh_with_priority(mesh Mesh, priority int) !u64
```

Queues RGBA8 pixels for streaming with default texture options and normal priority. Use
stream_texture_options when the texture needs mipmaps, another format or a priority.

```v
pub fn (mut r Renderer) stream_texture(width u32, height u32, rgba []u8) !u64
```

Queues RGBA8 (or the selected format's) pixels for a later upload. Validation happens here, so a
wrong byte count fails at enqueue instead of mid-frame.

```v
pub fn (mut r Renderer) stream_texture_options(width u32, height u32, rgba []u8, options TextureOptions, priority int) !u64
```

Queues bytes for an asynchronous copy into a buffer you already own. The buffer needs
buffer_usage_transfer_dst_bit and must outlive the job. pop_streamed_buffer returns the id once the
GPU has the bytes, so a compute dispatch never reads a half-written buffer.

```v
pub fn (mut r Renderer) stream_buffer(destination &Buffer, bytes []u8) !u64
```

Queues an asynchronous copy into an existing buffer at a chosen priority. Use it for compute or
vertex data that should arrive without blocking the frame; the buffer must outlive the job.

```v
pub fn (mut r Renderer) stream_buffer_with_priority(destination &Buffer, bytes []u8, priority int) !u64
```

One budgeted step. Call it outside begin_view, once per frame.

```v
pub fn (mut r Renderer) stream_tick() !StreamTick
```

stream_tick with an explicit byte budget for this step. Never blocks on the GPU.

```v
pub fn (mut r Renderer) stream_tick_budget(budget u64) !StreamTick
```

Drops a queued job, or flags an in-flight one so its GPU objects are freed when its fence signals.
Returns false when the id is unknown or already delivered.

```v
pub fn (mut r Renderer) cancel_stream(id u64) bool
```

Returns the oldest mesh whose upload finished, or none while none is ready. Pop in a loop to hand
completed assets to the scene without a callback.

```v
pub fn (mut r Renderer) pop_streamed_mesh() ?StreamedMesh
```

Returns the oldest texture whose upload finished, or none while none is ready. The caller owns the
returned texture and must destroy it when done.

```v
pub fn (mut r Renderer) pop_streamed_texture() ?StreamedTexture
```

Returns the next buffer whose upload finished, or none while it is still in flight.

```v
pub fn (mut r Renderer) pop_streamed_buffer() ?StreamedBuffer
```

Takes a snapshot of queue depth, in-flight work, completed and cancelled counts, and byte totals.
Use it for loading UI, diagnostics or a budget check without touching streamer internals.

```v
pub fn (r &Renderer) stream_stats() StreamStats
```

Reports whether no jobs are queued and no transfer slot is busy. It is the quick check for a
streamer that has fully drained.

```v
pub fn (r &Renderer) stream_idle() bool
```

### upload_async.v

A mesh upload submitted without waiting for the GPU. The renderer owns the state until destroy, so
dropping a pending upload cannot leak its staging/device buffers or command buffer.

```v
pub struct AsyncMeshUpload {
}
```

Starts a mesh upload and returns before the GPU finishes copying it. Poll pending or call
finish_async_mesh_upload when the handle is needed.

```v
pub fn (mut r Renderer) begin_async_mesh_upload(mesh Mesh) !AsyncMeshUpload
```

The handle is available only after finish_async_mesh_upload waits for the copy fence.

```v
pub fn (upload &AsyncMeshUpload) completed_handle() ?MeshHandle
```

Reports whether the upload's copy fence has not been waited on yet. It is a cheap check for a
loading loop.

```v
pub fn (upload &AsyncMeshUpload) pending() bool
```

Waits for the upload fence, registers the mesh handle and releases transient upload resources. Call
it once before drawing the mesh.

```v
pub fn (mut r Renderer) finish_async_mesh_upload(mut upload AsyncMeshUpload) !MeshHandle
```

Waits for an upload that will not be used and releases its staging/device buffers. It is safe to
call after finish (a completed upload is a no-op).

```v
pub fn (mut r Renderer) cancel_async_mesh_upload(mut upload AsyncMeshUpload) !
```

## Windows, input and cameras

### window_x11.v

key_a is the X11 KeySym for the A key.

```v
pub const key_a = u64(0x61)
```

key_d is the X11 KeySym for the D key.

```v
pub const key_d = u64(0x64)
```

key_s is the X11 KeySym for the S key.

```v
pub const key_s = u64(0x73)
```

key_w is the X11 KeySym for the W key.

```v
pub const key_w = u64(0x77)
```

key_left is the X11 KeySym for the left arrow key.

```v
pub const key_left = u64(0xff51)
```

key_up is the X11 KeySym for the up arrow key.

```v
pub const key_up = u64(0xff52)
```

key_right is the X11 KeySym for the right arrow key.

```v
pub const key_right = u64(0xff53)
```

key_down is the X11 KeySym for the down arrow key.

```v
pub const key_down = u64(0xff54)
```

key_plus is the X11 KeySym for the plus key.

```v
pub const key_plus = u64(0x2b)
```

key_minus is the X11 KeySym for the minus key.

```v
pub const key_minus = u64(0x2d)
```

A small X11 window. The display connection is deliberately not closed on destroy: with the
NVIDIA driver, XCloseDisplay after Vulkan WSI teardown can crash inside libX11, and process exit
closes it anyway.

```v
pub struct Window {
pub mut:
	width  u32
	height u32
}
```

Creates a mapped X11 window with a title and WM_DELETE_WINDOW handling. Use it on Linux desktops;
it fails with a clear message when no X display is available. X11 is off by default; compile
with -d x11 to enable this function. Without -d x11 it returns an error; use create_sdl_window
or a headless renderer instead.

```v
pub fn create_window(title string, width u32, height u32) !Window
```

Returns the window title the caller supplied. SurfaceProvider uses it for diagnostics and window
identification.

```v
pub fn (w &Window) title() string
```

Returns the window's current client size in pixels. The renderer reads this during resize
handling and when it needs the drawable extent.

```v
pub fn (w &Window) size() (u32, u32)
```

Returns the Vulkan instance extensions required for an Xlib surface. Pass them to the instance
before calling create_surface. A build without -d x11 returns an empty list.

```v
pub fn (w &Window) surface_extensions() []string
```

Creates the VK_KHR_xlib_surface for this window. The surface belongs to the instance and must be
destroyed with destroy_surface before the window. A build without -d x11 returns an error.

```v
pub fn (w &Window) create_surface(instance vulkan.Instance) !vulkan.SurfaceKHR
```

Destroys an Xlib Vulkan surface created by this window. Call it after the swapchain is gone and
before destroying the window. It is a no-op without -d x11.

```v
pub fn (w &Window) destroy_surface(instance vulkan.Instance, surface vulkan.SurfaceKHR)
```

Drain close and configure events. Returns false once the window manager asks us to close.
A stub window without -d x11 returns false.

```v
pub fn (mut w Window) poll() bool
```

True while an X11 KeySym is held. Input is polled by poll(), so call this after poll().

```v
pub fn (w &Window) key_down(keysym u64) bool
```

True while a portable Key is held, matching SdlWindow.key_pressed. Poll first.

```v
pub fn (w &Window) key_pressed(key Key) bool
```

Resize the X window and wait for the server to apply it, so the next frame sees the new
surface size. The window manager may still add decorations or clamp to the screen.
A stub window without -d x11 ignores this call.

```v
pub fn (mut w Window) resize(width u32, height u32)
```

Returns true once for each pending resize and clears the flag. The frame loop uses it to recreate
the swapchain only when the size actually changed.

```v
pub fn (mut w Window) take_resize() bool
```

Returns the last left-button press in window pixels, and clears it.

```v
pub fn (mut w Window) take_click() ?[2]int
```

Destroys the X11 window and forgets its handle. The display connection stays open until process
exit because closing it after Vulkan teardown can crash some drivers. A stub window without
-d x11 ignores this call.

```v
pub fn (mut w Window) destroy()
```

### sdl3_window.v

TouchKind is the phase of one finger event.

```v
pub enum TouchKind {
	down
	motion
	up
	cancel
}
```

TouchEvent is one finger event in drawable pixels. id is the SDL finger id, which stays stable
for the whole contact so a game can track several fingers at once.

```v
pub struct TouchEvent {
pub:
	id       int
	kind     TouchKind
	x        f32
	y        f32
	dx       f32
	dy       f32
	pressure f32
}
```

SdlWindow owns an SDL3 window and implements SurfaceProvider. SDL owns the platform surface; the
renderer calls destroy_surface before the window is destroyed.

```v
pub struct SdlWindow {
pub mut:
	width  u32
	height u32
}
```

create_sdl_window creates a Vulkan-capable window. Caller flags are ORed with
SDL_WINDOW_VULKAN; with no flags, the window defaults to resizable and high-DPI.

```v
pub fn create_sdl_window(title string, width u32, height u32, requested_flags ...sdl.WindowFlags) !SdlWindow
```

set_orientation_hint sets SDL's preferred-orientation hint. Call it before SDL is initialized
(before create_sdl_window); SDL reads the hint when it creates the window. Empty clears it.

```v
pub fn set_orientation_hint(value string)
```

Returns the window title the caller supplied. SurfaceProvider uses it for diagnostics and window
identification.

```v
pub fn (w &SdlWindow) title() string
```

Returns the current pixel size of the SDL window. High-DPI displays can make this larger than the
logical size passed to create_sdl_window.

```v
pub fn (w &SdlWindow) size() (u32, u32)
```

Returns the window client size in points. On a high-DPI display this differs from size().

```v
pub fn (w &SdlWindow) logical_size() (u32, u32)
```

Returns the bounds of the display that owns this window. A multi-monitor window uses the display
it is on, not always the primary display. A zero result means SDL could not read the bounds.

```v
pub fn (w &SdlWindow) display_bounds() (u32, u32)
```

Returns the Vulkan instance extensions SDL requires for its surface. Pass them when creating the
instance, then call create_surface.

```v
pub fn (w &SdlWindow) surface_extensions() []string
```

Creates the Vulkan surface SDL uses for this window. The surface belongs to the instance and must
be destroyed with destroy_surface before the SDL window.

```v
pub fn (w &SdlWindow) create_surface(instance vulkan.Instance) !vulkan.SurfaceKHR
```

Destroys a surface created by this SDL window. Call it after the swapchain is gone and before
destroying the window.

```v
pub fn (w &SdlWindow) destroy_surface(instance vulkan.Instance, surface vulkan.SurfaceKHR)
```

Polls SDL events and updates the pixel size used by the renderer. Returns false after a close
request, matching the X11 window's polling contract.

```v
pub fn (mut w SdlWindow) poll() bool
```

clear_close clears the close latch set by a close request, so a frame loop can keep running
when the app cancels the close.

```v
pub fn (mut w SdlWindow) clear_close()
```

suspended reports whether the platform has delivered a background transition that is not yet
matched by a foreground transition.

```v
pub fn (w &SdlWindow) suspended() bool
```

take_resumed returns true once after the app returns to the foreground, even when SDL blocked
the event loop while the app was in the background.

```v
pub fn (w &SdlWindow) take_resumed() bool
```

take_surface_lost returns true once when the platform destroyed the native window surface.
The renderer must rebuild its Vulkan surface and swapchain before drawing again.

```v
pub fn (w &SdlWindow) take_surface_lost() bool
```

Returns true once for each pending pixel-size change and clears the flag. The frame loop uses it
to recreate the swapchain only when the drawable size changed.

```v
pub fn (mut w SdlWindow) take_resize() bool
```

True while a portable Key is held, matching Window.key_pressed. Poll first.

```v
pub fn (w &SdlWindow) key_pressed(key Key) bool
```

take_key_press returns true once for a key-down event since the last call. A press and release
between polls stays visible, so a quick tap is not lost.

```v
pub fn (mut w SdlWindow) take_key_press(key Key) bool
```

Returns the current mouse position in renderer pixels, converted from the last poll's window
coordinates. Raw events are kept so a resize between events cannot skew the result.

```v
pub fn (w &SdlWindow) mouse_position() (f32, f32)
```

focused is true while the window has keyboard focus. A focus-loss event sets it to false and
releases held keys so the game does not see a stuck key when focus returns.

```v
pub fn (w &SdlWindow) focused() bool
```

take_text returns the text typed since the last call and clears it. UTF-8 is preserved.

```v
pub fn (mut w SdlWindow) take_text() string
```

take_wheel returns the wheel motion since the last call and clears it. Positive y scrolls away
from the user; a flipped wheel has already been corrected.

```v
pub fn (mut w SdlWindow) take_wheel() (f32, f32)
```

take_touch_events returns the finger events since the last call and clears the queue.

```v
pub fn (mut w SdlWindow) take_touch_events() []TouchEvent
```

take_mouse_motion returns relative motion in renderer pixels and clears it.

```v
pub fn (mut w SdlWindow) take_mouse_motion() (f32, f32)
```

mouse_down is true while one SDL mouse button is held. Use 1 left, 2 middle and 3 right.

```v
pub fn (w &SdlWindow) mouse_down(button int) bool
```

take_mouse_press returns true once for a button-down event since the last call.

```v
pub fn (mut w SdlWindow) take_mouse_press(button int) bool
```

resize requests a window size in logical pixels and syncs it. The next poll reports the pixel
size so the renderer can recreate the swapchain.

```v
pub fn (mut w SdlWindow) resize(width u32, height u32) !
```

set_fullscreen enters or leaves desktop fullscreen and syncs the window size. The renderer still
recreates the swapchain when its next poll sees the resize.

```v
pub fn (mut w SdlWindow) set_fullscreen(fullscreen bool) !
```

move_window places the window's top-left corner at (x, y) in desktop coordinates.

```v
pub fn (mut w SdlWindow) move_window(x int, y int)
```

is_fullscreen reports the window's fullscreen flag.

```v
pub fn (w &SdlWindow) is_fullscreen() bool
```

display_scale is the window's content scale. 1.0 is a normal display; 2.0 is high-DPI. It
returns 1.0 when SDL has no value yet.

```v
pub fn (w &SdlWindow) display_scale() f32
```

set_cursor_visible shows the cursor and releases any grab.

```v
pub fn (w &SdlWindow) set_cursor_visible()
```

set_cursor_hidden hides the cursor without a grab.

```v
pub fn (w &SdlWindow) set_cursor_hidden()
```

set_cursor_captured hides and grabs the cursor for relative mouse control.

```v
pub fn (w &SdlWindow) set_cursor_captured()
```

set_icon loads a PNG, JPEG, TGA or BMP icon and gives it to the window. SDL copies the pixels
for the window icon, so the temporary surface and decoded bytes are freed here.

```v
pub fn (w &SdlWindow) set_icon(path string) !
```

Returns the last left-button press in renderer pixels, and clears it, like Window.take_click.

```v
pub fn (mut w SdlWindow) take_click() ?[2]int
```

Destroys the SDL window and releases the video subsystem. It is safe to call more than once
because a destroyed window clears its handle.

```v
pub fn (mut w SdlWindow) destroy()
```

### input.v

Key is a small, backend-independent keyboard vocabulary so game code never needs X11 keysyms or SDL
scancodes. Letters are physical, unshifted keys: Key.a is the A key with or without shift held.
Both Window (X11) and SdlWindow answer key_pressed with it after their poll().

```v
pub enum Key {
	a
	b
	c
	d
	e
	f
	g
	h
	i
	j
	k
	l
	m
	n
	o
	p
	q
	r
	s
	t
	u
	v
	w
	x
	y
	z
	digit0
	digit1
	digit2
	digit3
	digit4
	digit5
	digit6
	digit7
	digit8
	digit9
	space
	enter
	escape
	tab
	backspace
	left
	right
	up
	down
	shift
	control
	alt
	minus
	equals
	left_bracket
	right_bracket
	backslash
	semicolon
	apostrophe
	grave
	comma
	period
	slash
	caps_lock
	print_screen
	scroll_lock
	pause
	insert
	home
	page_up
	delete
	end
	page_down
	f1
	f2
	f3
	f4
	f5
	f6
	f7
	f8
	f9
	f10
	f11
	f12
	num_lock
	numpad_divide
	numpad_multiply
	numpad_subtract
	numpad_add
	numpad_enter
	numpad_decimal
	numpad0
	numpad1
	numpad2
	numpad3
	numpad4
	numpad5
	numpad6
	numpad7
	numpad8
	numpad9
}
```

### camera_controller.v

Turntable controls for Camera: A/D or Left/Right orbit, W/S or Up/Down change height, +/- zoom.
Call update after Window.poll so it sees this frame's key state.

```v
pub struct CameraController {
pub mut:
	angle  f32
	height f32
	radius f32
	target [3]f32
	fov_y  f32
	near   f32
	far    f32
}
```

Applies keyboard orbit, height and zoom input to the controller. Call it after Window.poll and
pass the frame's delta time.

```v
pub fn (mut c CameraController) update(window &Window, dt f32)
```

update_sdl applies the same keyboard controls from an SDL window. Call it after SdlWindow.poll
and pass the frame's delta time.

```v
pub fn (mut c CameraController) update_sdl(window &SdlWindow, dt f32)
```

Builds a Camera from the controller's orbit angle, height and radius. The camera looks at the
controller's target with a world-up vector.

```v
pub fn (c &CameraController) camera() Camera
```

## Math

### mathx.v

mat4_identity returns the 4x4 identity matrix.

```v
pub fn mat4_identity() Mat4
```

mat4_mul returns the matrix product a * b: it applies b first, then a.

```v
pub fn mat4_mul(a Mat4, b Mat4) Mat4
```

mat4_translate returns a matrix that translates by x, y and z.

```v
pub fn mat4_translate(x f32, y f32, z f32) Mat4
```

mat4_scale returns a matrix that scales by x, y and z.

```v
pub fn mat4_scale(x f32, y f32, z f32) Mat4
```

mat4_rotate_x returns a rotation around the X axis by radians.

```v
pub fn mat4_rotate_x(radians f32) Mat4
```

mat4_rotate_y returns a rotation around the Y axis by radians.

```v
pub fn mat4_rotate_y(radians f32) Mat4
```

Vulkan clip space: y down, depth 0 at the near plane and 1 at the far plane. The camera looks down
-Z in view space, so this maps z = -near to 0 and z = -far to 1.

```v
pub fn mat4_perspective(fov_y_radians f32, aspect f32, near f32, far f32) Mat4
```

mat4_look_at returns a view matrix from eye toward target, with up as the up direction.

```v
pub fn mat4_look_at(eye [3]f32, target [3]f32, up [3]f32) Mat4
```

Vulkan orthographic projection: x/y span the given bounds and depth maps near to 0, far to 1.
The light view looks down -Z, so callers pass positive near/far distances.

```v
pub fn mat4_ortho(left f32, right f32, bottom f32, top f32, near f32, far f32) Mat4
```

A reusable perspective camera. view() and projection(aspect) are ready for mathx.mat4_mul.

```v
pub struct Camera {
pub mut:
	eye    [3]f32
	target [3]f32
	up     [3]f32
	fov_y  f32
	near   f32
	far    f32
}
```

view returns the camera's view matrix from eye, target and up.

```v
pub fn (c &Camera) view() Mat4
```

projection returns the camera's perspective projection matrix for the given aspect ratio.

```v
pub fn (c &Camera) projection(aspect f32) Mat4
```

## Metrics and diagnostics

### metrics.v

Budget used to count slow frames when the application does not set one. The default is one frame
at 60 Hz.

```v
pub const default_frame_budget_ms = f32(16.6667)
```

FrameTiming is a snapshot of the renderer's built-in frame meter. Every presented window frame and
every offscreen target frame feeds it:
  * fps is the uncapped rate implied by the frame's own work - the larger of the CPU record time and
    the GPU time - so an example paced to 60 Hz still reports the headroom it has;
  * presented_fps, avg_ms and the percentiles come from the interval between frame starts, so they
    include pacing and present waiting and describe what the display actually shows;
  * cpu_* is the time spent building and recording the frame, before submit/present;
  * gpu_* is the previous frame's timestamp pair when the device supports timestamps.

```v
pub struct FrameTiming {
pub:
	budget_ms         f32
	frames            int
	fps               f32
	presented_fps     f32
	cost_avg_ms       f32
	cost_p95_ms       f32
	avg_ms            f32
	min_ms            f32
	max_ms            f32
	p50_ms            f32
	p95_ms            f32
	p99_ms            f32
	cpu_avg_ms        f32
	cpu_p95_ms        f32
	gpu_avg_ms        f32
	gpu_p95_ms        f32
	gpu_available     bool
	slow_frames       int
	total_frames      u64
	total_slow_frames u64
}
```

DeviceMemoryStats describes every VkDeviceMemory allocation the renderer has made. The renderer
funnels all of its device allocations (swapchain images, depth buffers, textures, render targets,
shadow maps, buffer blocks) through GpuDevice.allocate_memory, so these counters cover the real
footprint and a leak shows up as live_allocations/live_bytes that never fall back.

```v
pub struct DeviceMemoryStats {
pub:
	live_allocations  int
	live_bytes        u64
	peak_allocations  int
	peak_bytes        u64
	total_allocations u64
	total_bytes       u64
	freed_allocations u64
}
```

Everything the renderer knows about where time and memory went. HUDs and automated benchmarks can
read one struct instead of each subsystem separately.

```v
pub struct RendererMetrics {
pub:
	timing           FrameTiming
	memory           DeviceMemoryStats
	buffers          BufferAllocatorStats
	staging          StagingStats
	frame            FrameStats
	resources        int
	deferred_buffers int
	stream_enqueued  int
	stream_completed int
	stream_cancelled int
	stream_bytes     u64
	// custom holds the numbers the application reports with set_metric/add_metric, sorted by name.
	custom []CustomMetric
}
```

A developer-defined number carried alongside the renderer's own metrics. Use counters for events
(draws skipped, chunks loaded) and gauges for current state (visible units, queued jobs).

```v
pub struct CustomMetric {
pub:
	name  string
	value f64
}
```

Records a named value. It replaces any value with the same name, so a gauge can be set every frame.

```v
pub fn (mut r Renderer) set_metric(name string, value f64)
```

Adds to a named counter, creating it at zero first. Use this for events that accumulate.

```v
pub fn (mut r Renderer) add_metric(name string, delta f64)
```

Returns the current value of one custom metric, or zero when it has never been set.

```v
pub fn (r &Renderer) metric(name string) f64
```

Returns the renderer's frame meter snapshot: cadence, cost, CPU/GPU percentiles and slow-frame
counts. Use it for HUDs and benchmark reports.

```v
pub fn (r &Renderer) frame_timing() FrameTiming
```

Sets the threshold that counts a frame as slow. It does not pace or cap the frame rate; use
RendererOptions.target_fps or set_target_fps for that. The default is 16.67 ms.

```v
pub fn (mut r Renderer) set_slow_frame_threshold(ms f32) !
```

Kept for existing callers. Prefer set_slow_frame_threshold, which says what the number does.

```v
pub fn (mut r Renderer) set_frame_budget(ms f32) !
```

Clears the rolling window and cumulative counters. Benchmarks call this between phases so a fast
phase is not hidden by a slow warm-up.

```v
pub fn (mut r Renderer) reset_frame_timing()
```

Returns device-memory allocation counters for this renderer. Live bytes that never fall back show a
leak; peak bytes show the high-water mark.

```v
pub fn (r &Renderer) memory_stats() DeviceMemoryStats
```

Collects timing, device memory, buffer and staging stats, frame counters, stream counters and
custom metrics into one struct. Use it for a HUD or a single benchmark report.

```v
pub fn (r &Renderer) metrics() RendererMetrics
```

### diagnostics.v

A validation message with the layer's stable message id separated from its prose. Keeping the id
makes logs and test expectations stable across driver wording changes; an empty id_name means the
layer did not provide one.

```v
pub struct ValidationMessage {
pub:
	severity  string
	id_name   string
	id_number i32
	message   string
}
```

TimerScope is the start record returned by begin_timer. Pass it to end_timer to store the elapsed
milliseconds under its name.

```v
pub struct TimerScope {
pub:
	name  string
	start time.Time
}
```

Starts a named CPU timer. Pair it with end_timer; the renderer stores the result under the same
name for timer_ms.

```v
pub fn (mut r Renderer) begin_timer(name string) TimerScope
```

Stops a timer started by begin_timer and stores its elapsed milliseconds. It also writes the value
to the debug log in a V debug build.

```v
pub fn (mut r Renderer) end_timer(scope TimerScope) f32
```

Returns the last recorded time for a named timer, or -1 when the name was never timed.

```v
pub fn (r &Renderer) timer_ms(name string) f32
```

Begins a debug-utils label on the active command buffer. It is a no-op when the instance does not
expose VK_EXT_debug_utils; end_debug_label still balances the call.

```v
pub fn (mut r Renderer) begin_debug_label(name string) !
```

Ends the most recent debug-utils label on the active command buffer. It rejects an unmatched end
and balances begin_debug_label.

```v
pub fn (mut r Renderer) end_debug_label() !
```

Returns a copy of the validation messages collected so far. Tests use it to assert that a clean
frame produced no warnings or errors.

```v
pub fn (r &Renderer) validation_messages() []ValidationMessage
```
