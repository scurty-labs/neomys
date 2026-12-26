# Neomys example performance and memory use

Benchmark of all 38 examples under `shrew/neomys/examples/` and `shrew/neomys-examples/`. Values come from the
renderer's built-in counters, `nvidia-smi`, and process resource usage.

## Test setup

- **CPU:** AMD Ryzen 9 7900X 12-Core Processor, 24 threads. **OS:** Linux 7.3.5-arch1-1.
- **GPU:** NVIDIA GeForce RTX 5070, 12227 MiB, driver 615.78.08, Vulkan 1.4.351.
- **Compiler:** V 0.5.2.
- **Display:** real desktop X11 display `:0`, 1920x1080 at 60 Hz. All windowed
  examples ran in real X11 windows on the GPU. No virtual display or software renderer
  was used. `sdl_clear` uses SDL3; `enumerate`, `offscreen_bench` and `screenshot` are
  headless by design and have no window.
- **Build:** X11 examples use `-d x11`; `sdl_clear` uses SDL3; headless examples use
  the default build.
- **Instrumentation:** a temporary copy of the `neomys` module printed the renderer
  counters at shutdown and paused once mid-run to sample GPU memory while resources
  were alive. Example sources and the repository were not changed.
- **Runs:** each example ran once with no Neomys pipeline-cache file (**cold**) and three
  times with a warm cache. Startup and frame values are medians of the three warm runs;
  the middle warm pass paused once mid-run so GPU memory could be sampled while
  resources were alive. Peak memory is the recorded high-water mark. The NVIDIA driver
  shader cache was already populated before the timed runs, so cold startup does not
  include first-ever shader compilation.
- **Startup variance:** cold startup is a single run. Desktop window-manager timing
  adds spread to window and swapchain creation. Host load and display state can also
  shift startup, first-frame, and process-memory values between benchmark sessions, so
  cross-session differences can exceed 100 ms.
- **Frames:** 80 frames per example, with a 20-frame warm-up discarded by resetting the
  frame meter. Single-view examples report about 59 measured frames. Exceptions:
  `instancing_bench` (60 frames per phase), `perf_audit` (40 frames per scenario),
  `offscreen_bench` (300 headless frames), `screenshot` (1 frame), and `enumerate` (no
  renderer). `NEOMYS_FRAME_DELAY_MS=0` removes the demo sleep. The windowed examples
  present with FIFO, so the desktop 60 Hz refresh limits the visible rate.
- **Cold start / warm start:** renderer creation time (`startup_stats().total_ms`).
  This excludes Vulkan instance and device creation.
- **First frame:** time from process start to the first `begin_view` call, from `/proc`.
  This includes dynamic loading, instance/device creation, renderer creation, asset and
  font loading, and mesh uploads done before the frame loop.
- **Frame work avg / p95:** `cost_avg_ms` / `cost_p95_ms` from `frame_timing()`, the
  larger of CPU record time and GPU timestamp time for a frame. It excludes present wait.
  **CPU / GPU avg** are the matching `cpu_avg_ms` and `gpu_avg_ms` values. **Work FPS** is
  `1000 / cost_avg_ms` (uncapped rate; the desktop refresh still limits visible rate).
- **Device memory:** `memory_stats().peak_bytes`, the peak VkDeviceMemory tracked by
  Neomys. Parentheses show the peak allocation count. It excludes driver-internal memory.
- **Staging:** `staging_stats().capacity_bytes` at shutdown. Examples that load their
  assets once call `release_staging()` after the initial uploads; others retain their
  reusable upload buffers.
- **GPU memory:** `nvidia-smi` reported memory for the live process, sampled once mid-run
  while resources were alive (frame 1 for `screenshot`, frame 5-100 for the others).
  It is a point value and includes driver overhead.
- **RSS:** peak resident set size (`ru_maxrss`), including about 130 MiB of mapped driver
  and system libraries for a simple window example.

## Performance and memory table

