# 13 — Math and cameras

> **What it is.** The `mathx` value types: `Vec2`, `Vec3`, `Vec4`, `Mat4`, `Quat`, `Rect`, `Transform3D`,
> curves and seeded random. The renderer uses the matrix and `Camera` part; the rest is ready for
> game code.
>
> **Where it lives.** The types live in the `neomys.mathx` submodule inside the renderer. Neomys
> imports it and re-exports the matrix names it uses: `neomys.mat4_mul(...)` and `mathx.mat4_mul(...)`
> are the same function, and `neomys.Mat4` is the same type as `mathx.Mat4`. Use
> `import neomys.mathx` when you only need the math; `Camera.view()` and `Camera.projection()` come
> with the type. Neomys uses `vec3_sub`, `vec3_cross`, `vec3_dot` and `vec3_normalize` internally and
> does not re-export them.

## What it does

### The matrix type

```v
pub type Mat4 = [4][4]f32
```

Row-major storage, with translation in the last column of the first three rows:

```
m[0] = [ 1, 0, 0, tx ]
m[1] = [ 0, 1, 0, ty ]
m[2] = [ 0, 0, 1, tz ]
m[3] = [ 0, 0, 0, 1  ]
```

`mat4_mul(a, b)` applies **b first, then a**. The usual chain is:

```v
view := neomys.mat4_look_at(eye, target, up)
vp   := neomys.mat4_mul(projection, view)          // projection * view
mvp  := neomys.mat4_mul(model, vp)                 // model * projection * view
```

And the built-in shaders compute `vec4(pos, 1.0) * mvp`. GLSL reads `mat4` column by column, so the
row-major data arrives transposed, and this left-multiply gives exactly the transform V built. Use
the same expression in your own shaders ([chapter 08](08-custom-pipelines.md)).

`Mat4` is a plain array: copy it freely, index it directly (`mvp[3][0]`), pass it by value.

### Constructors

| Function | Result |
| --- | --- |
| `mat4_identity()` | identity |
| `mat4_mul(a, b)` | a ∘ b (b applied first) |
| `mat4_translate(x, y, z)` | translation |
| `mat4_scale(x, y, z)` | scale (non-uniform allowed) |
| `mat4_rotate_x(radians)` | pitch |
| `mat4_rotate_y(radians)` | yaw |
| `mat4_rotate_z(radians)` | roll |
| `mat4_perspective(fov_y_radians, aspect, near, far)` | Vulkan clip space |
| `mat4_ortho(left, right, bottom, top, near, far)` | orthographic projection |
| `mat4_look_at(eye, target, up)` | right-handed view matrix |
| `mat4_inverse(m)` | inverse, `(Mat4, bool)` |
| `mat4_transform_point(m, [x, y, z])` | point through a matrix |
| `mat4_transform_direction(m, [x, y, z])` | direction, no translation |

`mat4_rotate_z`, `mat4_inverse`, `mat4_transform_point` and `mat4_transform_direction` are exported
by the submodule. Neomys re-exports the original matrix names, so use `import neomys.mathx` to call
these four.

Notes that matter:

* **`mat4_perspective` targets Vulkan**: clip-space Y points **down**, depth is **0 at near / 1 at
  far**, and the camera looks down **−Z** in view space. That is why the projection's Y term is
  negative.
* **`fov_y` is vertical field of view in radians.** `f32(math.radians(55))` is a common choice.
* **`mat4_rotate_z`, `mat4_ortho` and `mat4_inverse` are available.**
  `mat4_inverse` returns `(Mat4, bool)`; the bool is false for a singular matrix.
* **`look_at` needs a non-parallel up vector.** Use `[0,1,0]`; if the camera looks straight down,
  use `[0,0,1]` instead.

### `Camera`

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

