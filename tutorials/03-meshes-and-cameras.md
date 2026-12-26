# 03 — 3D meshes, camera and transforms

![Tutorial 03 preview: rotating cube](files/03-meshes/preview.png)

In the last chapter you drew 2D shapes with pixel coordinates. This chapter adds depth and 3D
geometry. You will build a cube from vertices and indices, upload it to the GPU, place a camera,
and spin the cube with a matrix chain.

## What you will build

A window with a rotating 3D cube. Each face has its own colour. Near faces cover far faces because
the built-in 3D pipeline tests depth. The projection updates when you resize the window.

## Before you start

- Complete [chapter 01](01-window-and-first-frame.md) and [chapter 02](02-drawing-in-2d.md).
- You need Neomys and the SDL V module installed as shown in
  [installation](00-installation.md). Neomys includes its bundled `mathx` and `vulkan` submodules;
  the only external V module is `sdl`.
- Keep the matching file open:
  [`files/03-meshes/main.v`](files/03-meshes/main.v).

## What changed from 2D

- 2D shapes use screen pixels and draw last, on top of 3D.
- 3D meshes use positions in model space and pass through a model, camera and projection matrix.
- The 3D pipeline writes depth. You do not sort opaque objects by hand.

## Step 1: Describe the cube on the CPU

A `neomys.Mesh` has two arrays:

- `vertices`: `neomys.Vertex` values with `pos`, `color` and `uv`.
- `indices`: `u32` positions in the vertex array. Every three indices form one triangle.

Each cube face gets four vertices. This lets every face have its own colour and UV rectangle.
The faces are listed in counter-clockwise order when viewed from outside the cube. The 3D pipeline
removes back faces, so a reversed face can disappear.

```v
	// The eight corners of a cube from -0.5 to +0.5 on each axis.
	corners := [
		[f32(-0.5), -0.5, -0.5]!,
		[f32(0.5), -0.5, -0.5]!,
		[f32(0.5), 0.5, -0.5]!,
		[f32(-0.5), 0.5, -0.5]!,
		[f32(-0.5), -0.5, 0.5]!,
		[f32(0.5), -0.5, 0.5]!,
		[f32(0.5), 0.5, 0.5]!,
		[f32(-0.5), 0.5, 0.5]!,
	]
	// Each face lists its corners in counter-clockwise order seen from outside the cube.
	// The 3D pipeline culls back faces. A reversed face disappears instead of covering the cube.
	faces := [
		[0, 3, 2, 1]!, // back (-Z)
		[4, 5, 6, 7]!, // front (+Z)
		[4, 7, 3, 0]!, // left (-X)
		[1, 2, 6, 5]!, // right (+X)
		[4, 0, 1, 5]!, // bottom (-Y)
		[3, 7, 6, 2]!, // top (+Y)
	]
```

For each face, the code adds four vertices and six indices. The last two indices split the quad
into two triangles. `base` is the first new vertex index for the face.

```v
		// Four new vertices per face start at this index in the vertex array.
		base := u32(face_index * 4)
		for corner_index, corner in face_corners {
			// Map each face corner to the 0..1 UV square. (0, 0) is the top-left of an image.
			uv_x := if corner_index == 1 || corner_index == 2 { f32(1) } else { f32(0) }
			uv_y := if corner_index >= 2 { f32(1) } else { f32(0) }
			vertices << neomys.Vertex{
				pos:   corners[corner]
				color: palette[face_index]
				uv:    [uv_x, uv_y]!
			}
		}
		// Split the quad into two triangles: 0-1-2 and 0-2-3.
		indices << base
		indices << base + 1
		indices << base + 2
		indices << base
		indices << base + 2
		indices << base + 3
```

The full `cube_mesh()` function is at the bottom of
[`files/03-meshes/main.v`](files/03-meshes/main.v). It returns a `neomys.Mesh`.

## Step 2: Upload the mesh once

`draw_mesh(mesh, mvp)` copies the mesh into the frame every time you call it. That is fine for a
single small mesh. For repeated geometry, upload the mesh once and keep the handle.

```v
	// Build the CPU mesh and upload it once. The handle owns GPU vertex and index buffers.
	// draw_mesh_handle reuses those buffers every frame instead of copying the mesh again.
	mut cube := renderer.upload_mesh(cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
```

`upload_mesh` is blocking. Call it during setup, not inside the frame loop. The handle stays valid
until you destroy it. `draw_mesh_handle` later uses the GPU buffers directly.

## Step 3: Place the camera

Neomys uses row-major `Mat4` values. `neomys.mat4_mul(a, b)` applies `b` first, then `a`.

- `neomys.mat4_perspective(fov_y, aspect, near, far)` builds the projection.
  `fov_y` is the vertical field of view in radians.
