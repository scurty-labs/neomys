# 05 — Lighting and shadows

[← 04 Textures and render targets](04-textures-and-render-targets.md) | [Tutorial index](README.md) | [06 PBR models and materials →](06-pbr-models-and-materials.md)

![Tutorial 05 preview: lit floor and two cubes with shadows](files/05-lighting/preview.png)

**What you will build.** A small tabletop scene with a lit floor, two spinning cubes, a warm
directional sun, and a shadow map. The cubes cast shadows on the floor. The result is a window
like this:

- one large lit floor quad,
- two coloured cubes turning above the floor,
- a soft `1024 × 1024` shadow that follows each cube.

The complete program is in
[`files/05-lighting/main.v`](files/05-lighting/main.v). It has comments on every step.

## Before you start

You need the window and frame loop from chapter 01, the 2D/3D basics from chapters 02 and 03, and
the matrix helpers from chapter 03. This chapter uses the 3D camera and matrix convention from
those chapters.

Neomys has two vertex formats:

| Path | Vertex type | Use it for |
| --- | --- | --- |
| unlit | `neomys.Vertex` | Flat colours and textures with no lights |
| lit | `neomys.LitVertex` | Normals, lights, fog, shadows and PBR previews |

This chapter uses the **lit path**. A lit vertex stores a position, a colour, a UV coordinate and a
normal:

| Field | Type | Meaning |
| --- | --- | --- |
| `pos` | `[3]f32` | Vertex position in model space |
| `color` | `[4]f32` | Linear RGBA base colour |
| `uv` | `[2]f32` | Texture coordinates |
| `normal` | `[3]f32` | Surface normal, pointing outward |

The normal is the direction the surface faces. The lit shader uses it to find the angle between the
surface and each light. If a normal is missing or wrong, the surface looks black or incorrectly lit.

## Step 1: Create the window, renderer and view

Start with the usual setup. The view keeps the clear colour, lights, ambient colour and shadow
settings for the whole run.

```v
	mut window := neomys.create_window('neomys tutorial 05 - lighting', width, height)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		// Destroy the renderer before the window it presents into.
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.012), 0.016, 0.028, 1.0]!
	})!
```

The `defer` block runs when `run` returns. The renderer must release its swapchain and Vulkan
objects before the window destroys the surface.

## Step 2: Upload lit meshes with normals

Neomys gives you a ready lit cube with per-face normals and colours:

```v
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut cube) or {}
	}
```

`upload_lit_mesh` copies the mesh to GPU memory one time. You draw it later with a handle, so the
geometry never crosses the bus again.

The floor is a simple quad. It needs an up-facing normal `[0, 1, 0]` so the sun and the shadow map
light it correctly:

```v
	mut floor := renderer.upload_lit_mesh(floor_mesh(8.0))!
	defer {
		renderer.destroy_lit_mesh(mut floor) or {}
	}
```

Add the `floor_mesh` helper at the bottom of the file. It builds four vertices and two triangles:

```v
// Builds one horizontal quad with an up-facing normal. Lit vertices need position, colour, UV
// and normal; the colour is multiplied by every light.
fn floor_mesh(size f32) neomys.LitMesh {
	half := size * 0.5
	color := [f32(0.55), 0.58, 0.56, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-half), 0.0, -half]!
				color:  color
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(-half), 0.0, half]!
				color:  color
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(half), 0.0, half]!
				color:  color
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(half), 0.0, -half]!
				color:  color
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}
```

The vertex colour multiplies each light's colour, so `color` is the base albedo of the floor.

## Step 3: Add lights and ambient fill

Lights are plain values. `directional_light` builds a sun with a travel direction, a linear RGB
colour and an intensity. The direction points the way the light travels, so a negative `y` points
down.

```v
	// One typed directional light. The direction is the direction the light travels, so a
	// negative y component points down toward the floor.
	mut sun := neomys.directional_light([f32(-0.45), -1.0, -0.35]!,
		[f32(1.0), 0.95, 0.82]!, 1.35)
	// A single-map view shadows one directional light. Mark the sun as the caster.
	sun.casts_shadow = true
	frame_view.set_lights([sun])!
	// Ambient fill lifts the faces that point away from the sun.
	frame_view.set_ambient([f32(0.06), 0.075, 0.11]!)
	// Bias and normal offset keep shadow acne away; darkness 1.0 is a full shadow.
	frame_view.set_shadow_options(0.00005, 0.03, 0.72)!
```

`set_lights` replaces the whole light list on the view. You can add point and spot lights with
`neomys.point_light(position, color, intensity, range)` and
`neomys.spot_light(position, direction, color, intensity, range, inner_degrees, outer_degrees)` in
the same list. For example, append a warm point light beside the sun:
`frame_view.set_lights([sun, neomys.point_light([f32(-2.0), 2.5, 1.5]!, [f32(1.0), 0.35, 0.2]!, 2.5, 8.0)])!`.