| Example | Mode / size | Workload | Cold start (ms) | Warm start (ms) | First frame (ms) | Frame work avg / p95 (ms) | CPU / GPU avg (ms) | Work FPS | Peak device MiB (allocs) | GPU mem (MiB) | RSS (MiB) | Staging (MiB) |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [basics/clear](examples/basics/clear.v) | X11 640x360 | clear and present only | 147.7 | 128.4 | 320 | 0.018 / 0.030 | 0.018 / 0.003 | 57,143 | 11.13 (18) | 10 | 177.9 | 0.12 |
| [basics/triangle](examples/basics/triangle.v) | X11 640x360 | 1 batched draw (rect + triangle) | 146.4 | 124.4 | 330 | 0.020 / 0.032 | 0.020 / 0.007 | 49,261 | 11.13 (18) | 10 | 177.5 | 0.12 |
| [basics/quad_batch](examples/basics/quad_batch.v) | X11 800x450 | 1,296 quads in 1 draw | 118.2 | 127.9 | 320 | 0.434 / 0.523 | 0.434 / 0.016 | 2,304 | 12.38 (18) | 11 | 177.4 | 0.12 |
| [basics/rotating_cubes](examples/basics/rotating_cubes.v) | X11 800x500 | 5 cubes, 5 draws | 129.5 | 121.0 | 320 | 0.034 / 0.051 | 0.034 / 0.007 | 29,674 | 12.38 (18) | 11 | 177.1 | 0.12 |
| [basics/text](examples/basics/text.v) | X11 820x360 | bitmap text + rule, 2 draws | 145.7 | 126.1 | 310 | 0.079 / 0.103 | 0.079 / 0.007 | 12,642 | 13.94 (20) | 12 | 182.9 | 1.06 |
| [basics/sdl_clear](examples/basics/sdl_clear.v) | SDL3 640x360 | clear and present only | 136.0 | 178.1 | 370 | 0.014 / 0.033 | 0.014 / 0.002 | 69,930 | 11.13 (18) | 10 | 183.2 | 0.12 |
| [basics/enumerate](examples/basics/enumerate.v) | headless | raw Vulkan device info, no renderer; 3 runs, 51 ms each | — | — | — | — | — | — | — | — | 116.8 | — |
| [rendering/render_to_texture](examples/rendering/render_to_texture.v) | X11 900x520 | scene to offscreen target, shown in window | 130.4 | 102.1 | 300 | 0.073 / 0.098 | 0.073 / 0.014 | 13,624 | 14.83 (22) | 13 | 179.9 | 0.12 |
| [rendering/split_view](examples/rendering/split_view.v) | X11 1080x600 | 2 camera views side by side | 119.5 | 113.5 | 330 | 0.097 / 0.134 | 0.097 / 0.039 | 10,288 | 22.97 (27) | 21 | 186.0 | 0.31 |
| [rendering/msaa_scene](examples/rendering/msaa_scene.v) | X11 700x320 | 1x and 4x MSAA targets side by side | 132.6 | 133.6 | 330 | 0.101 / 0.158 | 0.101 / 0.020 | 9,940 | 17.75 (28) | 15 | 186.2 | 1.06 |
| [rendering/picking](examples/rendering/picking.v) | X11 800x500 | cubes with object-ID target readback | 165.8 | 113.5 | 300 | 0.029 / 0.043 | 0.029 / 0.007 | 34,247 | 17.25 (21) | 14 | 182.0 | 0.12 |
| [rendering/textured_cubes](examples/rendering/textured_cubes.v) | X11 860x520 | 3 textured cubes, 64x64 atlas | 129.2 | 108.5 | 290 | 0.030 / 0.048 | 0.030 / 0.007 | 33,445 | 13.49 (19) | 12 | 177.3 | 0.12 |
| [rendering/instanced_cubes](examples/rendering/instanced_cubes.v) | X11 900x560 | 512 cubes, 1 instanced draw | 110.0 | 114.6 | 290 | 0.239 / 0.316 | 0.239 / 0.014 | 4,188 | 13.96 (19) | 13 | 179.7 | 0.12 |
| [rendering/lit_cubes](examples/rendering/lit_cubes.v) | X11 900x560 | 512 lit cubes, 1 instanced draw | 100.4 | 128.6 | 300 | 0.239 / 0.300 | 0.239 / 0.025 | 4,179 | 13.96 (19) | 13 | 179.6 | 0.12 |
| [rendering/indirect_cubes](examples/rendering/indirect_cubes.v) | X11 900x560 | 512 cubes, 4 indirect commands | 113.4 | 110.1 | 280 | 0.047 / 0.062 | 0.047 / 0.013 | 21,413 | 13.96 (19) | 13 | 178.6 | 0.12 |
| [rendering/sprite_instances](examples/rendering/sprite_instances.v) | X11 900x560 | 256 sprites, 1 instanced draw | 113.1 | 112.8 | 280 | 0.033 / 0.047 | 0.033 / 0.009 | 29,940 | 13.96 (20) | 13 | 178.3 | 0.12 |
| [rendering/transparent_cubes](examples/rendering/transparent_cubes.v) | X11 900x560 | sorted translucent cubes | 122.0 | 130.1 | 300 | 0.070 / 0.084 | 0.070 / 0.008 | 14,388 | 13.71 (18) | 13 | 177.9 | 0.12 |
| [rendering/diagnostics_hud](examples/rendering/diagnostics_hud.v) | X11 1000x620 | 12 cubes + diagnostics HUD | 129.5 | 124.9 | 300 | 0.279 / 0.419 | 0.279 / 0.011 | 3,588 | 16.68 (22) | 14 | 184.4 | 1.06 |
| [rendering/screenshot](examples/rendering/screenshot.v) | headless 640x360 | single frame written as PPM; 151 ms total per run | 5.7 | 5.2 | 110 | — | — | — | 12.13 (19) | 9 | 166.6 | 0.12 |
| [lighting/lighting](examples/lighting/lighting.v) | X11 1200x720, 4x MSAA | 5 lights, 2048 shadow map, SSAO | 191.0 | 113.5 | 320 | 0.182 / 0.254 | 0.170 / 0.155 | 5,495 | 85.06 (29) | 84 | 185.2 | 1.06 |
| [lighting/colored_lights](examples/lighting/colored_lights.v) | X11 960x600 | 3 shadowed spot lights + glow halos | 103.7 | 119.7 | 300 | 0.151 / 0.217 | 0.151 / 0.041 | 6,618 | 32.94 (23) | 32 | 185.5 | 1.06 |
| [lighting/ssao](examples/lighting/ssao.v) | X11 1100x700 | offscreen depth SSAO post pass | 107.9 | 110.6 | 330 | 0.121 / 0.234 | 0.033 / 0.121 | 8,237 | 24.91 (25) | 23 | 189.8 | 1.06 |
| [shadows/shadow_cubes](examples/shadows/shadow_cubes.v) | X11 900x560 | 216 cubes, 1024 shadow map | 104.8 | 117.1 | 310 | 0.024 / 0.037 | 0.023 / 0.019 | 42,553 | 18.46 (21) | 19 | 179.5 | 0.12 |
| [shadows/dynamic_shadows](examples/shadows/dynamic_shadows.v) | X11 960x600 | 1024 spot shadow tile rebuilt each frame | 100.9 | 113.2 | 310 | 0.110 / 0.187 | 0.110 / 0.034 | 9,116 | 20.94 (23) | 20 | 185.8 | 1.06 |
| [shadows/tree_shadows](examples/shadows/tree_shadows.v) | X11 1100x700 | tree + bush OBJ models, 2048 shadow map | 120.1 | 116.9 | 710 | 0.135 / 0.192 | 0.133 / 0.078 | 7,396 | 80.33 (31) | 72 | 252.0 | 0.00 |
| [compute/compute_particles](examples/compute/compute_particles.v) | X11 900x560 | 1024 particles written by compute | 109.3 | 96.5 | 280 | 0.020 / 0.036 | 0.020 / 0.014 | 49,261 | 13.96 (19) | 13 | 178.5 | 0.12 |
| [compute/graph_particles](examples/compute/graph_particles.v) | X11 1100x640 | 1024 particles through a render graph | 106.9 | 108.4 | 310 | 0.167 / 0.235 | 0.167 / 0.017 | 6,006 | 17.14 (21) | 15 | 186.4 | 1.06 |
| [compute/gpu_culled_cubes](examples/compute/gpu_culled_cubes.v) | X11 900x560 | 8000 instances, compute culling | 117.3 | 120.7 | 300 | 0.058 / 0.060 | 0.019 / 0.058 | 17,241 | 15.96 (21) | 14 | 180.9 | 1.06 |
| [pbr/model_viewer](examples/pbr/model_viewer.v) | X11 900x560, PBR | PBR sphere, HDR, IBL | 122.3 | 117.4 | 320 | 0.027 / 0.041 | 0.023 / 0.023 | 37,313 | 23.09 (24) | 26 | 181.3 | 0.00 |
| [pbr/ship](../neomys-examples/pbr/ship.v) | X11 1280x720, PBR | glTF ship, PBR, HDR | 121.4 | 195.0 | 1760 | 0.099 / 0.107 | 0.028 / 0.099 | 10,132 | 263.84 (28) | 260 | 441.5 | 0.00 |
| [pbr/streaming_assets](examples/pbr/streaming_assets.v) | X11 1060x680 | 60 streamed 128 px textures | 123.4 | 118.4 | 360 | 0.153 / 0.219 | 0.153 / 0.008 | 6,515 | 22.28 (83) | 20 | 191.7 | 1.06 |
| [shaders/custom_shader](examples/shaders/custom_shader.v) | X11 960x600 | fullscreen plasma (custom SPIR-V) | 106.1 | 106.4 | 320 | 0.114 / 0.149 | 0.114 / 0.013 | 8,780 | 16.44 (21) | 14 | 183.2 | 1.06 |
| [shaders/mandelbrot](examples/shaders/mandelbrot.v) | X11 1100x700 | fullscreen Mandelbrot (custom SPIR-V) | 106.6 | 99.9 | 300 | 0.079 / 0.111 | 0.079 / 0.027 | 12,739 | 18.22 (21) | 16 | 185.0 | 1.06 |
| [shaders/blackhole](examples/shaders/blackhole.v) | X11 1100x660, PBR | ray-traced black hole (custom SPIR-V) | 117.9 | 118.0 | 310 | 0.374 / 0.386 | 0.185 / 0.374 | 2,672 | 31.16 (23) | 29 | 185.8 | 1.06 |
| [benchmarks/instancing_bench](examples/benchmarks/instancing_bench.v) | X11 900x560 | 512 draws vs 1 instanced draw (self-timed) | 126.5 | 142.1 | 340 | — | — | — | 13.96 (19) | 13 | 177.4 | 0.12 |
| [benchmarks/offscreen_bench](examples/benchmarks/offscreen_bench.v) | headless 640x360 | 8 cubes + 24 rects + readback; self-timed 0.25 ms/frame with readback | 5.1 | 5.2 | 120 | 0.026 / 0.031 | 0.026 / 0.006 | 38,760 | 12.13 (19) | 9 | 175.6 | 0.12 |
| [benchmarks/perf_audit](examples/benchmarks/perf_audit.v) | X11 1280x720 | 8 draw-path scenarios (self-timed) | 192.6 | 110.1 | 310 | — | — | — | 36.25 (26) | 35 | 185.5 | 1.06 |
| [nature-scene/nature-scene](../neomys-examples/nature-scene/main.v) | X11 1280x720, 4x MSAA | 3,376 instances, 38 models, 4096 shadow map | 138.3 | 201.9 | 2800 | 0.776 / 0.851 | 0.350 / 0.776 | 1,288 | 314.21 (70) | 306 | 323.1 | 0.00 |

