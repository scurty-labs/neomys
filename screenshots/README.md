# Neomys screenshot gallery

A visual tour of every Neomys example, captured from the current tree. Windowed examples run on a
private Xvfb display with software Vulkan; the headless examples keep their frame or terminal output.

<p align="center"><img src="contact-examples.png" width="920" alt="Contact sheet of all Neomys examples"></p>

Run any example from `shrew/neomys/` with `./scripts/run_example.sh NAME`. The `nature-scene` and
`ship` showcase examples also need the sibling `neomys-examples/` assets in the full repository checkout.
Regenerate this folder with `./scripts/capture_gallery.sh` from `shrew/neomys/`.

## Basics

Minimal starting points: clear, SDL3, 2D shapes, a batching grid, 3D cubes, text, font quality and device listing.

### Clear

<a href="examples/clear.png"><img src="examples/clear.png" width="720" alt="Clear screenshot"></a>

The smallest windowed program: create an SDL3 window and renderer, clear the view to a deep indigo color and present one frame at a time. No draws, no HUD, no extra state.

**Run:** `./scripts/run_example.sh clear`

### SDL3 clear

<a href="examples/sdl_clear.png"><img src="examples/sdl_clear.png" width="720" alt="SDL3 clear screenshot"></a>

A clear-only frame that creates its SDL3 window directly with explicit resizable and high-pixel-density flags, then renders through the SurfaceProvider interface.

**Run:** `./scripts/run_example.sh sdl_clear`

### Triangle

<a href="examples/triangle.png"><img src="examples/triangle.png" width="720" alt="Triangle screenshot"></a>

A translucent 2D rectangle and a layered warm triangle sharing one 2D batch, with a glass-style HUD title.

**Run:** `./scripts/run_example.sh triangle`

### Quad batch

<a href="examples/quad_batch.png"><img src="examples/quad_batch.png" width="720" alt="Quad batch screenshot"></a>

Forty-eight by thirty animated tiles in one batch and one indexed draw. A travelling wave moves a teal, violet and coral palette across the grid.

**Run:** `./scripts/run_example.sh quad_batch`

### Rotating cubes

<a href="examples/rotating_cubes.png"><img src="examples/rotating_cubes.png" width="720" alt="Rotating cubes screenshot"></a>

Five colored cubes orbit on a ring, each with its own slow spin. The depth buffer resolves occlusion between them.

**Run:** `./scripts/run_example.sh rotating_cubes`

### Text specimen

<a href="examples/text.png"><img src="examples/text.png" width="720" alt="Text specimen screenshot"></a>

A type and color specimen using the bundled DejaVu Sans face: a pulsing display title, uppercase, lowercase, digits, punctuation and a row of palette swatches.

**Run:** `./scripts/run_example.sh text`

### Font quality

<a href="examples/font_quality.png"><img src="examples/font_quality.png" width="720" alt="Font quality screenshot"></a>

An antialiased font quality sheet: dynamic SDF text from small HUD sizes to large display sizes, a live scale swatch, a fixed-bitmap comparison, atlas details and a measured draw-cost comparison against the bitmap path.

**Run:** `./scripts/run_example.sh font_quality`

### Enumerate

<a href="examples/enumerate.png"><img src="examples/enumerate.png" width="720" alt="Enumerate screenshot"></a>

A headless Vulkan device report using the raw bindings: loader version, instance extensions, physical devices, queue families and memory heaps.

**Run:** `./scripts/run_example.sh enumerate`

## Rendering

Meshes, instancing, transparency, textures, render targets, split views, picking, MSAA, diagnostics and screenshots.

### Render to texture

<a href="examples/render_to_texture.png"><img src="examples/render_to_texture.png" width="720" alt="Render to texture screenshot"></a>

A 3D scene is rendered into an offscreen target and then sampled as a textured rectangle in the window, with a border and readable HUD.

**Run:** `./scripts/run_example.sh render_to_texture`

### Split view

<a href="examples/split_view.png"><img src="examples/split_view.png" width="720" alt="Split view screenshot"></a>

One scene rendered into two targets from two cameras and two key lights, warm on the left and cool on the right, then composited side by side.

**Run:** `./scripts/run_example.sh split_view`

