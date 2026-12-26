# 03 — Meshes, instances, batches, sprites and text

> **What it is.** Everything visible starts as a `Mesh` on the CPU. There are two ways to get it on
> screen: stream it into the current frame (`draw_mesh`), or upload it once and keep the handle
> (`upload_mesh` + `draw_mesh_handle`). Instances multiply either path without duplicating geometry.

## What it does

### The vertex format is fixed and shared

```v
pub struct Vertex {
pub:
	pos   [3]f32   // world/local position
	color [4]f32   // multiplied by the pipeline's vertex colour
	uv    [2]f32   // texture coordinates, (0,0) = top-left of the image
}
```

Every 3D path and the 2D batch use this layout, which is why one frame has one vertex buffer. Lit
geometry uses `LitVertex` — the same fields plus `normal [3]f32` — and its own pipeline and buffer.

```mermaid
flowchart LR
  subgraph CPU["CPU"]
    M["Mesh<br/>vertices + indices"]
    I["Instance<br/>transform + tint"]
  end
  subgraph Frame["Frame arrays"]
    V["mesh_vertices"]
    X["mesh_indices"]
    D["draw records"]
    N["instances"]
  end
  subgraph GPU["GPU"]
    VB["vertex buffer"]
    IB["index buffer"]
    inst["instance buffer"]
  end
  M --> V
  M --> X
  M --> D
  I --> N
  V --> VB
  X --> IB
  N --> inst
  D -->|replay| GPU

  classDef actor fill:#E0F2FE,stroke:#0369A1,color:#0C4A6E;
  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef runtime fill:#DCFCE7,stroke:#16A34A,color:#14532D;
  classDef data fill:#FEF3C7,stroke:#D97706,color:#78350F;
  class M,I actor;
  class V,X,D,N control;
  class VB,IB,inst runtime;
```

### Drawing a mesh each frame

```v
renderer.draw_mesh(cube, mvp)!                    // white texture
renderer.draw_mesh_textured(cube, mvp, &tex)!     // explicit texture
renderer.draw_mesh_transparent(cube, mvp, 2.5)!   // sorted, blended
```

Each call **copies** the mesh into `r.mesh_vertices` / `r.mesh_indices` and appends one draw record.
Sharing the same `Mesh` value across ten draws copies it ten times. For static geometry that is
wasteful; use a handle instead.

Per-frame geometry is growable. A renderer starts at 65,536 vertices, 196,608 indices and 4,096
instances; when a frame records more, its upload buffers double at `end_view` and the frame draws
normally. `renderer.limits()` reports the current capacity, and `FrameLimits.grows_on_demand` says the
`max_*` fields are sizes rather than ceilings. Growth reallocates every frame slot's buffers, so a
scene pays one resize per doubling, never one per draw. Lights also grow on demand, and textures,
materials, compute buffers, compute jobs, cull systems and environments each own a descriptor pool,
so content growth has no fixed descriptor ceiling.

### Caching geometry on the GPU

```v
mut cube := renderer.upload_mesh(neomys.cube_mesh())!
defer {
	renderer.destroy_mesh(mut cube) or {}
}
for i in 0 .. 1000 {
	renderer.draw_mesh_handle(cube, models[i])!
}
```

`upload_mesh` validates the mesh, stages vertex and index data, submits once and waits. The handle
stores the counts, the two device-local buffers and a generation token. `draw_mesh_handle` uploads
nothing: one vertex-buffer bind, one index-buffer bind, one draw.

`upload_meshes([]Mesh) ![]MeshHandle` does a batch in a single staging submit — the fast path for
loading a level.

### Instancing

```v
instances := [
	neomys.Instance{ transform: neomys.mat4_translate(-1, 0, 0), tint: [f32(1), 1, 1, 1]! },
	neomys.Instance{ transform: neomys.mat4_translate(1, 0, 0),  tint: [f32(0.5), 1, 1, 1]! },
]

// streamed geometry + frame instances
renderer.draw_mesh_instanced(cube_mesh, view_projection, instances)!

// cached geometry + frame instances (cheapest CPU path)
renderer.draw_mesh_instanced_handle(cube, view_projection, instances)!
```

The instance buffer is filled from `r.instances` once per frame and bound at vertex binding 1,
locations 3–6 (the four transform rows) and 7 (tint), input rate `instance`. The vertex shader
multiplies `vec4(pos,1) * model * view_projection`, so `view_projection` is `projection * view`
and `Instance.transform` is the model.

`draw_mesh_instanced_indirect(handle, vp, instances, commands)` adds a third layer: an
`IndirectCommand` buffer is uploaded and one `vkCmdDrawIndexedIndirect` replays it. Commands are
relative to this call's instance slice; the renderer adds the base.

### Transparency

```v
// depth is the distance from the camera, used only for sorting
for object in scene.objects {
	renderer.draw_mesh_transparent_textured(object.mesh, object.mvp, object.distance,
		&object.texture)!
}
```

