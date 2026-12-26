# 02 — Drawing in 2D

[Previous: Window and first frame](01-window-and-first-frame.md) · [Index](README.md) · [Next: Meshes and cameras](03-meshes-and-cameras.md)

![Tutorial 02 preview: coloured shapes in 2D](files/02-2d/preview.png)

## What you will build

You will add coloured shapes to the window from chapter 01. The scene has a translucent panel, a moving bar, a floating triangle and a second translucent rectangle. The program animates the shapes, pauses with Space, changes the palette with a mouse click, and quits with Escape or the window close button.

## Before you start

- Finish [01 — Window and first frame](01-window-and-first-frame.md).
- The matching file is [`tutorials/files/02-2d/main.v`](files/02-2d/main.v). It has comments on the same steps as this chapter.

## What changed from chapter 01

- Added `import math` for sine and cosine motion.
- Added a palette table with three colours.
- Added an elapsed-time clock, a pause flag and a click palette index.
- Added `draw_rect` and `draw_triangle` calls between `begin_view` and `end_view`.
- Added Space, Escape and mouse click handling.

## How 2D drawing works in Neomys

`renderer.draw_rect` and `renderer.draw_triangle` add vertices to the frame's **2D batch**. The batch is a list of shapes that Neomys turns into one draw call when the frame ends. A draw call does not touch the GPU at once. You record calls between `begin_view` and `end_view`, then `end_view` submits the batch.

These rules apply to every 2D call:

- Coordinates are pixels. The origin `(0, 0)` is the top-left corner. `x` grows to the right and `y` grows down.
- A colour is `[r, g, b, a]` with four `f32` values. Each value is in `0..1`. The alpha value controls transparency.
- Later calls draw on top of earlier calls in the same frame. The batch keeps the call order.
- 2D shapes ignore the depth buffer. They act as an overlay and always draw after 3D geometry.
- Call a draw function only between `begin_view` and `end_view`. A call outside a frame returns an error.

## Step 1: Add the imports and palette table

Start with the same imports as chapter 01, add `math` for the sine waves, and add a small palette table. Each palette entry has four values: red, green, blue and alpha.

```v
module main

import math
import os
import time
import neomys

// Tutorial 02: draw coloured shapes in 2D, animate them, and read basic input.
// Build: v -d x11 -o /tmp/neomys-tutorial-02 shrew/neomys/tutorials/files/02-2d/main.v
// Run:   /tmp/neomys-tutorial-02            (close the window or press Escape to quit)
//        /tmp/neomys-tutorial-02 240        (quit after 240 frames)

const palettes = [
	[f32(0.95), 0.45, 0.18, 1.0]!,
	[f32(0.20), 0.65, 0.95, 1.0]!,
	[f32(0.55), 0.85, 0.35, 1.0]!,
]
```

## Step 2: Create the window, renderer and view

The setup is the same as chapter 01. Change the title and size, and use a slightly darker clear colour so the shapes stand out. The `main` function stays the same:

```v
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}
```

The `run` function opens the window, creates the renderer and the view, and reads the frame count:

```v
fn run() ! {
	mut window := neomys.create_window('Neomys tutorial 02', 900, 560)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.03), 0.04, 0.07, 1.0]!
	})!
	println('Neomys tutorial 02: Escape quits, Space pauses, click changes the palette')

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
```

## Step 3: Add the program state

The scene needs a palette index, a pause flag and a time accumulator. `space_was_down` remembers the Space key state from the previous frame so one key press toggles the pause only once.

`last` and `elapsed` measure real seconds between frames. Do not use the frame count for motion if you want the speed to stay the same on a slow machine.

```v
	mut palette := 0
	mut paused := false
	mut space_was_down := false
	mut elapsed := f32(0.0)
	mut last := time.now()
	mut frame := 0
```

## Step 4: Read input and update the clock

Input is ready after `window.poll()`. Call `key_pressed` after the poll, not before it.

`key_pressed` reports the **held** state of a key. For a one-shot action, compare the current state with the previous state. A click is different. `take_click()` returns the last click and clears it. Further calls return `none` until another click arrives.

The clock update uses `time.now()` and `time.since(last)`. The value `dt` is in seconds. When the scene is paused, `elapsed` stops, but the window still presents frames.

```v
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.key_pressed(.escape) {
			break
		}
		// key_pressed reports held state. Compare with the previous frame for a one-shot toggle.
		space := window.key_pressed(.space)
		if space && !space_was_down {
			paused = !paused
		}
		space_was_down = space
		// take_click consumes the latest click. It returns none when there is no new click.
		if click := window.take_click() {
			palette = (palette + 1) % palettes.len
			println('click at ${click[0]}, ${click[1]} -> palette ${palette}')
		}

		now := time.now()
		dt := f32(time.since(last).microseconds()) / 1_000_000.0
		last = now
		if !paused {
			elapsed += dt
		}
```

