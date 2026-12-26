# 08 — Custom pipelines and shaders

Prev: [07 — Text and fonts](07-text-and-fonts.md) · Index: [Neomys tutorials](README.md) · Next: [09 — Compute shaders](09-compute-shaders.md)

![Tutorial 08 preview: animated ripple shader](files/08-pipelines/preview.png)

## What you will build

You will write your own GLSL vertex and fragment shaders. You will compile them to
SPIR-V, wrap them in a `CustomPipeline`, and draw an animated fullscreen ripple effect.
The program also rebuilds the pipeline when the window resizes.

You need the Neomys installation from [00 — Installation](00-installation.md) and the
window loop from [01 — Window and first frame](01-window-and-first-frame.md). You also
need `glslangValidator` on your `PATH` to compile GLSL.

## Built-in pipelines and custom pipelines

Up to now you used built-in pipelines: `draw_rect`, `draw_mesh`, `draw_lit_handle`, and
the other `draw_*` calls choose an engine shader for you.

A `CustomPipeline` runs **your** shader SPIR-V inside a Neomys render pass. It still uses
the renderer's command buffer, depth state, batching rules, and error checks. It has a
fixed contract:

| Input | Location or binding | Meaning |
| --- | --- | --- |
| Vertex buffer | binding 0, locations 0, 1, 2 | `neomys.Vertex`: `vec3` position, `vec4` colour, `vec2` uv |
| Instance buffer | binding 1, locations 3–7 | `neomys.Instance`: four `vec4` matrix rows and one `vec4` tint |
| Texture | descriptor set 0, binding 0 | the active texture, or a white 1×1 texture |
| Push constants | offset 0 | exactly one 64-byte `mat4` |

The instance buffer is bound for every custom draw. A shader that does not use instancing
can ignore locations 3–7, but those locations are reserved. A custom pipeline also cannot
add its own descriptor bindings. Use the active texture on set 0 if you need an image.

The renderer copies the `mat4` you pass to `draw_custom_*` into the push constant. Both
shader stages can read it. For a fullscreen effect, the transform matrix is not needed,
so this tutorial stores two scalar values in row 0.

Custom draws use a cached `MeshHandle` from `upload_mesh`. There is no streaming custom
draw. Upload your mesh once, then reuse the handle.

The files for this tutorial are:

```text
shrew/neomys/tutorials/files/08-pipelines/
  main.v
  shaders/ripple.vert
  shaders/ripple.frag
  shaders/ripple.vert.spv
  shaders/ripple.frag.spv
```

The `.spv` files are the compiled shaders. The program embeds them at build time, so the
binary does not read shader files at run time.

## Step 1 — Write the vertex shader

The vertex shader reads the fixed vertex layout. It passes the UV to the fragment shader.
It also declares the push constant block that both stages share.

Create `shrew/neomys/tutorials/files/08-pipelines/shaders/ripple.vert`:

```glsl
#version 450

// Neomys binds a fixed vertex layout for custom pipelines:
// location 0 = position (vec3), location 1 = colour (vec4), location 2 = uv (vec2).
// This tutorial draws one fullscreen triangle already in normalised device coordinates,
// so it reads the position and UV only. Location 1 (colour) stays unused.
layout(location = 0) in vec3 a_position;
layout(location = 1) in vec4 a_color;
layout(location = 2) in vec2 a_uv;

// Pass the UV to the fragment shader. Across the fullscreen triangle this covers 0..1
// over the visible viewport.
layout(location = 0) out vec2 v_uv;

// A custom pipeline gets exactly one 64-byte mat4 push constant, visible to both stages.
// The material only needs time and aspect, so it packs them into row 0:
// data[0][0] = time in seconds, data[0][1] = aspect ratio.
layout(push_constant) uniform Push {
    mat4 data;
} pc;

void main() {
    // Positions are already in normalised device coordinates (-1..1).
    gl_Position = vec4(a_position.xy, 0.0, 1.0);
    v_uv = a_uv;
}
```