- `neomys.mat4_look_at(eye, target, up)` builds the view matrix.
- `up` must not point along the view direction. `[0, 1, 0]` works for this scene.

```v
	// Camera position, look-at target and up vector. The camera looks down -Z in view space.
	eye := [f32(2.6), 2.0, 3.8]!
	target := [f32(0.0), 0.0, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!
```

The projection uses the window aspect ratio, so rebuild it each frame after reading
`renderer.width` and `renderer.height`.

```v
		// The projection depends on the current window size. Rebuild it every frame.
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		camera_view := neomys.mat4_look_at(eye, target, up)
```

This projection targets Vulkan clip space. Depth is 0 at the near plane and 1 at the far plane.

## Step 4: Compose the model and MVP matrices

The model matrix puts the cube in the world. Compose it in the order "scale, rotate, translate".
Because `mat4_mul(a, b)` applies `b` first, the right side runs first:

```v
		// mat4_mul(a, b) applies b first, then a. Scale first, then spin, then move.
		model := neomys.mat4_mul(neomys.mat4_translate(0, 0, 0), neomys.mat4_mul(neomys.mat4_rotate_y(t),
			neomys.mat4_mul(neomys.mat4_rotate_x(t * 0.7), neomys.mat4_scale(cube_size, cube_size,
				cube_size))))
		// The model-view-projection matrix turns local cube positions into clip-space positions.
		mvp := neomys.mat4_mul(projection, neomys.mat4_mul(camera_view, model))
```

Read `mvp` as: local position → model → view → projection. The shader multiplies the position by
this combined matrix.

## Step 5: Draw the cube

Now record one draw with the uploaded handle:

```v
		// The built-in 3D pipeline tests and writes depth. Near faces cover far faces.
		renderer.draw_mesh_handle(cube, mvp)!
```

This is an opaque 3D draw. It runs inside `begin_view` … `end_view`. The view already has a depth
image, so the cube faces cover each other correctly without CPU sorting.

The frame loop is the same shape as in the 2D chapters. It polls the window, skips zero-sized
frames, handles resize, calls `begin_view`, records the draw, and calls `end_view`.

```v
		if window.take_resize() {
			// The projection uses the window aspect ratio, so update the swapchain on resize.
			renderer.resize(window.width, window.height)!
		}

		// begin_view can return false when the swapchain is out of date. Skip that frame.
		if !renderer.begin_view(mut view)! {
			continue
		}
```

If `begin_view` returns false, skip the frame. Do not call `end_view` for a frame that did not
start.

## Step 6: Release resources in the right order

The matching file sets two `defer` blocks near the start:

1. `renderer.destroy()` then `window.destroy()`. The renderer releases its swapchain before the
   window loses its surface.
2. `renderer.destroy_mesh(mut cube)`. V runs defers in reverse order, so the mesh handle is freed
   before the renderer is destroyed.

Do not destroy a mesh while a frame is open. `upload_mesh` creates GPU memory once, and
`destroy_mesh` frees it and waits for safe GPU reuse.

## Step 7: Build and run

From the repository root:

```sh
v -d x11 -o /tmp/neomys-tutorial-03 shrew/neomys/tutorials/files/03-meshes/main.v
/tmp/neomys-tutorial-03
/tmp/neomys-tutorial-03 120
```

The frame count argument is optional. Without it, the window stays open until you close it. This
chapter opens an X11 window, so compile with `-d x11` on a desktop with X11 development files.

## Expected result

A dark blue window with one cube spinning on two axes. Each face has a different colour. The
terminal prints `rendered 120 frames` when the frame limit ends.

## Try it

- Move the camera: change `eye` in the matching file, for example to `[f32(0.0), 0.5, 3.0]!`.
- Stretch the cube: change the scale call to `neomys.mat4_scale(1.4, 0.4, 1.0)`.
- Draw two cubes from one handle: add a loop around `draw_mesh_handle` and build a second `model`
  with `neomys.mat4_translate(1.6, 0, 0)`.
- Remove the `mat4_rotate_x` call and compare the spin.

## Rules to remember

- The mesh vertex format is fixed: `pos`, `color`, `uv`. Lit geometry later adds `normal`.
- Counter-clockwise winding is front-facing. A missing face usually means reversed indices.
- `mat4_mul(a, b)` applies `b` first. Keep the order scale → rotate → translate.
- `draw_mesh` copies each call. Use `upload_mesh` + `draw_mesh_handle` for repeated geometry.
- Rebuild the projection when the window changes size.
- Destroy the mesh before the renderer, and the renderer before the window.

## Next

- Previous: [02 — Drawing in 2D](02-drawing-in-2d.md)
- Next: [04 — Textures and render targets](04-textures-and-render-targets.md)
- Index: [Neomys tutorials](README.md)
