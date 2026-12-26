# 08 — Custom pipelines

> **What it is.** A `CustomPipeline` wraps your own SPIR-V vertex and fragment shaders in the
> renderer's fixed vertex layout, descriptor sets, depth/blend state and cached mesh handles. It is
> the escape hatch when the built-in lit/unlit shaders are not the material you need — water,
> holograms, toon shading, procedural surfaces — without touching the renderer.

## What it does

### The fixed contract

Your shaders receive:

**Binding 0 — `neomys.Vertex`**

| Location | Type | Field |
| --- | --- | --- |
| 0 | `vec3` | position |
| 1 | `vec4` | colour |
| 2 | `vec2` | uv |

**Binding 1 — `neomys.Instance`** (input rate `instance`, bound for *every* custom draw)

| Location | Type | Field |
| --- | --- | --- |
| 3–6 | `vec4 ×4` | model matrix rows |
| 7 | `vec4` | tint |

**Set 0** — the active texture (or the white 1×1 texture). Sample `texture(tex, uv)` freely.

**Push constants** — exactly **one `Mat4` at offset 0**, visible to both stages. The renderer pushes
the matrix you pass to the draw; if you need other per-draw values, pack them into unused elements
of that matrix, as `shaders/custom_shader.v` does with time and aspect.

Matrix convention is **row-vector**: `vec4(pos, 1.0) * model * view_projection`, matching every
built-in shader.

```mermaid
flowchart LR
  A["draw_custom_instanced_handle()<br/>mesh handle · instances<br/>pipeline · view_projection"]
  B["your .vert<br/>binding 0: Vertex<br/>binding 1: Instance"]
  C["one Mat4<br/>push constant"]
  D["your .frag<br/>set 0: texture"]
  T["texture"]
  A --> B
  A --> C
  C --> B
  B --> D
  T --> D

  classDef actor fill:#E0F2FE,stroke:#0369A1,color:#0C4A6E;
  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef runtime fill:#DCFCE7,stroke:#16A34A,color:#14532D;
  class A,T actor;
  class C control;
  class B,D runtime;
```

### Options

```v
pub struct CustomPipelineOptions {
pub mut:
	blend       bool = true     // alpha blend by default
	depth_test  bool            // off by default
	depth_write bool            // off by default
	cull_back   bool            // off by default
	blend_mode  CustomBlendMode = .alpha   // .alpha | .multiply
}
```

For a 3D material set `depth_test: true, depth_write: true, cull_back: true, blend: false`. For a
fullscreen effect leave depth off and blend on. `.multiply` exists for composite passes (the SSAO
post pass uses it).

### Creating it

```v
vert_words := load_spv('shaders/marble.vert.spv')!
frag_words := load_spv('shaders/marble.frag.spv')!
mut pipeline := renderer.create_custom_pipeline(vert_words, frag_words,
	neomys.CustomPipelineOptions{ depth_test: true, depth_write: true, cull_back: true, blend: false })!
defer {
	renderer.destroy_custom_pipeline(mut pipeline) or {}
}
```

For a target:

* `create_custom_pipeline_for_target(target, vert, frag, options)` — built for the target's colour and
  depth formats and sample count;
* `create_custom_pipeline_for_target_post(target, vert, frag, options)` — built for the post scope
  (colour load + depth sampling), single-sample targets only.

Pipelines are created with `VkPipelineRenderingCreateInfo`; the stored pass identity is only a
compatibility token. **After a resize or automatic swapchain recreation that identity is stale**, and
every custom draw using it errors:
`pipeline belongs to a different pass; recreate it after resize`. Destroy and rebuild on
`take_resize`.

### Drawing

```v
renderer.draw_custom_handle(mesh, mvp, pipeline)!
renderer.draw_custom_textured_handle(mesh, mvp, &texture, pipeline)!
renderer.draw_custom_instanced_handle(mesh, view_projection, instances, pipeline)!
renderer.draw_custom_instanced_textured_handle(mesh, vp, instances, &texture, pipeline)!
```

All take a **cached `MeshHandle`** — there is no streaming variant. Upload once with `upload_mesh`.
Custom draws are recorded after lit and before transparent draws, so they can write depth that
transparent geometry tests against.

