# 15 — Environment variables

This chapter is a reference for environment variables that affect Neomys, its build scripts,
its tests and the Vulkan/X11/SDL layers under it.

Many variables here are **test-only**. They exist so the test harness can capture images, enforce
budgets or skip unsupported GPU features. Do not depend on them in a game. Test-only variables are
marked clearly below.

Set a variable for one command like this:

```sh
NEOMYS_FRAME_DELAY_MS=0 ./my_app 120
```

Or export it for the rest of the shell:

```sh
export VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation
./my_app
```

Environment variables are read by the process when it runs. Changing the shell variable after a
process starts does not change that process. The test harness reads some variables before it builds
test binaries.

## 1. Neomys runtime variables

These are read by the Neomys library itself. They affect every program that uses Neomys.

| Variable | Default when unset | Accepted values | Effect | Source |
| --- | --- | --- | --- | --- |
| `NEOMYS_PRESENT_MODE` | caller's `RendererOptions.present_mode` (`.fifo` by default) | `fifo`, `mailbox`, `immediate` (ignores case and surrounding spaces) | Overrides present mode for every windowed renderer created after the value is read. Unknown values leave the caller's choice alone. Unsupported modes still fall back to FIFO. | `renderer.v` |
| `NEOMYS_FRAME_DELAY_MS` | `16` ms | integer milliseconds; negative values become `0` | Sets the pause returned by `neomys.example_frame_delay()`. Bundled examples sleep this long after each presented frame. `0` removes the pause for benchmarks. This is not `RendererOptions.target_fps`. | `renderer.v` |
| `NEOMYS_PIPELINE_CACHE` | per-app file in the temp directory | file path | Overrides the Vulkan pipeline cache path used when a device is created. Empty means use the automatic path. The default name includes the executable name, GPU name, driver version and device id so apps and GPUs do not overwrite each other. | `gpu_device.v` |
| `NEOMYS_PBR_PROFILE` | unset (off) | any non-empty string enables it; `1` is the usual value | Enables CPU command-recording timers for PBR material binds and draw recording. The totals appear in `FrameStats.pbr_material_bind_ns` and `pbr_draw_record_ns`. Unset keeps the faster unprofiled path. | `pbr.v` |
| `NEOMYS_CAPTURE_PPM` | unset | file path | **Test-only seam in the library.** On a readback path, if the frame recorded draw calls, has non-black pixels and the file does not exist yet, writes the first such frame as a binary P6 PPM. Clear-only and black frames are skipped. Applies to target readbacks, HDR tonemap readbacks and `renderer.capture()`. Test harnesses set this per test. | `renderer.v` |

### `NEOMYS_PRESENT_MODE`

Values are trimmed and lowercased. Only three names are accepted:

- `fifo`: vertical sync, first-in first-out. This is the fallback when another mode is not offered.
- `mailbox`: no tearing, newer frames replace waiting frames.
- `immediate`: no wait for display refresh; can tear. Useful for benchmarks.

The override is applied when the renderer is created. The caller's `RendererOptions` object is not
changed. Ask `renderer.present_mode()` for the mode actually in use, because the driver can fall
back to FIFO.

```sh
NEOMYS_PRESENT_MODE=immediate ./my_app 300
```

This variable is an opt-in for performance runs. Do not ship a game that depends on it. Use
`RendererOptions.present_mode` or `renderer.set_present_mode(...)` in application code.

### `NEOMYS_FRAME_DELAY_MS`

`example_frame_delay()` reads the value on each call. Unset or empty returns 16 ms. A negative
integer returns 0. The examples call this after `end_view`:

```v
time.sleep(neomys.example_frame_delay())
```

For a benchmark, remove both the demo pause and the display's vsync limit:

```sh
NEOMYS_FRAME_DELAY_MS=0 NEOMYS_PRESENT_MODE=immediate ./my_app 600
```

If the surface does not offer `immediate`, the present mode falls back to FIFO. The delay still
becomes 0. App code can also set `RendererOptions.target_fps` or call `renderer.set_target_fps(n)`;
that is separate from this variable.

### `NEOMYS_PIPELINE_CACHE`

