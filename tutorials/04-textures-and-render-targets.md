# 04 — Textures and render targets

![Tutorial 04 preview: textured quad in a render target](files/04-textures/preview.png)

In the last chapter you drew a 3D mesh with vertex colours. This chapter adds images and offscreen
rendering. You will make a texture from CPU pixels, map it onto a quad with UVs, draw that quad
into an offscreen render target, read its pixels back, and show the target texture in the window.

## What you will build

A window that shows a 320×200 offscreen image. The offscreen pass draws a moving, textured
checker quad. The CPU reads the target pixels once and prints one pixel. The window then draws the
target's colour texture as a normal texture.

## Before you start

- Complete [chapter 03](03-meshes-and-cameras.md). You need meshes, UVs and matrix transforms.
- Keep the matching file open:
  [`files/04-textures/main.v`](files/04-textures/main.v).

## What changed from chapter 03

- Chapter 03 used vertex colours and drew directly to the window.
- This chapter samples a texture and renders a first pass into a target. The window pass only
  samples the target image.
- A target is fixed size, independent of the window size.

## Step 1: Create a texture from RGBA pixels

A `neomys.Texture` is an image, a view, a sampler and a descriptor set. Create one from CPU bytes
with `renderer.create_texture_with_options(width, height, rgba, options)`.

Pixels are RGBA8, **top row first**. The buffer length must be `width * height * 4`.

```v
	// Create a colour texture from CPU bytes. Pixels are RGBA8 and stored top row first.
	// sRGB is for colour data that people see. Leave srgb false for masks, normals and data.
	// Nearest filtering keeps this pixel-art checker crisp. Mipmaps help when it is scaled down.
	mut checker := renderer.create_texture_with_options(checker_size, checker_size, make_checker(),
		neomys.TextureOptions{
			filter:  .nearest
			wrap:    .repeat
			mipmaps: true
			srgb:    true
		})!
```

`TextureOptions` controls sampling and storage:

| Option | Values | Use |
| --- | --- | --- |
| `filter` | `.nearest`, `.linear` | Nearest keeps pixel art sharp. Linear smooths images. |
| `wrap` | `.clamp`, `.repeat`, `.mirror` | Repeat tiles UVs outside 0..1. |
| `mipmaps` | `false`, `true` | Builds smaller levels for minified images. |
| `srgb` | `false`, `true` | Uses an sRGB format for visible colour data. |

**sRGB or linear?** Set `srgb: true` for colour that people see: albedo, UI art, emissive colour.
Leave `srgb: false` for data: roughness, metallic, occlusion, normal maps and masks. sRGB is not a
brightness slider. It tells the GPU to convert stored colour to linear light when it samples.

The helper `make_checker()` fills the 32×32 texture with four 16×16 squares. Row 0 is the top row.

```v
			dark := ((x / cell) + (y / cell)) % 2 == 0
			// Use strong colours so the sRGB conversion is easy to see.
			r := if dark { u8(40) } else { u8(235) }
			g := if dark { u8(90) } else { u8(170) }
			b := if dark { u8(150) } else { u8(70) }
			i := (y * checker_size + x) * 4
			pixels[i] = r
			pixels[i + 1] = g
			pixels[i + 2] = b
			pixels[i + 3] = 255
```

Try changing `filter` from `.nearest` to `.linear` and compare the edges.

## Step 2: Put UVs on a textured quad

Each `neomys.Vertex` has a `uv` field with two values from 0 to 1. In Neomys, `(0, 0)` is the
top-left of the image and `(1, 1)` is the bottom-right.

```v
// textured_quad builds a 1x1 quad in the XY plane facing +Z. Winding is counter-clockwise seen
// from +Z. UV (0, 0) is the top-left of the texture, so the bottom corners use v = 1.
```

The quad has four vertices. The bottom corners use `v = 1`, and the top corners use `v = 0`:

```v
		neomys.Vertex{
			pos:   [f32(-0.5), -0.5, 0.0]!
			color: [f32(1.0), 1.0, 1.0, 1.0]!
			uv:    [f32(0.0), 1.0]!
		},
		neomys.Vertex{
			pos:   [f32(0.5), -0.5, 0.0]!
			color: [f32(1.0), 1.0, 1.0, 1.0]!
			uv:    [f32(1.0), 1.0]!
		},
```

