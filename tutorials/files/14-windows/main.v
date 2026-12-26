module main

import math
import neomys
import neomys.font as nfont
import os
import sdl
import time

// SDL3 window with input. The renderer accepts any SurfaceProvider, so the drawing code is the
// same as the X11 examples. This demo shows keys, mouse buttons, wheel, text and focus.
// Build: v -o /tmp/windows shrew/neomys/tutorials/files/14-windows/main.v
// Run:   /tmp/windows 3        (or /tmp/windows on a desktop display)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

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

	mut box_x := f32(430)
	mut box_y := f32(310)
	mut cursor_size := f32(32)
	mut left_clicks := 0
	mut right_presses := 0
	mut wheel_total := f32(0)
	mut typed := ''
	mut last := time.now()
	mut frame := 0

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
	}
	println('SDL input demo ran ${frame} frames: ${left_clicks} left, ${right_presses} right, ${typed.len} text bytes')
}
