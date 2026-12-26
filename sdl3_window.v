module neomys

import os
import sdl
import sdl.vulkan as svk
import neomys.vulkan

#flag -lSDL3
#include "@VMODROOT/sdl3_shim.h"

// SDL shim binding: returns one Vulkan instance extension name from SDL's list. The string is owned
// by SDL and is copied before it leaves surface_extensions.
fn C.neomys_sdl3_extension_name(extensions voidptr, index u32) &char
// SDL shim binding: creates a Vulkan surface for an SDL window. The shim keeps the platform-specific
// surface call out of the V code.
fn C.neomys_sdl3_create_surface(window &sdl.Window, instance voidptr, allocator voidptr, surface &u64) bool
// SDL shim binding: destroys a Vulkan surface created for an SDL window.
fn C.neomys_sdl3_destroy_surface(instance voidptr, surface u64, allocator voidptr)
// SDL shim bindings for lifecycle state. Background and foreground events call event watchers
// directly in SDL3, so the shim records them in heap state the frame loop can read.
fn C.neomys_sdl3_lifecycle_new() voidptr
fn C.neomys_sdl3_lifecycle_free(state voidptr)
fn C.neomys_sdl3_lifecycle_handle(state voidptr, event &sdl.Event) bool
fn C.neomys_sdl3_lifecycle_suspended(state voidptr) int
fn C.neomys_sdl3_lifecycle_resumed(state voidptr) int
fn C.neomys_sdl3_lifecycle_take_resumed(state voidptr) int
fn C.neomys_sdl3_lifecycle_take_surface_lost(state voidptr) int

fn lifecycle_event_watch(userdata voidptr, event &sdl.Event) bool {
	return C.neomys_sdl3_lifecycle_handle(userdata, event)
}

// Returns SDL's last error as a V string. Surface and window creation use it to report the real
// platform failure instead of a generic message.
fn sdl_error() string {
	return unsafe { cstring_to_vstring(sdl.get_error()) }
}

// SDL ref-counts subsystems. Each window acquires the video subsystem and releases it when
// destroyed; the last release shuts SDL down. This keeps the lifecycle in V without module globals.
fn sdl_acquire() ! {
	if !sdl.init_sub_system(sdl.init_video) {
		err := sdl_error()
		debug_log('SDL_InitSubSystem failed: ${err}')
		return error('SDL_InitSubSystem failed: ${err}')
	}
}

// Releases the SDL video subsystem acquired by one window. It shuts SDL down when the last window
// releases it, matching SDL's reference-counted subsystem model.
fn sdl_release() {
	sdl.quit_sub_system(sdl.init_video)
	if sdl.was_init(0) == 0 {
		sdl.quit()
	}
}

// TouchKind is the phase of one finger event.
pub enum TouchKind {
	down
	motion
	up
	cancel
}

// TouchEvent is one finger event in drawable pixels. id is the SDL finger id, which stays stable
// for the whole contact so a game can track several fingers at once.
pub struct TouchEvent {
pub:
	id       int
	kind     TouchKind
	x        f32
	y        f32
	dx       f32
	dy       f32
	pressure f32
}

// SdlWindow owns an SDL3 window and implements SurfaceProvider. SDL owns the platform surface; the
// renderer calls destroy_surface before the window is destroyed.
pub struct SdlWindow {
pub mut:
	width  u32
	height u32
mut:
	window          &sdl.Window = unsafe { nil }
	title           string
	resized         bool
	closed          bool
	focused         bool = true
	keys            map[int]bool
	pressed_keys    map[int]bool
	mouse_buttons   map[int]bool
	pressed_buttons map[int]bool
	clicked         bool
	click_x         int
	click_y         int
	mouse_x         f32
	mouse_y         f32
	rel_x           f32
	rel_y           f32
	wheel_x         f32
	wheel_y         f32
	text            string
	win_width       u32
	win_height      u32
	fingers         map[int]bool
	touch_events    []TouchEvent
	lifecycle       voidptr
}

