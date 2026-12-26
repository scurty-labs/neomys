# 12 — Windows and input

> **What it is.** Two window backends behind one `SurfaceProvider` seam: an optional **X11**
> window and an **SDL3** window. Both give the renderer a Vulkan surface, both expose the same
> `poll`, `take_resize`, `key_pressed` and `take_click` vocabulary, and the rest of the library never
> needs to know which one is in use.

## What it does

### Choosing a backend

| | X11 (`create_window`) | SDL3 (`create_sdl_window`) |
| --- | --- | --- |
| Build deps | libX11 (opt-in: compile with `-d x11`) | `pkg-config sdl3` (see `scripts/check_deps.sh`) |
| Creation | `create_window(title, w, h) !Window` | `create_sdl_window(title, w, h, flags...) !SdlWindow` |
| Renderer | `create_renderer(&window)` | `create_renderer_from_provider(&window)` |
| Flags | none | ORed with `WINDOW_VULKAN`; defaults resizable + high-DPI |
| Input | keysyms + portable `Key` | scancodes + portable `Key` |
| Headless CI | `xvfb-run -a ./app` | `xvfb-run -a ./app` (SDL dummy video also works) |

Both satisfy `SurfaceProvider`: `title()`, `size()`, `surface_extensions()`, `create_surface()`,
`destroy_surface()`. `create_renderer` is the X11 convenience wrapper;
`create_renderer_from_provider` is the seam.

X11 is off by default. Compile with `-d x11` to include the X11 header and link flag. In the
default build `Window` and `create_window` still exist so code compiles, but `create_window`
returns an error; use SDL3 or a headless renderer. The SDL3 backend works without X11 headers.

```v
// X11
mut window := neomys.create_window('viewer', 1100, 620)!
mut renderer := neomys.create_renderer(window)!

// SDL3
mut window := neomys.create_sdl_window('viewer', 1100, 620, sdl.window_resizable)!
mut renderer := neomys.create_renderer_from_provider(&window)!
```

Both `create_renderer` overloads take the window by reference; V auto-references a local variable, so
`create_renderer(window)` works. For the provider call, pass `&window` explicitly — the interface is
the parameter type.

### The frame loop contract

```v
// frame_view: the window view, created once after the renderer:
//   mut frame_view := renderer.create_window_view(neomys.ViewDesc{ clear: clear })!
for {
	if !window.poll() {
		break                       // window closed, or zero-size until next poll
	}
	if window.width == 0 || window.height == 0 {
		time.sleep(16 * time.millisecond)
		continue                    // minimized: no swapchain work
	}
	if window.take_resize() {
		renderer.resize(window.width, window.height)!
	}
	if !renderer.begin_view(mut frame_view)! {
		continue                    // frame skipped (swapchain not ready)
	}
	// ... draws ...
	renderer.end_view(mut frame_view)!
}
```

`poll()` drains the platform event queue: close requests, resizes, key events, clicks. It returns
`false` when the window is closed (and keeps returning false). Width and height are already updated
when it returns; `take_resize()` is a one-shot flag telling you the surface size changed.

```mermaid
stateDiagram-v2
  [*] --> Polling
  Polling --> Closed: poll() false
  Polling --> Minimized: width/height 0
  Minimized --> Polling: sleep 16ms
  Polling --> Resized: take_resize()
  Resized --> Drawing: renderer.resize()
  Polling --> Drawing: no resize
  Drawing --> Skipped: begin_view false
  Skipped --> Polling
  Drawing --> Polling: end_view()
  Closed --> [*]
```

### Keys

`Key` is a backend-independent, physical-key vocabulary:

```
a..z, digit0..digit9, space, enter, escape, tab, backspace,
left, right, up, down, shift, control, alt
```

Letters mean the physical key, unshifted: `.a` is the A key whether or not shift is held. There is no
text entry, no key-up event and no repeat flag.

```v
if window.key_pressed(.left) { orbit -= 1.4 * dt }
if window.key_pressed(.space) { /* held */ }
if window.key_pressed(.escape) { break }
```

`key_pressed` reports **held** state, sampled at the last `poll()`. For a one-shot action, compare
with the previous frame:

```v
space := window.key_pressed(.space)
if space && !space_was_down {
	paused = !paused
}
space_was_down = space
```

On X11 there is also `window.key_down(keysym u64)` for raw keysyms; portable code should not need it.

### Mouse

```v
if click := window.take_click() {
	println('left click at ${click[0]}, ${click[1]}')
}
```

`take_click()` returns the most recent press in renderer pixels and clears it; further calls return
`none` until another click. The backends differ: **SDL3 records only the left button, X11 records
any mouse button.** SDL3 also records mouse motion: `mouse_position()` returns the latest position
converted from window coordinates to renderer pixels, so high-DPI displays stay aligned. X11 exposes
the click position only. There is no wheel or delta event.

### Resizing and DPI

* `take_resize()` reports a change; `window.width`/`height` are already the new values.
* `renderer.resize(w, h)!` rebuilds the swapchain, depth image and built-in pipelines.
* **Custom pipelines are tied to the old target/pass identity** and must be rebuilt (see
  [chapter 08](08-custom-pipelines.md)).
* Render targets and meshes are unaffected by resize.
* SDL windows request `WINDOW_HIGH_PIXEL_DENSITY` by default, so `width`/`height` are pixels, not
  points; use them for the perspective aspect ratio.
* Programmatic resize: `window.resize(w, h)` (X11 waits for the server; the next poll sees it).

### Destroy order

```v
defer {
	renderer.destroy()
	window.destroy()
}
```

Renderer first: it destroys the surface, then the window. SDL is acquired before window creation and
released after the last window is destroyed, so keep window objects alive until then.

