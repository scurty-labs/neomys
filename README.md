# Neomys

**A Vulkan renderer and 2D/3D drawing library for the V programming language.**

> [!WARNING]
> **Neomys is alpha software.** It is under active development. APIs can change without notice, and
> bugs are expected. Use it for experiments and prototypes, not production work. So far Neomys has
> only been tested on Linux; other platforms are untested.

Neomys owns the Vulkan device, swapchain, frame lifetime and GPU resources. Application code
records draws and views; Neomys orders them, inserts barriers, submits and presents. Application
code never needs a raw Vulkan handle, and every drawing call returns a specific error instead of
corrupting the command stream.

## Highlights

- **SDL3 by default, X11 optional.** `create_sdl_window` uses SDL3 and works in the default build
  without X11 headers. The native X11 provider is opt-in with `-d x11`; without it,
  `create_window` returns an error that points to the SDL backend.
- **2D drawing.** Batched rectangles, lines, quads and sprites with blend modes, textures, atlases,
  render targets, MSAA and split views. Text uses a built-in bitmap font, FreeType TrueType faces
  or BMFont atlases.
- **3D meshes and instancing.** Depth-tested meshes, cached GPU handles, instanced draws, model
  transforms, cameras and screen-to-world picking. Built-in helpers include `cube_mesh()` and
  `cube_lit_mesh()`.
- **PBR and lighting.** Metallic-roughness PBR with image-based lighting, OBJ/MTL and glTF models,
  KTX2 textures and meshopt decoding. Directional, point and spot lights support shadow atlases,
  alpha-tested and two-sided shadow casters, ambient occlusion, fog, procedural sky and glow.
  `RendererOptions.render_scale` renders the HDR/PBR scene below swapchain resolution and upscales
  it in the resolve (the 2D overlay stays full resolution), and `RendererOptions.low_shading`
  selects a cheap vertex-normal Lambert plus highlight PBR response for phones and integrated GPUs.
- **GPU-driven work.** Compute jobs and storage buffers, GPU particles, compute culling into
  indirect draws, and a render graph with automatic resource aliasing and barriers.
- **Custom rendering.** User SPIR-V pipelines, custom material shaders, post-processing and custom
  fullscreen passes.
- **Streaming and async upload.** Budgeted mesh and texture streaming with priorities, transfer
  slots and cancellation, so frames keep presenting while content arrives.
- **Diagnostics.** Frame and pass timing, GPU timestamp queries, memory statistics, custom metrics,
  a trace channel, on-screen HUD helpers and optional Vulkan validation.
- **Testable everywhere.** Headless rendering works without a window or display. The test suite
  runs on software Vulkan (lavapipe) under Xvfb, and a separate gate runs on a real GPU.

## Requirements

Neomys targets **V 0.5.2 or newer** and currently runs on **Linux**.

