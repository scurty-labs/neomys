# Neomys documentation

Neomys is the renderer under Shrew: one V module that owns the Vulkan device, the swapchain, the
frame, and every GPU object a game draws with. The game says *draw this*; Neomys records it, orders
it, barriers it, submits it, and presents it. Application code never needs a Vulkan handle: the only
Vulkan types in the public surface are the `Instance` and `SurfaceKHR` arguments that a custom window
provider passes back. Nothing below the API knows what a sprite or a scene is.

New to Neomys? The [tutorials](../tutorials/README.md) are an ordered, step-by-step course with
matching runnable files. Start at [installation](../tutorials/00-installation.md), then build up
from a window to pipelines, compute and diagnostics. Chapter 15 of the tutorials is a dedicated
environment-variable reference.

These docs are for two readers at once:

* **a developer learning the module** — read the numbered chapters in order, run the example each
  one points at, and change it;
* **a developer with a specific question** — jump to a chapter's *API* table or to the generated
  [API reference](15-api-reference.md) and copy the signature.

Every system chapter (03–14) follows the same shape, so you always know where to look. Chapter 01
is the map, 02 is the tutorial, 15 is generated, 16 is a cookbook of combined recipes, and 17 is a
task-first index into the otherwise flat API:

| Section | What it answers |
| --- | --- |
| **What it is** | the mental model, in plain language |
| **What it does** | the detailed behaviour: ordering, limits, defaults, lifetimes |
| **The API** | the exact functions and types for that system |
| **A real-world example** | a scenario with code you can run and change |
| **Illustration** | a diagram of the data or call flow |
| **Rules and gotchas** | the things that bite |

## Read this first

1. [Architecture](01-architecture.md) — the map: what exists, who owns what, what a frame looks like.
2. [Getting started](02-getting-started.md) — a window, a frame, a triangle, a capture.
3. Then the system you need, then the [cookbook](16-cookbook.md) when you want to combine systems.

## The map

```mermaid
flowchart LR
  subgraph Game["Your game"]
    Loop["Game loop"]
    Scene["Scene state"]
  end

  subgraph Neomys["neomys"]
    direction TB
    R["Renderer<br/>device + frame"]
    subgraph Recording["Record"]
      Draws["draw_* calls"]
      Arrays["Frame arrays<br/>mesh, lit, instances"]
    end
    subgraph Systems["Systems"]
      Cull["GPU culling"]
      Compute["Compute jobs"]
      Stream["Streaming"]
      Graph["Render graph"]
      Shadow["Shadow maps"]
    end
    Out["Swapchain or<br/>RenderTarget"]
  end

  Loop --> R
  Scene --> Draws
  R --> Arrays --> Out
  Systems --> Arrays
  Cull --> Compute
  Stream --> Arrays
  Graph --> Compute
  Shadow --> Arrays

  classDef actor fill:#E0F2FE,stroke:#0369A1,color:#0C4A6E;
  classDef control fill:#F5F3FF,stroke:#7C3AED,color:#4C1D95;
  classDef runtime fill:#DCFCE7,stroke:#16A34A,color:#14532D;
  classDef data fill:#FEF3C7,stroke:#D97706,color:#78350F;
  class Loop,Scene actor;
  class R,Draws control;
  class Arrays,Out,Cull,Compute,Stream,Graph,Shadow runtime;
```

## The chapters