By default the cache path is under `os.temp_dir()`, which normally uses `TMPDIR` on Linux. The file
name is built from the executable name, sanitized GPU name, driver version and device id.

Set an explicit file when a tool or CI job wants a stable cache location:

```sh
NEOMYS_PIPELINE_CACHE=/tmp/neomys-pipelines.cache ./my_app
```

Use a writable path. A cold cache means longer startup. A cache file from another GPU or driver is
not useful; keep one path per GPU/driver pair if you manage caches yourself.

### `NEOMYS_PBR_PROFILE`

Read once for each PBR draw batch. Any non-empty value, including `0`, enables the timers; only an
empty or unset value disables them. The timing data is accumulated into `FrameStats`:

```v
os.setenv('NEOMYS_PBR_PROFILE', '1', true)
```

This is a profiling hook, not a normal game setting. Leave it unset in shipping builds.

### `NEOMYS_CAPTURE_PPM` (test-only)

This is a test seam. It runs on target readbacks, HDR tonemap readbacks (`tonemap_pixels`) and
`renderer.capture()`. `write_test_capture` checks this variable. Conditions:

1. The path is non-empty.
2. The file does not exist yet.
3. The frame recorded at least one draw call (`draw_calls > 0`).
4. At least one pixel is non-black.

If all conditions hold, it writes a binary PPM (`P6`) to the path. The first captured frame wins.
Later frames do not overwrite it. Clear-only frames and all-black frames do not create the file.
Leave it unset for normal programs. It only writes files when set.

## 2. Test and capture hooks

These variables are read by specific tests or examples. They do not change library behavior.

| Variable | Default when unset | Accepted values | Effect | Source |
| --- | --- | --- | --- | --- |
| `NEOMYS_FRAME_BUDGET_MS` | unset (report only) | positive decimal milliseconds | In `tests/core/frame_budget.v`, makes a p95 frame time over the budget an error. Unset prints p50/p95/p99 and passes. `gpu_gate.sh` defaults it to `50` when unset. | `tests/core/frame_budget.v`, `scripts/gpu_gate.sh` |
| `NEOMYS_REQUIRE_GPU_TIMESTAMPS` | unset (skip when unsupported) | `1` to require | When `1`, timing tests fail if the Vulkan device exposes no timestamp support. Other values or unset skip instead. `gpu_gate.sh` defaults it to `1` when unset. | `tests/core/gpu_pass_timing.v`, `gpu_pass_window.v`, `tests/metrics/gpu_scene_timing.v`, `tests/window/target_window_timing.v`, `scripts/gpu_gate.sh` |
| `NEOMYS_GOLDEN_OUTPUT` | unset | file path | Writes the rendered golden test frame to this PPM path, even when comparison fails. | `tests/capture/golden.v` |
| `NEOMYS_GOLDEN_UPDATE` | unset | `1` to update | Rewrites `tests/golden/frame.ppm` from the current render and exits successfully. Any other value compares as usual. | `tests/capture/golden.v` |
| `NEOMYS_GOLDEN_MAX_CHANNEL` | `8` | integer | Maximum allowed difference per RGB channel before a pixel counts as different. `gpu_gate.sh` defaults it to `12`. | `tests/capture/golden.v`, `scripts/gpu_gate.sh` |
| `NEOMYS_GOLDEN_MAX_DIFF_PERCENT` | `0.5` | number (percent) | Maximum percentage of pixels allowed to exceed `NEOMYS_GOLDEN_MAX_CHANNEL`. `gpu_gate.sh` defaults it to `1.0`. | `tests/capture/golden.v`, `scripts/gpu_gate.sh` |
| `NEOMYS_VISUAL_OUTPUT` | unset | directory path | Saves every visual-gallery scene PPM into this directory (creates it). | `tests/capture/visual.v` |
| `NEOMYS_VISUAL_UPDATE` | unset | `1` to update | Rewrites all checked-in visual golden PPMs and skips comparison. | `tests/capture/visual.v` |
| `NEOMYS_CAPTURE_DIR` | unset | directory path | **Harness only.** `shrew/neomys/scripts/test.sh` creates the directory, sets a per-test `NEOMYS_CAPTURE_PPM` path and sets `NEOMYS_VISUAL_OUTPUT` for the `visual` test. Also used by `capture_gallery.sh`. | `scripts/test.sh`, `scripts/capture_gallery.sh` |
| `NEOMYS_BLACKHOLE_CHECK` | unset | any non-empty string; `1` is used | **Example-only.** In `shrew/neomys/examples/shaders/blackhole.v`, asks for one readback after frame 1, checks that at least 1000 centre pixels are lit, prints the count and exits. The test harness sets `1`. | `shrew/neomys/examples/shaders/blackhole.v`, `scripts/test.sh` |

