# 01 — Window and first frame

[Previous: Installation](00-installation.md) · [Index](README.md) · [Next: Drawing in 2D](02-drawing-in-2d.md)

![Tutorial 01 preview: dark blue window](files/01-window/preview.png)

## What you will build

You will open an 800×450 window, clear it to a dark blue colour, and present frames until the user closes the window or a frame limit is reached. The program is the starting point for every later tutorial.

This chapter uses these Neomys objects:

- `Window` — a native X11 window. Neomys borrows a Vulkan surface from it. It needs compile flag
  `-d x11`.
- `Renderer` — the object that owns the Vulkan device, the swapchain and the frame state.
- `View` — the object that holds the clear colour and the pass scope for one frame.

## Before you start

- Finish [00 — Installation and verification](00-installation.md).
- Run the tutorial in a desktop session.
- This chapter uses the X11 window provider. It needs X11 development files and compile flag
  `-d x11`. If you do not want to use X11, use [chapter 14](14-windows-sdl-and-input.md) for an
  SDL3 window instead; `create_window` returns an error in the default build.
- The matching file is [`tutorials/files/01-window/main.v`](files/01-window/main.v). It has comments on the same steps as this chapter.

## Step 1: Start with a small error handler

A Neomys call returns an error when something fails, such as a missing display or an unsupported Vulkan device. The `main` function calls `run()` and prints any error, then exits with status 1.

```v
module main

import os
import time
import neomys

// Tutorial 01: open a window, clear it to a colour, and present frames.
// Build: v -d x11 -o /tmp/neomys-tutorial-01 shrew/neomys/tutorials/files/01-window/main.v
// Run:   /tmp/neomys-tutorial-01            (close the window to quit)
//        /tmp/neomys-tutorial-01 120        (quit after 120 frames)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
```

`import neomys` gives the file access to the renderer. `import time` is used for the frame pacing and minimized-window wait. `import os` reads the command-line frame count.

## Step 2: Create the window and the renderer

The window is created first. The renderer then creates its Vulkan instance, device and swapchain for that window. Keep the window alive while the renderer exists.

```v
fn run() ! {
	// 1. Create the window. Neomys borrows a Vulkan surface from this window.
	mut window := neomys.create_window('Neomys tutorial 01', 800, 450)!
	// 2. Create the renderer. It owns the Vulkan device, swapchain and frame state.
	mut renderer := neomys.create_renderer(window)!
	defer {
		// 8. Destroy the renderer before the window. The surface belongs to the window.
		renderer.destroy()
		window.destroy()
	}
```

The `defer` block runs when `run` returns, even on an error. It destroys the renderer first because the renderer owns the surface that points to the window.

## Step 3: Create the window view

A view is created once and reused for every frame. The view stores the clear colour and the pass settings for the frame. Neomys uses the window size for the view at each `begin_view`, so a resize does not invalidate the view.

```v
	// 3. Create one window view. The view holds the clear colour for each frame.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.04), 0.08, 0.16, 1.0]!
	})!
	println('Neomys tutorial 01: close the window to quit, or pass a frame count')
```

The clear colour uses four numbers in `0..1`: red, green, blue and alpha. `[0.04, 0.08, 0.16, 1.0]` is a dark blue.

## Step 4: Read an optional frame count

A window program normally runs until the user closes the window. For tests and screenshots, you can pass a frame count. `os.args[1..]` skips the program name. The literal `--` is skipped because `v run` can pass it through.

```v
	// 4. Read an optional frame count from the command line.
	mut limit := 0
	for arg in os.args[1..] {
		if arg == '--' {
			continue
		}
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	mut frame := 0
```

With no argument, `limit` is 0. The loop condition `limit == 0 || frame < limit` then runs until the window closes.

## Step 5: Poll the window and handle a resize

Each frame starts with `window.poll()`. It reads the platform event queue, updates the window size and returns `false` when the user asks to close the window.

```v
	// 5. Run one loop iteration for each presented frame.
	for limit == 0 || frame < limit {
		// 6. Poll the window. false means the user closed it.
		if !window.poll() {
			break
		}
		// A minimized window has no drawable size. Wait and try again.
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		// 7. Resize the swapchain when the drawable size changes.
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
```

Three checks protect the frame loop:

1. `poll()` false means the window is closed. Leave the loop.
2. A minimized window can report a width or height of 0. Do not resize the swapchain to 0×0. Sleep for a short time and poll again.
3. `take_resize()` returns `true` one time after the size changes. Call `renderer.resize` with the new size before the next frame.

## Step 6: Begin the frame, then end it

`begin_view` acquires the next swapchain image, starts the command buffer and applies the clear colour. It returns `false` when no image is ready, such as after an out-of-date swapchain. A `false` result is normal: skip the frame with `continue`.

If `begin_view` returns `true`, you must call `end_view`. `end_view` records the frame, submits it to the GPU and presents the image. This chapter records no draws, so the frame contains only the clear colour.

```v
		// begin_view can return false when no swapchain image is ready. Skip that frame.
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// There are no draws in this chapter. end_view submits the clear and presents the image.
		renderer.end_view(mut frame_view)!
		frame++
		// Pace the loop near 60 frames per second. NEOMYS_FRAME_DELAY_MS=0 removes this pause.
		time.sleep(neomys.example_frame_delay())
	}
	println('presented ${frame} frames')
}
```

`neomys.example_frame_delay()` returns a 16 ms pause, which keeps a demo near 60 frames per second. Set `NEOMYS_FRAME_DELAY_MS=0` to remove the pause for a benchmark. The [environment variables chapter](15-environment-variables.md) lists this and other variables.

## Build and run

Run these commands from the repository root:

```sh
v -d x11 -o /tmp/neomys-tutorial-01 shrew/neomys/tutorials/files/01-window/main.v
/tmp/neomys-tutorial-01
```

This chapter needs X11 headers and `libX11` at build time. Compile with `-d x11` to enable the
X11 window provider. A default build compiles `create_window` but returns an error at run time;
use chapter 14 instead.

To quit after 120 frames:

```sh
/tmp/neomys-tutorial-01 120
```

Expected result: a dark blue 800×450 window appears and stays open. Close the window to stop it. The terminal prints:

```text
Neomys tutorial 01: close the window to quit, or pass a frame count
presented 120 frames
```

The matching file is [`tutorials/files/01-window/main.v`](files/01-window/main.v). Every snippet above comes from that file.

## Rules to remember

- Call `window.poll()` once per frame. It collects close events, input and resize events.
- Call `renderer.resize` after `window.take_resize()`. Never resize to a zero size.
- Treat `begin_view` returning `false` as a skipped frame. Continue the loop.
- Call `end_view` for every `begin_view` that returns `true`.
- Destroy the renderer before the window.
- On a machine with no display, X11 returns an error that says `DISPLAY` is not set. Use a desktop terminal.

## What comes next

The window only shows a clear colour. In [02 — Drawing in 2D](02-drawing-in-2d.md), you will add rectangles and triangles, animate them, and read keyboard and mouse input.
