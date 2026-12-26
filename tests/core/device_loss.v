module main

import neomys

// Device loss is sticky: after the driver reports it, frame and resource calls reject and destroy()
// remains the only useful operation. The testing seam avoids needing a real VK_ERROR_DEVICE_LOST to
// pin down that contract.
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
	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}

	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	renderer.simulate_device_lost()
	if !renderer.is_lost() {
		return error('simulate_device_lost did not mark the renderer lost')
	}
	if _ := renderer.begin_view(mut view) {
		return error('begin_view accepted a lost device')
	}
	if _ := renderer.create_texture(2, 2, []u8{len: 16}) {
		return error('create_texture accepted a lost device')
	}
	if _ := renderer.create_render_target(8, 8) {
		return error('create_render_target accepted a lost device')
	}
	if _ := renderer.upload_mesh(neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-0.5), -0.5, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(0), 0]!
			},
			neomys.Vertex{
				pos:   [f32(0.5), -0.5, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(1), 0]!
			},
			neomys.Vertex{
				pos:   [f32(0), 0.5, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(0.5), 1]!
			},
		]
		indices:  [u32(0), 1, 2]
	}) {
		return error('upload_mesh accepted a lost device')
	}
	if _ := renderer.stream_mesh(neomys.Mesh{}) {
		return error('stream_mesh accepted a lost device')
	}

	// Teardown still has to release the target and the device owned by the lost renderer.
	renderer.destroy_render_target(mut target)!
	renderer.destroy()
	println('ok: device loss is sticky and teardown still releases resources')
}