// SDL's scancode enum matches the physical-key order Key uses, so these tables map by index.
const sdl_letter_scancodes = [sdl.Scancode.a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m, .n,
	.o, .p, .q, .r, .s, .t, .u, .v, .w, .x, .y, .z]

const sdl_digit_scancodes = [sdl.Scancode._0, ._1, ._2, ._3, ._4, ._5, ._6, ._7, ._8, ._9]

// Maps a portable Key to an SDL scancode. Unmapped keys return .unknown, so key_pressed does not
// accidentally match a real key.
fn sdl_scancode_for_key(key Key) sdl.Scancode {
	index := int(key)
	if index <= int(Key.z) {
		return sdl_letter_scancodes[index]
	}
	if index >= int(Key.digit0) && index <= int(Key.digit9) {
		return sdl_digit_scancodes[index - int(Key.digit0)]
	}
	return match key {
		.space { .space }
		.enter { .return }
		.escape { .escape }
		.tab { .tab }
		.backspace { .backspace }
		.left { .left }
		.right { .right }
		.up { .up }
		.down { .down }
		.shift { .lshift }
		.control { .lctrl }
		.alt { .lalt }
		.minus { .minus }
		.equals { .equals }
		.left_bracket { .leftbracket }
		.right_bracket { .rightbracket }
		.backslash { .backslash }
		.semicolon { .semicolon }
		.apostrophe { .apostrophe }
		.grave { .grave }
		.comma { .comma }
		.period { .period }
		.slash { .slash }
		.caps_lock { .capslock }
		.print_screen { .printscreen }
		.scroll_lock { .scrolllock }
		.pause { .pause }
		.insert { .insert }
		.home { .home }
		.page_up { .pageup }
		.delete { .delete }
		.end { .end }
		.page_down { .pagedown }
		.f1 { .f1 }
		.f2 { .f2 }
		.f3 { .f3 }
		.f4 { .f4 }
		.f5 { .f5 }
		.f6 { .f6 }
		.f7 { .f7 }
		.f8 { .f8 }
		.f9 { .f9 }
		.f10 { .f10 }
		.f11 { .f11 }
		.f12 { .f12 }
		.num_lock { .numlockclear }
		.numpad_divide { .kp_divide }
		.numpad_multiply { .kp_multiply }
		.numpad_subtract { .kp_minus }
		.numpad_add { .kp_plus }
		.numpad_enter { .kp_enter }
		.numpad_decimal { .kp_period }
		.numpad0 { .kp_0 }
		.numpad1 { .kp_1 }
		.numpad2 { .kp_2 }
		.numpad3 { .kp_3 }
		.numpad4 { .kp_4 }
		.numpad5 { .kp_5 }
		.numpad6 { .kp_6 }
		.numpad7 { .kp_7 }
		.numpad8 { .kp_8 }
		.numpad9 { .kp_9 }
		else { .unknown }
	}
}

