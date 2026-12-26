# 05 — Lighting, shadows, sky and SSAO

> **What it is.** The lit path adds normals and typed directional, point and spot lights to
> geometry, an ambient term, distance fog, shadow maps (a single map, or one atlas tile per casting
> light), a procedural sky, and optional screen-space ambient occlusion. It is a different vertex
> layout and a different pipeline family from the unlit path, so nothing about `draw_mesh` changes
> shape.

## What it does

### The lighting model

The lit fragment shader evaluates every light in the scene's `SceneLights` storage buffer; the list
grows without a fixed count:

* **directional** — direction, colour, intensity; no attenuation;
* **point** — position, colour, intensity, range (linear-ish falloff to the range edge);
* **spot** — position, direction, colour, intensity, range, inner/outer cone as half-angles in
  degrees.

`color` is linear RGB and does the same job for every kind: it multiplies the intensity and tints
both the diffuse and the specular response, so a red lamp on a white floor leaves a red pool instead
of a white one, and a blue fill makes the shaded side cool. Components may exceed `1.0` for a
brighter or more saturated emitter (the intensity is the knob for brightness); negative or NaN
components are rejected by `set_lights` and friends. Lights add, so overlapping red and green pools
read yellow, each keeping its own tint while the others stay neutral. The same field drives lit and
PBR draws, and `set_light(dir, color)` keeps the legacy single directional light colored.

`view.set_light_culling(true)` builds 128 px 2D tiles before the scene pass. A directional light
enters every tile, and each local light enters every tile its range reaches. The tile count and each
tile's light list live in a storage buffer and grow with the view; there is no per-tile entry cap and
no full-table fallback. `Renderer.light_tile_stats()` reports total tiles, the fullest tile's light
count, and a third value kept at zero for compatibility.

`Light.units` defaults to `.arbitrary`; `.lux` (directional) and `.candela` (point/spot) are
converted by the renderer (100,000 lux and 1,000 cd both map to arbitrary intensity 1.0).
`ev100_for_lux()` and `ev100_for_candela()` return the exposure that keeps a physically measured
light at the same brightness as the arbitrary reference: 100,000 lux or 1,000 cd is EV100 0. The CPU
readback and GPU tonemap share `exposure = 1 / (1.2 * 2^EV100)`.

Plus:

* a visible halo on any positioned light that sets `glow`, drawn with `renderer.draw_light_glows`;
* an ambient colour (`view.set_ambient`);
* distance fog (`view.set_fog(color, density, start_distance)`);
* an alpha-test cutoff for masked geometry (`view.set_alpha_cutoff`);
* shadow darkening for lights flagged `casts_shadow` (a single map is shared by casting directional
  lights, so mark one; an atlas shadows every flagged spot/point light and the sun —
  `view.set_shadow_options(bias, offset, darkness)`, `view.set_shadow_softness(softness)` and
  `view.set_shadow_color_strength(strength)`);
* the sky pass, drawn first with depth test and write disabled, so geometry always draws over it.

All of this state belongs to the **view**: a new `View` starts from the defaults and a view that
renders lit geometry must be configured, even if another view in the same process already was.

```mermaid
flowchart LR
  subgraph Input["Per frame uniforms"]
    L["lights storage buffer<br/>pos, dir, colour, cone"]
    A["ambient"]
    F["fog"]
    S["shadow matrix<br/>+ options"]
    C["camera position"]
  end
  subgraph Frag["Lit fragment"]
    N["normal"]
    D["light accumulation"]
    O["alpha test"]
    FG["fog mix"]
  end
  L --> D
  A --> D
  N --> D
  O --> D
  S --> D
  D --> FG
  F --> FG
  C --> FG

  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef runtime fill:#DCFCE7,stroke:#16A34A,color:#14532D;
  classDef data fill:#FEF3C7,stroke:#D97706,color:#78350F;
  class L,A,F,S,C control;
  class Frag runtime;
  class Input data;
```

### Materials: `LitVertex` and `LitMesh`

```v
pub struct LitVertex {
pub mut:
	pos    [3]f32
	color  [4]f32
	uv     [2]f32
	normal [3]f32
}
```

`cube_lit_mesh()` gives a ready cube with per-face normals; `load_obj` / `load_obj_model` produce
`LitMesh` parts from files. `upload_lit_mesh` validates and uploads once, exactly like
`upload_mesh`.

