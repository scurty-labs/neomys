module neomys

import neomys.vulkan

// X11 is opt-in. Compile with -d x11 to include the Xlib header and link flag. In the default
// build create_window returns an error; use create_sdl_window or a headless renderer instead.
$if $d('x11', false) {
	#flag linux -lX11
	#include <X11/Xlib.h>

	// Xlib binding: opens a display connection. A null result tells create_window that no X server is
	// reachable, which is the common headless failure.
	fn C.XOpenDisplay(name &char) voidptr
	// Xlib binding: returns the root window of a display. create_window uses it as the parent of the
	// small render window.
	fn C.XDefaultRootWindow(dpy voidptr) u64
	// Xlib binding: creates an unmapped window with a simple background. The window is mapped only after
	// its title and close protocol are installed.
	fn C.XCreateSimpleWindow(dpy voidptr, parent u64, x int, y int, width u32, height u32, border_width u32, border u64, background u64) u64
	// Xlib binding: makes a window visible. create_window calls it before waiting for MapNotify.
	fn C.XMapWindow(dpy voidptr, win u64) int
	// Xlib binding: requests a new window size. Window.resize calls it and then syncs so the next frame
	// sees the new surface size.
	fn C.XResizeWindow(dpy voidptr, win u64, width u32, height u32) int
	// Xlib binding: sends queued requests to the server without waiting. Window.destroy uses it before
	// dropping the connection state.
	fn C.XFlush(dpy voidptr) int
	// Xlib binding: sets the window title. The title is stored on the X server, not only in the V struct.
	fn C.XStoreName(dpy voidptr, win u64, name &char) int
	// Xlib binding: looks up an atom by name. create_window uses WM_DELETE_WINDOW to receive close
	// requests as client messages.
	fn C.XInternAtom(dpy voidptr, name &char, only_if_exists int) u64
	// Xlib binding: registers window-manager protocols. Registering WM_DELETE_WINDOW lets poll() see a
	// close request instead of losing the window without notice.
	fn C.XSetWMProtocols(dpy voidptr, win u64, protocols &u64, count int) int
	// Xlib binding: removes one queued event of a given type. poll() drains each event type this way
	// without blocking the frame loop.
	fn C.XCheckTypedWindowEvent(dpy voidptr, win u64, event_type int, event voidptr) int
	// Xlib binding: selects which event types the window receives. create_window asks for structure,
	// key, button and exposure events.
	fn C.XSelectInput(dpy voidptr, win u64, mask u64) int
	// Xlib binding: waits until the server has processed all requests. create_window and resize use it
	// to make the next event check see the new state.
	fn C.XSync(dpy voidptr, discard int) int
	// Xlib binding: blocks for the next event. create_window uses it while waiting for MapNotify before
	// returning a usable window.
	fn C.XNextEvent(dpy voidptr, event voidptr) int
	// Xlib binding: destroys a window and its server-side resources. Window.destroy calls it once.
	fn C.XDestroyWindow(dpy voidptr, win u64) int
	// Xlib binding: reads the KeySym from a key event. poll() stores the symbol so key_down and
	// key_pressed can answer layout-aware queries.
	fn C.XLookupKeysym(event voidptr, index int) u64

	const client_message_event = 33
	const key_press_event = 2
	const key_release_event = 3
	const configure_notify_event = 22
	const button_press_event = 4
	const map_notify_event = 19
	const destroy_notify_event = 17

	fn create_x11_window(title string, width u32, height u32) !Window {
		dpy := C.XOpenDisplay(unsafe { nil })
		if dpy == unsafe { nil } {
			return error('no X display: DISPLAY is not set. Run from a desktop terminal.')
		}
		win := C.XCreateSimpleWindow(dpy, C.XDefaultRootWindow(dpy), 0, 0, width, height, 0, 0, 0)
		if win == 0 {
			return error('XCreateSimpleWindow failed')
		}
		C.XStoreName(dpy, win, vulkan.cstr(title))
		atom := C.XInternAtom(dpy, vulkan.cstr('WM_DELETE_WINDOW'), 0)
		protocols := [atom]
		if C.XSetWMProtocols(dpy, win, unsafe { &protocols[0] }, 1) == 0 {
			C.XDestroyWindow(dpy, win)
			return error('XSetWMProtocols failed')
		}
		// StructureNotify covers ConfigureNotify, Button/Key events are input; WM_DELETE_WINDOW arrives
		// as a ClientMessage.
		C.XSelectInput(dpy, win, (u64(1) << 17) | (u64(1) << 2) | (u64(1) << 0) | (u64(1) << 1))
		C.XMapWindow(dpy, win)
		C.XSync(dpy, 0)
		mut event := [24]u64{}
		for {
			C.XNextEvent(dpy, unsafe { voidptr(&event[0]) })
			etype := int(event[0] & 0xFFFFFFFF)
			if etype == map_notify_event {
				break
			}
			if etype == destroy_notify_event {
				return error('window was destroyed before it could be mapped')
			}
		}
		return Window{
			display:     dpy
			handle:      win
			width:       width
			height:      height
			title:       title
			delete_atom: atom
		}
	}

	fn poll_x11_window(mut w Window) bool {
		if w.closed {
			return false
		}
		mut event := [24]u64{}
		for C.XCheckTypedWindowEvent(w.display, w.handle, client_message_event, unsafe {
			voidptr(&event[0])
		}) != 0 {
			// XClientMessageEvent: slot 5 is message_type, slot 6 is format (both after `window`).
			if event[5] == w.delete_atom && (event[6] & 0xFFFFFFFF) == 32 {
				w.closed = true
				return false
			}
		}
		for C.XCheckTypedWindowEvent(w.display, w.handle, destroy_notify_event, unsafe {
			voidptr(&event[0])
		}) != 0 {
			w.closed = true
			return false
		}
		// XButtonEvent: x and y are the low/high halves of the ninth 64-bit payload slot (after time).
		for C.XCheckTypedWindowEvent(w.display, w.handle, button_press_event, unsafe {
			voidptr(&event[0])
		}) != 0 {
			w.click_x = int(event[8] & 0xFFFFFFFF)
			w.click_y = int(event[8] >> 32)
			w.clicked = true
		}
		for C.XCheckTypedWindowEvent(w.display, w.handle, key_press_event, unsafe {
			voidptr(&event[0])
		}) != 0 {
			keysym := C.XLookupKeysym(unsafe { voidptr(&event[0]) }, 0)
			w.keys[keysym] = true
		}
		for C.XCheckTypedWindowEvent(w.display, w.handle, key_release_event, unsafe {
			voidptr(&event[0])
		}) != 0 {
			keysym := C.XLookupKeysym(unsafe { voidptr(&event[0]) }, 0)
			w.keys[keysym] = false
		}
		// XConfigureEvent: width/height are the low/high halves of the fourth 64-bit payload slot.
		for C.XCheckTypedWindowEvent(w.display, w.handle, configure_notify_event, unsafe {
			voidptr(&event[0])
		}) != 0 {
			ew := u32(event[7] & 0xFFFFFFFF)
			eh := u32(event[7] >> 32)
			if ew > 0 && eh > 0 && (ew != w.width || eh != w.height) {
				w.width = ew
				w.height = eh
				w.resized = true
			}
		}
		return true
	}

	fn resize_x11_window(mut w Window, width u32, height u32) {
		if width == 0 || height == 0 || w.handle == 0 {
			return
		}
		C.XResizeWindow(w.display, w.handle, width, height)
		C.XSync(w.display, 0)
		w.width = width
		w.height = height
		w.resized = true
	}

	fn destroy_x11_window(mut w Window) {
		if w.handle != 0 {
			C.XDestroyWindow(w.display, w.handle)
			C.XFlush(w.display)
			w.handle = 0
		}
	}
}