// create_sdl_window creates a Vulkan-capable window. Caller flags are ORed with
// SDL_WINDOW_VULKAN; with no flags, the window defaults to resizable and high-DPI.
pub fn create_sdl_window(title string, width u32, height u32, requested_flags ...sdl.WindowFlags) !SdlWindow {
	// Shrew reads finger events directly. Stop SDL from also synthesizing mouse events from touch,
	// so a joystick or button touch cannot trip a mouse-bound game action.
	sdl.set_hint(sdl.hint_touch_mouse_events, vulkan.cstr('0'))
	$if android {
		// Do not block the event loop while paused: shrew.run needs to observe the pause
		// transition to pause audio and checkpoint settings before Android can stop the process.
		sdl.set_hint(sdl.hint_android_block_on_pause, vulkan.cstr('0'))
	}
	sdl_acquire()!
	platform_raw := sdl.get_platform()
	platform := if platform_raw == unsafe { nil } {
		'unknown'
	} else {
		unsafe { cstring_to_vstring(platform_raw) }
	}
	driver_raw := sdl.get_current_video_driver()
	driver := if driver_raw == unsafe { nil } {
		'unknown'
	} else {
		unsafe { cstring_to_vstring(driver_raw) }
	}
	debug_log('SDL ${sdl.linked_version_string()} · ${platform} · video ${driver} · compiled ${sdl.compiled_version_string()}')
	// SurfaceProvider requires a Vulkan window; any caller flags are added to that requirement.
	mut flags := sdl.window_vulkan
	for requested in requested_flags {
		flags |= requested
	}
	if requested_flags.len == 0 {
		flags |= sdl.window_resizable | sdl.window_high_pixel_density
	}
	window := sdl.create_window(vulkan.cstr(title), int(width), int(height), flags)
	if window == unsafe { nil } {
		err := sdl_error()
		debug_log('SDL_CreateWindow failed: ${err}')
		sdl_release()
		return error('SDL_CreateWindow failed: ${err}')
	}
	lifecycle := C.neomys_sdl3_lifecycle_new()
	if lifecycle == voidptr(0) {
		sdl.destroy_window(window)
		sdl_release()
		return error('SDL lifecycle state allocation failed')
	}
	if !sdl.add_event_watch(lifecycle_event_watch, lifecycle) {
		err := sdl_error()
		C.neomys_sdl3_lifecycle_free(lifecycle)
		sdl.destroy_window(window)
		sdl_release()
		return error('SDL_AddEventWatch failed: ${err}')
	}
	mut pixel_width := int(width)
	mut pixel_height := int(height)
	sdl.get_window_size_in_pixels(window, &pixel_width, &pixel_height)
	mut window_width := int(width)
	mut window_height := int(height)
	sdl.get_window_size(window, &window_width, &window_height)
	// Text input is off by default in SDL. The run loop consumes text events for settings fields.
	sdl.start_text_input(window)
	debug_log('created "${title}" · ${pixel_width}x${pixel_height} px · ${window_width}x${window_height} logical · flags 0x${flags:x}')
	return SdlWindow{
		window:        window
		width:         u32(pixel_width)
		height:        u32(pixel_height)
		title:         title
		mouse_x:       f32(window_width) * 0.5
		mouse_y:       f32(window_height) * 0.5
		mouse_buttons: map[int]bool{}
		win_width:     u32(window_width)
		win_height:    u32(window_height)
		fingers:       map[int]bool{}
		lifecycle:     lifecycle
	}
}

// set_orientation_hint sets SDL's preferred-orientation hint. Call it before SDL is initialized
// (before create_sdl_window); SDL reads the hint when it creates the window. Empty clears it.
pub fn set_orientation_hint(value string) {
	if value == '' {
		return
	}
	sdl.set_hint(sdl.hint_orientations, vulkan.cstr(value))
}

// Returns the window title the caller supplied. SurfaceProvider uses it for diagnostics and window
// identification.
pub fn (w &SdlWindow) title() string {
	return w.title
}

// Returns the current pixel size of the SDL window. High-DPI displays can make this larger than the
// logical size passed to create_sdl_window.
pub fn (w &SdlWindow) size() (u32, u32) {
	return w.width, w.height
}

// Returns the window client size in points. On a high-DPI display this differs from size().
pub fn (w &SdlWindow) logical_size() (u32, u32) {
	return w.win_width, w.win_height
}

// Returns the bounds of the display that owns this window. A multi-monitor window uses the display
// it is on, not always the primary display. A zero result means SDL could not read the bounds.
pub fn (w &SdlWindow) display_bounds() (u32, u32) {
	display_id := sdl.get_display_for_window(w.window)
	mut bounds := sdl.Rect{}
	if !sdl.get_display_bounds(display_id, &bounds) || bounds.w <= 0 || bounds.h <= 0 {
		return 0, 0
	}
	return u32(bounds.w), u32(bounds.h)
}

// Returns the Vulkan instance extensions SDL requires for its surface. Pass them when creating the
// instance, then call create_surface.
pub fn (w &SdlWindow) surface_extensions() []string {
	mut count := u32(0)
	raw := svk.vulkan_get_instance_extensions(&count)
	if raw == unsafe { nil } || count == 0 {
		return []string{}
	}
	mut extensions := []string{cap: int(count)}
	for i in 0 .. int(count) {
		name := C.neomys_sdl3_extension_name(voidptr(raw), u32(i))
		if name != unsafe { nil } {
			extensions << unsafe { cstring_to_vstring(name) }
		}
	}
	return extensions
}