The vertex colour multiplies the fragment's albedo; tint an instance to vary colour without new
geometry.

### Drawing lit geometry

```v
renderer.draw_lit_handle(cube, model, view_projection)!                       // white texture
renderer.draw_lit_handle_textured(cube, model, view_projection, &tex)!        // texture
renderer.draw_lit_instanced_handle(cube, view_projection, instances)!
renderer.draw_lit_instanced_handle_textured(cube, view_projection, &tex, instances)!
renderer.draw_lit_handle_textured_masked(cube, model, vp, &leaf_atlas)!       // alpha test
renderer.draw_lit_instanced_handle_textured_masked(cube, vp, &leaf_atlas, instances)!
```

Unlike the unlit calls, lit draws take **`model` and `view_projection` separately**. The shader
computes `world = vec4(pos,1) * model`, then `clip = world * view_projection`, so the normal can be
transformed by the model matrix.

### Shadows

```v
mut shadow := renderer.create_shadow_map(1024)!   // 1..8192
defer {
	renderer.destroy_shadow_map(mut shadow) or {}
}

// Build a camera from the light:
light_projection := neomys.mat4_perspective(f32(math.radians(55)), 1.0, 0.1, 30.0)
light_view := neomys.mat4_look_at(light_eye, [f32(0.0), 0.0, 0.0]!, [f32(0.0), 1.0, 0.0]!)

// Before begin_view: record and submit the depth pass without waiting.
renderer.render_shadow_map(mut view, mut shadow,
	neomys.mat4_mul(light_projection, light_view), cube, instances)!

// Or several meshes into the same map:
renderer.render_shadow_map_batch(mut view, mut shadow, light_vp, [
	neomys.ShadowCaster{ mesh: trunk, instances: trunks },
	neomys.ShadowCaster{ mesh: canopy, instances: canopies },
])!

renderer.use_shadow_map(mut view, shadow)!   // makes it the active source for lit draws
```

The submission is asynchronous: `render_shadow_map` returns immediately, the next frame samples the
finished map (queue order guarantees completion), and the shadow command buffer is reaped on the next
update. `use_shadow_map` copies the map's light matrix into the view's scene and makes the map that
view's shadow source. The binding is per-view: it stays on `view` from frame to frame, while another
view keeps its own map or the default 1x1 texture.

A view that samples a single `ShadowMap` has **one** light matrix, and the lit fragment shader
applies that map to every casting directional light (`kind == 0 && params.z > 0.5`), so mark exactly
one directional light. Spot and point lights have no shadow in the single-map path: give the view a
`ShadowAtlas` instead, where every casting light gets its own tile and the lit shader looks up that
light's own matrix (see [Cascaded and per-light shadows](#cascaded-and-per-light-shadows)). A single
map per view keeps the forest-sized depth pass affordable.

#### Masked casters

Opaque geometry casts the silhouette of its triangles. Alpha-cutout geometry — leaf cards, grass,
flowers — would instead cast its full quads, so such a caster opts into the alpha-tested, two-sided
shadow pipeline:

```v
renderer.render_shadow_map_batch(mut view, mut shadow, light_vp, [
	neomys.ShadowCaster{ mesh: trunk, instances: trunks },
	neomys.ShadowCaster{
		mesh:      canopy
		instances: canopies
		masked:    true
		texture:   &leaf_texture
		cutoff:    0.42 // the same value the lit masked pipeline uses
	},
])!
```

Masked casters are drawn with culling disabled: a leaf card is a single-sided quad, so only the cards
facing the light would survive a culled pass and the canopy shadow would thin out or vanish as the
light moves. Each fragment samples the caster's texture and is discarded below `cutoff`, writing only
the depth of the opaque texels. The texture is sampled through the same descriptor layout as lit
draws, so it must be a texture created by the same renderer. `texture` is optional, but a masked
caster without one (or with a destroyed/stale handle) fails the call instead of silently casting a
solid quad. The single-mesh `render_shadow_map` has no caster flags; use the batch form for masked
geometry. Both the single map and the atlas honour the flags.

#### Swaying foliage

A caster drawn by a vertex-swaying lit pipeline needs a shadow that follows the motion, or the grass
shadow stands in the rest pose while the grass moves. Such a caster sets `sway` to the mesh the lit
wind path draws (the plain `Vertex` upload, not the lit mesh) and leaves `mesh` unused:

```v
neomys.ShadowCaster{
	instances: grass_instances,
	masked:    true, // sway implies the alpha-tested, two-sided fragment stage
	texture:   &grass_texture,
	cutoff:    alpha_cutoff,
	sway:      grass_wind_mesh,
}
```

The sway vertex stage replays the lit shader's height-weighted bend, and reads the wind globals from
the instance's last matrix row exactly as the lit shader does, so a caster can share the lit instance
data unchanged (store `[seconds, day, 0, 1]` in that row). Those rows are not affine, so a model with
both swaying and opaque parts has to be cast per part: an opaque caster reads the whole matrix, so
the globals become its last row and project through a corrupted w. `masked` is required: a sway caster without masking, a texture
or a live sway mesh fails the call instead of silently casting a solid or stale silhouette. The
cutout uses the same fragment stage and layout as the masked pipeline, so pass the cutoff its lit
shader uses. Refresh the map as often as the sway needs; the nature scene rebuilds it every frame.
The atlas honours `sway` the same way.

Both wind shaders include `shaders/wind_bend.glsl`, so the shared bend cannot drift between the lit
leaf and its shadow. `scripts/build_nature_shaders.sh` passes the engine's `shaders` directory
as an include path; a manual `glslangValidator` run on `wind_foliage.vert` needs the same `-I`.

### Cascaded and per-light shadows

The lit and PBR paths can use a square depth atlas instead of the single map. Its grid is 1×1 for
one slot, 2×2 for up to four slots and 4×4 beyond that, so a two-tile setup allocates a 2×2 image. The first `cascades` slots
are directional cascades, the next slots are spot lights, and each point light consumes six face
slots:

```v
mut atlas := renderer.create_shadow_atlas(1024, 4, 2, 1)! // tile, cascades, spots, points
defer {
	renderer.destroy_shadow_atlas(mut atlas) or {}
}

renderer.render_shadow_atlas(mut view, mut atlas, camera, aspect, [
	neomys.ShadowCaster{ mesh: trunk, instances: trunks },
	neomys.ShadowCaster{ mesh: canopy, instances: canopies },
])!
// render_shadow_atlas also makes the atlas active; use_shadow_atlas(mut view, atlas)! reactivates a
// previously rendered atlas without rendering again.
```

`cascades` is 0–4, `spots` is 0–4, `points` is 0–2, and
`cascades + spots + points * 6` must fit in sixteen slots. Sixteen is the fixed size of the scene
uniform's shadow matrix and tile arrays, so the atlas slot table stays bounded. `casts_shadow` opts a
light in; the first
shadow-casting directional light supplies the cascades, so mark only one directional light, and only
the reserved spot/point counts are allowed. If `cascades` is zero, do not mark a directional light
for shadows; the atlas rejects that layout. For a room-scale scene the fast default is a 1024 px
tile, one sun cascade and one spot tile. The atlas packs those two tiles into a 2048x1024 image, so
the layout pays for two tiles of depth memory, not a four-tile square, and fills only two small
viewports. `create_shadow_atlas(1024, 1, 1, 0)` builds exactly this layout. Use 2048 px tiles or more
cascades only when the view needs them. Lit and PBR draws select the cascade by camera view depth, spot lights read their single
tile, and point lights pick one of their six faces from the dominant light direction. Adjacent
cascades overlap by 10% of their split distance; both maps cover that band and the shader blends
them with a smoothstep, so cascade transitions do not pop as the camera moves. The cascade fit also
starts its light-space depth range at the light so casters in front of a slice are not clipped
during the blend. When no atlas is active `lit.frag` falls back to the single map, so existing
examples that only set `light_view_projection` still work. The atlas is a `sampler2D`, not a texture
array or cube map; per-slot matrices and UV rectangles live in the scene UBO after the existing
fields.

#### Compact point faces and 16-bit depth

`create_shadow_atlas_with_options` takes a `ShadowAtlasOptions` value. `half_point_faces` renders
each cube face into a quarter of a cell, so six faces need two cells instead of six; it is on by
default in `ShadowSettings.compact_points`. `depth_16` selects a 16-bit depth image when the GPU can
render and sample it, and falls back to the window format otherwise. A 1024 px sun + spot + point
layout is 8 MiB with half faces and D16, 16 MiB with half faces and 32-bit depth; full faces and D32
cost 32 MiB. A device without D16 falls back to 32-bit depth and pays 16 MiB, and the live atlas
reports the size and format it got. Scenes that used the old full-face default keep it with
`compact_points = false`.