| # | Chapter | You will learn | Example to run |
| --- | --- | --- | --- |
| 01 | [Architecture](01-architecture.md) | the systems, ownership rules, one frame end to end | `basics/clear.v` |
| 02 | [Getting started](02-getting-started.md) | create, draw, present, resize, capture, headless | `basics/triangle.v`, `basics/clear.v` |
| 03 | [Meshes and instances](03-meshes-and-instances.md) | `Mesh`, `Instance`, batching, handles, transparency, sprites, text | `basics/rotating_cubes.v`, `basics/text.v` |
| 04 | [Textures and targets](04-textures-and-targets.md) | sampling, formats, mipmaps, render targets, MSAA, post passes | `rendering/textured_cubes.v`, `rendering/render_to_texture.v` |
| 05 | [Lighting and shadows](05-lighting-and-shadows.md) | typed lights, lit materials, shadow maps, sky, SSAO | `lighting/lighting.v`, `shadows/shadow_cubes.v`, `lighting/ssao.v` |
| 06 | [GPU culling](06-culling.md) | frustum culling on the GPU, indirect draws, live instance updates | `compute/gpu_culled_cubes.v` |
| 07 | [Compute](07-compute.md) | your own SPIR-V, storage buffers, dispatches, GPU particles, GPU-driven instancing | `compute/compute_particles.v`, `rendering/indirect_cubes.v` |
| 08 | [Custom pipelines](08-custom-pipelines.md) | your shaders inside Neomys' passes, instancing, post passes | `shaders/custom_shader.v` |
| 09 | [Streaming and async uploads](09-streaming-and-async.md) | budgeted asset streaming, priorities, cancellation, async meshes | `pbr/streaming_assets.v` |
| 10 | [Render graph](10-render-graph.md) | declaring passes, automatic aliasing, barriers declared with `mark_usage`, graph compute | `compute/graph_particles.v` |
| 11 | [Metrics and diagnostics](11-metrics-and-diagnostics.md) | frame timing, memory, custom metrics, trace channel, validation | `rendering/diagnostics_hud.v`, `benchmarks/perf_audit.v` |
| 12 | [Windows and input](12-windows-and-input.md) | X11 (opt-in with `-d x11`) and SDL windows, polling, `Key`, clicks, resizing | `basics/sdl_clear.v` |
| 13 | [Math and cameras](13-math-and-cameras.md) | the row-major `Mat4` convention, transforms, `Camera`, turntable controls | `basics/rotating_cubes.v`, `rendering/picking.v` |
| 14 | [Assets and fonts](14-assets-and-fonts.md) | OBJ/MTL loading, image files, material groups, bitmap text, TrueType and BMFont faces | `pbr/model_viewer.v`, `basics/text.v` |
| 15 | [API reference](15-api-reference.md) | every public function, struct, enum, const (generated) | — |
| 16 | [Cookbook](16-cookbook.md) | recipes that combine systems | several |
| 17 | [API index](17-api-index.md) | find the call for a task when you do not know its name | — |

## Conventions in these docs

**Code is V.** `!` means the call can fail; `or { ... }` handles it. Every drawing function returns
`!` and rejects misuse (wrong frame state, destroyed handle, stale handle) instead of corrupting the
command stream. `unsafe` only appears where a mapped GPU buffer is written.

**Matrices are row-major `[4][4]f32`,** and the vertex shaders multiply from the left:
`world_pos * model * view_projection`. Translation lives in `m[0][3]`, `m[1][3]`, `m[2][3]`.
See [chapter 13](13-math-and-cameras.md).

**Handles are values, ownership is explicit.**

| You create | You destroy | Notes |
| --- | --- | --- |
| `MeshHandle` (`upload_mesh`) | `destroy_mesh` | geometry lives on the GPU |
| `LitMeshHandle` (`upload_lit_mesh`) | `destroy_lit_mesh` | geometry + normals |
| `Texture` | `destroy_texture` | do not copy a `Texture` value |
| `RenderTarget` | `destroy_render_target` | invalidates pipelines made for it |
| `ShadowMap` | `destroy_shadow_map` | |
| `CullSystem` | `destroy_cull_system` | |
| `ComputeBuffer` | `destroy_compute_buffer` | |
| `ComputePipeline` | `destroy_compute_pipeline` | |
| `ComputeJob` | `destroy_compute_job` | buffers stay yours |
| `CustomPipeline` | `destroy_custom_pipeline` | recreate after a swapchain resize |
| `Buffer` (`create_storage_buffer` / `create_uniform_buffer`) | `destroy_buffer` | |
| `nfont.BitmapFont` | `destroy_texture(font.texture)` | built-in 3×5 fallback |
| `nfont.FontAtlas` | `nfont.FontAtlas.destroy(r)` | BMFont `.fnt` + page textures |
| `neomys.font.core.Font` | `Font.destroy()` | face, metrics and layout only; `shrew.font.Font` is the same alias |
| `neomys.font.Font` | `Font.destroy(r)` | atlas plus face |
| `Renderer` | `destroy` | destroys everything else |

A destroyed handle is detected: passing it again returns an error rather than a use-after-free.
The same is true for a handle from a previous renderer or an earlier generation of the same object.

**The frame owns short-lived data.** `draw_mesh`, `draw_mesh_instanced`, `draw_rect`, `draw_sprites`
copy into per-frame arrays. You never allocate GPU memory to draw a `Mesh`, and you never free one.
`upload_mesh` is the opposite: it allocates once and draws from a stable handle.

**Errors are cheap and specific.** The message names the call, the expectation, and the actual
value, e.g. `draw_culled: use the mesh the cull system was created for`.

## Repository layout