// Creates the Vulkan surface SDL uses for this window. The surface belongs to the instance and must
// be destroyed with destroy_surface before the SDL window.
pub fn (w &SdlWindow) create_surface(instance vulkan.Instance) !vulkan.SurfaceKHR {
	mut surface := u64(0)
	if !C.neomys_sdl3_create_surface(w.window, instance, unsafe { nil }, &surface) {
		return error('SDL_Vulkan_CreateSurface failed: ${sdl_error()}')
	}
	return vulkan.SurfaceKHR(surface)
}

// Destroys a surface created by this SDL window. Call it after the swapchain is gone and before
// destroying the window.
pub fn (w &SdlWindow) destroy_surface(instance vulkan.Instance, surface vulkan.SurfaceKHR) {
	C.neomys_sdl3_destroy_surface(instance, u64(surface), unsafe { nil })
}

// Polls SDL events and updates the pixel size used by the renderer. Returns false after a close
// request, matching the X11 window's polling contract.
pub fn (mut w SdlWindow) poll() bool {
	if w.closed {
		return false
	}
	if w.lifecycle != voidptr(0) {
		resumed := C.neomys_sdl3_lifecycle_resumed(w.lifecycle) != 0
		if resumed || C.neomys_sdl3_lifecycle_suspended(w.lifecycle) != 0 {
			// A backgrounded app must not keep held input state or stale text.
			w.cancel_touches()
			w.keys.clear()
			w.pressed_keys.clear()
			w.mouse_buttons.clear()
			w.pressed_buttons.clear()
			w.text = ''
		}
	}
	// SDL reports mouse positions in window coordinates, while the renderer works in pixels.
	// Keep the current window size so mouse events can be converted on high-DPI displays.
	mut window_width := int(w.win_width)
	mut window_height := int(w.win_height)
	if sdl.get_window_size(w.window, &window_width, &window_height) && window_width > 0
		&& window_height > 0 {
		w.win_width = u32(window_width)
		w.win_height = u32(window_height)
	}
	// SDL keeps the current button levels outside events. Read them before events so a held
	// button stays down even when no new event arrives.
	mut mouse_x := f32(0.0)
	mut mouse_y := f32(0.0)
	buttons := sdl.get_mouse_state(&mouse_x, &mouse_y)
	w.mouse_buttons[1] = buttons & sdl.button_lmask != 0
	w.mouse_buttons[2] = buttons & sdl.button_mmask != 0
	w.mouse_buttons[3] = buttons & sdl.button_rmask != 0
	mut event := sdl.Event{}
	for sdl.poll_event(&event) {
		event_type := unsafe { event.type }
		match event_type {
			.quit, .window_close_requested {
				w.closed = true
			}
			.window_focus_gained {
				w.focused = true
			}
			.window_focus_lost {
				w.focused = false
				w.cancel_touches()
				w.keys.clear()
				w.pressed_keys.clear()
				w.mouse_buttons.clear()
				w.pressed_buttons.clear()
			}
			.window_resized {
				data1 := unsafe { event.window.data1 }
				data2 := unsafe { event.window.data2 }
				if data1 > 0 && data2 > 0 {
					w.win_width = u32(data1)
					w.win_height = u32(data2)
				}
			}
			.window_pixel_size_changed {
				data1 := unsafe { event.window.data1 }
				data2 := unsafe { event.window.data2 }
				if data1 > 0 && data2 > 0 {
					new_width := u32(data1)
					new_height := u32(data2)
					if new_width != w.width || new_height != w.height {
						w.width = new_width
						w.height = new_height
						w.resized = true
					}
				}
			}
			.key_down, .key_up {
				scancode := int(unsafe { event.key.scancode })
				down := unsafe { event.key.down }
				repeat := unsafe { event.key.repeat }
				// A repeat is held state, not a new tap. A tap that starts and ends between polls
				// still sets pressed_keys once on the first key-down event.
				if down && !repeat {
					w.pressed_keys[scancode] = true
				}
				w.keys[scancode] = down
			}
			.text_input {
				text := unsafe { event.text.text }
				if text != unsafe { nil } {
					w.text += unsafe { cstring_to_vstring(text) }
				}
			}
			.mouse_motion {
				w.mouse_x = unsafe { event.motion.x }
				w.mouse_y = unsafe { event.motion.y }
				w.rel_x += unsafe { event.motion.xrel }
				w.rel_y += unsafe { event.motion.yrel }
			}
			.mouse_wheel {
				sign := if unsafe { event.wheel.direction } == .flipped {
					f32(-1.0)
				} else {
					f32(1.0)
				}
				w.wheel_x += unsafe { event.wheel.x } * sign
				w.wheel_y += unsafe { event.wheel.y } * sign
			}
			.mouse_button_down {
				button := int(unsafe { event.button.button })
				w.mouse_buttons[button] = true
				w.pressed_buttons[button] = true
				w.mouse_x = unsafe { event.button.x }
				w.mouse_y = unsafe { event.button.y }
				if button == 1 {
					w.click_x = int(unsafe { event.button.x })
					w.click_y = int(unsafe { event.button.y })
					w.clicked = true
				}
			}
			.mouse_button_up {
				w.mouse_buttons[int(unsafe { event.button.button })] = false
			}
			.finger_down, .finger_motion, .finger_up, .finger_canceled {
				kind := match event_type {
					.finger_down { TouchKind.down }
					.finger_motion { TouchKind.motion }
					.finger_up { TouchKind.up }
					else { TouchKind.cancel }
				}
				id := int(unsafe { event.tfinger.fingerID })
				// SDL reports finger positions normalized to 0..1; the rest of Shrew uses pixels.
				w.touch_events << TouchEvent{
					id:       id
					kind:     kind
					x:        unsafe { event.tfinger.x } * f32(w.width)
					y:        unsafe { event.tfinger.y } * f32(w.height)
					dx:       unsafe { event.tfinger.dx } * f32(w.width)
					dy:       unsafe { event.tfinger.dy } * f32(w.height)
					pressure: unsafe { event.tfinger.pressure }
				}
				if kind == .down {
					w.fingers[id] = true
				} else if kind == .up || kind == .cancel {
					w.fingers[id] = false
				}
			}
			else {}
		}
	}
	return !w.closed
}