## Self-timed benchmark details

The three examples under `benchmarks/` report their own timings in addition to the
table above.

### `instancing_bench` — 512 cubes, 60 frames per phase

| Phase | Draws / frame | CPU median (ms) | CPU p95 (ms) | GPU median (ms) | Uploaded / frame (B) |
| --- | ---: | ---: | ---: | ---: | ---: |
| individual | 512 | 0.096 | 0.138 | 0.014 | 0 |
| instanced | 1 | 0.025 | 0.036 | 0.013 | 40960 |

### `offscreen_bench` — 300 headless frames

Self-timed: 76 ms total, average 0.25 ms per frame including submit, wait and readback. The table above reports the renderer frame meter without readback wait.

### `perf_audit` — 8 scenarios, 40 frames each

| Scenario | Draws | Instances | Work FPS | Frame avg / p95 (ms) | CPU avg / p95 (ms) | GPU avg / p95 (ms) | Prep avg / max (ms) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| lit instanced x2048 | 1 | 2048 | 11355 | 0.14 / 0.14 | 0.09 / 0.10 | 0.03 / 0.03 | N/A / N/A |
| lit individual x512 | 512 | 0 | 7769 | 0.18 / 0.24 | 0.13 / 0.13 | 0.01 / 0.01 | N/A / N/A |
| masked foliage x1024 | 1 | 1024 | 22543 | 0.08 / 0.09 | 0.04 / 0.05 | 0.02 / 0.02 | N/A / N/A |
| shadow batch + lit | 1 | 2048 | 8088 | 0.16 / 0.18 | 0.12 / 0.14 | 0.03 / 0.03 | N/A / N/A |
| sprites x4096 | 1 | 4096 | 6270 | 0.20 / 0.21 | 0.16 / 0.17 | 0.02 / 0.02 | N/A / N/A |
| gpu cull x8192 async | 1 | 0 | 20247 | 0.09 / 0.10 | 0.00 / 0.00 | 0.05 / 0.05 | 0.01 / 0.02 |
| gpu cull x8192 sync | 1 | 0 | 20480 | 0.12 / 0.23 | 0.00 / 0.00 | 0.05 / 0.05 | 0.07 / 0.22 |
| compute particles x4096 | 1 | 4096 | 41831 | 0.05 / 0.06 | 0.00 / 0.00 | 0.02 / 0.02 | 0.00 / 0.00 |