### Object-ID picking

<a href="examples/picking.png"><img src="examples/picking.png" width="720" alt="Object-ID picking screenshot"></a>

Four colored cubes bob and spin. Clicking renders flat object IDs to an offscreen target and reads one pixel to highlight the picked cube.

**Run:** `./scripts/run_example.sh picking`

### Textured cubes

<a href="examples/textured_cubes.png"><img src="examples/textured_cubes.png" width="720" alt="Textured cubes screenshot"></a>

Three cubes sample a generated 64x64 atlas with rich coral, teal, violet and gold quadrant patterns on every face.

**Run:** `./scripts/run_example.sh textured_cubes`

### Instanced cubes

<a href="examples/instanced_cubes.png"><img src="examples/instanced_cubes.png" width="720" alt="Instanced cubes screenshot"></a>

An 8x8x8 grid of 512 pastel cubes drawn with one instanced call; transforms and tints live in the frame instance buffer.

**Run:** `./scripts/run_example.sh instanced_cubes`

### Lit cubes

<a href="examples/lit_cubes.png"><img src="examples/lit_cubes.png" width="720" alt="Lit cubes screenshot"></a>

The same 512-cube grid with per-face normals and a warm directional light, shaded by the lit pipeline in one instanced draw.

**Run:** `./scripts/run_example.sh lit_cubes`

### Transparent cubes

<a href="examples/transparent_cubes.png"><img src="examples/transparent_cubes.png" width="720" alt="Transparent cubes screenshot"></a>

Six faceted glass cubes orbit a warm golden core. The renderer sorts them back to front and blends them over the opaque layer so each layer stays distinct.

**Run:** `./scripts/run_example.sh transparent_cubes`

### Indirect cubes

<a href="examples/indirect_cubes.png"><img src="examples/indirect_cubes.png" width="720" alt="Indirect cubes screenshot"></a>

A 512-cube grid split into four Vulkan indirect draw records and issued with one indexed-indirect call.

**Run:** `./scripts/run_example.sh indirect_cubes`

### Sprite instances

<a href="examples/sprite_instances.png"><img src="examples/sprite_instances.png" width="720" alt="Sprite instances screenshot"></a>

A 16x16 grid of 256 tinted checker sprites drawn with one instanced call, each with its own pixel-space transform and tint.

**Run:** `./scripts/run_example.sh sprite_instances`

### MSAA comparison

<a href="examples/msaa_scene.png"><img src="examples/msaa_scene.png" width="720" alt="MSAA comparison screenshot"></a>

The same spinning cubes rendered into a single-sample target and a 4x MSAA target, shown side by side so the smoother edges are easy to compare.

**Run:** `./scripts/run_example.sh msaa_scene`

### Diagnostics HUD

<a href="examples/diagnostics_hud.png"><img src="examples/diagnostics_hud.png" width="720" alt="Diagnostics HUD screenshot"></a>

An animated cube scene with a clean diagnostics overlay: frame timing, CPU scopes, draw statistics, validation messages, memory and budget bars.

**Run:** `./scripts/run_example.sh diagnostics_hud`

### Headless screenshot

<a href="examples/screenshot.png"><img src="examples/screenshot.png" width="720" alt="Headless screenshot screenshot"></a>

A windowless renderer draws a small 3D scene and HUD overlay into an offscreen target, reads it back and writes a PPM file.

**Run:** `./scripts/run_example.sh screenshot`

## Lighting

PBR lighting, coloured spot lights with SDF glows, global illumination and depth SSAO.

### Lighting lab

<a href="examples/lighting.png"><img src="examples/lighting.png" width="720" alt="Lighting lab screenshot"></a>

A single tour of the lighting model: shadowed sun, warm and cool point lights, sweeping and rim spots, fog, sky, SSAO and alpha-tested foliage.

**Run:** `./scripts/run_example.sh lighting`

### Colored lights

<a href="examples/colored_lights.png"><img src="examples/colored_lights.png" width="720" alt="Colored lights screenshot"></a>

Red, green and blue spot lights orbit three cubes, each casting its own shadow-atlas tile and drawing a soft SDF glow with its own shape and intensity.

**Run:** `./scripts/run_example.sh colored_lights`

