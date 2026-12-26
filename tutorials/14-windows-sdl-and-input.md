# 14 — Windows, SDL and input

![Tutorial 14 preview: SDL window with input HUD](files/14-windows/preview.png)

> **What you will build.** An SDL3 window that receives keyboard, mouse, wheel, text and focus
> events, draws a movable box and a pointer cursor, and shows the input state in a small HUD.

Neomys has two window backends behind one interface called `SurfaceProvider`:

- `Window` uses X11 directly (`create_window`). It needs X11 headers, `libX11` and compile flag
  `-d x11`. In the default build, `create_window` returns an error.
- `SdlWindow` uses SDL3 (`create_sdl_window`). It adds high-DPI pixel sizes, text input, wheel and
  mouse motion, and the full set of mouse buttons. It works in the default build without X11.

The renderer does not care which backend you use. It asks the provider for a title, a size, Vulkan
surface extensions and a Vulkan surface. Everything after `create_renderer_from_provider` is the
same.

**Before you start:** finish [13 — Streaming and async uploads](13-streaming-and-async.md). You
need SDL3 development files and the `sdl` V module (see the installation tutorial and
`scripts/check_deps.sh`). The complete matching file is
[`files/14-windows/main.v`](files/14-windows/main.v).

---

## Step 1 — Create an SDL window and borrow its surface

```v
// SDL owns the window and its Vulkan surface. Ask for a resizable high-DPI window.
mut window := neomys.create_sdl_window('neomys SDL input', 900, 560,
	sdl.window_resizable | sdl.window_high_pixel_density)!
defer {
	window.destroy()
}
// create_renderer_from_provider takes any SurfaceProvider, including SdlWindow.
mut renderer := neomys.create_renderer_from_provider(&window)!
defer {
	renderer.destroy()
}
mut frame_view := renderer.create_window_view(neomys.ViewDesc{
	clear: [f32(0.04), 0.05, 0.08, 1.0]!
})!
mut font := nfont.create_bitmap_font(mut renderer)!
defer {
	renderer.destroy_texture(mut font.texture) or {}
}
```

Important details:

- `create_sdl_window` always adds `SDL_WINDOW_VULKAN`. The flags you pass add resizing and
  high-DPI window behavior. With no flags, it defaults to resizable and high-DPI.
- Pass `&window` to `create_renderer_from_provider`. The parameter type is the `SurfaceProvider`
  interface, so V needs the address explicitly.
- The `defer` order matters. `renderer` is created after `window`, so its defer runs first and
  destroys the surface and swapchain before `window.destroy()` releases SDL.
- The font texture belongs to the renderer. Destroy it before the renderer; its defer is declared
  last, so it runs first.

`create_sdl_window` imports the `sdl` module for window flags. The file imports it as:

```v
import math
import neomys
import neomys.font as nfont
import os
import sdl
import time
```

## Step 2 — Understand the frame loop contract

Both X11 and SDL windows use the same frame loop:

```v
for limit == 0 || frame < limit {
	// poll() drains SDL events and updates size, keys, mouse and focus state.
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
```

- Call `poll()` every frame. It drains the platform event queue. It returns `false` after the
  window closes.
- Skip zero-size windows. A minimized window can report 0×0. Do not resize the swapchain to 0.
- `take_resize()` is one-shot. It returns true once per pixel-size change. Call
  `renderer.resize(window.width, window.height)!` to rebuild the swapchain and built-in pipelines.
- Custom pipelines are tied to the old swapchain pass. Rebuild them after a resize.

The file also reads an optional frame count from the command line. That lets automated runs end
without clicking the close button:

```v
fn run() ! {
	// Optional frame count: /tmp/windows 120 exits after 120 frames.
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

## Step 3 — Read keys: held state and one-shot presses

Neomys uses a portable `Key` enum. Letters are physical keys: `.a` is the A key with or without
Shift. The same enum works on X11 and SDL.

Use `key_pressed` for held state, such as movement. Use `take_key_press` for one-shot actions on
`SdlWindow`, such as opening a menu. `take_key_press` reports a tap even if the key went down and up
between two polls.

```v
// take_key_press is one-shot: a quick tap between polls is not lost.
if window.take_key_press(.escape) {
	break
}
if window.take_key_press(.enter) {
	typed = ''
}
now := time.now()
dt := f32(time.since(last).microseconds()) / 1_000_000.0
last = now
// key_pressed is the held state. Use it for smooth movement.
step := 220.0 * dt
if window.key_pressed(.left) {
	box_x -= step
}
if window.key_pressed(.right) {
	box_x += step
}
if window.key_pressed(.up) {
	box_y -= step
}
if window.key_pressed(.down) {
	box_y += step
}
box_x = math.max(0.0, math.min(box_x, f32(renderer.width) - 56.0))
box_y = math.max(0.0, math.min(box_y, f32(renderer.height) - 56.0))
```

Notes:

- `key_pressed` is the held state sampled at the last `poll()`. It is not an edge event.
- `Escape` does not quit by itself. The program must handle it.
- `X11 Window` has `key_pressed(Key)` and raw `key_down(keysym)`. It does not have
  `take_key_press`. If you want portable one-shot keys with X11, compare `key_pressed` with the
  previous frame yourself.
- Clamp positions after a resize. A window can become smaller while an object is near an edge.

## Step 4 — Read the mouse, wheel and typed text

`SdlWindow` records the mouse state during `poll()`. `mouse_position()` returns the pointer in
renderer pixels. It already corrects for high-DPI window scaling.

```v
// SDL reports the pointer in renderer pixels, already corrected for high-DPI scaling.
mouse_x, mouse_y := window.mouse_position()
// take_click is a left-click shortcut that also returns the click position.
if click := window.take_click() {
	left_clicks++
	box_x = math.max(0.0, math.min(f32(click[0]) - 28.0, f32(renderer.width) - 56.0))
	box_y = math.max(0.0, math.min(f32(click[1]) - 28.0, f32(renderer.height) - 56.0))
}
// take_mouse_press works for any SDL button: 1 left, 2 middle, 3 right.
if window.take_mouse_press(3) {
	right_presses++
	cursor_size = 32
}
// take_wheel returns the wheel motion since the last call and clears it.
wheel_x, wheel_y := window.take_wheel()
if wheel_x != 0.0 || wheel_y != 0.0 {
	wheel_total += wheel_y
	cursor_size = math.max(8.0, math.min(120.0, cursor_size + wheel_y * 8.0))
}
// take_text returns typed UTF-8 text since the last call.
text := window.take_text()
if text != '' {
	typed += text
}
```

How the mouse calls differ:

| Call | What it returns | Clears state? |
| --- | --- | --- |
| `mouse_position()` | latest pointer position in renderer pixels | no |
| `take_click()` | last left-button press as `[x, y]`, or none | yes |
| `take_mouse_press(button)` | true once for that button press | yes |
| `mouse_down(button)` | true while a button is held; 1 left, 2 middle, 3 right | no |
| `take_mouse_motion()` | relative motion in renderer pixels since last call | yes |
| `take_wheel()` | `(x, y)` wheel motion since last call | yes |
| `take_text()` | typed UTF-8 text since last call | yes |
| `focused()` | true while the window has keyboard focus | no |

The sample uses `take_click()` for left clicks and `take_mouse_press(3)` for right clicks. Do not
also count `take_mouse_press(1)` for the same left click; both methods see the same button-down
event. Use `take_click()` when you want the click position. Use `take_mouse_press` when you need
middle or right buttons.

`take_click()` on SDL records left clicks only. The X11 `take_click()` records any mouse button.
`take_mouse_press`, `mouse_down`, `mouse_position`, `take_mouse_motion`, `take_wheel`,
`take_text` and `focused` are `SdlWindow` methods. The X11 `Window` exposes `key_pressed`,
`key_down`, `take_resize` and `take_click` only.

## Step 5 — Draw the input state

The drawing calls are ordinary Neomys 2D drawing and work with either window backend. The
`window.focused()` check and mouse state in this snippet come from `SdlWindow`; an X11 `Window`
does not have them.

```v
if !renderer.begin_view(mut frame_view)! {
	continue
}
width := f32(renderer.width)
// Draw the movable box that the arrow keys and left clicks control.
renderer.draw_rect(box_x, box_y, 56, 56, [f32(0.95), 0.55, 0.2, 1.0]!)!
renderer.draw_rect(box_x + 8, box_y + 8, 40, 40, [f32(1.0), 0.82, 0.45, 1.0]!)!
// Draw a square around the pointer. The wheel changes its size.
if window.focused() {
	renderer.draw_rect(mouse_x - cursor_size * 0.5, mouse_y - cursor_size * 0.5,
		cursor_size, cursor_size, [f32(0.25), 0.75, 1.0, 0.7]!)!
}
// A small HUD shows the state collected from the input calls above.
renderer.draw_rect(20, 20, width - 40, 118, [f32(0.02), 0.03, 0.05, 0.8]!)!
font.draw_text(mut renderer, 34, 32, 2.0, 'SDL3 WINDOW AND INPUT',
	[f32(0.92), 0.96, 1.0, 1.0]!)!
font.draw_text(mut renderer, 34, 58, 1.0, 'ARROWS: MOVE BOX  LEFT CLICK: PLACE  RIGHT CLICK: RESET SIZE',
	[f32(0.62), 0.74, 0.9, 1.0]!)!
font.draw_text(mut renderer, 34, 76, 1.0, 'WHEEL: ${wheel_total:.0f}  SIZE: ${cursor_size:.0f}  LEFT: ${left_clicks}  RIGHT: ${right_presses}',
	[f32(0.62), 0.74, 0.9, 1.0]!)!
focus_text := if window.focused() {
	'FOCUSED'
} else {
	'UNFOCUSED - CLICK WINDOW'
}
font.draw_text(mut renderer, 34, 94, 1.0, 'POINTER ${mouse_x:.0f},${mouse_y:.0f}  ${focus_text}',
	[f32(0.62), 0.74, 0.9, 1.0]!)!