```v
mut atlas := renderer.create_shadow_atlas_with_options(1024, 1, 1, 1,
	neomys.ShadowAtlasOptions{
		half_point_faces: true
		depth_16:         true
	})!
```

#### GPU scene timing

`Renderer.gpu_scene_ms()` returns the last completed frame's scene-pass time in milliseconds, or -1
when the device has no timestamps. The renderer already records pass timestamps; this accessor is
the direct-light number. It reads a completed frame, so it does not stall. `shrew.gfx` exposes the
same value as `Draw.gpu_scene_ms()`.

A positioned spot light is the usual lamp shadow. Reserve one spot slot, flag the light, and rebuild
the atlas each frame from wherever the light currently is — only that light reads its tile, so the
shadow follows the light without touching any other light. In `shrew.gfx` use
`gfx.spot_light(...)`; the Kenney arcade packs one sun cascade, one spot tile and a point cube at
1024 px into a 4x2 atlas (32 MiB), and rebuilds them only when its orbit camera moves.

```v
mut atlas := renderer.create_shadow_atlas(1024, 0, 1, 0)! // one spot tile, no cascades
mut spot := neomys.spot_light(orbit_position, aim_direction, colour, 6.0, 34.0, 24.0, 44.0)
spot.casts_shadow = true
fill := neomys.directional_light([f32(-0.25), -1.0, -0.4]!, fill_colour, 0.3) // no shadow
view.set_lights([spot, fill])!
// Every frame: the tile is rebuilt from the light's current position and the lit pass reads it.
renderer.render_shadow_atlas(mut view, mut atlas, camera, aspect, casters)!
```

The lit shader applies `set_shadow_options` darkness to each light that has a map, so a spot's
shadow uses the same bias/offset/darkness as the sun's. `set_shadow_softness(0..1)` widens the PCF
filter from the original 3x3 footprint to a Gaussian 5x5 kernel over more texels, which gives a
soft penumbra without a second pass. Softness defaults to 0.0, so edges stay crisp; set it higher
to opt into a soft penumbra. `set_shadow_color_strength(0..1)` keeps a little of the casting
light's color in the darkest part of its shadow: a warm spot casts a warm shadow and a blue lamp a
blue one. The strength applies per light and uses each light's own color, while a strength of zero
keeps neutral black. The defaults keep the old crisp neutral shadow; call both setters to opt into
the soft, tinted look. All five examples that draw shadows with the lit path keep
working with either source: `render_shadow_map_batch` for the single map, `render_shadow_atlas` for
per-light tiles.

```v
view.set_shadow_options(0.00005, 0.02, 1.0)!
view.set_shadow_softness(0.65)!
view.set_shadow_color_strength(0.22)!
```

```mermaid
sequenceDiagram
  box rgba(224, 242, 254, 0.45) Game
    participant G as Frame N
  end
  box rgba(245, 243, 255, 0.55) Neomys
    participant S as Shadow pass
    participant R as Main pass
  end
  box rgba(220, 252, 231, 0.55) GPU
    participant Q as Queue
  end
  G->>S: render_shadow_map(light_vp, casters)
  S->>Q: submit depth-only pass (fence)
  G->>R: begin_view + lit draws
  R->>Q: submit main pass
  Note over Q: shadow submission is queued first
  G->>S: frame N+1 render_shadow_map
  S-->>G: reaps frame N's fence, reuses command buffer
```

### Visible light sources

A light normally shows only through what it lights. Setting `light.glow` makes the source itself part
of the frame: `renderer.draw_light_glows(view, camera, aspect)` draws a signed-distance glow at each
glowing light's position, tinted with the light's `color` and styled per light — `glow_radius` in
world units (default `0.5`) and the same `glow_shape`, `glow_falloff`, `glow_softness` and
`glow_core` knobs as `GlowStyle`, so a square marker and a soft bloom can share a color and still
read apart. The halo is additive and needs no texture, it is exposed and tonemapped with the HDR
scene, and it tests against opaque depth, so a halo behind a wall stays hidden.