The shader keeps locations 0, 1, and 2 declared even though it uses only position and UV.
This matches the canonical `neomys.Vertex` layout and keeps the shader easy to extend.
A 3D custom shader reads the full vertex and multiplies from the left:

```glsl
// Example only: a 3D transform uses the whole mat4 push constant.
gl_Position = vec4(a_position, 1.0) * pc.data;
```

Neomys matrices are row-major. This convention matches all built-in shaders and chapter
[03 — Meshes and cameras](03-meshes-and-cameras.md).

## Step 2 — Write the fragment shader

The fragment shader turns the viewport UV into an animated pattern. It uses the time and
aspect ratio from row 0 of the push constant.

Create `shrew/neomys/tutorials/files/08-pipelines/shaders/ripple.frag`:

```glsl
#version 450

// The vertex shader passes viewport UVs: (0, 0) at the top-left, (1, 1) at the bottom-right.
layout(location = 0) in vec2 v_uv;

// One colour attachment, the window's swapchain image.
layout(location = 0) out vec4 out_color;

// Same push constant as the vertex shader. Row 0 holds x = time, y = aspect ratio.
layout(push_constant) uniform Push {
    mat4 data;
} pc;

void main() {
    float t = pc.data[0][0];
    float aspect = pc.data[0][1];

    // Move the origin to the centre. Multiply x by aspect so the rings stay round on
    // wide windows instead of stretching with the window.
    vec2 p = (v_uv - 0.5) * 2.0;
    p.x *= aspect;

    float radius = length(p);
    float angle = atan(p.y, p.x);

    // Three waves add together: circular rings, a slow twist, and a moving cross wave.
    float wave = sin(radius * 18.0 - t * 2.2)
        + 0.45 * sin(angle * 3.0 + radius * 9.0 + t * 0.8)
        + 0.25 * sin(p.x * 5.0 + p.y * 7.0 - t * 1.1);
    float bands = 0.5 + 0.5 * sin(wave * 2.4);

    // Map the wave value to a deep-blue to cyan palette.
    vec3 deep = vec3(0.015, 0.04, 0.11);
    vec3 cyan = vec3(0.10, 0.72, 0.88);
    vec3 color = mix(deep, cyan, bands * bands);

    // Add a warm centre glow and darken the outer rim with a vignette.
    float core = exp(-radius * 3.0);
    color += vec3(1.0, 0.42, 0.12) * pow(core, 2.0) * 0.7;
    color *= 1.0 - 0.45 * smoothstep(0.75, 1.75, radius);

    out_color = vec4(color, 1.0);
}
```

The shader writes one colour to one output. It does not sample a texture, so set 0 is
unused. If your shader samples a texture, declare
`layout(set = 0, binding = 0) uniform sampler2D tex;` and draw with
`renderer.draw_custom_textured_handle(mesh, mvp, &texture, pipeline)!`.

## Step 3 — Compile GLSL to SPIR-V

The renderer loads SPIR-V, not GLSL. Compile both shader files with
`glslangValidator`:

```sh
cd shrew/neomys/tutorials/files/08-pipelines
glslangValidator -V --target-env vulkan1.2 -o shaders/ripple.vert.spv shaders/ripple.vert
glslangValidator -V --target-env vulkan1.2 -o shaders/ripple.frag.spv shaders/ripple.frag
cd -
```

The tutorial folder already has the compiled `.spv` files. Recompile them every time you
change a `.vert` or `.frag` file. `glslangValidator` is a build-time tool only. The
renderer program does not need it at run time.

The `.spv` files are embedded in the program with `$embed_file`. The path in
`$embed_file` is relative to `main.v`:

```v
vert_file := $embed_file('shaders/ripple.vert.spv')
frag_file := $embed_file('shaders/ripple.frag.spv')
```

The `$embed_file` data is bytes in memory. The renderer wants SPIR-V as 32-bit words. The
helper below copies the bytes into a `[]u32`. This is the same code as in `main.v`:

```v
// Copies an embedded SPIR-V file into the u32 word array the renderer expects.
fn embedded_words(data &u8, byte_len int) []u32 {
	if byte_len == 0 || byte_len % 4 != 0 {
		panic('SPIR-V file is empty or not a multiple of four bytes')
	}
	mut words := []u32{len: byte_len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(data), byte_len)
	}
	return words
}
```

If you keep shader files next to the executable instead of embedding them, read the
bytes with `os.read_bytes(path)!`, check that the length is a non-zero multiple of four,
and copy them into `[]u32` in the same way. The renderer only needs the words.

## Step 4 — Create the custom pipeline

`create_custom_pipeline` compiles the SPIR-V modules and creates the Vulkan pipeline for
the window pass. The options control blend, depth test, depth write, and back-face culling.
This fullscreen effect leaves depth off and blend off:

```v
// Builds the custom pipeline for the current window swapchain. A custom pipeline is tied
// to the window pass, so call this again after a resize.
fn create_ripple_pipeline(mut renderer neomys.Renderer) !neomys.CustomPipeline {
	vert_file := $embed_file('shaders/ripple.vert.spv')
	frag_file := $embed_file('shaders/ripple.frag.spv')
	vert_words := embedded_words(vert_file.data(), vert_file.len)
	frag_words := embedded_words(frag_file.data(), frag_file.len)
	return renderer.create_custom_pipeline(vert_words, frag_words, neomys.CustomPipelineOptions{
		blend: false // Opaque fullscreen effect: no alpha blending needed.
	})!
}
```

For a visible 3D material, use depth test and depth write, and usually cull back faces:

```v
// Example options for a solid 3D custom material.
neomys.CustomPipelineOptions{
	depth_test:  true
	depth_write: true
	cull_back:   true
	blend:       false
}
```

There are two target variants as well:

* `create_custom_pipeline_for_target(target, vert_words, frag_words, options)` builds a
  pipeline for an offscreen `RenderTarget`.
* `create_custom_pipeline_for_target_post(target, vert_words, frag_words, options)` builds
  a post pass that loads the target colour and can sample its depth.

## Step 5 — Upload the fullscreen triangle

One large triangle covers the whole viewport. The GPU clips the parts outside the
normalised device box (-1 to 1). This avoids a seam between two triangles.

The mesh uses the standard `neomys.Vertex` layout. The UVs extend from 0 to 2 at the
triangle corners. Interpolation inside the visible viewport gives UVs from 0 to 1.

```v
// One triangle larger than the viewport covers every pixel. The GPU clips the parts
// outside the -1..1 box, so no seam appears between two triangles.
fn fullscreen_triangle() neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-1.0), -1.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(3.0), -1.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(2.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(-1.0), 3.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 2.0]!
			},
		]
		indices:  [u32(0), 1, 2]
	}
}
```

Upload it once after the renderer exists:

```v
	// Custom draws use a cached mesh handle, never a streaming draw. Upload once.
	mut triangle := renderer.upload_mesh(fullscreen_triangle())!
	defer {
		renderer.destroy_mesh(mut triangle) or {}
	}
	// Build the pipeline once for the initial window pass.
	mut pipeline := create_ripple_pipeline(mut renderer)!
	defer {
		renderer.destroy_custom_pipeline(mut pipeline) or {}
	}
```

## Step 6 — Draw and handle resize

A custom pipeline belongs to the render pass and target format it was created for. When
the window resizes, `renderer.resize` recreates the swapchain. The old pipeline is stale.
Destroy it **before** `renderer.resize`, then create a new one after the resize. Destroy a
pipeline outside a frame.

`begin_view` can also return `false` after an out-of-date acquire. That path can rebuild
the swapchain too. Rebuild the pipeline before the next frame.

The main loop in `main.v` does both checks:

