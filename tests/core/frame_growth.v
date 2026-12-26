module main

import neomys

// Frame geometry growth: one frame draws more vertices, indices and instances than the historical fixed
// budgets (65,536 / 196,608 / 4,096) and must grow its per-frame buffers instead of failing. A second
// frame pushes the instance buffer higher again, proving growth is repeatable rather than one-shot.
const grid = 264 // (grid + 1)^2 = 70,225 vertices, grid^2 * 6 = 418,176 indices
const first_instances = 5_000
const second_instances = 9_000

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// grid_mesh is a shared-vertex quad grid: it exceeds the old vertex budget and, because each vertex is
// reused by up to six indices, the old index budget as well.
fn grid_mesh(size int) neomys.Mesh {
	stride := size + 1
	mut vertices := []neomys.Vertex{cap: stride * stride}
	for y in 0 .. stride {
		for x in 0 .. stride {
			u := f32(x) / f32(size)
			v := f32(y) / f32(size)
			vertices << neomys.Vertex{
				pos:   [u * 8.0 - 4.0, v * 4.0 - 2.0, f32(0)]!
				color: [f32(0.85), 0.5, 0.2, 1.0]!
				uv:    [u, v]!
			}
		}
	}
	mut indices := []u32{cap: size * size * 6}
	for y in 0 .. size {
		for x in 0 .. size {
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
	mut window := neomys.create_window('neomys frame growth', 320, 200) or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			return
		}
		return err
	}
	mut renderer := neomys.create_renderer(window)!
	mut view_window := renderer.create_window_view(neomys.ViewDesc{})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	initial := renderer.limits()
	println('initial capacity: ${initial.max_vertices}v ${initial.max_indices}i ${initial.max_instances} instances')

	mesh := grid_mesh(grid)
	cube := neomys.cube_mesh()
	projection := neomys.mat4_perspective(f32(1.05), f32(320) / f32(200), 0.1, 100.0)
	view := neomys.mat4_look_at([f32(0.0), 0.0, 4.0]!, [f32(0.0), 0.0, 0.0]!, [
		f32(0.0),
		1.0,
		0.0,
	]!)
	view_projection := neomys.mat4_mul(projection, view)

	mut presented := 0
	for frame in 0 .. 2 {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			continue
		}
		view_window.clear = [f32(0.02), 0.03, 0.06, 1.0]!
		if !renderer.begin_view(mut view_window)! {
			continue
		}
		if frame == 0 {
			renderer.draw_mesh(mesh, view_projection)!
			renderer.draw_mesh_instanced(cube, view_projection, cubes(first_instances))!
		} else {
			renderer.draw_mesh_instanced(cube, view_projection, cubes(second_instances))!
		}
		renderer.end_view(mut view_window)!
		stats := renderer.stats()
		limits := renderer.limits()
		if frame == 0 {
			// The instanced draw copies the cube too, so the frame holds both meshes.
			assert stats.vertex_count == mesh.vertices.len + cube.vertices.len, 'frame 0 recorded ${stats.vertex_count} vertices, want ${mesh.vertices.len + cube.vertices.len}'
			assert limits.max_vertices >= mesh.vertices.len, 'vertex capacity ${limits.max_vertices} did not grow to hold ${mesh.vertices.len}'
			assert limits.max_indices >= mesh.indices.len, 'index capacity ${limits.max_indices} did not grow to hold ${mesh.indices.len}'
			assert limits.max_instances >= first_instances, 'instance capacity ${limits.max_instances} did not grow to hold ${first_instances}'
			println('after frame 0: ${limits.max_vertices}v ${limits.max_indices}i ${limits.max_instances} instances, ${stats.vertex_count} vertices recorded')
		} else {
			assert stats.instance_count == second_instances, 'frame 1 recorded ${stats.instance_count} instances'
			assert limits.max_instances >= second_instances, 'instance capacity ${limits.max_instances} did not grow again to hold ${second_instances}'
			println('after frame 1: ${limits.max_instances} instances capacity, ${stats.instance_count} instances recorded')
		}
		presented++
	}
	assert presented == 2, 'presented ${presented} frames instead of 2'
	println('ok: ${mesh.vertices.len} vertices, ${mesh.indices.len} indices and ${second_instances} instances in one frame')
}
