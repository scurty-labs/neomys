# 12 — Metrics, diagnostics and validation

![Tutorial 12 preview: cubes with diagnostic HUD](files/12-diagnostics/preview.png)

> **What you will build.** A small scene with eight spinning cubes and a diagnostic HUD drawn with
> the built-in bitmap font. The program reads the device capabilities, limits and startup timings,
> measures CPU scopes around the scene and HUD, shows frame timing and memory numbers, and prints a
> compact summary line to stdout. It also reports validation messages and stops cleanly if the
> device is lost.

**Before you start:** finish [Chapter 11](11-render-graph.md). You should know how to draw a mesh
handle and a 2D rectangle. This chapter uses `neomys.font` for the HUD, so the font dependency from
[Chapter 07](07-text-and-fonts.md) must be installed, along with the modules from
[Chapter 00](00-installation.md).
The complete program for this chapter is
[`files/12-diagnostics/main.v`](files/12-diagnostics/main.v).

## What you will learn

- What `caps()`, `limits()` and `startup_stats()` tell you.
- How to time CPU sections with `begin_timer` and `end_timer`.
- How to use debug labels and custom metrics.
- How to read `FrameTiming` and `FrameStats` fields correctly.
- Where validation messages come from and how to enable the validation layer.
- How to notice device loss with `is_lost()`.

## Step 1: Set up the scene and bitmap font

Create the window, renderer and view as in earlier chapters. Upload one cube and reuse it for all
eight cubes. `nfont.create_bitmap_font` builds the built-in 3×5 font atlas as a texture; destroy
that texture when you are done. The font draws uppercase ASCII, which is why the HUD strings are
uppercase.

```v
module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Tutorial 12: metrics, diagnostics and validation.
// Build: v -d x11 -o /tmp/tutorial_12_diagnostics shrew/neomys/tutorials/files/12-diagnostics/main.v
// Run:   /tmp/tutorial_12_diagnostics 2       (or pass another frame count; close the window to quit)
//
// The scene draws eight spinning cubes. A small bitmap-font HUD shows frame timing, counters and
// memory. The program also prints a one-line summary to stdout, so it is easy to read in a
// terminal or a log. Validation messages appear when the Vulkan validation layer is enabled.

const cube_count = 8
const summary_every = 60

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
```

Inside `run`:

```v
	mut window := neomys.create_window('neomys diagnostics tutorial', 1000, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}

	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.012), 0.016, 0.03, 1.0]!
	})!

	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}

	// The built-in bitmap font needs no asset file. It draws uppercase ASCII through the 2D batch.
	mut font := nfont.create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut font.texture) or {}
	}
```

## Step 2: Read capabilities, limits and startup cost

`caps()` reports what the device supports. `limits()` reports the recorder's current capacities, not
hard ceilings. Geometry buffers grow on demand; read `limits()` again after a heavy frame to see the
new size. `startup_stats()` reports how long renderer creation took and where the pipeline cache
lives. The cache is keyed by application, GPU and driver, so two programs do not overwrite each
other.

```v
	// caps() and limits() are fixed facts about the device and the current recorder capacities.
	caps := renderer.caps()
	limits := renderer.limits()
	startup := renderer.startup_stats()
	println('device: ${caps.device_name} (${caps.device_type}), api ${caps.api_version}')
	println('msaa ${caps.sample_counts} present ${caps.present_modes} timestamps ${caps.timestamp_supported} debug utils ${caps.debug_utils}')
	println('limits: ${limits.max_vertices} vertices, ${limits.max_indices} indices, ${limits.max_instances} instances, ${limits.max_lights} lights, grows on demand ${limits.grows_on_demand}')
	println('startup: total ${startup.total_ms:.2f} ms (pipelines ${startup.pipelines_ms:.2f} ms), cache ${startup.pipeline_cache_loaded_bytes} bytes at ${startup.pipeline_cache_path}')
```

The `api` number is the Vulkan API version in packed form. `timestamp_supported` tells you whether
GPU timestamps are available. `debug_utils` tells you whether debug labels can reach a capture tool
that supports `VK_EXT_debug_utils`.

Change the slow-frame cutoff before the loop. The cutoff does not pace the frame rate; it only
changes how the frame meter counts slow frames. `reset_frame_timing` clears the rolling window and
the total counters.