Transparent draws are depth-tested but do not write depth, are blended with the draw's mode (alpha by
default), and are sorted **far to near** by the `depth` argument before recording. The matrix is not
inspected. Supply a camera distance (or any monotonic stand-in) and the result is stable.

### Soft particles

```v
renderer.draw_mesh_transparent_textured_soft_blend(mesh, mvp, depth, &texture, .alpha,
	camera.near, camera.far, 0.4)!
```

On a single-sample window view (legacy or HDR) this draw waits for a pass after the scene, which
samples the opaque depth and fades the particle over `soft_distance` world units before the card
meets geometry. `near` and `far` must match the camera projection. The pass draws after opaque and
hard transparent geometry and before the 2D overlay, so the HUD stays on top. Targets, multisample
window scenes, SSAO and the orthographic gfx path fall back to the ordinary transparent draw, so the
mesh still draws, just with a hard edge. One depth sample per pixel; the cost is one extra pass and
one draw per soft batch.

### Sprites

```v
renderer.draw_sprites(&atlas, quad, [
	neomys.SpriteInstance{
		transform: neomys.mat4_translate(64, 32, 0)
		tint:      [f32(1), 1, 1, 0.8]!
		uv:        [f32(0.0), 0.0, 0.25, 0.25]!   // u0, v0, u1, v1
	},
])!
```

One instanced draw for the whole array. The quad is expected in a unit square around the origin with
UV 0..1; each instance maps it into pixel space. Sprites are a screen-space overlay: no depth test,
drawn after 3D and after custom draws.

### Textured 2D quads and blend modes

`draw_textured_quad(texture, cx, cy, hw, hh, rotation, uv, colour, blend)` records one rotated, tinted
quad in the 2D batch. It takes a `BlendMode` and is the path for textured particles and decals:

| Mode | Result | Use |
| --- | --- | --- |
| `.alpha` | normal source-over | smoke, spray, text decoration |
| `.additive` | source light is added | fire, sparks, engine glow |
| `.multiply` | destination is scaled by the source colour and alpha | dust, soft shadows, decals |
| `.screen` | `src + dst * (1 - src)` per channel | soft light, magic, lens flare |

Multiply and screen use a premultiplied fragment shader, so a texel with alpha 0 changes nothing. The
quad joins the same batch as `draw_rect` and `draw_triangle`, so draw order is preserved. Shapes that
do not pass a mode reset the batch to `.alpha`, so text and HUD draws after a blend run keep their
normal look. One texture and one mode cost one draw run; the batch splits runs when either changes.
The same four modes are available on sprites (`draw_sprites_blend`, `draw_sprites_scene_blend`) and on
the transparent 3D pass (`draw_mesh_transparent_blend`,
`draw_mesh_transparent_textured_blend`). The transparent pass keeps its depth state and sorts every
draw by depth, then binds the pipeline for that draw's mode. `draw_rect`, `draw_triangle` and the
opaque 3D pass stay alpha or opaque.

```v
renderer.draw_textured_quad(smoke, 120, 300, 40, 40, 0.0, [f32(0), 0, 1, 1]!,
	[f32(1), 1, 1, 0.5]!, .alpha)!
```

### Text

```v
mut font := nfont.create_bitmap_font(mut renderer)!
font.draw_text(mut renderer, 24, 24, 2.0, 'FPS ${timing.fps:.0f}', [f32(0.8), 0.9, 1.0, 1.0]!)!
```

A 3×5 pixel font baked into an atlas at creation, drawn through the 2D batch. `text_width` measures a
string at a scale. `draw_text` binds the atlas; call `set_texture` again before drawing a textured
rect afterwards.

## The API

| Function | Upload | Draws |
| --- | --- | --- |
| `draw_mesh(mesh, mvp)` | mesh, every call | 1 |
| `draw_mesh_textured(mesh, mvp, texture)` | mesh, every call | 1 |
| `draw_mesh_transparent(mesh, mvp, depth)` | mesh | 1, sorted by depth |
| `draw_mesh_transparent_textured(mesh, mvp, depth, texture)` | mesh | 1 |
| `draw_mesh_instanced(mesh, vp, instances)` | mesh once | N instances |
| `upload_mesh(mesh) !MeshHandle` | once | — |
| `upload_meshes(meshes) ![]MeshHandle` | once, batched | — |
| `draw_mesh_handle(handle, mvp)` | none | 1 |
| `draw_mesh_handle_textured(handle, mvp, texture)` | none | 1 |
| `draw_mesh_instanced_handle(handle, vp, instances)` | none | N |
| `draw_mesh_instanced_indirect(handle, vp, instances, commands)` | none | commands |
| `draw_sprites(texture, quad, instances)` | none | N |
| `draw_sprites_blend(texture, quad, instances, blend)` | none | N |
| `draw_rect(x, y, w, h, color)` | none | 1 (2D) |
| `draw_textured_quad(texture, cx, cy, hw, hh, rotation, uv, color, blend)` | none | 1 (2D run) |
| `draw_triangle(x1, y1, x2, y2, x3, y3, color)` | none | 1 (2D) |
| `draw_triangle_blend(x1, y1, x2, y2, x3, y3, color, blend)` | none | 1 (2D) |
| `draw_mesh_transparent_blend(mesh, mvp, depth, blend)` | mesh | 1, sorted |
| `draw_mesh_transparent_textured_blend(mesh, mvp, depth, texture, blend)` | mesh | 1, sorted |
| `draw_text(mut r, x, y, scale, text, color)` | none | one per glyph |