// clear_close clears the close latch set by a close request, so a frame loop can keep running
// when the app cancels the close.
pub fn (mut w SdlWindow) clear_close() {
	w.closed = false
}

// suspended reports whether the platform has delivered a background transition that is not yet
// matched by a foreground transition.
pub fn (w &SdlWindow) suspended() bool {
	if w.lifecycle == voidptr(0) {
		return false
	}
	return C.neomys_sdl3_lifecycle_suspended(w.lifecycle) != 0
}

// take_resumed returns true once after the app returns to the foreground, even when SDL blocked
// the event loop while the app was in the background.
pub fn (w &SdlWindow) take_resumed() bool {
	if w.lifecycle == voidptr(0) {
		return false
	}
	return C.neomys_sdl3_lifecycle_take_resumed(w.lifecycle) != 0
}

// take_surface_lost returns true once when the platform destroyed the native window surface.
// The renderer must rebuild its Vulkan surface and swapchain before drawing again.
pub fn (w &SdlWindow) take_surface_lost() bool {
	if w.lifecycle == voidptr(0) {
		return false
	}
	return C.neomys_sdl3_lifecycle_take_surface_lost(w.lifecycle) != 0
}

// Returns true once for each pending pixel-size change and clears the flag. The frame loop uses it
// to recreate the swapchain only when the drawable size changed.
pub fn (mut w SdlWindow) take_resize() bool {
	if !w.resized {
		return false
	}
	w.resized = false
	return true
}

// True while a portable Key is held, matching Window.key_pressed. Poll first.
pub fn (w &SdlWindow) key_pressed(key Key) bool {
	return w.keys[int(sdl_scancode_for_key(key))] or { false }
}