// X11 KeySym values for the keys the camera controller uses.

// key_a is the X11 KeySym for the A key.
pub const key_a = u64(0x61)

// key_d is the X11 KeySym for the D key.
pub const key_d = u64(0x64)

// key_s is the X11 KeySym for the S key.
pub const key_s = u64(0x73)

// key_w is the X11 KeySym for the W key.
pub const key_w = u64(0x77)

// key_left is the X11 KeySym for the left arrow key.
pub const key_left = u64(0xff51)

// key_up is the X11 KeySym for the up arrow key.
pub const key_up = u64(0xff52)

// key_right is the X11 KeySym for the right arrow key.
pub const key_right = u64(0xff53)

// key_down is the X11 KeySym for the down arrow key.
pub const key_down = u64(0xff54)

// key_plus is the X11 KeySym for the plus key.
pub const key_plus = u64(0x2b)

// key_minus is the X11 KeySym for the minus key.
pub const key_minus = u64(0x2d)

// A small X11 window. The display connection is deliberately not closed on destroy: with the
// NVIDIA driver, XCloseDisplay after Vulkan WSI teardown can crash inside libX11, and process exit
// closes it anyway.
pub struct Window {
pub mut:
	width  u32
	height u32
mut:
	display     voidptr
	handle      u64
	title       string
	delete_atom u64
	resized     bool
	closed      bool
	clicked     bool
	click_x     int
	click_y     int
	keys        map[u64]bool
}

// Creates a mapped X11 window with a title and WM_DELETE_WINDOW handling. Use it on Linux desktops;
// it fails with a clear message when no X display is available. X11 is off by default; compile
// with -d x11 to enable this function. Without -d x11 it returns an error; use create_sdl_window
// or a headless renderer instead.
pub fn create_window(title string, width u32, height u32) !Window {
	$if !$d('x11', false) {
		return error('Neomys was built without X11; use create_sdl_window, or compile with -d x11 for the X11 window provider')
	} $else {
		return create_x11_window(title, width, height)
	}
}