### Golden and visual output examples

Save a copy of the deterministic golden frame without changing the baseline:

```sh
v -o /tmp/golden shrew/neomys/tests/capture/golden.v
NEOMYS_GOLDEN_OUTPUT=/tmp/frame.ppm /tmp/golden
```

Accept a new golden frame after an intentional rendering change:

```sh
NEOMYS_GOLDEN_UPDATE=1 /tmp/golden
```

Relax the comparison for a different GPU driver:

```sh
NEOMYS_GOLDEN_MAX_CHANNEL=16 NEOMYS_GOLDEN_MAX_DIFF_PERCENT=1.0 /tmp/golden
```

Keep every test's first drawn frame under one directory:

```sh
NEOMYS_CAPTURE_DIR=/tmp/neomys-frames ./shrew/neomys/scripts/test.sh --only test:lighting
```

`NEOMYS_CAPTURE_DIR` is read by the harness before tests run. It sets the per-test capture path.
It is not read as a directory by the library.

### Frame budget and timestamps

The real-GPU gate enables stricter checks automatically:

```sh
./shrew/neomys/scripts/gpu_gate.sh
```

`gpu_gate.sh` exports defaults only when the variables are unset:
`NEOMYS_REQUIRE_GPU_TIMESTAMPS=1`, `NEOMYS_FRAME_BUDGET_MS=50`,
`NEOMYS_GOLDEN_MAX_CHANNEL=12` and `NEOMYS_GOLDEN_MAX_DIFF_PERCENT=1.0`. Override one for a
specific machine:

```sh
NEOMYS_FRAME_BUDGET_MS=16.7 ./shrew/neomys/scripts/gpu_gate.sh
```

## 3. Build, install and test harness variables

### Building and installing

| Variable | Default when unset | Effect |
| --- | --- | --- |
| `VMODULES` | `$HOME/.vmodules` | Module directory used by V. Install the SDL V module there, or set `SDL_VMODULE_DIR` for `scripts/check_deps.sh`. The Vulkan bindings are bundled with Neomys. |
| `HOME` | user's home directory | Used by scripts to compute the default `$HOME/.vmodules` and `$HOME/.vmodules/sdl` paths. |
| `TMPDIR` | `/tmp` | Scripts put build output, example binaries and temporary files under `${TMPDIR:-/tmp}`. V's `os.temp_dir()` also normally follows it, so the default pipeline cache moves with it. |
| `ROOT` | resolved paths | Neomys `scripts/test.sh` exports `ROOT` as the Neomys directory. `shrew/neomys/examples/pbr/model_viewer.v` checks `ROOT/examples/assets/sphere.obj`; `tests/content/nature_assets.v` checks `ROOT/../neomys-examples/assets` for the nature kit. You can set it by hand when running those examples from another directory: `ROOT=$PWD/shrew/neomys`. |
| `NEOMYS_SDL_COMMIT` | `5849f59` | Expected short git commit of the SDL V module checked by `scripts/check_deps.sh`. Set it only when you intentionally test another revision. |
| `NEOMYS_SDL3_VERSION` | `3.4.20` | Expected `pkg-config sdl3` version checked by `scripts/check_deps.sh`. Set it only when you intentionally test another release. |
| `SDL_VMODULE_DIR` | `$HOME/.vmodules/sdl` | Where `scripts/check_deps.sh` looks for the SDL V module. |
| `NEOMYS_VULKAN_DIR` | `$ROOT/vulkan` | Where the test parity report looks for the bundled Vulkan bindings' `gen/coverage.py`. Set it only to test bindings from another directory. |

Examples:

```sh
# Check the SDL V module at a custom path.
SDL_VMODULE_DIR=/opt/vmods/sdl ./shrew/neomys/scripts/check_deps.sh

# Run model_viewer from outside the repository tree.
ROOT=/path/to/neomys /tmp/model_viewer
```

`scripts/check_deps.sh` also checks the bundled `neomys/mathx` and `neomys/vulkan` submodules,
`glslangValidator` and SDL3 development files (`pkg-config sdl3`).

### Neomys test harness

| Variable | Default when unset | Effect |
| --- | --- | --- |
| `NEOMYS_TEST_JOBS` | `min(nproc, 12)` | Number of parallel builds and headless jobs in `shrew/neomys/scripts/test.sh`. Must be a positive integer; `0` or text exits with status 2. The root `scripts/test.sh` also respects it unless `--jobs N` overrides it. |
| `NEOMYS_TEST_TIMEOUT` | `240` seconds | Timeout passed to `timeout` around each test or example run in `scripts/test.sh`. |
| `NEOMYS_GALLERY_JOBS` | `6` | Parallel job limit for `scripts/capture_gallery.sh`. |
| `NEOMYS_VULKAN_DIR` | `$ROOT/vulkan` | See above. |
| `NEOMYS_CAPTURE_DIR` | unset | See test hooks above. |

Examples:

```sh
# Build and run the Neomys suite with 4 parallel jobs.
NEOMYS_TEST_JOBS=4 ./shrew/neomys/scripts/test.sh

# Give one slow display test more time.
NEOMYS_TEST_TIMEOUT=600 ./shrew/neomys/scripts/test.sh --only test:present_clear

# Build the gallery with 3 parallel jobs.
NEOMYS_GALLERY_JOBS=3 ./shrew/neomys/scripts/capture_gallery.sh
```

### Root repository test front door

The repository root `scripts/test.sh` wraps both Shrew and Neomys suites. These variables affect
it and the Shrew-side checks.

| Variable | Default when unset | Effect |
| --- | --- | --- |
| `TEST_JOBS` | unset | Same as `--jobs N` for the root `scripts/test.sh`. A number set here overrides `SHREW_JOBS` and `NEOMYS_TEST_JOBS`. |
| `SHREW_JOBS` | `min(nproc, 8)` | Parallel build and headless jobs for the Shrew suite. Also used by `scripts/check.sh`. |
| `NEOMYS_TEST_JOBS` | `min(nproc, 8)` in the root wrapper; `min(nproc, 12)` in the Neomys script | Parallel jobs for the Neomys suite. |
| `VJOBS` | value of `SHREW_JOBS` | V test worker and compiler budget exported by the root `scripts/test.sh`. |
| `SHREW_CAPTURES` | `1` | Set by the root wrapper and read by `scripts/check.sh`. `0` skips Shrew capture comparison. The root wrapper sets it to `0` for `--no-captures`. |
| `SHREW_CI_KEEP` | `0` | `1` keeps the Shrew temporary output directory for inspection. The root wrapper sets it for `--keep`. |
| `SHREW_CI_OUT` | a new `mktemp` directory | Directory for the Shrew gate's temporary output. |
| `SHREW_VK_DRIVER` | lavapipe ICD in `scripts/check.sh` | Overrides `VK_DRIVER_FILES` for the Shrew sky window test and capture comparison. |
| `SHREW_WM_BIN` | unset | Path to the built window-manager helper used by `scripts/check.sh` for the live window test. |
| `SHREW_WM_READY` | unset | Internal ready file passed from the helper script to the window-manager helper. |
| `SHREW_GFX_SKY_WINDOW` | unset | `tests/window/gfx_sky_camera_test.v` skips unless it is `1`. The Shrew gate sets it. |
| `SHREW_LIVE_WINDOW` | unset | `shrew/window_live_test.v` skips unless it is `1`. |
| `SHREW_LIVE_EXPECT_SCALE` | unset | Required by the live window test; expected display scale above 1.0. |
| `SHREW_LIVE_RESULT` | unset | Optional file where the live window test writes its result. |

### CI-only workflow variables