The click position is in renderer pixels. The origin is the top-left corner, so `click[0]` is `x` and `click[1]` is `y`.

## Step 5: Keep the frame setup from chapter 01

The minimized guard, resize handling and `begin_view` check stay the same. The only new work happens after `begin_view` returns `true`.

```v
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
```

## Step 6: Read the window size and the active colour

`renderer.width` and `renderer.height` are the current drawable size in pixels. Use them to place shapes relative to the window, so the scene still fits after a resize.

The active palette entry is a `[4]f32` array. The next step uses it for the shapes.

```v
		// Coordinates are pixels. The origin is the top-left corner and y points down.
		w := f32(renderer.width)
		h := f32(renderer.height)
		accent := palettes[palette]
```

## Step 7: Record the shapes

The draw order matters. The panel goes down first. The moving bar goes over the panel. The translucent square blends over the bar. The triangle goes over the square. The last small rectangle blends over the triangle.

```v
		// Later 2D calls draw on top of earlier ones. First, draw a translucent panel.
		renderer.draw_rect(w * 0.5 - 260.0, h * 0.5 - 150.0, 520.0, 300.0,
			[f32(0.10), 0.13, 0.20, 0.85]!)!
		// Draw a thin bar that moves left and right with a sine wave.
		bar_x := w * 0.5 + f32(math.sin(f64(elapsed * 1.4))) * (w * 0.22) - 90.0
		renderer.draw_rect(bar_x, h * 0.5 - 110.0, 180.0, 18.0, accent)!
		// Draw a translucent square over the bar. Its alpha blends with what is below it.
		renderer.draw_rect(w * 0.5 - 90.0, h * 0.5 - 95.0, 180.0, 180.0,
			[accent[0], accent[1], accent[2], 0.28]!)!
		// Draw a triangle that floats up and down. This triangle is drawn after the square,
		// so it appears on top of it.
		bob := f32(math.sin(f64(elapsed * 2.2))) * 28.0
		tri_y := h * 0.5 + 20.0 + bob
		renderer.draw_triangle(w * 0.5, tri_y - 70.0, w * 0.5 + 85.0, tri_y + 55.0,
			w * 0.5 - 85.0, tri_y + 55.0, [f32(1.0), 0.92, 0.72, 1.0]!)!
		// Draw a second translucent rectangle on top of the triangle corners.
		renderer.draw_rect(w * 0.5 - 55.0, h * 0.5 + 115.0, 110.0, 22.0,
			[f32(0.95), 0.45, 0.18, 0.65]!)!
```

`draw_rect(x, y, width, height, color)` takes the top-left corner, the width and the height. `draw_triangle(x1, y1, x2, y2, x3, y3, color)` takes three corners. All three values are pixels.

The first panel uses alpha `0.85`, so the dark clear colour shows through it. The square uses alpha `0.28`, so the bar shows through it. The small rectangle uses a fixed warm orange with alpha `0.65`.

## Step 8: End the frame and pace the loop

The last part is the same as chapter 01. `end_view` uploads and draws the 2D batch, then presents the image. `frame` counts presented frames for the optional frame limit.

```v
		// end_view uploads the 2D batch, draws the shapes and presents the frame.
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames')
}
```

## Build and run

Run these commands from the repository root:

```sh
v -d x11 -o /tmp/neomys-tutorial-02 shrew/neomys/tutorials/files/02-2d/main.v
/tmp/neomys-tutorial-02
```

This chapter opens an X11 window. Compile it with `-d x11` on a desktop with X11 development
files.

To quit after 240 frames:

```sh
/tmp/neomys-tutorial-02 240
```

Expected result: a 900×560 window shows the panel and the floating shapes. The bar moves left and right and the triangle bobs up and down.

Try these controls:

- Press **Space** to pause the motion. Press **Space** again to continue.
- Click in the window to change the accent colour. The terminal prints the click position and palette number.
- Press **Escape** or close the window to quit.
- Resize the window. The scene keeps its centre and fits the new size.

The matching file is [`tutorials/files/02-2d/main.v`](files/02-2d/main.v). Every snippet above comes from that file.

## Rules to remember

- Call 2D draw functions inside `begin_view` … `end_view`. The frame owns the geometry.
- The origin is top-left. `y` points down, so a larger `y` moves a shape down.
- Later draws cover earlier draws. Sort your shapes by the order you want them to appear.
- 2D draws act as an overlay. They draw after 3D draws, even if you call them first.
- `key_pressed` is the held state. Use a previous-frame flag for a one-shot key action.
- `take_click()` consumes the click. Call it once per frame if you want every click.
- Keep the minimized check and the resize check before `begin_view`.
- `end_view` must run for every `begin_view` that returns `true`.

## What comes next

You can now draw flat shapes. In [03 — Meshes and cameras](03-meshes-and-cameras.md), you will upload 3D vertex and index data, set a camera, and draw a rotating object.