// take_key_press returns true once for a key-down event since the last call. A press and release
// between polls stays visible, so a quick tap is not lost.
pub fn (mut w SdlWindow) take_key_press(key Key) bool {
	scancode := int(sdl_scancode_for_key(key))
	if w.pressed_keys[scancode] or { false } {
		w.pressed_keys[scancode] = false
		return true
	}
	return false
}

// Converts an SDL event position in window coordinates to renderer pixels. The scale is one on
// normal displays and two on a 2x high-DPI display.
fn (w &SdlWindow) event_to_pixels(x f32, y f32) (f32, f32) {
	if w.win_width == 0 || w.win_height == 0 || w.width == 0 || w.height == 0 {
		return x, y
	}
	return x * f32(w.width) / f32(w.win_width), y * f32(w.height) / f32(w.win_height)
}

// Returns the current mouse position in renderer pixels, converted from the last poll's window
// coordinates. Raw events are kept so a resize between events cannot skew the result.
pub fn (w &SdlWindow) mouse_position() (f32, f32) {
	return w.event_to_pixels(w.mouse_x, w.mouse_y)
}

// focused is true while the window has keyboard focus. A focus-loss event sets it to false and
// releases held keys so the game does not see a stuck key when focus returns.
pub fn (w &SdlWindow) focused() bool {
	return w.focused
}

// take_text returns the text typed since the last call and clears it. UTF-8 is preserved.
pub fn (mut w SdlWindow) take_text() string {
	text := w.text
	w.text = ''
	return text
}

// take_wheel returns the wheel motion since the last call and clears it. Positive y scrolls away
// from the user; a flipped wheel has already been corrected.
pub fn (mut w SdlWindow) take_wheel() (f32, f32) {
	x := w.wheel_x
	y := w.wheel_y
	w.wheel_x = 0.0
	w.wheel_y = 0.0
	return x, y
}

// cancel_touches queues a cancel event for every finger still down, so a focus loss or suspend
// cannot leave a virtual stick or button stuck on resume.
fn (mut w SdlWindow) cancel_touches() {
	for id, active in w.fingers {
		if active {
			w.touch_events << TouchEvent{
				id:   id
				kind: .cancel
			}
		}
	}
	w.fingers.clear()
}

// take_touch_events returns the finger events since the last call and clears the queue.
pub fn (mut w SdlWindow) take_touch_events() []TouchEvent {
	events := w.touch_events.clone()
	w.touch_events.clear()
	return events
}

// take_mouse_motion returns relative motion in renderer pixels and clears it.
pub fn (mut w SdlWindow) take_mouse_motion() (f32, f32) {
	x := w.rel_x
	y := w.rel_y
	w.rel_x = 0.0
	w.rel_y = 0.0
	if w.win_width == 0 || w.win_height == 0 || w.width == 0 || w.height == 0 {
		return x, y
	}
	return x * f32(w.width) / f32(w.win_width), y * f32(w.height) / f32(w.win_height)
}

// mouse_down is true while one SDL mouse button is held. Use 1 left, 2 middle and 3 right.
pub fn (w &SdlWindow) mouse_down(button int) bool {
	return w.mouse_buttons[button] or { false }
}

// take_mouse_press returns true once for a button-down event since the last call.
pub fn (mut w SdlWindow) take_mouse_press(button int) bool {
	if w.pressed_buttons[button] or { false } {
		w.pressed_buttons[button] = false
		return true
	}
	return false
}

// resize requests a window size in logical pixels and syncs it. The next poll reports the pixel
// size so the renderer can recreate the swapchain.
pub fn (mut w SdlWindow) resize(width u32, height u32) ! {
	if width == 0 || height == 0 {
		return error('window size must be positive: ${width}x${height}')
	}
	if !sdl.set_window_size(w.window, int(width), int(height)) {
		return error('SDL_SetWindowSize failed: ${sdl_error()}')
	}
	w.sync_pixel_size()
}

// set_fullscreen enters or leaves desktop fullscreen and syncs the window size. The renderer still
// recreates the swapchain when its next poll sees the resize.
pub fn (mut w SdlWindow) set_fullscreen(fullscreen bool) ! {
	if !sdl.set_window_fullscreen(w.window, fullscreen) {
		return error('SDL_SetWindowFullscreen failed: ${sdl_error()}')
	}
	w.sync_pixel_size()
}