| Dependency | Needed for |
| --- | --- |
| [V](https://github.com/vlang/v) 0.5.2 or newer | Builds V programs and resolves modules |
| Vulkan loader and GPU driver | Instance, device, swapchain and rendering |
| [SDL3 3.4.20](https://github.com/libsdl-org/SDL/releases/tag/release-3.4.20) development files | Default SDL3 window provider (`pkg-config sdl3`) |
| SDL V module ([`vlang/sdl` `3.4.0` branch](https://github.com/vlang/sdl/tree/3.4.0)) | V bindings used by the SDL3 window provider |
| FreeType development files | `neomys.font` TrueType faces |
| X11 headers and `libX11` | Optional X11 provider, only when compiled with `-d x11` |
| `glslangValidator` | Rebuilds GLSL shaders; required by the test suite's shader checks |

`mathx` and the Vulkan V bindings are bundled inside `neomys/` at `neomys/mathx` and
`neomys/vulkan`. They are imported as `neomys.mathx` and `neomys.vulkan` and need no separate module
install or link.

SDL3 3.4.20 uses the `vlang/sdl` [`3.4.0` branch](https://github.com/vlang/sdl/tree/3.4.0).
The `vlang/sdl` repository has no separate `3.4.20` branch.

### Install the dependencies

Install V 0.5.2 or newer from [vlang/v](https://github.com/vlang/v), then install the system
packages for your distribution.

#### Arch Linux and EndeavourOS

```sh
sudo pacman -S --needed git pkg-config cmake ninja \
  vulkan-icd-loader vulkan-tools sdl3 freetype2 glslang

# Optional X11 window provider (compile with -d x11):
sudo pacman -S --needed libx11

# Install one Vulkan driver package as well:
#   NVIDIA: nvidia-utils
#   AMD:    vulkan-radeon
#   Intel:  vulkan-intel
#   No GPU: vulkan-swrast   # Mesa lavapipe, software Vulkan
```

#### Debian and Ubuntu

```sh
sudo apt-get update
sudo apt-get install -y build-essential git pkg-config cmake ninja-build \
  libfreetype-dev glslang-tools vulkan-tools libvulkan1 mesa-vulkan-drivers \
  libx11-dev libxext-dev libxrandr-dev libxi-dev libxcursor-dev \
  libxfixes-dev libxtst-dev libxss-dev libxkbcommon-dev

# If your release provides the SDL3 3.4.20 package, you can use it instead of
# building SDL3 from source:
# sudo apt-get install -y libsdl3-dev
```

These X11 development packages are required to build SDL3 from source with its X11 backend. They
also let you compile Neomys with `-d x11`.

Ubuntu 24.04 and some Debian releases do not provide SDL3 3.4.20 packages. Build and install it
from source in that case:

```sh
curl -fsSL "https://github.com/libsdl-org/SDL/archive/refs/tags/release-3.4.20.tar.gz" \
  | tar -xz -C /tmp
cmake -S /tmp/SDL-release-3.4.20 -B /tmp/sdl3-build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=/usr/local \
  -DSDL_SHARED=ON -DSDL_STATIC=OFF -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF \
  -DSDL_X11=ON -DSDL_X11_XTEST=ON -DSDL_WAYLAND=OFF -DSDL_KMSDRM=OFF \
  -DSDL_ALSA=OFF -DSDL_PULSEAUDIO=OFF -DSDL_PIPEWIRE=OFF -DSDL_JACK=OFF \
  -DSDL_HIDAPI=OFF
cmake --build /tmp/sdl3-build
sudo cmake --install /tmp/sdl3-build
sudo ldconfig
export PKG_CONFIG_PATH="/usr/local/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
```

#### SDL V module

Clone the SDL V module from the [`3.4.0` branch](https://github.com/vlang/sdl/tree/3.4.0)
(upstream commit `d4f8898`):

```sh
git clone https://github.com/vlang/sdl.git "$HOME/.vmodules/sdl"
git -C "$HOME/.vmodules/sdl" checkout 3.4.0
```

`scripts/check_deps.sh` in this checkout expects patched short commit `5849f59`. When you use the
upstream branch tip, run the check with the override:

```sh
NEOMYS_SDL_COMMIT=d4f8898 ./scripts/check_deps.sh
```

#### Neomys module

From the repository root, copy Neomys into `~/.vmodules`. The copy includes the module's
`examples/` folder, tutorials, docs, and bundled `mathx` and `vulkan` files, so no separate V
module install or link is needed:

```sh
mkdir -p "$HOME/.vmodules"
cp -a shrew/neomys "$HOME/.vmodules/neomys"
```

In a standalone Neomys checkout, use that checkout root as the copy source instead:

```sh
mkdir -p "$HOME/.vmodules"
cp -a /path/to/neomys "$HOME/.vmodules/neomys"
```

Do not copy or link `mathx` or `vulkan` separately. The copied `neomys/mathx` and `neomys/vulkan`
directories are the bundled modules. The sibling `neomys-examples/` showcase folder is not needed
to use Neomys as a library.

#### Verify the dependencies

```sh
v version
vulkaninfo --summary
pkg-config --modversion sdl3
pkg-config --modversion freetype2

# Needed to rebuild GLSL shaders and run the shader checks
glslangValidator --version
```

From the `neomys/` directory, `./scripts/check_deps.sh` checks the bundled `mathx` and `vulkan`
bindings, the SDL module, SDL3 and `glslangValidator`.

On systems without a GPU, Mesa lavapipe (`vulkan-swrast` on Arch) can run the examples and tests.

## Installation and tutorials

Full setup steps, package lists, module setup (`neomys` with its bundled `mathx` and `vulkan`,
plus `sdl`), and verification commands are in the **[installation tutorial](tutorials/00-installation.md)**.

The **[tutorial series](tutorials/README.md)** is an ordered, step-by-step course from
a first window to PBR, compute, render graphs, streaming and diagnostics. Each chapter links its
complete runnable source file and a PNG preview.

After installation, run an example from this directory (`neomys/`):

```sh
# Default build: SDL3 window, no X11 required
./scripts/run_example.sh sdl_clear

# Interactive SDL3 examples
./scripts/run_example.sh triangle 120
./scripts/run_example.sh font_quality
./scripts/run_example.sh lighting
./scripts/run_example.sh nature-scene
./scripts/run_example.sh ship
```

The example launcher finds most examples under `examples/` inside `neomys/`. The full nature scene
and the ship viewer stay in the sibling `../neomys-examples/` folder with their large assets. The
launcher searches both locations. Every windowed example uses an SDL3 window, so they build with
the default backend and need no `-d x11` flag. `examples/shadows/tree_shadows.v` also reads the
nature kit from that sibling folder.

## Simple SDL3 window and rotating cube

After following the installation steps, save this complete file as `sdl_cube.v`. It creates an SDL3
window and renderer, draws the built-in cube mesh with a perspective camera, rotates it each frame
and exits when the window closes. It uses only the default SDL3 backend, so no `-d x11` flag is
needed.

```v
module main

import math
import sdl
import time
import neomys

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('Neomys - rotating cube', 800, 500,
		sdl.window_resizable | sdl.window_high_pixel_density)!
	defer {
		window.destroy()
	}
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
	}
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.03, 0.06, 1.0]!
	})!

	cube := neomys.cube_mesh()
	eye := [f32(0.0), 1.2, 3.6]!
	target := [f32(0.0), 0.0, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!
	mut angle := f32(0.0)

	for {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		if !renderer.begin_view(mut view)! {
			continue
		}

		projection := neomys.mat4_perspective(f32(math.radians(60)),
			f32(renderer.width) / f32(renderer.height), 0.1, 100.0)
		camera := neomys.mat4_look_at(eye, target, up)
		model := neomys.mat4_mul(neomys.mat4_rotate_y(angle),
			neomys.mat4_rotate_x(angle * 0.7))
		mvp := neomys.mat4_mul(projection, neomys.mat4_mul(camera, model))
		renderer.draw_mesh(cube, mvp)!

		renderer.end_view(mut view)!
		angle += 0.02
		time.sleep(neomys.example_frame_delay())
	}
}
```

Build and run it:

```sh
v -o sdl_cube sdl_cube.v
./sdl_cube
```

## Documentation

- **[Tutorials](tutorials/README.md)** — step-by-step course with runnable files and previews. Start
  with [installation](tutorials/00-installation.md).
- **[Documentation index](doc/README.md)** — architecture, per-system chapters, rules, API tables
  and diagrams.
- **[API reference](doc/15-api-reference.md)** — generated list of every public function, struct,
  enum and constant.
- **[Cookbook](doc/16-cookbook.md)** — combined recipes for common tasks.
- **[API index](doc/17-api-index.md)** — find calls by task.
- **[Examples](examples/)** — programs grouped by feature: basics, rendering, lighting, shadows,
  compute, PBR, shaders and benchmarks.
- **[Showcase examples](../neomys-examples/)** — the full nature scene and the ship viewer, with
  their large model and texture assets.
- **[Screenshot gallery](screenshots/README.md)** — captures of every example and test scene, generated in this module by `scripts/capture_gallery.sh`.

## Examples and repository layout

In this checkout, `neomys/` is the module directory and holds most examples inside `examples/`.
The full nature scene and the ship viewer stay in the sibling `neomys-examples/` folder with their
large assets. The `mathx` and `vulkan` submodules are inside `neomys/`:

```
neomys/                   the renderer module (V source, shaders, tests, scripts, tutorials, docs, examples)
  examples/               runnable programs, grouped by theme:
                          basics/ benchmarks/ compute/ lighting/ pbr/ rendering/ shaders/ shadows/
    assets/               shared example assets (sphere.obj)
  screenshots/            visual gallery of every example and test scene, with a README
  mathx/                  bundled math submodule: vectors, matrices, camera, quats, rects, curves, random
  vulkan/                 bundled Vulkan bindings submodule: generated vk.v, helpers and generator
  tutorials/              ordered step-by-step course with runnable files
  doc/                    architecture chapters, rules, API tables and diagrams
  scripts/                test, capture, shader, dependency and example launchers
  tests/                  headless and display tests
../neomys-examples/       showcase examples and their assets:
  nature-scene/           full nature walk with wind foliage shaders
  pbr/ship.v              glTF ship PBR viewer
  assets/                 SpaceShip and StylizedNatureMegaKit models and textures
```

Every example is a self-contained `main` program. Run one with
`./scripts/run_example.sh NAME`, or build its `.v` file directly with `v`.

## Testing

The Neomys test harness uses lavapipe (software Vulkan) under Xvfb and needs no GPU. Run the
commands from this directory (`neomys/`):

```sh
./scripts/test.sh --quick   # fast headless check
./scripts/test.sh           # full Neomys suite
./scripts/gpu_gate.sh       # real-GPU gate (needs a GPU and display)
```

The documentation check builds the rotating-cube program above, every complete block in `doc/`, and
every file under `tutorials/files/`:

```sh
python3 doc/tools/check_doc_examples.py
```

The full suite requires the sibling `../neomys-examples/` assets for `ship_gltf`, `nature_assets`
and `tree_shadows`. When a standalone module copy has no `neomys-examples/` folder, the harness
reports a skip for those items. `scripts/capture_gallery.sh` and `scripts/bench_examples.py` need
the full repository checkout for their default all-example run. The gallery script writes to
`screenshots/` inside this module by default.

See [TESTING.md](../../TESTING.md) in the repository root for profiles, lanes, manifest rules and
capture options.

## Status and contributing

Neomys is in active alpha development. Bug reports, small fixes and focused improvements are
welcome. For larger changes, open an issue first so the API and design can be discussed. Run
`./scripts/test.sh` and `v fmt -verify` on changed V files before sending a change.

## License

Neomys is released under the [MIT License](LICENSE).

Bundled third-party files keep their own licenses:

- Default font: [`assets/fonts/LICENSE.txt`](assets/fonts/LICENSE.txt)
- Test fonts and Khronos sample assets: [`tests/assets/bmfont_packed/LICENSE.txt`](tests/assets/bmfont_packed/LICENSE.txt)
  and [`tests/assets/LICENSES`](tests/assets/LICENSES)
- Basis Universal transcoder: [`third_party/basis/LICENSE`](third_party/basis/LICENSE) (Apache 2.0)

The shared example sphere at [`examples/assets/sphere.obj`](examples/assets/sphere.obj) is generated
for Neomys and is covered by the MIT License.
