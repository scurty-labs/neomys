# 00 — Installation and verification

[Index](README.md) · [Next: 01 — Window and first frame](01-window-and-first-frame.md)

![Tutorial 00 preview: installation check terminal output](files/00-install/preview.png)

This chapter installs Neomys and proves that it works. Follow the steps in order. Later chapters
assume the installation steps on this page.

## What you need

Neomys is a V module that renders with Vulkan. The current source tree uses two window backends:
X11 for `neomys.create_window`, and SDL3 for `neomys.create_sdl_window`. X11 is off by default.
Compile with `v -d x11` to enable it and link `libX11`. The module also uses FreeType for
TrueType text. You need these components:

| Component | Why Neomys needs it | Check command |
| --- | --- | --- |
| V 0.5.2 or compatible | Builds V programs and resolves modules | `v version` |
| Vulkan loader and GPU driver | Creates the instance, device and swapchain | `vulkaninfo --summary` |
| X11 headers and library (optional) | Builds the X11 window provider when you compile with `-d x11` and links `-lX11` | `test -f /usr/include/X11/Xlib.h` |
| SDL3 development files 3.4.20 | Builds `sdl3_window.v`, includes `<SDL3/SDL.h>` and links `-lSDL3`; `pkg-config sdl3` checks it | `pkg-config --modversion sdl3` |
| FreeType development files | Builds `neomys.font.core` for TrueType text (`neomys.font`) | `pkg-config --modversion freetype2` |
| Git | Fetches the SDL V module | `git --version` |
| `glslangValidator` (optional) | Rebuilds GLSL shaders for chapters 08 and 09 | `glslangValidator --version` |

On Arch and EndeavourOS, install the packages with the vendor driver for your GPU. For example:

```sh
sudo pacman -S --needed \
  vulkan-icd-loader vulkan-tools sdl3 freetype2 glslang git
# Optional, for the X11 window provider (compile with -d x11):
# sudo pacman -S libx11
# Install one GPU driver package as well, for example:
# sudo pacman -S nvidia-utils        # NVIDIA
# sudo pacman -S vulkan-radeon       # AMD
# sudo pacman -S vulkan-intel        # Intel
# sudo pacman -S vulkan-swrast       # software renderer (lavapipe)
```

On Debian and Ubuntu, package names change with the release. Install the Vulkan loader and a
driver, SDL3 development files, FreeType development files and glslang. Install the X11
development files if you want the optional X11 window provider (`-d x11`). For example:

```sh
sudo apt-get install -y libfreetype-dev glslang-tools git \
  vulkan-tools libvulkan1 mesa-vulkan-drivers
# Optional, for the X11 window provider (compile with -d x11):
# sudo apt-get install -y libx11-dev
# SDL3 packages may be called libsdl3-dev or may need a build from source on older releases.
```

## Verify Vulkan first

Before you install V modules, make sure the Vulkan loader can see a device:

```sh
vulkaninfo --summary
```

You should see a device name such as `NVIDIA GeForce RTX 5070` or `llvmpipe`. If the command fails,
fix the Vulkan driver first. Neomys cannot create a device without it.

Check the other development libraries:

```sh
pkg-config --modversion sdl3
pkg-config --modversion freetype2
```

This machine reports SDL3 `3.4.20` and FreeType `26.7.20`. The exact FreeType version does not matter
to Neomys; SDL3 must provide the API that the `sdl` V module expects.

## The short answer: can I install only Vulkan and neomys?

**Neomys needs no Shrew module, but it still needs the SDL V module.** Neomys does not import the
`shrew` module. The only external V module it needs is `sdl`:

| V module | What Neomys uses from it |
| --- | --- |
| `sdl` | The SDL3 window provider in `sdl3_window.v`; the package compiles that file for `import neomys` |

`mathx` and the Vulkan bindings are not separate dependencies. They are bundled inside Neomys at
`neomys/mathx` and `neomys/vulkan` and imported as `neomys.mathx` and `neomys.vulkan`, so copying or
installing `neomys` includes them.

The package links system SDL3 because `sdl3_window.v` is part of the module. By default it does
not link X11; compile with `-d x11` to add the X11 window provider. `neomys.font` adds FreeType
when you import it. You do **not** need the Shrew module, `shrew.gfx`, Shrew physics or the Shrew
game framework to use Neomys.

The rest of this chapter puts Neomys and the SDL V module in `~/.vmodules` in the layout that we
verified. You do not need root access for this step.

## Step 1: Install Neomys and the SDL V module in `~/.vmodules`