`set_shadow_options(depth_bias, normal_offset, darkness)` controls the shadow look. Start with
small values and adjust them if you see stripes (acne) or detached shadows. Values are:

- `depth_bias`: depth comparison offset. Smaller values reduce acne at one distance but can make
  distant shadows shimmer.
- `normal_offset`: moves the sampling point along the surface normal. It removes acne on sloped
  surfaces.
- `darkness`: `0.0` is no shadow, `1.0` is a fully dark shadow. The sample uses `0.72` so ambient
  and fill light remain visible in shadowed areas.

## Step 4: Create the shadow map and light camera

A shadow map is a depth texture rendered from the light's point of view. Create it once with a
square size from 1 to 8192:

```v
	// A shadow map is a depth texture rendered from the light's point of view.
	mut shadow := renderer.create_shadow_map(1024)!
	defer {
		renderer.destroy_shadow_map(mut shadow) or {}
	}
```

Now place a camera at the light. It must cover every caster and receiver you want in the shadow
pass. This camera sits high above the scene and looks down:

```v
	// The light camera stands opposite the light travel direction. It looks at the origin and
	// covers the floor and both cubes. The aspect is 1 because the shadow map is square.
	light_eye := [f32(4.5), 9.0, 3.5]!
	light_target := [f32(0.0), 0.4, 0.0]!
	light_up := [f32(0.0), 1.0, 0.0]!
	light_projection := neomys.mat4_perspective(f32(math.radians(55)), 1.0, 0.1, 30.0)
	light_view := neomys.mat4_look_at(light_eye, light_target, light_up)
	light_vp := neomys.mat4_mul(light_projection, light_view)
```

The shadow map is square, so its aspect ratio is `1.0`. Keep the light camera tight around the
scene. A very wide light camera spreads the same depth pixels over more world space and gives
blurrier shadows.

## Step 5: Move the cubes each frame

The main camera stays fixed in this tutorial. The cubes spin, so their shadows also move.

```v
	// The main camera looks down at the tabletop scene.
	eye := [f32(5.2), 3.6, 6.0]!
	target := [f32(0.0), 0.5, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!
```

The loop reads optional frames, polls the window, guards a zero-sized window, and resizes the
swapchain:

```v
	started := time.now()
	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			// A minimized window has a zero-sized drawable. Wait for it to return.
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
```

Each cube is an `Instance`: a model matrix plus a tint. The tint multiplies the vertex colour, so
you can colour the same cube mesh many times.

```v
		// Seconds since the first frame drive the cube rotation.
		t := f32(time.since(started).seconds())
		spin := t * 0.7
		cube_instances := [
			neomys.Instance{
				transform: neomys.mat4_mul(neomys.mat4_translate(0.0, 0.68, 0.0),
					neomys.mat4_mul(neomys.mat4_rotate_y(spin), neomys.mat4_scale(1.25, 1.25,
						1.25)))
				tint:      [f32(0.95), 0.62, 0.42, 1.0]!
			},
			neomys.Instance{
				transform: neomys.mat4_mul(neomys.mat4_translate(1.6, 0.4, 0.55),
					neomys.mat4_mul(neomys.mat4_rotate_y(-spin * 1.3), neomys.mat4_scale(0.72,
						0.72, 0.72)))
				tint:      [f32(0.48), 0.72, 0.95, 1.0]!
			},
		]
```

The transforms are built with `model = translate × rotate × scale`. `mat4_mul(a, b)` applies `b`
first, then `a`, as chapter 03 explained.

## Step 6: Render the shadow map

Call `render_shadow_map` before `begin_view` for the main frame. It draws the mesh once for every
instance into the depth map, then makes that map the view's shadow source.

```v
		// Render the depth map before the main view. This call also makes the map the view's
		// shadow source, so lit draws below pick it up without extra binding code. The shadow
		// pass runs first on the queue; the lit pass samples its finished depth values.
		renderer.render_shadow_map(mut frame_view, mut shadow, light_vp, cube, cube_instances)!
```

Use these points to stay correct:

- Pass only meshes that should cast a shadow. The floor is a receiver, so it stays out of the
  shadow pass.
- An empty instance list is an error. Pass at least one `Instance`.
- `render_shadow_map` records and submits the shadow command buffer. On the same queue, the main
  frame recorded next runs after the shadow pass. That makes the depth map ready to sample.
- Only a directional light casts a shadow through a single `ShadowMap` in this path. Mark one
  directional light with `casts_shadow = true`. For spot and point shadows, use a `ShadowAtlas`
  (see chapter 05 in the reference docs linked below).