```v
mut spot := neomys.spot_light(position, direction, [f32(1.0), 0.2, 0.15]!, 2.6, 28.0, 16.0, 30.0)
spot.glow = true
spot.glow_radius = 0.55
spot.glow_shape = .diamond
spot.glow_falloff = 1.2
spot.glow_softness = 0.6
spot.glow_core = 0.4
view.set_lights([spot])!
// Inside the frame, after the opaque draws:
renderer.draw_light_glows(frame_view, camera, aspect)!
```

Directional lights have no position, so a `glow` flag on one draws nothing. The helper returns the
number of glows recorded, which is also a cheap way to report how many sources are visible.
`shrew/neomys/examples/lighting/colored_lights.v` gives its three colored spots a differently styled glow each.

### SDF glows

One shader, `glow.frag`, draws every glow: `glow.vert` billboards a quad for a world position and
`glow2d.vert` places one in frame pixels, so the options below serve lights and HUD or screen content
alike. Each fragment measures a 2D signed distance to the chosen shape, keeps the silhouette at
`CORE_FRACTION` (0.45) of the radius, fills the core inside it, and decays the halo beyond it as
`pow(1 - d / radius, falloff)`. The result is added with `ONE / ONE` blending, so glows stack and
never darken what is behind them.

`GlowStyle` holds every option:

| field | meaning |
| --- | --- |
| `color` | RGB tint of the glow |
| `intensity` | brightness multiplier, `1.0` is the neutral level |
| `radius` | world units for `draw_glow`, pixels for the 2D calls |
| `falloff` | halo exponent; higher is a tighter halo, lower spreads it further |
| `softness` | width of the blend from the core into the halo |
| `core` | strength of the solid silhouette, `0.0` leaves a hollow halo |
| `shape` | `.circle`, `.square` or `.diamond` |

```v
glow := neomys.GlowStyle{
    color:     [f32(1.0), 0.6, 0.2]!
    intensity: 1.2
    radius:    0.6
    falloff:   2.4
    softness:  0.35
    core:      0.9
    shape:     .circle
}
renderer.draw_glow(light_position, camera, view_projection, glow)!   // world-space billboard
mut hud := glow
hud.radius = 24.0                                                    // radius is pixels for 2D
renderer.draw_glow_2d(700, 66, hud)!                                 // HUD overlay, pixel space
renderer.draw_glow_2d_scene(400, 300, hud)!                          // scene pass, pixel space
```

`draw_glow` billboards the quad with the camera's basis, so it always faces the frame's camera.
`draw_glow_2d` and `draw_glow_2d_scene` place it in frame pixels instead: the first in the overlay
pass, over the tonemapped image with the HUD, the second in the HDR scene pass, where it is exposed
and depth-tested. All three reject a zero radius, a negative `color` or a non-finite option instead
of drawing a degenerate quad, and all three ride the sprite instance buffer, so they add no bindings;
glows recorded back to back with the same projection share one instanced draw.

### Sky

```v
view.set_sky_camera(forward, up, tan_half_fov, aspect)
view.set_sky_colors([f32(0.2), 0.42, 0.8]!, [f32(0.66), 0.75, 0.8]!, [f32(0.3), 0.35, 0.29]!)
view.set_sky_params(0.7, 0.0, 0.0, 0.6)      // glow, stars, night, clouds
renderer.draw_sky()!                           // scheduled first in the frame
```

The sky is a full-screen triangle with a procedural gradient, sun glow, stars and clouds. Its
pipeline has depth test and depth write disabled, so it never occludes geometry. `set_sky_camera`
must use the **same** camera basis as the frame (it takes the forward and up vectors and the
projection spread).

### Ambient occlusion

Two forms:

* **Window SSAO** — enable with `RendererOptions{ ssao: true }`, which needs 4× MSAA and depth. On the HDR/PBR path the renderer records a depth-only PBR prepass, computes AO from that current-frame depth, then opens the scene; the PBR shader multiplies the AO image into the image-based light only, and direct light keeps its energy. A moving camera therefore gets AO for the frame it renders, not the previous frame's geometry. The HDR path without PBR runs AO after the scene and multiplies it in the tonemap. On the legacy path the pass runs after the scene and composites into the window image. Without 4× MSAA the renderer logs it and runs without the pass. Then:

  ```v
  renderer.set_window_ssao(neomys.SsaoSettings{
  	radius:          0.45,
  	bias:            0.025,
  	intensity:       0.85,
  	samples:         16,   // 1..32 taps per pixel, rotated per pixel
  	full_resolution: false // true computes AO at swapchain size (HD)
  })!
  renderer.set_window_ssao_camera(tan_half_fov, aspect, near, far)!
  if renderer.window_ssao_active() { /* the composite ran */ }
  ```

  By default AO is computed at half resolution. The legacy composite upsamples it with a depth-aware
  filter; the HDR/PBR path samples it bilinearly, so silhouettes can soften. `samples` sets the tap count (default 16, the shader accepts up to 32) and the
  kernel is rotated per pixel, so the composite has fine noise rather than structured banding to
  average out. `full_resolution: true` computes the AO image at the swapchain's size; the 32-sample
  full-resolution combination is the HD setting used by the nature scene, where contact occlusion on
  stems and rocks is only a few pixels wide. Changing `full_resolution` recreates the AO images, so
  call it outside a frame; the other fields only update uniforms/push constants. No readback, no
  extra target.

* **Target SSAO** — a post pass into the target, kept on the GPU:

  The target must keep `depth: true`; SSAO rejects a target created with `depth: false`.

  ```v
  mut target := renderer.create_render_target(640, 360)!
  ssao_pipeline := renderer.create_ssao_pipeline(target)!
  settings := neomys.SsaoSettings{ radius: 0.45, bias: 0.025, intensity: 0.85 }
  // quad: a fullscreen-triangle MeshHandle uploaded once with upload_mesh.
  // ... draw the scene into target, end the scene view ...
  renderer.record_ssao(mut target, &quad, ssao_pipeline, settings,
      tan_half_fov, aspect, near, far)!
  // target.texture now holds the composited image; draw it in a later view.
  ```

  Requires a single-sample target. `apply_ssao` takes the same arguments and also returns the
  composited pixels; that readback adds a submit, a wait and a full-image copy, so use
  `record_ssao` whenever the result is sampled on the GPU instead.

## The API

Scene functions below are `View` methods; the shadow entries are renderer calls that take the view
they configure.

| Function | Purpose |
| --- | --- |
| `directional_light(dir, color, intensity) Light` | helper |
| `point_light(pos, color, intensity, range) Light` | helper |
| `spot_light(pos, dir, color, intensity, range, inner_deg, outer_deg) Light` | helper |
| `view.set_lights([]Light) !` | replace all lights; the list grows without a fixed cap |
| `view.set_light_culling(bool)` | 2D tiled light lists; tiles and per-tile lists grow on demand |
| `view.add_light(Light) !` | append one |
| `view.clear_lights()` | remove all |
| `view.set_light(dir, color) !` | legacy single directional helper |
| `view.set_ambient(color [3]f32)` | ambient term |
| `view.set_fog(color, density, start_distance) !` | distance fog |
| `view.set_camera_position(pos [3]f32)` | for fog and specular-ish terms |
| `view.set_alpha_cutoff(cutoff f32) !` | masked pipelines |
| `view.set_shadow_options(bias, normal_offset, darkness) !` | shadow bias, normal offset and darkness |
| `view.set_shadow_softness(0..1) !` | soft PCF penumbra; zero keeps the 3x3 filter |
| `view.set_shadow_color_strength(0..1) !` | keep each casting light's color in its shadow |
| `view.use_scene(other &View)` | copy another view's scene and lights |
| `create_shadow_map(size) !ShadowMap` | 1..8192 |
| `render_shadow_map(mut view, mut sm, vp, mesh, instances) !` | one mesh, async |
| `render_shadow_map_batch(mut view, mut sm, vp, casters) !` | many meshes, async |
| `ShadowCaster{masked, texture, cutoff, sway}` | alpha-tested, two-sided casting; `sway` replays a vertex-swaying lit pipeline |
| `use_shadow_map(mut view, &sm) !` | activate for lit draws |
| `destroy_shadow_map(mut sm) !` | |
| `view.set_sky_camera(forward, up, tan_half_fov, aspect)` | |
| `view.set_sky_colors(zenith, horizon, ground)` | |
| `view.set_sky_params(glow, stars, night, clouds)` | |
| `draw_sky() !` | schedule the pass |
| `create_ssao_pipeline(target) !CustomPipeline` | target path |
| `record_ssao(mut target, mesh, pipeline, settings, tan_half, aspect, near, far) !` | target path, no readback |
| `apply_ssao(mut target, mesh, pipeline, settings, tan_half, aspect, near, far) ![]u8` | same, returns pixels |
| `set_window_ssao(settings) !` | window path; `samples`/`full_resolution` select AO quality |
| `set_window_ssao_camera(tan_half, aspect, near, far) !` | |
| `window_ssao_active() bool` | |
| `window_ssao_ao_size() (u32, u32)` | AO image size; swapchain size with `full_resolution`, else half |