camera.view() Mat4
camera.projection(aspect f32) Mat4
```

A value type: adjust `eye` for movement, call `view()`/`projection()` each frame, or keep a
`Mat4 vp` cached until something changes.

### `CameraController`

A turntable: orbit angle, height, radius, look-at target, and projection parameters.

```v
mut controller := neomys.CameraController{
	angle:  0.6
	height: 6.0
	radius: 14.0
	target: [f32(0.0), 0.5, 0.0]!
	fov_y:  f32(math.radians(55))
	near:   0.1
	far:    120.0
}
// after window.poll():
controller.update(window, dt)
camera := controller.camera()
```

Controls: **A/D or Left/Right** orbit, **W/S or Up/Down** change height, **+/−** zoom. `update`
takes `&Window`, the X11 type, and reads raw keysyms — X11 support needs `-d x11`; on SDL windows,
drive `Camera` yourself.

```mermaid
flowchart TD
  K["held keys<br/>(poll)"] --> U["update(window, dt)"]
  U --> A["angle, height, radius"]
  A --> C["camera()"]
  C --> V["view()"]
  C --> P["projection(aspect)"]
  V --> M["mul(P, V)"]
  P --> M
  M --> D["draw"]

  classDef actor fill:#E0F2FE,stroke:#0369A1,color:#0C4A6E;
  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef runtime fill:#DCFCE7,stroke:#16A34A,color:#14532D;
  class K actor;
  class U,A,C,M control;
  class V,P,D runtime;
```

### The rest of mathx

`mathx` also gives game code the value types that the renderer does not need:

| Type | Use |
| --- | --- |
| `Vec2`, `Vec3`, `Vec4` | vector arithmetic, dot, cross, length, normalize, lerp |
| `Quat` | axis-angle rotations, multiply, rotate, normalize, `to_mat4()` |
| `Rect` | min/max rectangle with size and centre constructors, width, height, centre |
| `Transform3D` | position/rotation/scale value with `matrix()` |
| `Curve`, `ColorCurve` | fixed-size keyframes with linear sampling |
| `Rand` | seeded SplitMix64 with float ranges, chance and shuffle |

Scalar helpers and easing live in the V standard library `math` module, for example `math.clip`,
`math.mix`, `math.exp_decay`, `math.angle_diff` and `math.easing`. All types are 32-bit and
allocate nothing.

### Object transforms

Compose in the order "scale, rotate, translate":

```v
model := neomys.mat4_mul(
	neomys.mat4_translate(x, y, z),
	neomys.mat4_mul(neomys.mat4_rotate_y(yaw), neomys.mat4_scale(s, s, s)))
```

Because `mat4_mul(a, b)` applies `b` first, the scale is applied to the vertices first, then the
rotation, then the translation — the intuitive order.

## The API

| Function / method | Purpose |
| --- | --- |
| `mat4_identity()` | identity |
| `mat4_mul(a, b)` | composition |
| `mat4_translate(x, y, z)` | |
| `mat4_scale(x, y, z)` | |
| `mat4_rotate_x(radians)`, `mat4_rotate_y(radians)`, `mat4_rotate_z(radians)` | |
| `mat4_perspective(fov_y, aspect, near, far)` | Vulkan projection |
| `mat4_ortho(left, right, bottom, top, near, far)` | Vulkan orthographic projection |
| `mat4_look_at(eye, target, up)` | view |
| `mathx.mat4_inverse(m)` | inverse |
| `mathx.mat4_transform_point(m, p)`, `mathx.mat4_transform_direction(m, v)` | transform helpers |
| `Camera.view()`, `Camera.projection(aspect)` | |
| `CameraController.update(&window, dt)` | turntable input from an X11 window |
| `CameraController.update_sdl(&window, dt)` | turntable input from an SDL3 window |
| `CameraController.camera() Camera` | |

Types: `Mat4`, `Camera`, `CameraController`.

## A real-world example: a product turntable

A plinth with three objects and a turntable camera. The controller is the whole navigation layer:
orbit, raise, zoom, while the scene stays still. A HUD shows the camera values.

```v
module main

