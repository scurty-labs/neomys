module main

import neomys

// Tutorial 11: the render graph.
// Build: v -o /tmp/tutorial_11_render_graph shrew/neomys/tutorials/files/11-render-graph/main.v
// Run:   /tmp/tutorial_11_render_graph
//
// The graph declares four transient buffers, orders four passes and records the barriers. The
// built-in particle compute shaders seed and update eight Instance records in the particle
// buffer. A copy pass takes one snapshot, and the CPU reads the snapshot to prove the bytes came
// back. This example is headless: no window and no display are needed.

const particle_count = 8
const scratch_bytes = u64(64)

// GraphState is the data every pass callback reads. Each pass gets this pointer through
// GraphPass.user_data.
struct GraphState {
mut:
	seed_pipeline   neomys.ComputePipeline
	update_pipeline neomys.ComputePipeline
	particles       neomys.ComputeBuffer
	clock           f32
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// graph_pass is the single callback for all four passes. It switches on the pass name and
// declares each resource usage with mark_usage before touching the resource.
fn graph_pass(mut _r neomys.Renderer, pass &neomys.GraphPass, mut graph &neomys.RenderGraph) ! {
	if pass.user_data == unsafe { nil } {
		return error('graph pass ${pass.name} has no user data')
	}
	mut state := unsafe { &GraphState(pass.user_data) }
	match pass.name {
		'seed scratch' {
			// A transfer fill writes the short-lived scratch buffer.
			graph.fill_buffer('scratch', 0x5eed_2026)!
		}
		'seed particles' {
			// The seed shader writes fresh Instance records into the particle buffer.
			graph.mark_usage('particles', .shader_write)!
			graph.dispatch_particles(state.seed_pipeline, state.particles, state.clock)!
		}
		'update particles' {
			// The update shader reads the records, then writes them back in place. The two
			// declarations give the graph the read-after-write and write-after-read barriers.
			graph.mark_usage('particles', .shader_read)!
			graph.dispatch_particles(state.update_pipeline, state.particles, state.clock)!
			graph.mark_usage('particles', .shader_write)!
		}
		'copy snapshot' {
			// copy_buffer records its own transfer_read and transfer_write barriers.
			graph.copy_buffer('particles', 'snapshot')!
		}
		else {
			return error('unknown graph pass ${pass.name}')
		}
	}
}

fn run() ! {
	// A headless renderer owns a Vulkan device but no window or swapchain.
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}

	// Declare every transient resource by name and size before allocating the arena.
	mut graph := neomys.RenderGraph{}
	graph.add_resource('scratch', scratch_bytes)!
	graph.add_resource('particles', u64(particle_count) * u64(sizeof(neomys.Instance)))!
	graph.add_resource('snapshot', u64(sizeof(neomys.Instance)))!

	// Declare the passes with their reads and writes. The graph uses these edges to order the
	// passes and to alias non-overlapping buffer lifetimes into one arena.
	graph.add_pass('seed scratch', [], ['scratch'], graph_pass)
	graph.add_pass('seed particles', [], ['particles'], graph_pass)
	graph.add_pass('update particles', ['particles'], ['particles'], graph_pass)
	graph.add_pass('copy snapshot', ['particles'], ['snapshot'], graph_pass)

	// Allocate the single device-local arena for every transient buffer.
	graph.allocate_transients(mut renderer)!
	defer {
		graph.release_transients(mut renderer)
	}

	// Wrap the graph's particle slice as a compute buffer. The particle shaders write and update
	// the slice directly; the data never leaves the GPU.
	mut particles := renderer.create_graph_compute_buffer(&graph, 'particles', particle_count)!
	defer {
		renderer.destroy_compute_buffer(mut particles) or {}
	}

	// The built-in particle pipelines seed and update Instance records. Chapter 09 showed how to
	// build a custom compute pipeline; this chapter keeps the focus on the graph.
	mut seed_pipeline := renderer.create_compute_pipeline()!
	defer {
		renderer.destroy_compute_pipeline(mut seed_pipeline) or {}
	}
	mut update_pipeline := renderer.create_particles_update_pipeline()!
	defer {
		renderer.destroy_compute_pipeline(mut update_pipeline) or {}
	}

	// Attach the shared state to every pass. The state must outlive every execute() call.
	mut state := GraphState{
		seed_pipeline:   seed_pipeline
		update_pipeline: update_pipeline
		particles:       particles
		clock:           0.5
	}
	for name in ['seed scratch', 'seed particles', 'update particles', 'copy snapshot'] {
		graph.set_pass_user_data(name, voidptr(&state))!
	}

	// execute compiles the plan, records every callback in order, submits and waits.
	schedule := graph.execute(mut renderer)!
	println('pass order: ${schedule.order.join(' -> ')}')
	println('arena: ${schedule.peak_bytes} peak bytes for ${graph.transient_bytes()} bytes live; barriers: ${graph.barriers_recorded()}')
	for alias in schedule.aliases {
		println('  alias ${alias.name}: offset ${alias.offset}, ${alias.bytes} bytes')
	}

	// read_buffer submits a staging copy and waits. Copying one Instance lets us decode the
	// translation without reading the whole particle buffer.
	bytes := graph.read_buffer(mut renderer, 'snapshot')!
	if bytes.len != int(sizeof(neomys.Instance)) {
		return error('snapshot has ${bytes.len} bytes, expected ${sizeof(neomys.Instance)}')
	}
	mut first := neomys.Instance{}
	unsafe {
		vmemcpy(&first, bytes.data, int(sizeof(neomys.Instance)))
	}
	// Mat4 is a row-major [4][4]f32 array. Translation lives in column 3 of rows 0..2.
	println('first particle translation: ${first.transform[0][3]:.3f}, ${first.transform[1][3]:.3f}, ${first.transform[2][3]:.3f}')
	println('first particle tint: ${first.tint[0]:.3f}, ${first.tint[1]:.3f}, ${first.tint[2]:.3f}')
	println('read snapshot: ${bytes.len} bytes; usage(particles)=${graph.usage('particles')}; usage(snapshot)=${graph.usage('snapshot')}')
}