To render several meshes into the same shadow map, use `render_shadow_map_batch`. Pass the light
matrix and a list of `neomys.ShadowCaster` values. Each caster holds a lit mesh handle and its
instance list: `neomys.ShadowCaster{ mesh: cube, instances: cube_instances }`.

If you already rendered a map and want to sample it again without drawing a new depth pass, call
`renderer.use_shadow_map(mut frame_view, &shadow)!`.

## Step 7: Draw the lit scene

Build the main camera and draw the scene. The lit draw path takes `model` and `view_projection`
separately because the shader transforms normals with the model matrix.

```v
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(52)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, target, up)
		vp := neomys.mat4_mul(projection, view)
		frame_view.set_camera_position(eye)

		if !renderer.begin_view(mut frame_view)! {
			// The swapchain was out of date. Try again on the next loop iteration.
			continue
		}
		// The floor is not a shadow caster, so it only appears in the main lit pass.
		renderer.draw_lit_handle(floor, neomys.mat4_identity(), vp)!
		// One instanced lit draw queues both cubes. The shader applies the sun, ambient and the
		// shadow map to each fragment.
		renderer.draw_lit_instanced_handle(cube, vp, cube_instances)!
		renderer.end_view(mut frame_view)!

		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} lighting frames')
}
```

The two draw calls are different paths over the same lit pipeline family:

| Call | What it draws |
| --- | --- |
| `draw_lit_handle(floor, model, vp)` | One mesh with one model matrix |
| `draw_lit_instanced_handle(cube, vp, instances)` | One mesh with many `Instance` values in one draw |

`draw_lit_handle` takes the white default texture, so the floor shows its vertex colour. To use a
texture, load a `Texture` and call `draw_lit_handle_textured(mesh, model, vp, &texture)`. The mesh
must have valid UVs.

The frame ends with `end_view`, which submits and presents the image. The `time.sleep` call uses
`neomys.example_frame_delay()`, the same pacing helper used by the examples. Set
`NEOMYS_FRAME_DELAY_MS=0` to remove the pause for timing runs.

## Step 8: Build and run

From the repository root:

```sh
v -d x11 -o /tmp/tutorial-05 shrew/neomys/tutorials/files/05-lighting/main.v
/tmp/tutorial-05          # close the window to quit
/tmp/tutorial-05 120      # or render 120 frames and exit
```

This chapter opens an X11 window. Compile with `-d x11` on a desktop with X11 development files.

Expected result: a dark blue window with a gray floor, two coloured cubes spinning above it, and a
shadow that moves with the cubes. The console prints `rendered N lighting frames` after the window
closes.

## Try it

1. Change the sun colour to a cooler moon colour and lower the intensity. Watch the cube faces
   become blue.
2. Change `set_shadow_options(0.00005, 0.03, 0.72)` to `(0.00005, 0.03, 1.0)`. The shadow becomes
   darker because ambient is the only light left in shadowed areas.
3. Add a point light beside the left cube. Move it each frame to make the warm pool of light move.
4. Add a second cube handle (for example, a scaled `floor_mesh` or another uploaded `cube_lit_mesh`)
   and use `render_shadow_map_batch` so both meshes cast shadows.
5. Set `sun.casts_shadow = false` and remove `render_shadow_map`. The scene is lit but has no
   shadows. This is a useful comparison when a shadow looks wrong.

## Rules and gotchas

- **Normals must point outward.** A flipped normal makes a face dark or produces wrong shadows.
- **The shadow pass goes before `begin_view`.** The shadow map is submitted on the queue before the
  main frame.
- **One shadow map shadows one directional light.** Use a `ShadowAtlas` for several casting lights.
- **Lit state belongs to the view.** Set `set_lights`, `set_ambient` and `set_shadow_options` on the
  view that draws the lit geometry. A new view starts with defaults.
- **Shadow darkness is not a multiplier on light intensity.** It controls how much the shadow map
  darkens the lit result. `0.72` keeps some light.
- **Destroy order matters.** Destroy lit meshes and the shadow map before `renderer.destroy()`, and
  destroy the renderer before the window.
- **A minimized window has size 0 × 0.** Keep the zero-size guard; do not call `resize(0, 0)`.

The full file with comments is [`files/05-lighting/main.v`](files/05-lighting/main.v). For deeper
reference, read [05 — Lighting, shadows, sky and SSAO](../doc/05-lighting-and-shadows.md) and the
runnable examples `shrew/neomys/examples/lighting/lighting.v`,
`shrew/neomys/examples/shadows/shadow_cubes.v` and
`shrew/neomys/examples/shadows/dynamic_shadows.v`.

[← 04 Textures and render targets](04-textures-and-render-targets.md) | [Tutorial index](README.md) | [06 PBR models and materials →](06-pbr-models-and-materials.md)