```v
	// Mark a frame as slow when its work costs more than 20 ms. This does not pace the frame rate.
	renderer.set_slow_frame_threshold(20.0)!
	renderer.reset_frame_timing()

	mut last_stats := neomys.FrameStats{}
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
	mut frame := 0
	println('window open: close it to quit, or run this program with a frame count')
```

## Step 3: Stop on device loss and time CPU scopes

At the top of each frame, check `is_lost()`. Device loss is sticky in Neomys: after the driver
reports `VK_ERROR_DEVICE_LOST`, further frame and resource calls fail. Stop the loop and let cleanup
run instead of retrying the lost device.

```v
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		// Device loss is sticky. Stop instead of sending more work to a lost device.
		if renderer.is_lost() {
			println('device lost: stopping')
			break
		}
```

After the window checks and resize, start a timer scope for the whole frame. If `begin_view`
returns false, end the timer and skip the frame as usual.

```v
		// Named CPU timers measure the whole frame, the 3D scene and the HUD.
		frame_timer := renderer.begin_timer('frame')
		if !renderer.begin_view(mut view)! {
			_ = renderer.end_timer(frame_timer)
			continue
		}
```

`begin_timer` returns a `TimerScope`. `end_timer` stores the elapsed milliseconds under the scope
name, so `renderer.timer_ms('frame')` returns it later. The timer measures wall-clock CPU time
between the two calls, including the time spent recording commands.

## Step 4: Draw the scene and mark it for captures

The scene is eight cubes in a ring, with a slowly orbiting camera. Wrap the draw loop in a debug
label. A debug label groups the commands in a GPU capture tool. When `VK_EXT_debug_utils` is not
available, `begin_debug_label` does nothing and `end_debug_label` still balances the call.

```v
		// Debug labels group the commands in a GPU capture. They do nothing when VK_EXT_debug_utils
		// is absent; end_debug_label still balances the call.
		scene_timer := renderer.begin_timer('scene')
		renderer.begin_debug_label('3d scene')!
		for i in 0 .. cube_count {
			angle := f32(i) * math.pi * 2.0 / f32(cube_count) + t
			radius := 2.0 + f32(i % 3) * 0.4
			model := neomys.mat4_mul(neomys.mat4_translate(f32(math.cos(f64(angle))) * radius,
				f32(math.sin(f64(angle * 1.7))) * 0.8, f32(math.sin(f64(angle))) * radius),
				neomys.mat4_mul(neomys.mat4_rotate_y(t * 1.4 + f32(i)), neomys.mat4_rotate_x(t +
					f32(i) * 0.3)))
			renderer.draw_mesh_handle(cube, neomys.mat4_mul(vp, model))!
		}
		renderer.end_debug_label()!
		_ = renderer.end_timer(scene_timer)
```

The `t`, `projection`, `eye`, `look` and `vp` locals above the snippet come from the standard camera
setup in the file. Now record custom application metrics. `set_metric` is a gauge: it replaces the
current value. `add_metric` is a counter: it adds to the old value. Both appear in
`renderer.metrics().custom`, sorted by name.

```v
		// Application metrics live beside the renderer's counters. A gauge replaces its value;
		// a counter adds to it.
		renderer.set_metric('cubes', f64(cube_count))
		renderer.add_metric('frames', 1)
```

## Step 5: Draw the diagnostic HUD

Time the HUD with its own timer and debug label, then call `draw_hud`. The function draws a dark
panel with `draw_rect`, then draws the text lines. The font texture stays bound after a text draw,
so draw every solid rectangle before the first text call:

Inside `draw_hud` (the full function is in the file), the panel starts with two rectangles:

```v
	w := f32(renderer.width)
	renderer.draw_rect(20, 18, w - 40, 190, [f32(0.008), 0.016, 0.035, 0.88]!)!
	renderer.draw_rect(20, 18, w - 40, 3, [f32(0.2), 0.55, 0.9, 1.0]!)!
```

```v
		hud_timer := renderer.begin_timer('hud')
		renderer.begin_debug_label('diagnostics hud')!
		draw_hud(mut renderer, font, caps, last_stats, frame)!
		renderer.end_debug_label()!
		_ = renderer.end_timer(hud_timer)

		renderer.end_view(mut view)!
		_ = renderer.end_timer(frame_timer)
```