## The API

| X11 / SDL method | Purpose |
| --- | --- |
| `create_window(title, w, h) !Window` | X11 window (needs `-d x11`; returns an error in the default build) |
| `create_sdl_window(title, w, h, flags...) !SdlWindow` | SDL3 window |
| `width`, `height` | current pixel size |
| `poll() bool` | drain events; false = closed |
| `take_resize() bool` | one-shot resize flag |
| `key_pressed(Key) bool` | held state |
| `key_down(keysym) bool` | X11 raw keysym |
| `take_click() ?[2]int` | last click in renderer pixels, consumed (SDL3: left only) |
| `mouse_position() (f32, f32)` | latest mouse position in renderer pixels (SDL3) |
| `resize(w, h)` | programmatic size (X11) |
| `title() string`, `size() (u32,u32)` | provider API |
| `destroy()` | |

Renderer entry points: `create_renderer(&window)`, `create_renderer_with_options(&window, options)`,
`create_renderer_from_provider(provider)`,
`create_renderer_from_provider_with_options(provider, options)`.

Types: `Window`, `SdlWindow`, `Key`, `SurfaceProvider`, `RendererOptions`.

## A real-world example: an orbit viewer

A cube grid you can orbit with the arrow keys, pause with space, cycle palettes with a click, and
quit with escape. Resize works while running, and the HUD shows the controls.

```v
module main

import math
import neomys
import neomys.font as nfont
import time

const palettes = [
	[f32(0.95), 0.55, 0.25, 1.0]!,
	[f32(0.35), 0.8, 0.95, 1.0]!,
	[f32(0.6), 0.95, 0.55, 1.0]!,
]

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_window('orbit viewer', 1100, 620)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.05), 0.06, 0.09, 1.0]!
	})!
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	mut font := nfont.create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut font.texture) or {}
		renderer.destroy_mesh(mut cube) or {}
	}

	mut instances := []neomys.Instance{cap: 512}
	for x in 0 .. 8 {
		for z in 0 .. 8 {
			instances << neomys.Instance{
				transform: neomys.mat4_translate(f32(x) - 3.5, 0.4, f32(z) - 3.5)
				tint:      [f32(0.9), 0.9, 0.9, 1.0]!
			}
		}
	}

	mut orbit := f32(0.0)
	mut height := f32(6.0)
	mut palette := 0
	mut paused := false
	mut space_was_down := false
	mut last := time.now()
	mut frame := 0

	for {
		if !window.poll() {
			break
		}
		now := time.now()
		dt := f32(time.since(last).microseconds()) / 1_000_000.0
		last = now
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		if window.key_pressed(.escape) {
			break
		}
		space := window.key_pressed(.space)
		if space && !space_was_down {
			paused = !paused
		}
		space_was_down = space
		if !paused {
			if window.key_pressed(.left) {
				orbit -= 1.4 * dt
			}
			if window.key_pressed(.right) {
				orbit += 1.4 * dt
			}
		}
		if window.key_pressed(.up) {
			height = math.min(height + 4.0 * dt, 18.0)
		}
		if window.key_pressed(.down) {
			height = math.max(height - 4.0 * dt, 2.0)
		}
		if click := window.take_click() {
			palette = (palette + 1) % palettes.len
			// Instance fields are immutable, so rebuild each element with the new tint.
			for i in 0 .. instances.len {
				instances[i] = neomys.Instance{
					transform: instances[i].transform
					tint:      palettes[palette]
				}
			}
			println('palette ${palette} at ${click[0]}, ${click[1]}')
		}

		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		eye := [f32(math.cos(orbit) * 13.0), height, f32(math.sin(orbit) * 13.0)]!
		view := neomys.mat4_look_at(eye, [f32(0.0), 0.1, 0.0]!, [f32(0.0), 1.0, 0.0]!)
		vp := neomys.mat4_mul(projection, view)

		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		colour := palettes[palette]
		for instance in instances {
			renderer.draw_mesh_handle(cube, neomys.mat4_mul(instance.transform, vp))!
		}
		renderer.draw_rect(16, 16, 460, 52, [f32(0.0), 0.0, 0.0, 0.5]!)!
		font.draw_text(mut renderer, 26, 26, 2.0, 'ARROWS ORBIT  SPACE PAUSE  CLICK PALETTE', colour)!
		renderer.end_view(mut frame_view)!
		frame++
	}
	println('viewer ran ${frame} frames')
}
```

Expected: a slow orbit you can steer, a pause toggle, a palette-cycling click, resizing without
crashes, and escape or the window close button both ending the loop cleanly.

## Rules and gotchas

* **`key_pressed` is held, not pressed.** Edge detection is application state.
* **Escape does not quit by itself.** Nothing in the library interprets keys; handle it.
* **`poll` must run every frame.** Events are only collected inside it.
* **`take_resize` is one-shot.** Calling it twice for one resize returns false.
* **Guard zero-size windows.** A minimized X11 window reports 0×0; resizing the swapchain to zero is
  an error.
* **Rebuild custom pipelines on resize.** Their target/pass identity is stale after `renderer.resize`.
* **Destroy the renderer before the window.** The surface belongs to the window.
* **X11 is opt-in at compile time.** Build with `-d x11` to include X11 headers and `-lX11`. The
  default build needs no X11; use SDL3 or a headless renderer instead.
* **X11 needs `DISPLAY` and `-d x11`.** A default build returns an error from `create_window`.
  Run X11 programs in a desktop session.
* **SDL3 needs its dev package.** `scripts/check_deps.sh` verifies `pkg-config sdl3`.

Next: [Math and cameras](13-math-and-cameras.md) — the matrix conventions, `Camera`, and the
keyboard camera controller.