font.draw_text(mut renderer, 34, 112, 1.0, 'TEXT: ${typed}', [f32(0.5), 0.95, 0.65, 1.0]!)!
renderer.end_view(mut frame_view)!
frame++
time.sleep(neomys.example_frame_delay())
```

The sample uses `nfont.create_bitmap_font`, the built-in 3×5 font. It needs no asset file. The
`Window` and `SdlWindow` `focused()` difference is worth repeating: only `SdlWindow` has
`focused()`. The SDL backend clears held keys on focus loss, so a key stuck down during Alt+Tab
does not stay held when focus returns.

## Step 6 — Finish and clean up

When the loop ends, print what happened and let the defers run. The end of the loop is:

```v
println('SDL input demo ran ${frame} frames: ${left_clicks} left, ${right_presses} right, ${typed.len} text bytes')
```

The deferred cleanup runs in this order:

1. Destroy the font texture.
2. Destroy the renderer (surface, swapchain and pipelines).
3. Destroy the window (releases the SDL video subsystem).

Destroying the renderer before the window is required. The swapchain presents into the window's
surface.

## Other SDL window helpers

`SdlWindow` also gives you these methods when you need them:

| Method | Purpose |
| --- | --- |
| `resize(width, height) !` | request a new logical window size and sync the pixel size |
| `set_fullscreen(fullscreen) !` | enter or leave fullscreen; the next poll sees the resize |
| `is_fullscreen() bool` | read the current fullscreen flag |
| `move_window(x, y)` | place the window in desktop coordinates |
| `display_scale() f32` | content scale (1.0 normal, 2.0 high-DPI) |
| `set_cursor_visible()` | show the cursor and release relative mouse mode |
| `title()`, `size()`, `logical_size()` | provider and display size queries |

You can create several SDL windows and share SDL's video subsystem. Destroying one window does not
shut SDL down while another window still exists. See
`tests/window/sdl_multi_window.v` in the source tree.

## X11 versus SDL3

| Feature | `Window` (X11) | `SdlWindow` (SDL3) |
| --- | --- | --- |
| Create | `neomys.create_window(title, w, h)` | `neomys.create_sdl_window(title, w, h, flags...)` |
| Renderer | `neomys.create_renderer(window)` | `neomys.create_renderer_from_provider(&window)` |
| Build dependency | X11 headers and libX11 (enable with `-d x11`) | SDL3 dev files and the `sdl` V module (default build) |
| `poll()`, `take_resize()`, `key_pressed()` | yes | yes |
| `take_click()` | records any mouse button | records the left button only |
| `take_key_press()` | no | yes |
| `mouse_position()`, `mouse_down()`, `take_mouse_press()`, `take_mouse_motion()` | no | yes |
| `take_wheel()`, `take_text()`, `focused()` | no | yes |
| High-DPI scaling | X11 pixels | requested by default; mouse positions converted to pixels |

`Window.take_click()` records any mouse button on X11. `SdlWindow.take_click()` records only the
left button; use `take_mouse_press` for other buttons on SDL. Keep input code in one place and
use only the shared calls if you want the same code to work with both backends.

## Build and run

From the repository root:

```sh
v -o /tmp/windows shrew/neomys/tutorials/files/14-windows/main.v
```

This chapter uses the SDL3 window backend. The default build needs no X11 headers or `-d x11`.

On a desktop:

```sh
/tmp/windows
```

To run 3 frames and exit:

```sh
/tmp/windows 3
```

Expected output:

```text
SDL input demo ran 3 frames: 0 left, 0 right, 0 text bytes
```

On a desktop the window shows a dark background, an orange box that moves with the arrow keys,
and a blue outline square at the mouse pointer. Move the pointer with the mouse. Scroll the wheel
to change the blue square size. Click with the left button to move the orange box to that spot.
Right-click to reset the blue square size. Type text to add it to the HUD. Press Enter to clear
the text. Press Escape or close the window to exit. The HUD shows pointer position, focus state,
wheel total, cursor size and click counts.

## Rules and gotchas

- **Poll every frame.** Events are collected only inside `poll()`.
- **Guard zero-size windows.** A minimized window can report 0×0.
- **`take_resize()` is one-shot.** Call it once per change.
- **Resize rebuilds built-in pipelines.** Custom pipelines must be recreated too.
- **Escape must be handled by your code.** Nothing quits automatically.
- **SDL mouse positions are already in renderer pixels.** Do not multiply them by the display scale
  a second time.
- **Focus loss clears held SDL input.** Check `focused()` or listen for zero-size/key state.
- **Destroy the renderer before the window.**
- **SDL3 needs its development package.** `scripts/check_deps.sh` checks `pkg-config sdl3` and the
  pinned SDL V module commit.
- **X11 is off by default.** Add `-d x11` to enable the direct X11 provider. This SDL3 tutorial
  works in the default build without X11 headers.

Prev: [13 — Streaming and async uploads](13-streaming-and-async.md).
Next: [15 — Environment variables](15-environment-variables.md).
Back to the [tutorial index](README.md).
