module main

import neomys

// Offscreen target growth. finish_target_frame records through record_draws -> record_world_draws ->
// prepare_frame_draws exactly like a window frame, then records the 2D overlay in the same pass, and
// the next begin_view waits for the device and reaps the buffers a growth retired. This test
// takes one target frame past all three initial capacities, then pushes instances higher in a second
// frame, and checks both the growth and the overlay pixels drawn after it.
const grid = 264 // (grid + 1)^2 = 70,225 vertices, grid^2 * 6 = 418,176 indices
const first_instances = 5_000
const second_instances = 9_000
const size = 96
const overlay_px = 8

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// grid_mesh is a shared-vertex quad grid, so it crosses the old vertex and index budgets at once.
fn grid_mesh(count int) neomys.Mesh {
	stride := count + 1
	mut vertices := []neomys.Vertex{cap: stride * stride}
	for y in 0 .. stride {
		for x in 0 .. stride {
			u := f32(x) / f32(count)
			v := f32(y) / f32(count)
			vertices << neomys.Vertex{
				pos:   [u * 8.0 - 4.0, v * 4.0 - 2.0, f32(0)]!
				color: [f32(0.85), 0.5, 0.2, 1.0]!
				uv:    [u, v]!
			}
		}
	}
	mut indices := []u32{cap: count * count * 6}
	for y in 0 .. count {
		for x in 0 .. count {
			a := u32(y * stride + x)
			b := a + 1
			c := a + u32(stride)
			d := c + 1
			indices << a
			indices << b
			indices << c
			indices << b
			indices << d
			indices << c
		}
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  indices
	}
}

fn cubes(count int) []neomys.Instance {
	mut instances := []neomys.Instance{cap: count}
	for i in 0 .. count {
		x := f32(i % 100) * 0.05 - 2.5
		y := f32((i / 100) % 50) * 0.05 - 1.25
		model := neomys.mat4_mul(neomys.mat4_translate(x, y, 1.0), neomys.mat4_scale(0.02,
			0.02, 0.02))
		instances << neomys.Instance{
			transform: model
			tint:      [f32(0.8), 0.6, 0.2, 1.0]!
		}
	}
	return instances
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(size, size)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
	initial := renderer.limits()
	assert initial.grows_on_demand, 'limits() does not report on-demand growth'
	assert initial.max_vertices < (grid + 1) * (grid + 1), 'test starts with room for its ${(grid + 1) * (grid + 1)} vertices'
	assert initial.max_instances < first_instances, 'test starts at ${initial.max_instances} instances, not below ${first_instances}'
	println('initial capacity: ${initial.max_vertices}v ${initial.max_indices}i ${initial.max_instances} instances')

	mesh := grid_mesh(grid)
	cube := neomys.cube_mesh()
	projection := neomys.mat4_perspective(f32(1.05), 1.0, 0.1, 100.0)
	view := neomys.mat4_look_at([f32(0.0), 0.0, 4.0]!, [f32(0.0), 0.0, 0.0]!, [
		f32(0.0),
		1.0,
		0.0,
	]!)
	view_projection := neomys.mat4_mul(projection, view)

	mut pixels := []u8{}
	for frame in 0 .. 2 {
		tview.clear = [f32(0.02), 0.03, 0.06, 1.0]!
		renderer.begin_view(mut tview)!
		if frame == 1 {
			// The target path frees a retired set here, after waiting for the device.
			assert renderer.deferred_buffer_count() == 0, 'begin_view left ${renderer.deferred_buffer_count()} retired buffers'
		}
		if frame == 0 {
			renderer.draw_mesh(mesh, view_projection)!
			renderer.draw_mesh_instanced(cube, view_projection, cubes(first_instances))!
			// Overlay draws are recorded after the scene pass, so this pixel only appears if that pass
			// received the frame prepare_frame_draws returned after growth.
			renderer.draw_rect(f32(size - overlay_px), f32(size - overlay_px), overlay_px,
				overlay_px, [f32(0), 1, 0, 1]!)!
			renderer.end_view(mut tview)!
			pixels = tview.pixels()
			stats := renderer.stats()
			limits := renderer.limits()
			assert stats.instance_count == first_instances, 'frame 0 recorded ${stats.instance_count} instances, want ${first_instances}'
			assert stats.vertex_count >= mesh.vertices.len + cube.vertices.len, 'frame 0 recorded ${stats.vertex_count} vertices, want at least ${mesh.vertices.len + cube.vertices.len}'
			assert limits.max_vertices > initial.max_vertices, 'vertex capacity stayed at ${limits.max_vertices}'
			assert limits.max_indices > initial.max_indices, 'index capacity stayed at ${limits.max_indices}'
			assert limits.max_instances >= first_instances, 'instance capacity ${limits.max_instances} did not grow to hold ${first_instances}'
			assert renderer.deferred_buffer_count() > 0, 'the resize kept no old buffer set for the retire queue'
			println('after frame 0: ${limits.max_vertices}v ${limits.max_indices}i ${limits.max_instances} instances, ${stats.vertex_count} vertices recorded')
		} else {
			renderer.draw_mesh_instanced(cube, view_projection, cubes(second_instances))!
			renderer.end_view(mut tview)!
			_ := tview.pixels()
			stats := renderer.stats()
			limits := renderer.limits()
			assert stats.instance_count == second_instances, 'frame 1 recorded ${stats.instance_count} instances'
			assert limits.max_instances >= second_instances, 'instance capacity ${limits.max_instances} did not grow again to hold ${second_instances}'
			println('after frame 1: ${limits.max_instances} instances capacity, ${stats.instance_count} instances recorded')
		}
	}

	assert pixels.len == size * size * 4, 'target capture is ${pixels.len} bytes, not RGBA8 ${size}x${size}'
	overlay := ((size - overlay_px / 2) * size + (size - overlay_px / 2)) * 4
	assert pixels[overlay + 1] > 200 && pixels[overlay] < 40, 'overlay rect after growth is (${pixels[overlay]}, ${pixels[overlay + 1]}, ${pixels[overlay + 2]}), not green'
	center := (size / 2 * size + size / 2) * 4
	assert int(pixels[center]) + int(pixels[center + 1]) + int(pixels[center + 2]) > 30, 'grown target frame is black at the centre'
	println('ok: ${mesh.vertices.len} vertices, ${mesh.indices.len} indices and ${second_instances} instances in an offscreen target frame')
}
