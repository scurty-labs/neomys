module main

import neomys
import sync

// The renderer is single-threaded. This proves the identity used by the public contract can be
// checked from a worker thread without touching GPU state, and that an ordinary owner-thread frame
// still works after that check.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	if renderer.owner_thread_id() == 0 {
		return error('a created renderer has no owner thread')
	}
	if !renderer.is_owner_thread() {
		return error('the creating thread is not recognized as the owner')
	}
	if renderer.owner_thread_id() != sync.thread_id() {
		return error('owner_thread_id does not match the creating thread')
	}

	// A read-only query from another thread is safe even though mutation is not. This is the check a
	// host can use in its own debug guards before dispatching work to a job pool.
	worker := spawn fn (r &neomys.Renderer) bool {
		return !r.is_owner_thread()
	}(renderer)
	if !worker.wait() {
		return error('a worker thread was accepted as the renderer owner')
	}

	mut target := renderer.create_render_target(16, 16)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.02), 0.03, 0.05, 1.0]!
	})!
	renderer.begin_view(mut view)!
	renderer.draw_rect(2, 2, 4, 4, [f32(0.9), 0.4, 0.2, 1.0]!)!
	renderer.end_view(mut view)!
	pixels := view.pixels()
	if pixels.len != 16 * 16 * 4 {
		return error('owner-thread target frame returned ${pixels.len} bytes')
	}
	println('ok: renderer ownership is explicit and worker threads are rejected')
}