`draw_hud` reads three groups of numbers:

```v
	timing := renderer.frame_timing()
	memory := renderer.memory_stats()
	scene_ms := renderer.timer_ms('scene')
	cpu_frame := renderer.timer_ms('frame')
	gpu_text := if timing.gpu_available { '${timing.gpu_avg_ms:.2f} MS' } else { 'N/A' }
```

The lines under the title show how to read them:

| HUD text | Field | How to read it |
| --- | --- | --- |
| `FPS` | `timing.fps` | Uncapped rate from frame **cost** (larger of CPU and GPU work), not from presentation pacing |
| `PRESENTED` | `timing.presented_fps` | Rate frames actually reach the display, including vsync and delays |
| `COST` | `timing.cost_avg_ms` | Average frame work without pacing and present waiting |
| `AVG` | `timing.avg_ms` | Average interval between frame starts; includes pacing |
| `P95`, `P99` | `timing.p95_ms`, `timing.p99_ms` | Slow-tail intervals from the rolling 240-frame window |
| `SLOW` | `timing.slow_frames/timing.total_frames` | Frames over the threshold in the window, then cumulative frames |
| `CPU FRAME` | `renderer.timer_ms('frame')` | Wall time of the whole recorded frame on the CPU |
| `SCENE` | `renderer.timer_ms('scene')` | Wall time spent recording the 3D scene |
| `GPU` | `timing.gpu_avg_ms` | Previous frame's GPU timestamp pair when `gpu_available` is true |
| `DRAWS` | `stats.draw_calls` | Draw calls recorded by the previous completed frame |
| `INSTANCES` | `stats.instance_count` | Instanced copies recorded by the previous frame; zero for non-instanced draws |
| `UPLOADED` | `stats.uploaded_bytes` | Geometry bytes copied into per-frame buffers |
| `MEM` | `memory.live_allocations`, `live_bytes`, `peak_bytes` | Device memory allocations and high-water mark |
| `VALIDATION` | `renderer.validation_messages().len` | Messages collected from the validation layer |
| `METRICS` | `renderer.metrics().custom` | Your `set_metric`/`add_metric` values |

The HUD uses `last_stats`, the `FrameStats` copy captured after the previous `end_view`, because
the current frame has not been submitted yet. `frame_timing()` includes frames that have completed,
so its numbers also arrive one step behind the current recording.

The diagnostic panel also shows custom metrics. Build the line from the sorted snapshot:

```v
	// Custom metrics are sorted by name in the snapshot.
	mut custom_text := 'METRICS'
	for metric in renderer.metrics().custom {
		custom_text += ' ${metric.name.to_upper()} ${metric.value:.0f}'
	}
```

## Step 6: Capture stats and print a summary line

After `end_view`, `renderer.stats()` returns the counters for the frame that just finished. Save
them for the next HUD, and print a one-line summary at frame 1 and then every 60 frames. Frame 0 has
no completed interval yet, so printing at frame 1 gives the frame meter a sample to report.

```v
		// stats() describes the frame that just completed. The HUD above used the previous frame's
		// copy because the current frame is not submitted yet.
		last_stats = renderer.stats()
		if frame == 1 || (frame > 0 && frame % summary_every == 0) {
			print_summary(renderer, last_stats, frame)
		}
		frame++
		time.sleep(neomys.example_frame_delay())
```

`print_summary` is a plain function over a renderer reference. It does not change renderer state:

```v
// print_summary writes one compact line to stdout. Read fps as the rate the work allows;
// presented_fps includes vsync and the example delay.
fn print_summary(renderer &neomys.Renderer, stats neomys.FrameStats, frame int) {
	timing := renderer.frame_timing()
	memory := renderer.memory_stats()
	gpu := if timing.gpu_available { '${timing.gpu_avg_ms:.2f}ms' } else { 'n/a' }
	validation := renderer.validation_messages()
	println('frame ${frame}: fps ${timing.fps:.1f} presented ${timing.presented_fps:.1f} cost ${timing.cost_avg_ms:.2f}ms p95 ${timing.p95_ms:.2f}ms cpu ${timing.cpu_avg_ms:.2f}ms gpu ${gpu} draws ${stats.draw_calls} instances ${stats.instance_count} vram ${memory.live_bytes} B validation ${validation.len} lost ${renderer.is_lost()}')
}
```

