module main

import neomys
import sdl

// SDL is process-wide. Destroying one window must not call SDL_Quit while another window is alive.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut first := neomys.create_sdl_window('neomys multi first', 320, 200,
		sdl.window_resizable)!
	defer {
		first.destroy()
	}
	mut second := neomys.create_sdl_window('neomys multi second', 320, 200,
		sdl.window_resizable | sdl.window_high_pixel_density)!
	defer {
		second.destroy()
	}

	// Destroying first here and again via its defer also checks destroy is idempotent. SDL's
	// subsystem refcount must still report video initialized, and the second window must still be
	// able to create a surface.
	first.destroy()
	if sdl.was_init(sdl.init_video) == 0 {
		return error('SDL video subsystem shut down while another window is alive')
	}
	mut renderer := neomys.create_renderer_from_provider(&second)!
	defer {
		renderer.destroy()
	}

	clear := [f32(0.1), 0.2, 0.3, 1.0]!
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: clear
	})!
	mut frames := 0
	for _ in 0 .. 2 {
		if renderer.begin_view(mut view)! {
			renderer.end_view(mut view)!
			frames++
		}
	}
	if frames == 0 {
		return error('multi-window test presented no frames')
	}

	// The last window release must leave no SDL subsystems initialized. The defers below call
	// destroy again, which also keeps the idempotence check.
	renderer.destroy()
	second.destroy()
	if sdl.was_init(0) != 0 {
		return error('SDL subsystems still initialized after the last window destroy')
	}
	println('SDL3 multi-window lifecycle ok')
}
