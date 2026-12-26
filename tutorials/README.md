# Neomys tutorials

These tutorials teach Neomys in order. Each chapter explains one part of the renderer, shows small
code steps, and points to a complete runnable file under `tutorials/files/` with comments. The
files are compiled and checked with the same repository version.

Start at [00 — Installation and verification](00-installation.md). It installs Neomys with its
bundled `mathx` and `vulkan` submodules and the external `sdl` V module, and proves that Vulkan and
Neomys work before you write your first window.

## Learning path

| # | Tutorial | You will build | Matching file |
| --- | --- | --- | --- |
| 00 | [Installation and verification](00-installation.md) | An install of Neomys and the SDL V module, a headless device check and a compiled window | [`files/00-install/verify.v`](files/00-install/verify.v) |
| 01 | [Window and first frame](01-window-and-first-frame.md) | An X11 window (with `-d x11`), renderer, view, clear loop, resize handling and clean shutdown | [`files/01-window/main.v`](files/01-window/main.v) |
| 02 | [Drawing in 2D](02-drawing-in-2d.md) | Coloured shapes, alpha, animation, keyboard and mouse input | [`files/02-2d/main.v`](files/02-2d/main.v) |
| 03 | [3D meshes, camera and transforms](03-meshes-and-cameras.md) | A cube from vertices and indices, a camera and a rotating model matrix | [`files/03-meshes/main.v`](files/03-meshes/main.v) |
| 04 | [Textures and render targets](04-textures-and-render-targets.md) | A textured quad, an offscreen render target, readback and sampling the target in the window | [`files/04-textures/main.v`](files/04-textures/main.v) |
| 05 | [Lighting and shadows](05-lighting-and-shadows.md) | Lit meshes, a directional sun and a shadow map | [`files/05-lighting/main.v`](files/05-lighting/main.v) |
| 06 | [PBR models and materials](06-pbr-models-and-materials.md) | An OBJ model with a PBR material, textures, lights and an environment | [`files/06-pbr/main.v`](files/06-pbr/main.v) |
| 07 | [Text and fonts](07-text-and-fonts.md) | The bitmap font, the default HUD face and a larger TrueType face with wrapping | [`files/07-text/main.v`](files/07-text/main.v) |
| 08 | [Custom pipelines and shaders](08-custom-pipelines.md) | GLSL vertex and fragment shaders, compiled SPIR-V and a custom draw pipeline | [`files/08-pipelines/main.v`](files/08-pipelines/main.v) |
| 09 | [Compute shaders](09-compute-shaders.md) | A compute pipeline, storage buffers, dispatch and readback | [`files/09-compute/main.v`](files/09-compute/main.v) |
| 10 | [Instancing and GPU culling](10-instancing-and-gpu-culling.md) | Instanced draws, a cull system and indirect GPU-driven drawing | [`files/10-culling/main.v`](files/10-culling/main.v) |
| 11 | [Render graph](11-render-graph.md) | Graph passes, resource alias planning, usage barriers and compute snapshots | [`files/11-render-graph/main.v`](files/11-render-graph/main.v) |
| 12 | [Diagnostics and metrics](12-diagnostics-and-metrics.md) | Caps, limits, frame timing, stats, validation messages and a text HUD | [`files/12-diagnostics/main.v`](files/12-diagnostics/main.v) |
| 13 | [Streaming and async uploads](13-streaming-and-async.md) | Budgeted asset streaming, priorities, cancellation and async mesh upload | [`files/13-streaming/main.v`](files/13-streaming/main.v) |
| 14 | [Windows, SDL and input](14-windows-sdl-and-input.md) | An SDL3 window, keyboard/mouse/wheel/text input and the SurfaceProvider contract | [`files/14-windows/main.v`](files/14-windows/main.v) |
| 15 | [Environment variables](15-environment-variables.md) | A reference for runtime, test, build and system environment variables | — |

## How to use the tutorials

1. Install the prerequisites in [00 — Installation and verification](00-installation.md).
2. Read the chapters in order. Each chapter assumes the previous one.
3. Keep the matching `.v` file open beside the chapter. Each numbered code step matches that file,
   and the file has comments on the same steps. Example-only snippets are marked.