`.github/workflows/ci.yml` and `.github/workflows/shrew.yml` define `SDL_VERSION: 3.4.20` and
`SDL_V_COMMIT: 5849f59`. They are used by the CI build steps to download and check out SDL. They
are not read by Neomys source or scripts. Change the workflow file and the matching
`NEOMYS_SDL3_VERSION` / `NEOMYS_SDL_COMMIT` overrides together when testing another SDL release.

### Other framework and example variables

These belong to Shrew, its audio layer or individual examples. They do not affect Neomys core.

| Variable | Scope | Effect |
| --- | --- | --- |
| `SDL_AUDIODRIVER=dummy` | SDL audio, Shrew audio tests | Uses SDL's dummy audio driver so tests run without a sound device. `shrew/audio/audio_test.v` sets it itself. `examples/saika` README uses it for captures. |
| `SHREW_AUDIO_HARDWARE` | `shrew/audio/smoke_test.v` | `1` opts into the real audio hardware smoke test; unset skips. It refuses `SDL_AUDIODRIVER=dummy`. |
| `SHREW_PLATFORMER_SETTINGS` | `examples/platformer-shrew/main.v` | Path to a settings file for that example. |
| `SAIKA_SETTINGS` | `examples/saika/frontend.v` | Overrides the settings file path. Usually unnecessary; the example stores settings in `$XDG_CONFIG_HOME/saika/settings.ini`. |
| `SAIKA_SHOT_TICKS` | `examples/saika/main.v` | Fixed update count for a Saika capture. Default 120. |
| `XDG_CONFIG_HOME` | `examples/saika/frontend.v` | Base config directory when `SAIKA_SETTINGS` is unset. Defaults to `$HOME/.config`. |

## 4. System graphics and display variables

These are read by the Vulkan loader, X11, SDL or Mesa, not by Neomys code. They still matter for
every Neomys app.

| Variable | Owner | Effect |
| --- | --- | --- |
| `DISPLAY` | X11 | Which X server the X11 window provider connects to. It is used only when you compile with `-d x11`. If it is unset, `create_window` fails with `no X display`. |
| `VK_DRIVER_FILES` | Vulkan loader | Path to one or more Vulkan ICD JSON files. Unset lets the loader choose the installed GPU driver. Setting it to Mesa's lavapipe ICD forces software Vulkan. |
| `VK_INSTANCE_LAYERS` | Vulkan loader | Layers to enable at instance creation. The Neomys test harness and gallery default this to `VK_LAYER_KHRONOS_validation` when it is unset. |
| `VK_LOADER_DEBUG` | Vulkan loader | Loader debug message level. The Neomys test harness and gallery default this to `error` when it is unset. |
| `SDL_VIDEODRIVER` | SDL3 | Video backend for SDL windows. Set `x11` yourself for predictable tests. `dummy` can create a window without a display, but Vulkan presentation needs a real surface. |
| `SDL_VIDEO_X11_SCALING_FACTOR` | SDL3 on X11 | Forces a content scale factor, for example `2`, without a high-DPI monitor. The Shrew live-window test uses it to force a 2x check. |
| `SDL_AUDIODRIVER` | SDL3 audio | Audio backend for SDL audio. `dummy` disables real playback for tests and captures. |

### Validation layers while developing

If validation layers are installed (`vulkan-validationlayers` on Arch,
`vulkan-validationlayers` / `vulkan-validationlayers-dev` on Debian-based systems), run with
validation enabled:

```sh
VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation \
VK_LOADER_DEBUG=error \
./my_app 60
```

The Neomys test suite enables validation layers by default. Messages from validation are errors or
warnings from your Vulkan usage; fix them before shipping.

### Software Vulkan for headless CI

On a machine without a GPU driver, Mesa's lavapipe provides software Vulkan. The Neomys and Shrew
test scripts default to it when `VK_DRIVER_FILES` is unset:

```sh
VK_DRIVER_FILES=/usr/share/vulkan/icd.d/lvp_icd.json ./my_app 60
```

Check which ICD files exist on your system:

```sh
ls /usr/share/vulkan/icd.d
```