Types: `Light`, `LightKind`, `LitVertex`, `LitMesh`, `LitMeshHandle`, `ShadowMap`, `ShadowCaster`,
`SsaoSettings`.

## A real-world example: a lantern-lit courtyard

A stone courtyard at night: one cool moon (directional, casting the shadow), three warm lanterns
(point lights), one torch (spot light), a lit ground plane, a lit crate stack, and a procedural sky.
The camera orbits slowly.

```v
module main

import math
import neomys
import time

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('courtyard', 1100, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.01), 0.012, 0.02, 1.0]!
	})!

	mut crate := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut crate) or {}
	}
	mut shadow := renderer.create_shadow_map(1024)!
	defer {
		renderer.destroy_shadow_map(mut shadow) or {}
	}

	frame_view.set_camera_position([f32(0.0), 3.0, 8.0]!)
	frame_view.set_fog([f32(0.03), 0.04, 0.07]!, 0.02, 14.0)!
	frame_view.set_sky_colors([f32(0.02), 0.03, 0.08]!, [f32(0.1), 0.12, 0.2]!,
		[f32(0.03), 0.035, 0.05]!)
	frame_view.set_sky_params(0.15, 0.9, 1.0, 0.25)
	frame_view.set_ambient([f32(0.05), 0.06, 0.1]!)

	frame_view.set_lights([
		// Moon: the shadow caster.
		neomys.Light{
			kind:         .directional
			direction:    [f32(-0.35), -1.0, -0.2]!
			color:        [f32(0.55), 0.65, 1.0]!
			intensity:    0.5
			casts_shadow: true
		},
		neomys.point_light([f32(-2.4), 1.4, 1.2]!, [f32(1.0), 0.62, 0.25]!, 3.2, 7.0),
		neomys.point_light([f32(2.2), 1.1, -1.0]!, [f32(1.0), 0.5, 0.2]!, 2.6, 6.0),
		neomys.point_light([f32(0.2), 0.9, 3.6]!, [f32(0.9), 0.7, 0.45]!, 1.6, 5.0),
		neomys.spot_light([f32(4.2), 4.4, 4.2]!, [f32(-1.0), -1.0, -1.0]!, [f32(1.0), 0.9, 0.7]!,
			4.0, 12.0, 18.0, 30.0),
	])!
	frame_view.set_shadow_options(0.00002, 0.05, 0.75)!

	stone := [f32(0.22), 0.21, 0.2, 1.0]!
	up := [f32(0.0), 1.0, 0.0]!
	mut ground := renderer.upload_lit_mesh(neomys.LitMesh{
		vertices: [
			neomys.LitVertex{ pos: [f32(-12), 0.0, -12]!, color: stone, uv: [f32(0.0), 0.0]!,
				normal: up },
			neomys.LitVertex{ pos: [f32(12), 0.0, -12]!, color: stone, uv: [f32(1.0), 0.0]!,
				normal: up },
			neomys.LitVertex{ pos: [f32(12), 0.0, 12]!, color: stone, uv: [f32(1.0), 1.0]!,
				normal: up },
			neomys.LitVertex{ pos: [f32(-12), 0.0, 12]!, color: stone, uv: [f32(0.0), 1.0]!,
				normal: up },
		]
		// Counter-clockwise seen from above, so the plane faces the camera.
		indices: [u32(0), 3, 2, 2, 1, 0]
	})!
	defer {
		renderer.destroy_lit_mesh(mut ground) or {}
	}
	projection := neomys.mat4_perspective(f32(math.radians(55)), 1100.0 / 620.0, 0.1, 100.0)
	mut frame := 0
	for {
		if !window.poll() {
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		t := f32(frame) * 0.012
		eye := [f32(math.cos(t) * 9.0), 3.6, f32(math.sin(t) * 9.0)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 0.8, 0.0]!, [f32(0.0), 1.0, 0.0]!)
		vp := neomys.mat4_mul(projection, view)

		// Shadow pass: a crop of the scene, from the moon.
		light_projection := neomys.mat4_perspective(f32(math.radians(60)), 1.0, 0.1, 30.0)
		light_view := neomys.mat4_look_at([f32(-3.5), 9.0, -2.0]!, [f32(0.0), 0.0, 0.0]!,
			[f32(0.0), 1.0, 0.0]!)
		mut crates := []neomys.Instance{cap: 64}
		for row in 0 .. 4 {
			for col in 0 .. 4 {
				crates << neomys.Instance{
					transform: neomys.mat4_translate(f32(col) * 1.0 - 1.5, 0.5,
						f32(row) * 1.0 - 1.5)
					tint:      [f32(0.55) + f32((row * 4 + col) % 5) * 0.05, 0.5, 0.45, 1.0]!
				}
			}
		}
		renderer.render_shadow_map(mut frame_view, mut shadow,
			neomys.mat4_mul(light_projection, light_view), crate, crates)!
		renderer.use_shadow_map(mut frame_view, shadow)!

		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		frame_view.set_camera_position(eye)
		frame_view.set_sky_camera([f32(-math.sin(t)), -0.12, f32(-math.cos(t))]!,
			[f32(0.0), 1.0, 0.0]!, f32(math.tan(math.radians(27.5))), 1100.0 / 620.0)
		renderer.draw_sky()!
		renderer.draw_lit_handle(ground, neomys.mat4_identity(), vp)!
		renderer.draw_lit_instanced_handle(crate, vp, crates)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(16 * time.millisecond)
	}
	println('rendered ${frame} frames')
}
```