The vertices run counter-clockwise from the front: bottom-left, bottom-right, top-right, top-left.
The indices `[0, 1, 2, 0, 2, 3]` make two triangles.

To draw a mesh with a texture, call `draw_mesh_textured(mesh, mvp, &texture)`. It copies the mesh
into the frame and binds the texture. For a mesh you draw many times, upload it once with
`upload_mesh` and use `draw_mesh_handle_textured` instead.

## Step 3: Create an offscreen render target

A `RenderTarget` is an offscreen colour image with a depth image. It never presents to a window, so
its size can stay fixed when the window resizes.

```v
	// A render target is an offscreen colour image with a depth image. It does not present to a
	// window, so its size can stay fixed while the window changes size.
	mut target := renderer.create_render_target(scene_w, scene_h)!
	defer {
		// The target owns target.texture and target.depth_texture. Destroy only the target.
		renderer.destroy_render_target(mut target) or {}
	}
	// A target view renders into the target. readback is true by default here, so pixels() works.
	// Set readback: false when a later pass only samples target.texture and the CPU never reads it.
	mut scene_view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.03), 0.05, 0.10, 1.0]!
	})!
```

`target.texture` is a normal sampler texture for the resolved colour image. `target.depth_texture`
exposes single-sample depth for later post effects. Both are **borrowed** from the target. Destroy
the target; do not pass them to `destroy_texture`.

`ViewDesc.readback` defaults to `true`. That makes `scene_view.pixels()` work after the pass. If a
later pass only samples the target and the CPU never reads pixels, set `readback: false` to skip
the blocking copy.

## Step 4: Draw the textured quad into the target

The offscreen pass uses the same frame contract as a window pass:

1. Call `renderer.begin_view(mut scene_view)!`.
2. Record draws inside the open frame.
3. Call `renderer.end_view(mut scene_view)!`.

Use the target size for the aspect ratio, not the window size.

```v
		// Pass 1: draw the textured quad into the offscreen target.
		renderer.begin_view(mut scene_view)!
		projection := neomys.mat4_perspective(f32(math.radians(50)), f32(scene_w) / f32(scene_h),
			0.1, 100.0)
		camera_view := neomys.mat4_look_at(eye, origin, up)
		// Turn the quad a little to show that its UVs stay attached to the surface.
		yaw := f32(math.sin(f64(t))) * 0.45
		model := neomys.mat4_mul(neomys.mat4_rotate_y(yaw), neomys.mat4_scale(1.8, 1.8, 1.8))
		mvp := neomys.mat4_mul(projection, neomys.mat4_mul(camera_view, model))
		renderer.draw_mesh_textured(quad, mvp, &checker)!
		renderer.end_view(mut scene_view)!
```

The target has a depth image by default, so 3D draws in this pass are depth-tested.

## Step 5: Read the target pixels back

`end_view` on a target view submits the pass, waits for the GPU and stores the colour readback on
the view. Call `scene_view.pixels()` to get it. The data is RGBA8, top row first, and has
`scene_w * scene_h * 4` bytes.

```v
		// pixels() returns the RGBA8 readback of the target view, top row first. The image is
		// scene_w * scene_h * 4 bytes. Read it once and print one pixel as a simple check. The
		// target is a linear rgba8_unorm image, so the sRGB checker colour arrives as linear RGB.
		pixels := scene_view.pixels()
		if !readback_printed && pixels.len >= scene_w * scene_h * 4 {
			px := scene_w * 5 / 8
			py := scene_h * 3 / 8
			index := (py * scene_w + px) * 4
			println('target readback: ${pixels.len} bytes, pixel (${px}, ${py}) RGB ${pixels[index]}, ${pixels[index + 1]}, ${pixels[index + 2]}')
			readback_printed = true
		}
```

The pixel index is `(y * width + x) * 4`. The four bytes at that index are red, green, blue and
alpha.

The checker pixel in a light square starts as sRGB `(235, 170, 70)`. Sampling it converts the
colour to linear light. The target's default format is `rgba8_unorm` (linear), so the fallback
readback reports the linear values `212, 103, 16`. The window pass displays the same texture as
colour, so the window output looks like the original checker.

