module main

import neomys

// Resource soak: repeatedly creates and destroys the object kinds that own Vulkan allocations. Run
// with validation layers enabled; the leaked-object check at vkDestroyDevice is the assertion.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	for _ in 0 .. 8 {
		mut renderer := neomys.create_headless_renderer()!
		mut target := renderer.create_render_target(48, 32)!
		mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
		for i in 0 .. 12 {
			mut texture := renderer.create_texture_with_options(2, 2, [
				u8(40 + i),
				20,
				30,
				255,
				u8(10),
				60 + i,
				90,
				255,
				u8(30),
				40,
				80,
				255,
				u8(200),
				180,
				u8(20 + i),
				255,
			], neomys.TextureOptions{
				filter:  if i % 2 == 0 { .nearest } else { .linear }
				wrap:    if i % 3 == 0 { .repeat } else { .clamp }
				mipmaps: i % 2 == 0
			})!
			renderer.update_texture(mut texture, [u8(90), 20, 40, 255, 20, 80, 90, 255, 40, 30,
				70, 255, 190, 170, 30, 255])!
			renderer.destroy_texture(mut texture)!
		}
		mut mesh := renderer.upload_mesh(neomys.cube_mesh())!
		view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
		renderer.begin_view(mut view)!
		renderer.draw_mesh_handle(mesh, neomys.mat4_identity())!
		renderer.end_view(mut view)!
		mut cull := renderer.create_cull_system(mesh, [neomys.Instance{
			transform: neomys.mat4_identity()
			tint:      [f32(1), 1, 1, 1]!
		}])!
		renderer.destroy_cull_system(mut cull)!
		renderer.destroy_mesh(mut mesh)!
		renderer.destroy_render_target(mut target)!
		renderer.destroy()
	}
	println('ok: 8 renderer/device lifecycles and 96 texture create/update/destroy cycles')
}