import math
import neomys
import neomys.font as nfont
import time

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('product turntable', 1100, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.06), 0.065, 0.08, 1.0]!
	})!
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	mut font := nfont.create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut font.texture) or {}
		renderer.destroy_mesh(mut cube) or {}
	}

	mut controller := neomys.CameraController{
		angle:  0.4
		height: 3.2
		radius: 9.5
		target: [f32(0.0), 0.6, 0.0]!
		fov_y:  f32(math.radians(50))
		near:   0.1
		far:    100.0
	}

	mut last := time.now()
	mut frame := 0
	for {
		if !window.poll() {
			break
		}
		now := time.now()
		dt := f32(time.since(last).microseconds()) / 1_000_000.0
		last = now
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		controller.update(window, dt)
		camera := controller.camera()
		aspect := f32(renderer.width) / f32(renderer.height)
		vp := neomys.mat4_mul(camera.projection(aspect), camera.view())

		// The plinth.
		plinth := neomys.mat4_mul(neomys.mat4_translate(0, 0.1, 0), neomys.mat4_scale(6.0, 0.2, 6.0))
		// Three products on it, turning slowly.
		spin := f32(frame) * 0.01
		mut models := [
			neomys.mat4_mul(neomys.mat4_translate(-1.8, 1.1, 0),
				neomys.mat4_mul(neomys.mat4_rotate_y(spin), neomys.mat4_scale(0.9, 0.9, 0.9))),
			neomys.mat4_mul(neomys.mat4_translate(0, 1.5, 0),
				neomys.mat4_mul(neomys.mat4_rotate_y(spin * 1.7), neomys.mat4_scale(1.4, 1.4, 1.4))),
			neomys.mat4_mul(neomys.mat4_translate(1.8, 0.9, 0),
				neomys.mat4_mul(neomys.mat4_rotate_y(-spin), neomys.mat4_scale(0.7, 1.6, 0.7))),
		]

		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_mesh_handle(cube, neomys.mat4_mul(plinth, vp))!
		for model in models {
			renderer.draw_mesh_handle(cube, neomys.mat4_mul(model, vp))!
		}
		renderer.draw_rect(16, 16, 420, 52, [f32(0.0), 0.0, 0.0, 0.5]!)!
		font.draw_text(mut renderer, 26, 26, 2.0, 'ORBIT ${controller.angle:.2f}  '
			+ 'HEIGHT ${controller.height:.1f}  RADIUS ${controller.radius:.1f}',
			[f32(0.8), 0.9, 1.0, 1.0]!)!
		renderer.end_view(mut frame_view)!
		frame++
	}
	println('turntable ran ${frame} frames')
}
```

Expected: a turntable you can orbit with A/D or arrows, raise with W/S, zoom with +/−, with three
rotating objects on a plinth. The HUD mirrors the controller's state.

To go first-person instead, keep `yaw`/`pitch` yourself and rebuild the target:

```v
mut camera := controller.camera()
forward := [f32(math.cos(yaw) * math.cos(pitch)), f32(math.sin(pitch)),
	f32(math.sin(yaw) * math.cos(pitch))]!
camera.target = [camera.eye[0] + forward[0], camera.eye[1] + forward[1], camera.eye[2] + forward[2]]!
```

Move `camera.eye` by `forward * speed * dt` (W/S) and by `normalize(cross(forward, up))` (A/D).

## Rules and gotchas

* **Y is down in clip space.** `mat4_perspective` already handles it; do not flip again.
* **Depth is 0..1, not −1..1.** Custom shaders and SSAO assume Vulkan's convention.
* **`mat4_mul` order is not commutative.** `mul(view, projection)` is a different, wrong camera.
* **`CameraController` fields start at zero.** Set `fov_y`, `near`, `far` (and usually `radius`,
  `height`) before the first frame, or the projection is degenerate.
* **`update` is X11-only.** It takes `&Window` and raw keysyms, and needs `-d x11`; for SDL, use
  `Camera` directly with `Key` polling.
* **`mathx.mat4_inverse` can fail.** It returns `(Mat4, bool)`; check the bool before you unproject
  a click or build a ray.
* **`mat4_rotate_z` exists.** Use it directly instead of composing two rotations.
* **Non-uniform scale breaks normals.** The lit shader transforms normals with the model matrix;
  keep scales uniform for lit geometry, or write a custom shader.

Next: [Assets and fonts](14-assets-and-fonts.md) — OBJ loading, images, runtime text faces, and
model parts.