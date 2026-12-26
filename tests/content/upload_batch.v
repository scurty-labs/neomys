module main

import neomys

// One upload_meshes call must stage every mesh in one allocation and still produce independent,
// drawable handles.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn quad(x0 f32, x1 f32, color [4]f32) neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{ pos: [x0, -1, 0]!, color: color, uv: [f32(0), 0]! },
			neomys.Vertex{ pos: [x0, 1, 0]!, color: color, uv: [f32(0), 1]! },
			neomys.Vertex{ pos: [x1, 1, 0]!, color: color, uv: [f32(1), 1]! },
			neomys.Vertex{ pos: [x1, -1, 0]!, color: color, uv: [f32(1), 0]! },
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }
	base_staging := renderer.staging_stats()
	mut target := renderer.create_render_target(80, 40)!
	defer { renderer.destroy_render_target(mut target) or {} }
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	base_allocator := renderer.buffer_allocator_stats()
	mut handles := renderer.upload_meshes([
		quad(-1.0, 0.0, [f32(1.0), 0.1, 0.1, 1.0]!),
		quad(0.0, 1.0, [f32(0.1), 0.9, 0.2, 1.0]!),
		quad(-1.0, 1.0, [f32(0.2), 0.3, 1.0, 1.0]!),
	])!
	defer {
		for mut handle in handles {
			renderer.destroy_mesh(mut handle) or {}
		}
	}
	if handles.len != 3 {
		return error('upload_meshes returned ${handles.len} handles, want 3')
	}
	staged := renderer.staging_stats()
	if staged.allocations <= base_staging.allocations {
		return error('upload_meshes did not stage the batch through the ring')
	}
	if staged.grows != base_staging.grows || staged.buffers != base_staging.buffers {
		return error('upload_meshes allocated a new staging buffer instead of reusing the ring')
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_mesh_handle(handles[0], neomys.mat4_identity())!
	renderer.draw_mesh_handle(handles[1], neomys.mat4_identity())!
	renderer.draw_mesh_handle(handles[2], neomys.mat4_identity())!
	renderer.end_view(mut view)!
	pixels := view.pixels()
	red := pixel(pixels, 10, 20)
	green := pixel(pixels, 70, 20)
	if red[0] < 200 || red[1] > 60 {
		return error('batched red mesh is ${red}')
	}
	if green[1] < 200 || green[0] > 60 {
		return error('batched green mesh is ${green}')
	}
	stats := renderer.buffer_allocator_stats()
	if stats.live < 7 || stats.allocations < 7 {
		return error('buffer allocator tracked ${stats.live}/${stats.allocations} allocations, want at least 7')
	}
	if stats.allocations - base_allocator.allocations != 6 {
		return error('mesh upload allocated ${stats.allocations - base_allocator.allocations} buffers, want 6')
	}
	if stats.blocks - base_allocator.blocks > 1 {
		return error('mesh upload added ${stats.blocks - base_allocator.blocks} allocator blocks, want at most 1')
	}
	renderer.destroy_mesh(mut handles[2])!
	if renderer.deferred_buffer_count() != 2 {
		return error('destroy_mesh deferred ${renderer.deferred_buffer_count()} buffers, want 2')
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.end_view(mut view)!
	if renderer.deferred_buffer_count() != 0 {
		return error('deferred buffers were not reaped at the next frame')
	}
	println('ok: one staging batch produced ${handles.len} drawable mesh handles')
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	index := (y * 80 + x) * 4
	return [pixels[index], pixels[index + 1], pixels[index + 2]]!
}
