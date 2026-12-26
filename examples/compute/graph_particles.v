module main

import math
import os
import time
import neomys
import neomys.font as nfont

// A compute-authored particle field driven by neomys.RenderGraph:
//
//   seed scratch     fill a short-lived graph buffer (aliases the particle arena later)
//   seed particles   compute writes 1024 instance transforms
//   update particles compute reads those transforms and advances them in place
//   draw             declares a vertex read for the instanced draw
//
// The HUD prints the compiled pass order, the alias plan and the barriers recorded by the graph.
// Build: v -o graph_particles graph_particles.v
// Run:   xvfb-run -a ./graph_particles          (or ./graph_particles N for N frames)

const particle_count = 1024
const scratch_bytes = u64(64)

// DemoState is the shared data every graph callback reads. The pass callbacks get this pointer
// through GraphPass.user_data.
struct DemoState {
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

// Every pass shares one callback here and gets its state from GraphPass.user_data.
fn graph_pass(mut _r neomys.Renderer, pass &neomys.GraphPass,
	mut graph &neomys.RenderGraph) ! {
	if pass.user_data == unsafe { nil } {
		return error('graph pass ${pass.name} has no user data')
	}
	mut state := unsafe { &DemoState(pass.user_data) }
	match pass.name {
		'seed scratch' {
			graph.fill_buffer('scratch', 0x5eed_2026)!
		}
		'seed particles' {
			graph.mark_usage('particles', .shader_write)!
			graph.dispatch_particles(state.seed_pipeline, state.particles, state.clock)!
		}
		'update particles' {
			// This barrier is the read-after-write dependency the update shader needs.
			graph.mark_usage('particles', .shader_read)!
			graph.dispatch_particles(state.update_pipeline, state.particles, state.clock)!
			graph.mark_usage('particles', .shader_write)!
		}
		'draw particles' {
			// The draw is queued after execute; declare the vertex fetch so the graph leaves the
			// arena visible to the graphics stage.
			graph.mark_usage('particles', .vertex_read)!
		}
		else {
			return error('unknown graph pass ${pass.name}')
		}
	}
}

fn run() ! {
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}
	mut window := neomys.create_sdl_window('neomys graph particles', 1100, 640)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}

	// Declare every transient resource and pass before allocating. Bytes are used for arena
	// planning; reads and writes let compile order the passes and insert barriers.
	mut graph := neomys.RenderGraph{}
	graph.add_resource('scratch', scratch_bytes)!
	graph.add_resource('particles', u64(particle_count) * u64(sizeof(neomys.Instance)))!
	graph.add_pass('seed scratch', [], ['scratch'], graph_pass)
	graph.add_pass('seed particles', [], ['particles'], graph_pass)
	graph.add_pass('update particles', ['particles'], ['particles'], graph_pass)
	graph.add_pass('draw particles', ['particles'], [], graph_pass)
	// The graph owns one arena for all transient buffers. Allocate it after the declarations, and
	// release it only after the last frame that uses those slices.
	graph.allocate_transients(mut renderer)!
	defer {
		graph.release_transients(mut renderer)
	}

	// Wrap the graph's particle slice as a compute buffer. Dispatch and draw use the same handle,
	// so the particle data never leaves the GPU.
	mut particles := renderer.create_graph_compute_buffer(&graph, 'particles', particle_count)!
	defer {
		renderer.destroy_compute_buffer(mut particles) or {}
	}
	// The seed pipeline writes the first transforms; the update pipeline advances them in place on
	// later frames. Both are ordinary compute pipelines used by the graph callbacks.
	mut state := DemoState{
		seed_pipeline:   renderer.create_compute_pipeline()!
		update_pipeline: renderer.create_particles_update_pipeline()!
		particles:       particles
		clock:           0
	}
	defer {
		renderer.destroy_compute_pipeline(mut state.seed_pipeline) or {}
		renderer.destroy_compute_pipeline(mut state.update_pipeline) or {}
	}
	// Every callback gets the same state pointer. The callback switches on the pass name.
	for name in ['seed scratch', 'seed particles', 'update particles', 'draw particles'] {
		graph.set_pass_user_data(name, voidptr(&state))!
	}

	// Seed the graph once so the HUD has a schedule and a barrier count before the first frame.
	// execute runs the graph's command buffer; the returned schedule describes pass order, aliases
	// and arena size, but does not own the resources.
	state.clock = 0
	schedule := graph.execute(mut renderer)!
	mut alias_slots := map[u64]bool{}
	for alias in schedule.aliases {
		if alias.bytes > 0 {
			alias_slots[alias.offset] = true
		}
	}
	peak_kb := int((schedule.peak_bytes + 1023) / 1024)
	println('graph ${schedule.order.len} passes: ${schedule.order.join(' -> ')}')
	println('graph ${schedule.aliases.len} aliases in ${alias_slots.len} arena slot(s), peak ${schedule.peak_bytes} bytes, ${graph.barriers_recorded()} barriers')
	println('graph particles: ${particle_count} instances written and updated by compute')

	order_text := schedule.order.join('  ')
	alias_text := 'ALIASES ${schedule.aliases.len}  SLOTS ${alias_slots.len}  PEAK ${peak_kb} KB'
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		t := f32(frame) * 0.016
		state.clock = t
		// Execute the compute passes before opening the frame. The draw below reads the particle
		// buffer that the graph just wrote.
		schedule_now := graph.execute(mut renderer)!
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		eye := [f32(math.cos(f64(t) * 0.18) * 5.4), 1.8, f32(math.sin(f64(t) * 0.18) * 5.4)]!
		view := neomys.mat4_look_at(eye, origin, up)
		frame_view.clear = [f32(0.030), 0.042, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_mesh_instanced_gpu(cube, neomys.mat4_mul(projection, view),
			state.particles, particle_count)!

		// HUD: one 2D batch over the particle scene. It shows the compiled order, alias plan
		// and barrier count so a newcomer can see what the graph did.
		width := f32(renderer.width)
		panel_w := f32(math.min(900.0, f64(width - 36.0)))
		renderer.draw_rect(18, 16, panel_w, 154, [f32(0.018), 0.028, 0.06, 0.85])!
		renderer.draw_rect(18, 16, 150, 3, [f32(1.0), 0.80, 0.48, 1.0])!
		renderer.draw_rect(176, 16, 210, 3, [f32(0.42), 0.80, 1.0, 0.95])!
		renderer.draw_rect(394, 16, f32(math.min(300.0, f64(panel_w - 386.0))), 3, [
			f32(1.0),
			0.56,
			0.44,
			0.95,
		])!
		font.draw_text(mut renderer, 32, 28, 4.0, 'GRAPH PARTICLES', [f32(1.0), 0.92, 0.78, 1.0]!)!
		font.draw_text(mut renderer, 32, 70, 2.3, order_text, [f32(0.72), 0.86, 1.0, 1.0]!)!
		font.draw_text(mut renderer, 32, 98, 2.3, alias_text, [f32(0.60), 0.90, 0.78, 1.0]!)!
		font.draw_text(mut renderer, 32, 126, 2.2, 'BARRIERS ${graph.barriers_recorded()} · PASSES ${schedule_now.order.len} · INSTANCES ${particle_count}', [
			f32(0.96),
			0.88,
			0.74,
			1.0,
		]!)!

		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} graph particle frames; ${graph.barriers_recorded()} barriers in the last graph execution')
}