### GI room

<a href="examples/gi_room.png"><img src="examples/gi_room.png" width="720" alt="GI room screenshot"></a>

A classic Cornell-style room with a cube and sphere lit by a warm ceiling lamp. Press G to toggle global illumination and I to inspect indirect light.

**Run:** `./scripts/run_example.sh gi_room`

### Depth SSAO

<a href="examples/ssao.png"><img src="examples/ssao.png" width="720" alt="Depth SSAO screenshot"></a>

A twilight scene with five pastel cubes rendered into an offscreen target, then multiplied by a 24-tap screen-space ambient occlusion pass and composited with a border and HUD.

**Run:** `./scripts/run_example.sh ssao`

## Shadows

Shadow maps, a moving spot shadow atlas and alpha-tested foliage shadows.

### Shadow cubes

<a href="examples/shadow_cubes.png"><img src="examples/shadow_cubes.png" width="720" alt="Shadow cubes screenshot"></a>

A 216-cube grid lit by a warm directional sun, rendered into a depth map and shaded with dynamic shadows.

**Run:** `./scripts/run_example.sh shadow_cubes`

### Dynamic spot shadows

<a href="examples/dynamic_shadows.png"><img src="examples/dynamic_shadows.png" width="720" alt="Dynamic spot shadows screenshot"></a>

A yard of coloured cubes on a floor under a spot light that follows a figure-8 path. Its 1024px shadow tile is rebuilt every frame with a dim cool fill.

**Run:** `./scripts/run_example.sh dynamic_shadows`

### Tree and bush shadows

<a href="examples/tree_shadows.png"><img src="examples/tree_shadows.png" width="720" alt="Tree and bush shadows screenshot"></a>

Nature-kit tree and flowering bush on a grass floor. Alpha-tested leaf cards cast detailed shadows while an orthographic sun shadow map updates each frame.

**Run:** `./scripts/run_example.sh tree_shadows`

## Compute

GPU-driven transforms, render graph particles, culling and indirect draws.

### Compute particles

<a href="examples/compute_particles.png"><img src="examples/compute_particles.png" width="720" alt="Compute particles screenshot"></a>

A compute shader writes 1024 cube transforms into a storage buffer that feeds an instanced draw directly, with no per-frame CPU instance upload.

**Run:** `./scripts/run_example.sh compute_particles`

### Graph particles

<a href="examples/graph_particles.png"><img src="examples/graph_particles.png" width="720" alt="Graph particles screenshot"></a>

A render graph seeds, updates and draws a 1024-particle field. The HUD reports the compiled pass order, transient aliases and recorded barriers.

**Run:** `./scripts/run_example.sh graph_particles`

### GPU culling

<a href="examples/gpu_culled_cubes.png"><img src="examples/gpu_culled_cubes.png" width="720" alt="GPU culling screenshot"></a>

Eight thousand cubes are frustum-culled by a compute pass that compacts visible instances into indirect draw commands, then drawn with one indirect-count call.

**Run:** `./scripts/run_example.sh gpu_culled_cubes`

## Shaders

Custom SPIR-V pipelines: plasma, Mandelbrot and a ray-marched black hole.

### Custom shader

<a href="examples/custom_shader.png"><img src="examples/custom_shader.png" width="720" alt="Custom shader screenshot"></a>

A user-authored vertex and fragment SPIR-V pipeline draws a fullscreen animated plasma; the HUD explains the push-constant inputs.

**Run:** `./scripts/run_example.sh custom_shader`

### Mandelbrot set

<a href="examples/mandelbrot.png"><img src="examples/mandelbrot.png" width="720" alt="Mandelbrot set screenshot"></a>

A fragment shader iterates the Mandelbrot set with a smooth palette and automatically dives into a deep valley. Arrow keys zoom and pan, R restarts the tour.

**Run:** `./scripts/run_example.sh mandelbrot`

### Black hole

<a href="examples/blackhole.png"><img src="examples/blackhole.png" width="720" alt="Black hole screenshot"></a>

A per-pixel Schwarzschild black hole with gravitational lensing, a photon ring, Doppler-beamed accretion disk and a procedural sky. Left/Right or A/D orbit, Up/Down change inclination, +/- or W/S change distance, Space toggles auto orbit, R resets and H hides the HUD.