**Warning:** Do not force lavapipe on a real desktop. It is slow, and Mesa presentation on a real
X server can fail with a protocol error such as `BadDrawable`. Use the real GPU driver for normal
desktop runs. Unset `VK_DRIVER_FILES` to let the loader pick the real GPU. Use lavapipe on a CI
machine without a GPU.

### Finding the active GPU and driver

```sh
vulkaninfo --summary
```

This prints the Vulkan loader version, devices and driver. The Neomys examples print similar
information when a renderer is created. `shrew/neomys/examples/basics/enumerate.v` is a headless Neomys
example that prints loader version, instance extensions, physical devices, queue families and memory heaps:

```sh
v -o /tmp/enumerate shrew/neomys/examples/basics/enumerate.v
/tmp/enumerate
```

Use `SDL_VIDEO_X11_SCALING_FACTOR=2` only when you want to test high-DPI UI behavior on a normal
display.

## 5. Quick recipes

### Uncapped benchmark of a windowed example

```sh
NEOMYS_FRAME_DELAY_MS=0 \
NEOMYS_PRESENT_MODE=immediate \
./my_app 600
```

The app must call `neomys.example_frame_delay()` in its loop for the delay variable to apply. If
the surface does not offer immediate mode, present mode falls back to FIFO.

### Capture a frame during development

```sh
NEOMYS_CAPTURE_PPM=/tmp/frame.ppm ./my_headless_or_target_test
```

This writes the first non-black readback that recorded draws. It is a test utility, not a
general screenshot tool. For a general screenshot, use `Renderer.request_capture()` and
`Renderer.capture()` on a window, or write a PPM from target pixels yourself.

### Point the pipeline cache at a specific file

```sh
NEOMYS_PIPELINE_CACHE=/tmp/my_app.cache ./my_app
```

Use a writable path. Delete it to measure cold startup.

### Enable PBR sub-timings

```sh
NEOMYS_PBR_PROFILE=1 ./my_pbr_app
```

Read `renderer.metrics().frame.pbr_material_bind_ns` and
`renderer.metrics().frame.pbr_draw_record_ns` (or inspect `FrameStats`) after a frame. Leave it
unset for normal runs.

### Check the installed dependencies

```sh
./shrew/neomys/scripts/check_deps.sh
```

Override versions only when you intentionally test a different SDL V module commit or SDL3
package. Keep `scripts/check_deps.sh` in sync with your CI.

## Summary

- **Runtime game code:** `NEOMYS_PRESENT_MODE`, `NEOMYS_FRAME_DELAY_MS`, `NEOMYS_PIPELINE_CACHE`,
  `NEOMYS_PBR_PROFILE`.
- **Test-only:** `NEOMYS_CAPTURE_PPM`, `NEOMYS_FRAME_BUDGET_MS`,
  `NEOMYS_REQUIRE_GPU_TIMESTAMPS`, `NEOMYS_GOLDEN_*`, `NEOMYS_VISUAL_*`, `NEOMYS_CAPTURE_DIR`,
  `NEOMYS_BLACKHOLE_CHECK`.
- **Build/test harness:** `VMODULES`, `TMPDIR`, `ROOT`, `NEOMYS_TEST_JOBS`, `NEOMYS_TEST_TIMEOUT`,
  `NEOMYS_GALLERY_JOBS`, `NEOMYS_VULKAN_DIR`, `NEOMYS_SDL_COMMIT`, `NEOMYS_SDL3_VERSION`,
  `SDL_VMODULE_DIR`, `TEST_JOBS`, `SHREW_JOBS`, `VJOBS`, `SHREW_CAPTURES`, `SHREW_CI_KEEP`,
  `SHREW_CI_OUT`, `SHREW_VK_DRIVER`, `SHREW_WM_*`, `SHREW_LIVE_*`.
- **System layers:** `DISPLAY`, `VK_DRIVER_FILES`, `VK_INSTANCE_LAYERS`, `VK_LOADER_DEBUG`,
  `SDL_VIDEODRIVER`, `SDL_VIDEO_X11_SCALING_FACTOR`, `SDL_AUDIODRIVER`.

Prev: [14 — Windows, SDL and input](14-windows-sdl-and-input.md).
Next: [Tutorial index](README.md).
Back to the [tutorial index](README.md).