// move_window places the window's top-left corner at (x, y) in desktop coordinates.
pub fn (mut w SdlWindow) move_window(x int, y int) {
	sdl.set_window_position(w.window, x, y)
}

// sync_pixel_size reads the drawable size after a window change and flags a resize when it differs.
fn (mut w SdlWindow) sync_pixel_size() {
	sdl.sync_window(w.window)
	mut pixel_width := int(0)
	mut pixel_height := int(0)
	sdl.get_window_size_in_pixels(w.window, &pixel_width, &pixel_height)
	if pixel_width > 0 && pixel_height > 0
		&& (u32(pixel_width) != w.width || u32(pixel_height) != w.height) {
		w.width = u32(pixel_width)
		w.height = u32(pixel_height)
		w.resized = true
	}
}

// is_fullscreen reports the window's fullscreen flag.
pub fn (w &SdlWindow) is_fullscreen() bool {
	return sdl.get_window_flags(w.window) & sdl.window_fullscreen != 0
}

// display_scale is the window's content scale. 1.0 is a normal display; 2.0 is high-DPI. It
// returns 1.0 when SDL has no value yet.
pub fn (w &SdlWindow) display_scale() f32 {
	scale := sdl.get_window_display_scale(w.window)
	return if scale > 0.0 { scale } else { 1.0 }
}

// set_cursor_visible shows the cursor and releases any grab.
pub fn (w &SdlWindow) set_cursor_visible() {
	sdl.set_window_relative_mouse_mode(w.window, false)
	sdl.set_window_mouse_grab(w.window, false)
	sdl.show_cursor()
}

// set_cursor_hidden hides the cursor without a grab.
pub fn (w &SdlWindow) set_cursor_hidden() {
	sdl.set_window_relative_mouse_mode(w.window, false)
	sdl.set_window_mouse_grab(w.window, false)
	sdl.hide_cursor()
}

// set_cursor_captured hides and grabs the cursor for relative mouse control.
pub fn (w &SdlWindow) set_cursor_captured() {
	sdl.set_window_relative_mouse_mode(w.window, true)
	sdl.set_window_mouse_grab(w.window, true)
	sdl.hide_cursor()
}

// set_icon loads a PNG, JPEG, TGA or BMP icon and gives it to the window. SDL copies the pixels
// for the window icon, so the temporary surface and decoded bytes are freed here.
pub fn (w &SdlWindow) set_icon(path string) ! {
	data := os.read_file(path)!
	image := decode_image_rgba(data.bytes())!
	surface := sdl.create_surface_from(image.width, image.height, sdl.PixelFormat.rgba32,
		image.rgba.data, image.width * 4)
	if surface == unsafe { nil } {
		return error('SDL_CreateSurfaceFrom failed for ${path}: ${sdl_error()}')
	}
	defer {
		sdl.destroy_surface(surface)
	}
	if !sdl.set_window_icon(w.window, surface) {
		return error('SDL_SetWindowIcon failed: ${sdl_error()}')
	}
}

// Returns the last left-button press in renderer pixels, and clears it, like Window.take_click.
pub fn (mut w SdlWindow) take_click() ?[2]int {
	if !w.clicked {
		return none
	}
	w.clicked = false
	x, y := w.event_to_pixels(f32(w.click_x), f32(w.click_y))
	return [int(x), int(y)]!
}

// Destroys the SDL window and releases the video subsystem. It is safe to call more than once
// because a destroyed window clears its handle.
pub fn (mut w SdlWindow) destroy() {
	if w.window == unsafe { nil } {
		return
	}
	debug_log('destroy "${w.title}"')
	if w.lifecycle != voidptr(0) {
		sdl.remove_event_watch(lifecycle_event_watch, w.lifecycle)
		C.neomys_sdl3_lifecycle_free(w.lifecycle)
		w.lifecycle = voidptr(0)
	}
	sdl.destroy_window(w.window)
	w.window = unsafe { nil }
	sdl_release()
}