`pipeline.reflection()` returns the `PipelineReflection` for tooling that validates shaders. With
`CustomPipelineOptions.reflect_vertex_layout` (the default), the vertex attributes come from the
vertex entry point's `Input` variables: `reflect_vertex_inputs(words)` reads their locations and
float/int scalar/vector types, and the pipeline binds them at the canonical Vertex/Instance offsets.
Locations 0–2 are binding 0; 3–7 are binding 1. If a shader has only built-ins or cannot be
reflected, the fixed layout is the fallback. Descriptor sets and the push-constant contract remain
fixed, so a shader cannot yet bring its own descriptor layout.

Reflection is available without creating a pipeline:

```v
inputs := neomys.reflect_vertex_inputs(vertex_words)!
for input in inputs {
	println('${input.location}: ${input.format} at offset ${input.offset}')
}
```

### Loading SPIR-V

Shaders are plain `.spv` files; the renderer takes 32-bit words:

```v
fn load_spv(path string) ![]u32 {
	bytes := os.read_bytes(path)!
	if bytes.len == 0 || bytes.len % 4 != 0 {
		return error('${path} is not SPIR-V')
	}
	mut words := []u32{len: bytes.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(bytes.data), bytes.len)
	}
	return words
}
```

The repository compiles its own shaders with `glslangValidator -V`; use the same tool for yours:

```sh
glslangValidator -V shaders/marble.vert -o shaders/marble.vert.spv
glslangValidator -V shaders/marble.frag -o shaders/marble.frag.spv
```

## The API

| Function | Purpose |
| --- | --- |
| `create_custom_pipeline(vert, frag, options) !CustomPipeline` | window pass |
| `create_custom_pipeline_for_target(target, vert, frag, options) !` | target pass |
| `create_custom_pipeline_for_target_post(target, vert, frag, options) !` | post pass |
| `destroy_custom_pipeline(mut pipeline) !` | outside a frame |
| `draw_custom_handle(handle, mvp, pipeline) !` | |
| `draw_custom_textured_handle(handle, mvp, texture, pipeline) !` | |
| `draw_custom_instanced_handle(handle, vp, instances, pipeline) !` | |
| `draw_custom_instanced_textured_handle(handle, vp, instances, texture, pipeline) !` | |
| `reflection() PipelineReflection` | reflected vertex layout + fixed descriptor contract |
| `reflect_vertex_inputs(words) ![]PipelineAttribute` | SPIR-V vertex-input introspection |

Types: `CustomPipeline`, `CustomPipelineOptions`, `CustomBlendMode`, `PipelineReflection`,
`PipelineAttribute`.

## A real-world example: a marble floor

A plaza floor of 24×24 slabs, all the same cached quad, each instance tinted slightly. A custom
fragment shader generates veined marble from the **world position**, so slabs line up seamlessly
across instances. No texture files, no lit pipeline.

`shaders/marble.vert`:

```glsl
#version 450

layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec4 a_color;
layout(location = 2) in vec2 a_uv;

layout(location = 3) in vec4 i_row0;
layout(location = 4) in vec4 i_row1;
layout(location = 5) in vec4 i_row2;
layout(location = 6) in vec4 i_row3;
layout(location = 7) in vec4 i_tint;

layout(push_constant) uniform Push {
    mat4 view_projection;   // row-major, same convention as the built-in shaders
} pc;

layout(location = 0) out vec3 v_world;
layout(location = 1) out vec4 v_tint;

void main() {
    mat4 model = mat4(i_row0, i_row1, i_row2, i_row3);
    vec4 world = vec4(a_pos, 1.0) * model;
    v_world = world.xyz;
    v_tint = a_color * i_tint;
    gl_Position = world * pc.view_projection;
}
```

`shaders/marble.frag`:

```glsl
#version 450

layout(location = 0) in vec3 v_world;
layout(location = 1) in vec4 v_tint;
layout(location = 0) out vec4 out_color;

float hash(vec2 p) {
    return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x),
               mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}

void main() {
    vec2 p = v_world.xz * 1.7;
    float t = 0.0;
    float amp = 0.5;
    for (int i = 0; i < 4; i++) {
        t += noise(p) * amp;
        p *= 2.03;
        amp *= 0.5;
    }
    // Veins: sharp ridges where the noise crosses a threshold.
    float vein = smoothstep(0.02, 0.0, abs(sin(t * 6.2831 + v_world.x * 0.4)));
    vec3 base = vec3(0.82, 0.81, 0.79) * v_tint.rgb;
    vec3 colour = mix(base, vec3(0.32, 0.31, 0.34), vein * 0.8);
    // Broad tonal drift so the floor is not flat.
    out_color = vec4(colour * (0.82 + 0.18 * t), 1.0);
}
```