Types: `Vertex`, `Mesh`, `Instance`, `MeshHandle`, `SpriteInstance`, `IndirectCommand`,
`nfont.BitmapFont`.

## A real-world example: a field of crates

A shipping-yard scene: one crate mesh, 400 placements, a camera that orbits, and a HUD counter. The
whole scene is three draw calls — the ground, the crates, the HUD.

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
	mut window := neomys.create_window('crate yard', 960, 540)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}

	mut crate := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut crate) or {}
	}
	ground := neomys.Mesh{
		vertices: [
			neomys.Vertex{ pos: [f32(-30), -0.01, -30]!, color: [f32(0.18), 0.2, 0.16, 1.0]!,
				uv: [f32(0.0), 0.0]! },
			neomys.Vertex{ pos: [f32(30), -0.01, -30]!, color: [f32(0.18), 0.2, 0.16, 1.0]!,
				uv: [f32(1.0), 0.0]! },
			neomys.Vertex{ pos: [f32(30), -0.01, 30]!, color: [f32(0.18), 0.2, 0.16, 1.0]!,
				uv: [f32(1.0), 1.0]! },
			neomys.Vertex{ pos: [f32(-30), -0.01, 30]!, color: [f32(0.18), 0.2, 0.16, 1.0]!,
				uv: [f32(0.0), 1.0]! },
		]
		// Counter-clockwise seen from above, so the plane faces the camera.
		indices: [u32(0), 3, 2, 2, 1, 0]
	}

	mut placements := []neomys.Instance{cap: 400}
	for row in 0 .. 20 {
		for col in 0 .. 20 {
			x := f32(col) * 1.15 - 11.0
			z := f32(row) * 1.15 - 11.0
			tint := 0.55 + f32((row * 7 + col * 3) % 10) * 0.04
			placements << neomys.Instance{
				transform: neomys.mat4_translate(x, 0.5, z)
				tint:      [f32(tint), tint * 0.92, tint * 0.8, 1.0]!
			}
		}
	}

	projection := neomys.mat4_perspective(f32(math.radians(55)), 960.0 / 540.0, 0.1, 200.0)
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.42), 0.55, 0.72, 1.0]!
	})!
	mut frame := 0
	for {
		if !window.poll() {
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		angle := f32(frame) * 0.004
		eye := [f32(math.cos(angle) * 22.0), 12.0, f32(math.sin(angle) * 22.0)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 0.0, 0.0]!, [f32(0.0), 1.0, 0.0]!)
		vp := neomys.mat4_mul(projection, view)

		renderer.draw_mesh(ground, vp)!
		renderer.draw_mesh_instanced_handle(crate, vp, placements)!
		renderer.draw_rect(16, 16, 200, 36, [f32(0.0), 0.0, 0.0, 0.45]!)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(16 * time.millisecond)
	}
}
```

Expected: a 20×20 grid of shaded crates on a dark plane, the camera slowly circling, one HUD bar.
The crates cost one upload at startup and one instanced draw per frame.

To vary colours per crate, tint is enough. To vary *shape*, keep one cube and use non-uniform
`mat4_scale` inside each transform — the shader only multiplies matrices.

## Rules and gotchas

* **`draw_mesh` copies.** Ten calls copy ten times; switch to `upload_mesh` for repeated geometry.
* **`Instance.transform` is a model matrix, not an mvp.** The shared `view_projection` is applied
  after it.
* **Transparent draws need a sensible `depth`.** Passing 0 (or a constant) makes sorting arbitrary.
* **`draw_*` calls must be inside an open view frame** (`begin_view` … `end_view`). Otherwise they error.
* **Do not keep a `Mesh` and a `MeshHandle` in sync by hand.** A handle copies GPU data at upload
  time; editing the CPU mesh afterwards changes nothing.
* **`destroy_mesh` defers the buffer free** until the GPU has finished with it; calling it during a
  frame is still rejected because the frame references the handle.
* **`bounds_radius` is computed at upload** from the mesh's positions; it is what GPU culling uses.

Next: [Textures and targets](04-textures-and-targets.md) — sampling, formats, and rendering into an
image you can read back or sample.