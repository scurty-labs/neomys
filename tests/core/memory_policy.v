module main

import neomys

fn noop(mut _r neomys.Renderer, _pass &neomys.GraphPass,
	mut _graph &neomys.RenderGraph) ! {}

fn cubes(count int) []neomys.Instance {
	mut instances := []neomys.Instance{cap: count}
	for i in 0 .. count {
		instances << neomys.Instance{
			transform: neomys.mat4_translate(f32(i % 100) * 0.05 - 2.5,
				f32((i / 100) % 50) * 0.05 - 1.25, 1.0)
			tint:      [f32(0.8), 0.6, 0.2, 1.0]!
		}
	}
	return instances
}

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
	policy := neomys.MemoryPolicy{
		max_buffer_bytes:  1024
		max_staging_bytes: 1024
		max_graph_bytes:   1024
	}
	renderer.set_memory_policy(policy)!
	got := renderer.memory_policy()
	if got.max_buffer_bytes != 1024 || got.max_staging_bytes != 1024
		|| got.max_graph_bytes != 1024 {
		return error('memory policy round-trip lost a limit')
	}
	mut small_texture := renderer.create_texture(10, 10, []u8{len: 400, init: u8(3)})!
	if renderer.staging_stats().capacity_bytes > 1024 {
		return error('staging capacity ${renderer.staging_stats().capacity_bytes} exceeds the 1024-byte policy')
	}
	renderer.destroy_texture(mut small_texture)!

	// A mesh with 40 vertices needs 1440 bytes of staging.
	mut vertices := []neomys.Vertex{len: 40}
	for i in 0 .. vertices.len {
		vertices[i] = neomys.Vertex{
			pos:   [f32(0), 0, 0]!
			color: [f32(1), 1, 1, 1]!
			uv:    [f32(0), 0]!
		}
	}
	mut staging_rejected := false
	renderer.upload_mesh(neomys.Mesh{
		vertices: vertices
		indices:  [u32(0), 1, 2]
	}) or { staging_rejected = true }
	if !staging_rejected {
		return error('upload_mesh ignored max_staging_bytes')
	}

	mut buffer_rejected := false
	renderer.create_compute_buffer(32) or { buffer_rejected = true }
	if !buffer_rejected {
		return error('create_compute_buffer ignored max_buffer_bytes')
	}

	mut graph := neomys.RenderGraph{}
	graph.add_resource('too_large', 2048)!
	graph.add_pass('write too_large', [], ['too_large'], noop)
	mut graph_rejected := false
	graph.allocate_transients(mut renderer) or { graph_rejected = true }
	if !graph_rejected {
		return error('graph ignored max_graph_bytes')
	}
	if graph.transient_bytes() != 0 {
		return error('rejected graph allocation left an arena behind')
	}

	// A failed replacement plan must not destroy an arena that is already live.
	mut small := neomys.RenderGraph{}
	small.add_resource('small', 256)!
	small.add_pass('write small', [], ['small'], noop)
	_ = small.allocate_transients(mut renderer)!
	if small.transient_bytes() != 256 {
		return error('small graph arena has ${small.transient_bytes()} bytes')
	}
	renderer.set_memory_policy(neomys.MemoryPolicy{
		max_buffer_bytes:  1024
		max_staging_bytes: 1024
		max_graph_bytes:   128
	})!
	mut bigger := neomys.RenderGraph{}
	bigger.add_resource('bigger', 512)!
	bigger.add_pass('write bigger', [], ['bigger'], noop)
	mut replacement_rejected := false
	bigger.allocate_transients(mut renderer) or { replacement_rejected = true }
	if !replacement_rejected || small.transient_bytes() != 256 {
		return error('failed graph replacement destroyed the live arena')
	}
	// A driver/allocation failure after policy validation must be transactional too.
	renderer.set_memory_policy(neomys.MemoryPolicy{
		max_buffer_bytes:  256
		max_staging_bytes: 1024
		max_graph_bytes:   1024
	})!
	mut allocation_rejected := false
	bigger.allocate_transients(mut renderer) or { allocation_rejected = true }
	if !allocation_rejected || small.transient_bytes() != 256 {
		return error('failed graph allocation destroyed the live arena')
	}
	small.release_transients(mut renderer)

	// A large compute buffer gets its own block; after it dies, trim_memory must return that block.
	renderer.set_memory_policy(neomys.MemoryPolicy{})!
	mut large := renderer.create_compute_buffer(4096)!
	before := renderer.buffer_allocator_stats().block_bytes
	renderer.destroy_compute_buffer(mut large)!
	trimmed := renderer.trim_memory()!
	after := renderer.buffer_allocator_stats().block_bytes
	if trimmed < 1 || after >= before {
		return error('trim_memory did not release the empty block: ${before} -> ${after}, trimmed ${trimmed}')
	}

	// Frame geometry growth allocates from the Device frame allocator. More than the initial 4,096
	// instances must grow the instance buffer, and a 1,024-byte limit must reject that growth before any
	// frame buffer is replaced.
	mut growth_target := renderer.create_render_target(32, 32)!
	mut growth_view := renderer.create_target_view(growth_target, neomys.ViewDesc{})!
	renderer.set_memory_policy(neomys.MemoryPolicy{
		max_buffer_bytes: 1024
	})!
	renderer.begin_view(mut growth_view)!
	renderer.draw_mesh_instanced(neomys.cube_mesh(), neomys.mat4_identity(), cubes(4097))!
	mut growth_rejected := false
	renderer.end_view(mut growth_view) or { growth_rejected = true }
	if !growth_rejected {
		return error('frame geometry growth ignored max_buffer_bytes')
	}
	renderer.destroy_render_target(mut growth_target)!
	println('ok: memory policy rejected oversized staging, buffer, graph and frame-growth requests; trim ${trimmed} empty blocks')
}