- Memory before scenarios: 25 device allocations, 36 MiB live (peak 36 MiB), 14 buffer blocks / 29 live ranges, staging 2 buffers.
- Memory after scenarios: 26 device allocations, 36 MiB live (peak 36 MiB), 14 buffer blocks / 93 live ranges, staging 2 buffers.
- Streaming: 32 meshes in 1 batch(es), 1.07 ms wall, 0.020 ms/tick, peak 0.939 ms, 32256 bytes uploaded.

## Notes

- All windowed examples ran on the real X11 desktop display `:0` at 1920x1080, 60 Hz,
  with windows mapped to the RTX GPU output. Frame-work values are far below the
  16.7 ms display interval, so present mode and desktop refresh control the visible frame
  rate, not renderer work.
- `ssao`, `split_view` and `render_to_texture` use multiple views per loop; the frame
  meter counts each view frame.
- Shader examples with custom pipelines use embedded SPIR-V and the pipeline cache;
  their cold-to-warm startup difference is small because the driver shader cache was warm.
- `perf_audit` requests immediate present. On the desktop display it ran unpaced, so its
  self-timed frame intervals are close to its work time.
- `screenshot`, `offscreen_bench` and `enumerate` are headless by design and could not
  open a window. `screenshot` has one frame, so its table row shows total run time instead
  of a steady-state frame meter.
- Tracked peak device memory is a high-water mark. `nvidia-smi` memory is one live
  sample and includes driver overhead, so it can be higher on small examples and lower
  when a short-lived allocation has already been freed (for example `ship` and
  `nature-scene`).

## Reproduce

Run the benchmark from the repository root in a desktop session:

```sh
python3 shrew/neomys/scripts/bench_examples.py
```

Use `--only NAME` to run one example, `--json PATH` to save raw results, and
`--keep-workdir` to keep logs and the temporary build tree.