Reading pixels back is optional. It forces a wait and a full-image copy. Set
`readback: false` in `ViewDesc` when another pass only samples `target.texture`.

## Step 6: Draw the target texture in the window

The second pass draws to the normal window view. Bind `target.texture` with `set_texture`, then
draw a rectangle. `draw_rect` samples the active texture with UV 0..1 across the rectangle.

```v
		// Pass 2: draw the target's colour texture into the window. target.texture is a normal
		// sampler texture. set_texture makes draw_rect sample it with UV 0..1.
		if !renderer.begin_view(mut view)! {
			continue
		}
		w := f32(renderer.width)
		h := f32(renderer.height)
		renderer.draw_rect(0, 0, w, h, [f32(0.02), 0.02, 0.04, 1.0]!)!
		x := (w - f32(scene_w)) * 0.5
		y := (h - f32(scene_h)) * 0.5
		// Draw a border behind the target image.
		renderer.draw_rect(x - 4, y - 4, f32(scene_w) + 8, f32(scene_h) + 8,
			[f32(0.25), 0.35, 0.55, 1.0]!)!
		renderer.set_texture(&target.texture)!
		renderer.draw_rect(x, y, f32(scene_w), f32(scene_h), [f32(1.0), 1.0, 1.0, 1.0]!)!
		renderer.end_view(mut view)!
```

The window can change size while the target stays 320×200. The border and rectangle stay centred
because `x` and `y` use the current window size.

This tutorial records two separate frames: the target pass submits at its `end_view`, then the
window pass submits and presents. For a faster path, `renderer.begin_frame()` and
`renderer.end_frame()` can record both passes into one command buffer and submit once.

## Step 7: Release resources

The `defer` blocks at the start clean up in reverse order:

1. Destroy the target with `destroy_render_target(mut target)`. This frees its colour image, depth
   image and the borrowed `target.texture` / `target.depth_texture` views.
2. Destroy your own `checker` texture with `destroy_texture(mut checker)`.
3. Destroy the renderer, then the window.

Never destroy a texture inside `begin_view` … `end_view`. Never copy a `Texture` value: it owns
GPU handles. Pass `&texture` when a call asks for a pointer.

## Step 8: Build and run

From the repository root:

```sh
v -d x11 -o /tmp/neomys-tutorial-04 shrew/neomys/tutorials/files/04-textures/main.v
/tmp/neomys-tutorial-04
/tmp/neomys-tutorial-04 120
```

This chapter opens an X11 window. Compile with `-d x11` on a desktop with X11 development files.

## Expected result

A dark window shows a 320×200 image inside a blue border. The image contains a bright checker quad
that rocks left and right. The terminal prints:

```
target readback: 256000 bytes, pixel (200, 75) RGB 212, 103, 16
rendered 120 frames; a 320x200 target sampled in the window
```

The frame count matches the number you passed. Without a count, close the window to stop.

## Try it

- Set `srgb: false` on the checker texture and compare the colours. Colour data should usually use
  `srgb: true`.
- Change `filter` to `.linear` and compare the cell edges.
- Set `readback: false` on `scene_view` and remove the readback print. The window still samples
  the target, but `pixels()` is empty.
- Change the quad's UVs to `0..2` with `wrap: .repeat` to see the checker tile twice.
- Render the cube from chapter 03 into the target instead of the quad. Use the target aspect ratio
  for its projection.
- Replace `create_render_target` with `create_render_target_samples(scene_w, scene_h, 4)` for
  4× MSAA on the offscreen scene.

## Rules to remember

- `create_texture_with_options` takes RGBA8 bytes with the top row first. The length is
  `width * height * 4`.
- Use `srgb: true` for visible colour, and `srgb: false` for data textures.
- `(0, 0)` UV is the top-left of the image.
- A `RenderTarget` owns its colour and depth images. Do not destroy `target.texture` yourself.
- `readback: true` makes `pixels()` work but costs a GPU wait and copy. Use `false` for
  sample-only targets.
- Destroy textures and targets outside a frame. Destroy the renderer before the window.

## Next

- Previous: [03 — 3D meshes, camera and transforms](03-meshes-and-cameras.md)
- Next: [05 — Lighting and shadows](05-lighting-and-shadows.md)
- Index: [Neomys tutorials](README.md)