**Run:** `./scripts/run_example.sh blackhole`

## PBR and showcase

Materials, streaming textures, the glTF ship viewer and the full stylized nature scene.

### Model viewer

<a href="examples/model_viewer.png"><img src="examples/model_viewer.png" width="720" alt="Model viewer screenshot"></a>

Loads the bundled UV sphere OBJ and renders it with a warm pearl PBR material, key and fill lights and a procedural twilight sky. The sphere turns slowly; A/D orbit, W/S change height and +/- zoom.

**Run:** `./scripts/run_example.sh model_viewer`

### Streaming assets

<a href="examples/streaming_assets.png"><img src="examples/streaming_assets.png" width="720" alt="Streaming assets screenshot"></a>

A 10x6 grid of cubes whose bright ring textures stream in under a fixed per-frame budget. The HUD shows queue depth, transfer slots, progress and completion.

**Run:** `./scripts/run_example.sh streaming_assets`

### Ship viewer

<a href="examples/ship.png"><img src="examples/ship.png" width="720" alt="Ship viewer screenshot"></a>

Loads the compressed glTF ship, uploads its embedded textures and PBR materials, and views it with an orbiting camera. A/D orbit, +/- zoom, Space pauses.

**Run:** `./scripts/run_example.sh ship`

### Stylized nature

<a href="examples/nature-scene.png"><img src="examples/nature-scene.png" width="720" alt="Stylized nature screenshot"></a>

The full showcase: a stylized forest valley with instanced trees, foliage wind sway and shadows, soft sky, fog, SSAO and an autonomous camera loop.

**Run:** `./scripts/run_example.sh nature-scene`

## Benchmarks

Measurement programs for instancing, scene workload and headless readback.

### Instancing benchmark

<a href="examples/instancing_bench.png"><img src="examples/instancing_bench.png" width="720" alt="Instancing benchmark screenshot"></a>

An A/B timing benchmark comparing 512 individual draw calls with one instanced draw over the same cube grid and scene.

**Run:** `./scripts/run_example.sh instancing_bench`

### Performance audit

<a href="examples/perf_audit.png"><img src="examples/perf_audit.png" width="720" alt="Performance audit screenshot"></a>

A multi-scenario benchmark (lit, instanced, shadowed and more) that prints frame timing and GPU cost for each path.

**Run:** `./scripts/run_example.sh perf_audit`

### Offscreen benchmark

<a href="examples/offscreen_bench.png"><img src="examples/offscreen_bench.png" width="720" alt="Offscreen benchmark screenshot"></a>

A headless benchmark that renders rotating cubes and an overlay strip into a 640x360 target with full submit, wait and readback cost each frame.

**Run:** `./scripts/run_example.sh offscreen_bench`

## Test visuals

The test suite can also save its visual readbacks. These are diagnostic images from individual
rendering tests, not example screens.