// Returns the window title the caller supplied. SurfaceProvider uses it for diagnostics and window
// identification.
pub fn (w &Window) title() string {
	return w.title
}

// Returns the window's current client size in pixels. The renderer reads this during resize
// handling and when it needs the drawable extent.
pub fn (w &Window) size() (u32, u32) {
	return w.width, w.height
}

// Returns the Vulkan instance extensions required for an Xlib surface. Pass them to the instance
// before calling create_surface. A build without -d x11 returns an empty list.
pub fn (w &Window) surface_extensions() []string {
	$if !$d('x11', false) {
		return []string{}
	} $else {
		return ['VK_KHR_surface', 'VK_KHR_xlib_surface']
	}
}

// Creates the VK_KHR_xlib_surface for this window. The surface belongs to the instance and must be
// destroyed with destroy_surface before the window. A build without -d x11 returns an error.
pub fn (w &Window) create_surface(instance vulkan.Instance) !vulkan.SurfaceKHR {
	$if !$d('x11', false) {
		return error('X11 window provider is unavailable; compile with -d x11')
	} $else {
		ci := vulkan.XlibSurfaceCreateInfoKHR{
			s_type: .xlib_surface_create_info_khr
			dpy:    w.display
			window: w.handle
		}
		mut surface := vulkan.SurfaceKHR(0)
		if vulkan.create_xlib_surface_khr(instance, &ci, unsafe { nil }, &surface) != .success {
			return error('VK_KHR_xlib_surface creation failed')
		}
		return surface
	}
}

// Destroys an Xlib Vulkan surface created by this window. Call it after the swapchain is gone and
// before destroying the window. It is a no-op without -d x11.
pub fn (w &Window) destroy_surface(instance vulkan.Instance, surface vulkan.SurfaceKHR) {
	$if !$d('x11', false) {
		return
	} $else {
		vulkan.destroy_surface_khr(instance, surface, unsafe { nil })
	}
}

// Drain close and configure events. Returns false once the window manager asks us to close.
// A stub window without -d x11 returns false.
pub fn (mut w Window) poll() bool {
	$if !$d('x11', false) {
		return false
	} $else {
		return poll_x11_window(mut w)
	}
}

// True while an X11 KeySym is held. Input is polled by poll(), so call this after poll().
pub fn (w &Window) key_down(keysym u64) bool {
	return w.keys[keysym] or { false }
}

// Maps a portable Key to its X11 KeySym. Unmapped keys return 0, so key_pressed reports false rather
// than matching an unrelated symbol.
fn x11_keysym_for_key(key Key) u64 {
	index := int(key)
	// Unshifted letters and digits use their ASCII values as X11 KeySyms.
	if index <= int(Key.z) {
		return u64(0x61) + u64(index)
	}
	if index >= int(Key.digit0) && index <= int(Key.digit9) {
		return u64(0x30) + u64(index - int(Key.digit0))
	}
	return match key {
		.space { u64(0x20) }
		.enter { u64(0xff0d) }
		.escape { u64(0xff1b) }
		.tab { u64(0xff09) }
		.backspace { u64(0xff08) }
		.left { u64(0xff51) }
		.up { u64(0xff52) }
		.right { u64(0xff53) }
		.down { u64(0xff54) }
		.shift { u64(0xffe1) }
		.control { u64(0xffe3) }
		.alt { u64(0xffe9) }
		else { u64(0) }
	}
}

// True while a portable Key is held, matching SdlWindow.key_pressed. Poll first.
pub fn (w &Window) key_pressed(key Key) bool {
	return w.key_down(x11_keysym_for_key(key))
}

// Resize the X window and wait for the server to apply it, so the next frame sees the new
// surface size. The window manager may still add decorations or clamp to the screen.
// A stub window without -d x11 ignores this call.
pub fn (mut w Window) resize(width u32, height u32) {
	$if !$d('x11', false) {
		return
	} $else {
		resize_x11_window(mut w, width, height)
	}
}

// Returns true once for each pending resize and clears the flag. The frame loop uses it to recreate
// the swapchain only when the size actually changed.
pub fn (mut w Window) take_resize() bool {
	if !w.resized {
		return false
	}
	w.resized = false
	return true
}

// Returns the last left-button press in window pixels, and clears it.
pub fn (mut w Window) take_click() ?[2]int {
	if !w.clicked {
		return none
	}
	w.clicked = false
	return [w.click_x, w.click_y]!
}

// Destroys the X11 window and forgets its handle. The display connection stays open until process
// exit because closing it after Vulkan teardown can crash some drivers. A stub window without
// -d x11 ignores this call.
pub fn (mut w Window) destroy() {
	$if !$d('x11', false) {
		return
	} $else {
		destroy_x11_window(mut w)
	}
}