```v
	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			// A minimised window has a zero-sized drawable. Wait and try again.
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// A resize recreates the swapchain. The old pipeline belongs to the old
			// window pass and cannot be used again, so destroy it and rebuild it.
			renderer.destroy_custom_pipeline(mut pipeline)!
			renderer.resize(window.width, window.height)!
			pipeline = create_ripple_pipeline(mut renderer)!
		}
		if !renderer.begin_view(mut frame_view)! {
			// An out-of-date acquire can also rebuild the swapchain behind the scenes.
			// The pipeline is stale now, so rebuild it before the next frame.
			renderer.destroy_custom_pipeline(mut pipeline) or {}
			pipeline = create_ripple_pipeline(mut renderer)!
			continue
		}

		t := f32(frame) * 0.016
		aspect := f32(renderer.width) / f32(renderer.height)
		// Neomys pushes one Mat4 to the shaders. Start from identity and put the two
		// scalar inputs in the first row, as both shaders expect.
		mut push := neomys.mat4_identity()
		push[0][0] = t
		push[0][1] = aspect
		renderer.draw_custom_handle(triangle, push, pipeline)!

		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
```

`draw_custom_handle(triangle, push, pipeline)` records one draw into the current frame.
It does not submit anything yet. `renderer.end_view` submits the frame and presents it.

The full program is `shrew/neomys/tutorials/files/08-pipelines/main.v`. It opens a
960×600 window, accepts an optional frame limit, and cleans up the mesh, pipeline,
renderer, and window in reverse order.

## Step 7 — Build and run

Run these commands from the repository root:

```sh
v -d x11 -o /tmp/tutorial08 shrew/neomys/tutorials/files/08-pipelines/main.v
/tmp/tutorial08 60
```

This chapter opens an X11 window. Compile with `-d x11` on a desktop with X11 development files.
If you change a shader,
recompile the `.spv` files from Step 3 before rebuilding the program.

Expected result: a 960×600 window shows an animated blue and cyan ripple pattern with a
warm glowing centre. After 60 frames the program prints:

```text
rendered 60 custom-pipeline frames
```

Resize the window while it runs. The ripples stay round because the shader uses the new
aspect ratio, and the pipeline is rebuilt for the new swapchain.

## Try it yourself

1. Change the colours in `ripple.frag` from deep blue and cyan to purple and orange.
   Recompile both `.spv` files and rebuild `main.v`.
2. Change `radius * 18.0` to a larger value. The rings become closer together.
3. Change the draw call to `draw_custom_textured_handle`, add a `sampler2D` to the
   fragment shader, and sample a texture from [04 — Textures and render targets](04-textures-and-render-targets.md).
4. Set `push[0][0] = 0.0` instead of the frame time. The pattern stops moving.

## Rules to remember

* **One `mat4` push constant, at offset 0.** Pack extra values into unused elements, or
  pass them with a uniform buffer if the pipeline contract allows it. There is no second
  push constant range.
* **Locations 0–2 are `neomys.Vertex`.** Locations 3–7 are the always-bound instance
  stream. Do not reuse those locations for vertex data.
* **Set 0 is the active texture.** Use `draw_custom_textured_handle` (or the instanced
  textured variant) to bind a texture. There is no `set_custom_texture` call.
* **Custom draws need a `MeshHandle`.** Upload the mesh once with `upload_mesh`.
* **Rebuild after resize.** A stale pipeline returns an error that tells you to recreate
  it. Destroy the old pipeline outside a frame and create it again.
* **Destroy pipelines outside a frame**, and destroy them before the renderer.
* **`blend_mode = .multiply` is for composite passes.** For normal materials, use alpha
  blend or turn blend off.

For the full API table and more examples, read
[08 — Custom pipelines](../doc/08-custom-pipelines.md) and
[shrew/neomys/examples/shaders/custom_shader.v](../examples/shaders/custom_shader.v).

Prev: [07 — Text and fonts](07-text-and-fonts.md) · Index: [Neomys tutorials](README.md) · Next: [09 — Compute shaders](09-compute-shaders.md)