| Test visual | Screenshot |
| --- | --- |
| `alpha` | [PNG](tests/alpha.png) |
| `asset_manager` | [PNG](tests/asset_manager.png) |
| `async_streaming` | [PNG](tests/async_streaming.png) |
| `atlas` | [PNG](tests/atlas.png) |
| `billboard_batch` | [PNG](tests/billboard_batch.png) |
| `blend` | [PNG](tests/blend.png) |
| `blend_window` | [PNG](tests/blend_window.png) |
| `capture` | [PNG](tests/capture.png) |
| `colored_lights` | [PNG](tests/colored_lights.png) |
| `cull` | [PNG](tests/cull.png) |
| `custom_instanced` | [PNG](tests/custom_instanced.png) |
| `custom_window` | [PNG](tests/custom_window.png) |
| `device_frame` | [PNG](tests/device_frame.png) |
| `font_atlas` | [PNG](tests/font_atlas.png) |
| `frame_batch` | [PNG](tests/frame_batch.png) |
| `frame_budget` | [PNG](tests/frame_budget.png) |
| `gi_pbr` | [PNG](tests/gi_pbr.png) |
| `glow_sdf` | [PNG](tests/glow_sdf.png) |
| `gltf` | [PNG](tests/gltf.png) |
| `golden` | [PNG](tests/golden.png) |
| `gpu_pass_timing` | [PNG](tests/gpu_pass_timing.png) |
| `ktx2` | [PNG](tests/ktx2.png) |
| `lighting` | [PNG](tests/lighting.png) |
| `lights_past_96` | [PNG](tests/lights_past_96.png) |
| `lit_spot_shadow` | [PNG](tests/lit_spot_shadow.png) |
| `material_shader` | [PNG](tests/material_shader.png) |
| `nature_assets` | [PNG](tests/nature_assets.png) |
| `pbr` | [PNG](tests/pbr.png) |
| `pbr_blend_sort` | [PNG](tests/pbr_blend_sort.png) |
| `pbr_environment` | [PNG](tests/pbr_environment.png) |
| `pbr_growth` | [PNG](tests/pbr_growth.png) |
| `pbr_instanced` | [PNG](tests/pbr_instanced.png) |
| `pbr_instanced_blend` | [PNG](tests/pbr_instanced_blend.png) |
| `pbr_ldr_window` | [PNG](tests/pbr_ldr_window.png) |
| `pbr_maps` | [PNG](tests/pbr_maps.png) |
| `pbr_one_slot` | [PNG](tests/pbr_one_slot.png) |
| `pbr_perf` | [PNG](tests/pbr_perf.png) |
| `pbr_pipeline_cache` | [PNG](tests/pbr_pipeline_cache.png) |
| `pbr_window` | [PNG](tests/pbr_window.png) |
| `pixels` | [PNG](tests/pixels.png) |
| `post_chain` | [PNG](tests/post_chain.png) |
| `render_options` | [PNG](tests/render_options.png) |
| `renderer_features` | [PNG](tests/renderer_features.png) |
| `renderer_features_window` | [PNG](tests/renderer_features_window.png) |
| `shadow_atlas` | [PNG](tests/shadow_atlas.png) |
| `shadow_masked` | [PNG](tests/shadow_masked.png) |
| `shadow_wind` | [PNG](tests/shadow_wind.png) |
| `shared_device` | [PNG](tests/shared_device.png) |
| `ship_gltf` | [PNG](tests/ship_gltf.png) |
| `sprite_batches` | [PNG](tests/sprite_batches.png) |
| `sprite_material` | [PNG](tests/sprite_material.png) |
| `sprite_material_params` | [PNG](tests/sprite_material_params.png) |
| `sprite_window` | [PNG](tests/sprite_window.png) |
| `ssao` | [PNG](tests/ssao.png) |
| `ssao_hdr_tonemap` | [PNG](tests/ssao_hdr_tonemap.png) |
| `ssao_ibl` | [PNG](tests/ssao_ibl.png) |
| `ssao_moving` | [PNG](tests/ssao_moving.png) |
| `ssao_window` | [PNG](tests/ssao_window.png) |
| `staging` | [PNG](tests/staging.png) |
| `state_mix` | [PNG](tests/state_mix.png) |
| `target_growth` | [PNG](tests/target_growth.png) |
| `target_window_timing` | [PNG](tests/target_window_timing.png) |
| `texture_formats` | [PNG](tests/texture_formats.png) |
| `thread_contract` | [PNG](tests/thread_contract.png) |
| `tiles` | [PNG](tests/tiles.png) |
| `upload_batch` | [PNG](tests/upload_batch.png) |
| `views` | [PNG](tests/views.png) |
| `visual-compute` | [PNG](tests/visual-compute.png) |
| `visual-custom` | [PNG](tests/visual-custom.png) |
| `visual-instancing` | [PNG](tests/visual-instancing.png) |
| `visual-msaa` | [PNG](tests/visual-msaa.png) |
| `visual-render_target` | [PNG](tests/visual-render_target.png) |
| `visual-sprites` | [PNG](tests/visual-sprites.png) |
| `visual-text` | [PNG](tests/visual-text.png) |
| `visual-textures` | [PNG](tests/visual-textures.png) |
| `visual` | [PNG](tests/visual.png) |

Assertion-only tests, clear-only setup frames and tests without a draw have no image here.
Run `shrew/neomys/scripts/test.sh` for their pass/fail result.