`main.v`:

```v
module main

import math
import neomys
import os

fn load_spv(path string) ![]u32 {
	bytes := os.read_bytes(path)!
	mut words := []u32{len: bytes.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(bytes.data), bytes.len)
	}
	return words
}

fn build_pipeline(mut renderer neomys.Renderer) !neomys.CustomPipeline {
	return renderer.create_custom_pipeline(load_spv('shaders/marble.vert.spv')!,
		load_spv('shaders/marble.frag.spv')!, neomys.CustomPipelineOptions{
		depth_test:  true
		depth_write: true
		cull_back:   true
		blend:       false
	})!
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('marble plaza', 1100, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.05), 0.06, 0.09, 1.0]!
	})!

	slab := neomys.Mesh{
		vertices: [
			neomys.Vertex{ pos: [f32(-0.5), 0.0, -0.5]!, color: [f32(1), 1, 1, 1]!,
				uv: [f32(0.0), 0.0]! },
			neomys.Vertex{ pos: [f32(0.5), 0.0, -0.5]!, color: [f32(1), 1, 1, 1]!,
				uv: [f32(1.0), 0.0]! },
			neomys.Vertex{ pos: [f32(0.5), 0.0, 0.5]!, color: [f32(1), 1, 1, 1]!,
				uv: [f32(1.0), 1.0]! },
			neomys.Vertex{ pos: [f32(-0.5), 0.0, 0.5]!, color: [f32(1), 1, 1, 1]!,
				uv: [f32(0.0), 1.0]! },
		]
		// Counter-clockwise seen from above.
		indices: [u32(0), 3, 2, 2, 1, 0]
	}
	mut tile := renderer.upload_mesh(slab)!
	mut pipeline := build_pipeline(mut renderer)!
	defer {
		renderer.destroy_custom_pipeline(mut pipeline) or {}
		renderer.destroy_mesh(mut tile) or {}
	}

	mut slabs := []neomys.Instance{cap: 576}
	for row in 0 .. 24 {
		for col in 0 .. 24 {
			tint := 0.9 + f32((row * 13 + col * 7) % 9) * 0.012
			slabs << neomys.Instance{
				transform: neomys.mat4_translate(f32(col) - 12.0, 0.0, f32(row) - 12.0)
				tint:      [f32(tint), tint, tint * 1.01, 1.0]!
			}
		}
	}

	mut frame := 0
	for {
		if !window.poll() {
			break
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
			// The swapchain's pass identity changed: rebuild the custom pipeline.
			renderer.destroy_custom_pipeline(mut pipeline) or {}
			pipeline = build_pipeline(mut renderer)!
		}
		eye := [f32(math.cos(f32(frame) * 0.004) * 14.0), 7.5,
			f32(math.sin(f32(frame) * 0.004) * 14.0)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 0.0, 0.0]!, [f32(0.0), 1.0, 0.0]!)
		aspect := f32(renderer.width) / f32(renderer.height)
		vp := neomys.mat4_mul(neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 80.0),
			view)
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_custom_instanced_handle(tile, vp, slabs, pipeline)!
		renderer.end_view(mut frame_view)!
		frame++
	}
}
```

Expected: a continuous veined stone floor with no visible tile seams — the pattern is computed from
world position, and the 576 slabs cost one instanced draw. Tinting each slab slightly breaks up the
repetition.

## Rules and gotchas

* **One `Mat4` push constant, nothing else.** Pack extra values into unused elements; there is no
  second push range.
* **The instance buffer is always bound.** A vertex shader that ignores binding 1 is fine, but the
  locations 3–7 are reserved.
* **No streaming custom draw.** Upload a `MeshHandle` first.
* **Rebuild after resize.** A custom pipeline carries a target/pass identity; keep that owner token,
  not just the pipeline.
* **Set 0 is the active texture.** Calling `set_custom_texture` is not a thing; use
  `draw_custom_*_textured_*` to bind one.
* **`destroy_custom_pipeline` outside a frame**, or it errors.
* **`blend_mode = .multiply` is for composites**, not for materials; it assumes a full-screen pass.

Next: [Streaming and async](09-streaming-and-async.md) — loading meshes and textures without
stalling the frame.