Start from the repository root, the folder that contains `shrew/`. For example:

```sh
cd /path/to/shrew-development-v
```

Make the module directory and copy `neomys` (which includes its bundled `mathx` and `vulkan`
directories) into it:

```sh
mkdir -p ~/.vmodules
cp -a shrew/neomys ~/.vmodules/neomys
```

V finds `neomys` as a top-level module without installing Shrew. `mathx` and the Vulkan bindings
live inside `neomys` at `neomys/mathx` and `neomys/vulkan` and are imported as `neomys.mathx` and
`neomys.vulkan`; do not copy or link them separately. The bundled font lives inside Neomys at
`neomys/assets/fonts/DejaVuSans.ttf`, so the default face lookup works for a copied `neomys`
directory.

Install the SDL V module at the pinned revision that `scripts/check_deps.sh` expects:

```sh
git clone https://github.com/vlang/sdl ~/.vmodules/sdl
git -C ~/.vmodules/sdl checkout 5849f59
```

If you use a custom module directory, run the same commands with that path instead of `~/.vmodules`
and set `VMODULES` when you build:

```sh
export VMODULES=/path/to/vmodules
```

Check the result:

```sh
ls -l ~/.vmodules
test -f ~/.vmodules/neomys/v.mod
test -f ~/.vmodules/neomys/mathx/mathx.v
test -f ~/.vmodules/neomys/vulkan/vk.v
test -f ~/.vmodules/neomys/font/core/font.v
test -f ~/.vmodules/neomys/assets/fonts/DejaVuSans.ttf
test -f ~/.vmodules/sdl/v.mod
```

Each `test` command exits with status 0 when the file exists. The
`~/.vmodules/neomys/mathx/mathx.v` and `~/.vmodules/neomys/vulkan/vk.v` lines confirm that the
bundled `mathx` and `vulkan` submodules came with the copy. V may already find the module when you
build from inside the repository. The steps above make a standalone program outside the repository
find it as well.

## Step 2: Run the install check

Create a temporary project outside the repository. For example:

```sh
mkdir -p /tmp/neomys-check
cd /tmp/neomys-check
```

Copy the tutorial check, or write it from
[`files/00-install/verify.v`](files/00-install/verify.v). The file is listed in full below:

```v
module main

import neomys

// Tutorial 00: verify that Neomys is installed and can reach a Vulkan device.
// This check is headless. It needs a Vulkan loader and driver, but no display.
// Build: v -o /tmp/neomys-verify shrew/neomys/tutorials/files/00-install/verify.v
// Run:   /tmp/neomys-verify

fn main() {
	run() or {
		eprintln('install check failed: ${err}')
		exit(1)
	}
}

fn run() ! {
	// 1. Create a headless renderer. It creates a Vulkan instance and device, then exits.
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	caps := renderer.caps()
	println('device: ${caps.device_name}')
	println('Vulkan API: ${caps.api_version} · debug utils: ${caps.debug_utils}')

	// 2. Create a small render target and clear it. This proves that a frame can be recorded.
	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.25), 0.5, 0.75, 1.0]!
	})!
	if !renderer.begin_view(mut view)! {
		return error('begin_view returned false for a headless target')
	}
	renderer.end_view(mut view)!

	// 3. Read the cleared pixels back. The view owns the RGBA8 bytes.
	pixels := view.pixels()
	if pixels.len != 32 * 32 * 4 {
		return error('readback size is ${pixels.len}, expected ${32 * 32 * 4}')
	}
	println('clear pixel: R=${pixels[0]} G=${pixels[1]} B=${pixels[2]} A=${pixels[3]}')
	println('install check passed')
}
```

Build the check from the repository root, where the tutorial file lives:

```sh
v -o /tmp/neomys-verify shrew/neomys/tutorials/files/00-install/verify.v
/tmp/neomys-verify
```

If the command exits with status 0, Neomys prints its startup and teardown diagnostics to stdout.
The check's own lines look like this on the test machine:

```text
device: NVIDIA GeForce RTX 5070
Vulkan API: 4211039 · debug utils: true
clear pixel: R=64 G=127 B=191 A=255
install check passed
```

The exact device name, API number and pixel values depend on your GPU and driver. The important part
is that the program prints `install check passed` and exits with status 0.

If you use a custom module directory, pass it to V:

```sh
VMODULES=/path/to/vmodules v -o /tmp/neomys-verify shrew/neomys/tutorials/files/00-install/verify.v
VMODULES=/path/to/vmodules /tmp/neomys-verify
```

