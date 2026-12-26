module main

import neomys

// Negative tests: public calls that are invalid must return an error instead of reaching Vulkan and
// producing a validation error or a crash.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn expect_error(errored bool, what string) ! {
	if !errored {
		return error('${what} unexpectedly succeeded')
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1.0]!
	})!

	mut failed := false
	// A copied handle must not stay usable after the original is destroyed.
	mut mesh := renderer.upload_mesh(neomys.cube_mesh())!
	mut stale_mesh := mesh
	renderer.destroy_mesh(mut mesh)!
	failed = false
	renderer.destroy_mesh(mut stale_mesh) or { failed = true }
	expect_error(failed, 'destroying a stale mesh handle')!
	mut lit_mesh := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	mut stale_lit_mesh := lit_mesh
	renderer.destroy_lit_mesh(mut lit_mesh)!
	failed = false
	renderer.destroy_lit_mesh(mut stale_lit_mesh) or { failed = true }
	expect_error(failed, 'destroying a stale lit mesh handle')!
	mut compute_buffer := renderer.create_compute_buffer(4)!
	mut stale_compute_buffer := compute_buffer
	renderer.destroy_compute_buffer(mut compute_buffer)!
	failed = false
	renderer.destroy_compute_buffer(mut stale_compute_buffer) or { failed = true }
	expect_error(failed, 'destroying a stale compute buffer handle')!
	mut cull_mesh := renderer.upload_mesh(neomys.cube_mesh())!
	mut cull := renderer.create_cull_system(cull_mesh, [
		neomys.Instance{
			transform: neomys.mat4_identity()
			tint:      [f32(1), 1, 1, 1]!
		},
	])!
	mut stale_cull := cull
	renderer.destroy_cull_system(mut cull)!
	failed = false
	renderer.destroy_cull_system(mut stale_cull) or { failed = true }
	expect_error(failed, 'destroying a stale cull system handle')!
	renderer.destroy_mesh(mut cull_mesh)!
	mut shadow := renderer.create_shadow_map(8)!
	mut stale_shadow := shadow
	renderer.destroy_shadow_map(mut shadow)!
	failed = false
	renderer.use_shadow_map(mut view, stale_shadow) or { failed = true }
	expect_error(failed, 'using a stale shadow map handle')!
	failed = false
	renderer.destroy_shadow_map(mut stale_shadow) or { failed = true }
	expect_error(failed, 'destroying a stale shadow map handle')!

	renderer.draw_rect(0, 0, 1, 1, [f32(1), 1, 1, 1]!) or { failed = true }
	expect_error(failed, 'draw_rect outside a frame')!

	failed = false
	renderer.draw_mesh(neomys.cube_mesh(), neomys.mat4_identity()) or { failed = true }
	expect_error(failed, 'draw_mesh outside a frame')!

	failed = false
	renderer.draw_mesh_instanced(neomys.cube_mesh(), neomys.mat4_identity(), []) or {
		failed = true
	}
	expect_error(failed, 'draw_mesh_instanced with no instances')!

	failed = false
	renderer.upload_mesh(neomys.Mesh{}) or { failed = true }
	expect_error(failed, 'upload_mesh with an empty mesh')!

	failed = false
	view.set_light([f32(0), 0, 0]!, [f32(1), 1, 1]!) or { failed = true }
	expect_error(failed, 'set_light with a zero direction')!

	failed = false
	renderer.create_shadow_map(0) or { failed = true }
	expect_error(failed, 'create_shadow_map with size 0')!

	failed = false
	renderer.create_compute_buffer(0) or { failed = true }
	expect_error(failed, 'create_compute_buffer with count 0')!

	renderer.begin_view(mut view)!
	// A live texture cannot be destroyed while its descriptor may already be bound.
	mut texture := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	failed = false
	renderer.destroy_texture(mut texture) or { failed = true }
	expect_error(failed, 'destroy_texture while a frame is open')!
	failed = false
	renderer.draw_mesh_handle(stale_mesh, neomys.mat4_identity()) or { failed = true }
	expect_error(failed, 'drawing a stale mesh handle')!
	renderer.end_view(mut view)!

	failed = false
	renderer.destroy_texture(mut texture) or { failed = true }
	if failed {
		return error('destroy_texture outside a frame should succeed')
	}
	mut stale_texture := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	stale_texture_copy := stale_texture
	renderer.destroy_texture(mut stale_texture)!
	failed = false
	renderer.set_texture(stale_texture_copy) or { failed = true }
	expect_error(failed, 'using a stale texture handle')!
	mut stale_target := renderer.create_render_target(8, 8)!
	mut stale_target_copy := stale_target
	mut stale_view := renderer.create_target_view(stale_target_copy, neomys.ViewDesc{})!
	renderer.destroy_render_target(mut stale_target)!
	failed = false
	renderer.begin_view(mut stale_view) or { failed = true }
	expect_error(failed, 'beginning a frame on a stale render target')!
	failed = false
	renderer.destroy_render_target(mut stale_target_copy) or { failed = true }
	expect_error(failed, 'destroying a stale render target')!
	println('ok: invalid API calls report errors without reaching Vulkan')
}