```
shrew-development-v/  the module repository
  shrew/neomys/       the renderer module: one .v file per system, plus v.mod
    shaders/          GLSL sources and committed SPIR-V, embedded at compile time
    mathx/            bundled math submodule (import neomys.mathx)
    vulkan/           bundled Vulkan bindings submodule (import neomys.vulkan)
    examples/         runnable programs, grouped by theme:
                      basics/ benchmarks/ compute/ lighting/ pbr/ rendering/ shaders/ shadows/
                      (plus assets/ for the shared OBJ model)
    tests/            correctness suite, grouped by system:
                      core/ content/ draw/ lighting/ shadows/ pbr/ graph/ window/
                      capture/ metrics/ (plus assets/ and golden/ for data)
    scripts/          every shell entry point
    tutorials/        ordered step-by-step course with matching runnable files
    doc/              these chapters and the generated API reference
  shrew/neomys-examples/  showcase examples and their large assets:
                      nature-scene/ (with shaders), pbr/ship.v,
                      assets/SpaceShip/, assets/StylizedNatureMegaKit/
```

`mathx` and `vulkan` are bundled submodules inside `neomys` (`import neomys.mathx`,
`import neomys.vulkan`). `neomys.Mat4`/`neomys.Camera` are aliases of the `mathx` types, so either
spelling works. Copying the `neomys` directory into `~/.vmodules/neomys` includes both submodules;
no separate install or link is needed.

No shell script lives outside `scripts/`:

| Script | What it does |
| --- | --- |
| `scripts/test.sh` | build and run the suite on lavapipe under Xvfb (no GPU needed); headless tests use parallel jobs; `--only test:NAME` or `--only example:NAME` selects one item |
| `scripts/gpu_gate.sh` | the same matrix on the real GPU and display |
| `scripts/capture_gallery.sh` | screenshot gallery of the examples and tests |
| `scripts/run_example.sh NAME` | build and run one example by name; searches `examples/` and `../neomys-examples/` |
| `scripts/build_shaders.sh [--check]` | compile engine GLSL into the committed SPIR-V |
| `scripts/build_nature_shaders.sh [--check]` | compile the nature scene's shaders |
| `scripts/check_embeds.sh` | verify every `$embed_file` target exists before a build |
| `scripts/check_deps.sh` | verify the SDL3, glslang and bundled-module dependencies |

The harness reads `scripts/test-manifest.tsv` and finds each source in whichever test or example
directory holds it, so moving a test or example between groups does not need a second list. It
fails when a test or example file is missing from the manifest. Headless tests run in parallel
with separate logs; display tests run one at a time on one Xvfb server. The repository front door
`./scripts/test.sh full` runs this suite and the Shrew suite together.

## Running the examples

```sh
# windowed example: needs a display; this one uses the opt-in X11 provider
v -d x11 -g run shrew/neomys/examples/basics/triangle.v

# SDL3 example: works in the default build without X11
v -g run shrew/neomys/examples/basics/sdl_clear.v

# same thing without a desktop session
xvfb-run -a v -d x11 -g run shrew/neomys/examples/basics/triangle.v 60

# headless tests (no window, no display)
./shrew/neomys/scripts/test.sh

# full local/CI front door from the repository root
./scripts/test.sh full
./scripts/test.sh full --suite neomys --jobs 8
```

Most examples live under `shrew/neomys/examples/` and accept an optional frame count and exit by
themselves: `v -d x11 -g run shrew/neomys/examples/basics/triangle.v 120`.
`shrew/neomys/examples/basics/enumerate.v` lists devices and capabilities,
`shrew/neomys/examples/rendering/picking.v` shows screen-to-world picking, and
`shrew/neomys/examples/benchmarks/perf_audit.v` prints a timing table for every draw path. The full
nature scene and ship viewer remain in `shrew/neomys-examples/`.

## Checking the examples in these pages

Every complete example (a block that starts with `module main` and defines `fn main`) in `README.md`
and `doc/` is compiled, together with every file under `tutorials/files/`:

```sh
python3 doc/tools/check_doc_examples.py
```

It extracts documentation examples to `.doccheck/` and builds each source with `v`. The check
fails if the README rotating-cube example is missing or incomplete, or if any source does not build.
Fragments are not compiled by that check; the generated API reference is the authority for
signatures.

## About the diagrams

Diagrams are Mermaid so they render in GitHub, in editors, and in the doc viewer. They were
authored with the `mermaid-diagrams` skill (semantic colors: blue = caller, purple = Neomys control
path, green = GPU runtime work, amber = data, red = failure).