The default build does not need X11 headers or `libX11`. The headless check uses only Vulkan and
the SDL3 module files.

## Step 3: Check a window

The headless check proves the Vulkan device and the module imports. The next check proves that the
X11 window provider and the swapchain work. It needs X11 headers and library at build time,
compile flag `-d x11`, and an X display at run time.

If you do not want to use X11, skip this check. Use the SDL3 window in
[chapter 14](14-windows-sdl-and-input.md) instead; it works in the default build. The headless
install check above also works in the default build.

Build chapter 01 with X11 enabled:

```sh
v -d x11 -o /tmp/neomys-tutorial-01 shrew/neomys/tutorials/files/01-window/main.v
```

On a desktop session, run it for 120 frames and exit:

```sh
/tmp/neomys-tutorial-01 120
```

## Step 4: Optional validation layers

Validation layers report Vulkan API misuse while you learn. Install the Vulkan validation layers
package (on Arch: `vulkan-validation-layers`; on Debian/Ubuntu: `vulkan-validationlayers`) and run a
tutorial with:

```sh
VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation VK_LOADER_DEBUG=error /tmp/neomys-tutorial-01 60
```

The validation output goes to the terminal. The chapter 12 tutorial shows how to read validation
messages from Neomys itself.

## What went wrong?

| Error | Cause | Fix |
| --- | --- | --- |
| `cannot import module "sdl"` | The SDL V module is not in `~/.vmodules` and you are outside the repository | Run the SDL clone in step 1 or set `VMODULES` to the directory that contains it |
| `cannot import module "neomys.vulkan"` | The copied Neomys directory is incomplete or old | Copy the full `shrew/neomys` directory, including its `vulkan/` folder |
| `cannot import module "mathx"` | The code uses the old top-level import | Use `import neomys.mathx`; `mathx` is embedded inside Neomys |
| `cannot import module "neomys.mathx"` | The copied Neomys directory is incomplete or old | Copy the full `shrew/neomys` directory, including its `mathx/` folder; do not copy `mathx` separately |
| `cannot import module "shrew.font"` | Your code imports the Shrew compatibility wrapper, but only Neomys was installed | Import `neomys.font.core` directly, or install the `shrew` module for existing Shrew code |
| `SDL3` header or `-lSDL3` missing | SDL3 development files are not installed | Install the SDL3 development package and check `pkg-config --modversion sdl3` |
| `X11/Xlib.h` missing or `-lX11` missing | The program was built with `-d x11`, but the X11 development files are not installed | Install the X11 development package (for example `libx11-dev` or `libx11`), or build without `-d x11` and use `create_sdl_window` or a headless renderer |
| `Neomys was built without X11; use create_sdl_window...` | The program calls `create_window` in a default build | Use `create_sdl_window` (chapter 14), or compile with `-d x11` and install X11 development files |
| `ft2build.h` missing or `-lfreetype` missing | FreeType development files are not installed | Install FreeType development files (`libfreetype-dev` or `freetype2`) |
| `font ... DejaVuSans.ttf ... cannot open font` | The bundled font file is missing from the Neomys module copy, or the path is wrong | Keep `neomys/assets/fonts/DejaVuSans.ttf` with the module, or pass your own font path to `nfont.load` |
| `no X display: DISPLAY is not set` | The window program has no display | Run from a desktop terminal with a display |
| `vkCreateInstance` fails or no physical device | The Vulkan loader cannot find a driver | Check `vulkaninfo --summary` and install a GPU driver or lavapipe |
| `sdl3` version mismatch in `scripts/check_deps.sh` | The SDL3 package or pinned V module differs | Use SDL3 3.4.20 and SDL V module commit `5849f59`, or override the check only for a deliberate test |

## What we verified

The bundled installation was tested in an isolated module directory with a temporary home
directory and no `shrew` module. The test copied `neomys` (including its bundled `mathx` and
`vulkan` directories) into `.vmodules/neomys`, linked the SDL V module, and built with plain `v`
from outside the repository. No separate top-level `mathx` or `vulkan` module was present.

- The headless install check built and exited with status 0 on software Vulkan.
- A program that imports both `neomys` and `neomys.vulkan` built and ran.
- Neomys does not import the `shrew` module. `neomys.font` uses `neomys.font.core`, and the core
  and bundled font live at `neomys/font/core` and `neomys/assets/fonts`. `shrew.font` is a thin
  compatibility wrapper around `neomys.font.core` for existing Shrew code.

## Next

You have a working Neomys install. Continue to
[01 — Window and first frame](01-window-and-first-frame.md), where you open a window and present
your first frame.