After the loop ends, the program prints the final frame count and the validation count. If any
validation messages exist, it prints the first one with its severity, stable id name and message.

## Step 7: Run it and read the numbers

Build and run from the repository root:

```sh
v -d x11 -o /tmp/tutorial_12_diagnostics shrew/neomys/tutorials/files/12-diagnostics/main.v
/tmp/tutorial_12_diagnostics 2
```

This chapter opens an X11 window. Compile with `-d x11` on a desktop with X11 development files.
Pass a frame count to exit by itself. Sample output from a software Vulkan device:

```text
device: llvmpipe (LLVM 23.1.5, 256 bits) (cpu), api 4211051
msaa [1, 4, 8] present [immediate, mailbox, fifo] timestamps true debug utils true
limits: 65536 vertices, 196608 indices, 4096 instances, 16 lights, grows on demand true
startup: total 60.95 ms (pipelines 60.27 ms), cache 32 bytes at /tmp/neomys_tutorial_12_diagnostics_llvmpipe__LLVM_23.1.5__256_bits__109064193_0.bin
window open: close it to quit, or run this program with a frame count
frame 1: fps 6622.5 presented 43.4 cost 0.15ms p95 23.05ms cpu 0.15ms gpu n/a draws 10 instances 0 vram 14968064 B validation 0 lost false
rendered 2 frames; validation messages 0
```

The numbers vary with the device, driver and window size. On this software device `gpu_available`
is false in the frame meter, so the line prints `gpu n/a` and the HUD prints `GPU N/A`. On a real
GPU with working timestamps the field reports a millisecond value and `gpu_available` is true.

Read `fps` and `presented fps` separately. This example sleeps for about 16 ms after every frame, so
`presented` is near the display cadence while `fps` and `cost` show the work headroom. `p95` and
`p99` include the sleep and presentation interval because they describe what the player sees.

## Step 8: Enable Vulkan validation

The validation layer is a Vulkan loader layer. Enable it before the process starts:

```sh
VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation VK_LOADER_DEBUG=error /tmp/tutorial_12_diagnostics
```

With the layer installed, Neomys requests `VK_EXT_debug_utils` and collects up to 256 messages in
`validation_messages()`. Each `ValidationMessage` has `severity`, `id_name`, `id_number` and
`message`. Without the layer, the list stays empty. `caps.debug_utils` tells you whether the debug
messenger extension is available.

`renderer.pass_timings()` is another useful diagnostic. It returns named GPU phase timings
(`scene`, `ssao`, `overlay`, `post`) for the last completed frame when timestamps exist. Use it to
find which phase got slower before reaching for a GPU capture.

Startup and load diagnostics from Neomys are printed to stdout. Shrew games can also configure
Shrew's own logger with `Config.log_profile`. Neomys writes errors through
`or { eprintln(err); exit(1) }` in these tutorials. A clean validation output plus
`is_lost() == false` is the normal healthy state.

## Rules and gotchas

- **`stats()` is the last completed frame.** It is not cumulative. Use `frame_timing()` for rolling
  trends and totals.
- **`fps` is not `presented_fps`.** `fps` measures render work; `presented_fps` measures the display
  cadence including pacing and vsync.
- **GPU timing is optional and one frame late.** Check `gpu_available` before printing a value.
- **The rolling window holds 240 samples.** Slow frames older than that leave the window, while
  `total_slow_frames` keeps the long count.
- **`set_slow_frame_threshold` does not cap the frame rate.** Use `RendererOptions.target_fps` or
  `set_target_fps` for pacing.
- **Validation needs the layer.** Without `VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation`, the
  message list is empty even when code has a bug.
- **Device loss is sticky.** Once `is_lost()` is true, stop recording and destroy the renderer.
- **`live_bytes` includes staging and other device memory.** It is a footprint gauge, not just mesh
  memory.

Previous: [Chapter 11](11-render-graph.md) · Next: [Chapter 13](13-streaming-and-async.md) · [Tutorial index](README.md)
