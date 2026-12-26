module main

import neomys

// Async uploads submit copies without blocking; their handles become usable only after finish.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }
	mut target := renderer.create_render_target(48, 32)!
	defer { renderer.destroy_render_target(mut target) or {} }
	mut first := renderer.begin_async_mesh_upload(neomys.cube_mesh())!
	mut second := renderer.begin_async_mesh_upload(neomys.cube_mesh())!
	if !first.pending() || !second.pending() {
		return error('async upload was reported complete before its fence waited')
	}
	mut mesh := renderer.finish_async_mesh_upload(mut first)!
	mut mesh2 := renderer.finish_async_mesh_upload(mut second)!
	_ := first.completed_handle() or {
		return error('finished async upload did not expose its registered handle')
	}
	if first.pending() {
		return error('finished async upload remained pending')
	}
	mut cancelled := renderer.begin_async_mesh_upload(neomys.cube_mesh())!
	renderer.cancel_async_mesh_upload(mut cancelled)!
	if cancelled.pending() {
		return error('cancelled async upload remained pending')
	}
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_mesh_handle(mesh, neomys.mat4_identity())!
	renderer.draw_mesh_handle(mesh2, neomys.mat4_identity())!
	renderer.end_view(mut view_target)!
	renderer.destroy_mesh(mut mesh)!
	renderer.destroy_mesh(mut mesh2)!
	// Dropping a pending upload leaves the renderer responsible for reclaiming its GPU objects.
	mut pending_renderer := neomys.create_headless_renderer()!
	_ = pending_renderer.begin_async_mesh_upload(neomys.cube_mesh())!
	pending_renderer.destroy()
	println('ok: async mesh uploads deferred completion and survived renderer destruction')
}