4. Build and run the chapter. The build and run commands are at the end of each chapter.

All code files use the same module layout as the rest of the repository. Build them from the
repository root, or from the tutorial directory when the chapter says to use its assets. In a
standalone Neomys checkout, replace `shrew/neomys/` in these commands with the checkout root:

```sh
v -d x11 -o /tmp/neomys-tutorial-01 shrew/neomys/tutorials/files/01-window/main.v
/tmp/neomys-tutorial-01 120
```

Chapters 01 through 08, 10 and 12 open an X11 window. Compile them with `-d x11` and run them in
a desktop session. Chapter 14 uses SDL3 and runs in the default build. Headless programs run
directly. The tutorial files have `// Build:` and `// Run:` comments at the top.

## Enabling X11

X11 is off by default. The default build does not need X11 headers or `libX11`, and it does not
link `-lX11`. In the default build, `neomys.create_window` compiles but returns an error. Use an
SDL3 window (`create_sdl_window`, chapter 14) or a headless renderer instead.

To use the X11 window provider, install X11 development files and compile with `-d x11`:

```sh
v -d x11 -o /tmp/neomys-tutorial-01 shrew/neomys/tutorials/files/01-window/main.v
```

Chapters 01 through 08, 10 and 12 open an X11 window and need `-d x11` and an X display. Chapters
00, 09, 11 and 13 are headless and chapter 14 uses SDL3; they work in the default build.

## Files that match the chapters

The code lives under `tutorials/files/`:

```text
tutorials/
  README.md
  00-installation.md
  01-window-and-first-frame.md
  ...
  15-environment-variables.md
  files/
    00-install/verify.v
    01-window/main.v
    02-2d/main.v
    ...
    06-pbr/main.v, cube.obj, cube.mtl
    08-pipelines/main.v, shaders/ripple.vert, ripple.frag, ripple.*.spv
    09-compute/main.v, shaders/transform.comp, transform.comp.spv
    14-windows/main.v
```

Each chapter links its matching files. Each project folder also holds `preview.png`, the PNG shown
at the top of its chapter; update it when you change the tutorial's visuals. Shader tutorials keep
both the GLSL source and the compiled SPIR-V so the example runs without a shader compiler. Rebuild SPIR-V with `glslangValidator -V`
when you change a shader; the chapter shows the exact command.

## Environment variables

[15 — Environment variables](15-environment-variables.md) is a dedicated reference. It covers:

- Neomys runtime variables such as `NEOMYS_PRESENT_MODE`, `NEOMYS_FRAME_DELAY_MS`,
  `NEOMYS_PIPELINE_CACHE` and `NEOMYS_PBR_PROFILE`;
- test and capture hooks such as `NEOMYS_CAPTURE_PPM`, `NEOMYS_FRAME_BUDGET_MS` and
  `NEOMYS_REQUIRE_GPU_TIMESTAMPS`;
- build and harness variables such as `VMODULES`, `TMPDIR`, `ROOT` and `NEOMYS_TEST_JOBS`;
- system graphics and display variables such as `VK_DRIVER_FILES`, `VK_INSTANCE_LAYERS`,
  `VK_LOADER_DEBUG`, `DISPLAY`, `SDL_VIDEODRIVER` and `SDL_VIDEO_X11_SCALING_FACTOR`.

The chapter marks test-only variables and warns about forcing software Vulkan on a desktop.

## Where to go after the tutorials

- [Reference documentation](../doc/README.md) — the numbered chapters cover each system in depth,
  with rules, API tables and diagrams.
- [API reference](../doc/15-api-reference.md) — every public function, struct and enum, generated
  from the sources.
- [Cookbook](../doc/16-cookbook.md) — combined recipes for common tasks.
- [API index](../doc/17-api-index.md) — find a call by task.
- [Runnable examples](../examples/) — programs grouped by feature inside the module. The full
  nature scene and ship viewer stay in the [showcase examples](../../neomys-examples/).

If you find a mismatch between a tutorial and the current API, the generated API reference and the
source tree are the final authority. Update the tutorial and its matching file together.