Expected: a dark courtyard, four crates lit warm from two lantern sides with a cool moon shadow cast
across the ground, a starfield behind the fog, and the torch pooling light in a corner.

## Rules and gotchas

* **Lit draws take `model` and `view_projection` separately.** `draw_mesh` takes a combined `mvp`.
* **Normals must be unit-ish and consistent.** `cube_lit_mesh` and the OBJ loader provide them; hand
  built meshes need `normal` filled or they look flat/dark.
* **Per-light shadows need the atlas.** A single `ShadowMap` shares one map across casting
  directional lights; mark one. Render a `ShadowAtlas` and flag each casting light with
  `casts_shadow` to give every spot, point and the sun its own map. `create_shadow_atlas(1024, 1, 1, 0)`
  gives the fast recipe: a 1024 px sun cascade and one spot tile.
* **`render_shadow_map*` must run before `begin_view`.** It submits its own command buffer; calling
  it inside a frame is not supported.
* **Each view keeps its own shadow source.** `use_shadow_map`, `render_shadow_map(_batch)`,
  `use_shadow_atlas` and `render_shadow_atlas` bind to the view passed in, and the binding persists
  until that view is given another source. Call them again when the map's light matrix changes, or on
  another view that should also sample the map. A view whose map or atlas was destroyed falls back to
  the renderer's default 1x1 shadow texture instead of binding a freed descriptor set.
* **Window SSAO needs `RendererOptions.ssao` and 4× MSAA.** On a device without it, the renderer logs
  and the pass stays inactive (`window_ssao_active()` false).
* **Window SSAO on HDR uses current-frame depth.** The PBR path records a depth-only PBR prepass
  before AO, so a moving camera does not carry stale occlusion. The AO image reaches the PBR shader
  for the IBL term only; the direct term and the legacy composite path are untouched. The non-PBR HDR
  path runs AO after the scene and the tonemap samples it.
* **The HDR AO prepass covers PBR draws.** Masked and custom-discard PBR materials are included with
  their own fragment shader and colour writes off. Legacy mesh/lit/custom world draws in a PBR window
  are not in the prepass, so AO around that geometry is absent; use PBR materials where AO matters.
* **Glow needs a position and a frame.** `draw_light_glows` is called inside `begin_view`/`end_view`
  and skips directional lights; a glowing light with `glow_radius <= 0` is rejected by `set_lights`.
* **Sky must be told the camera.** Forgetting `set_sky_camera` leaves the gradient fixed in world
  space.
* **Fog reads `set_camera_position`.** It is not the view matrix's translation.

Next: [GPU culling](06-culling.md) — the same lit geometry, culled on the GPU and drawn from indirect
commands.