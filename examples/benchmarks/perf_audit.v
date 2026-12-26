module main

import math
import os
import time
import neomys

// Repeatable performance audit for the renderer's main draw paths. Each scenario runs a warm-up and
// then a measured block; the numbers come from the renderer's built-in frame meter (FPS, frame time
// percentiles, CPU record time) and GPU timestamps, plus the device-memory and allocator counters.
//
// Build: v -o perf_audit perf_audit.v
// Run:   ./perf_audit            (120 frames per scenario)
//        ./perf_audit 300        (300 frames per scenario)
//
// The window asks for immediate presentation so frame time is not masked by vsync; the renderer falls
// back to FIFO when the surface cannot do that. The fps column still reports the uncapped rate the
// frame work allows, while the ms columns stay wall-clock and show the vsync cadence.

const width = 1280
const height = 720
const default_frames = 120

// Each scenario isolates one renderer path so the table compares like with like. The scene and
// view-projection stay the same; only the draw path changes.
enum Scenario {
	instanced
	individual
	masked
	shadowed
	sprites
	culled
	culled_sync
	compute
}

// label returns the short name printed in the result table.
fn (scenario Scenario) label() string {
	return match scenario {
		.instanced { 'lit instanced x2048' }
		.individual { 'lit individual x512' }
		.masked { 'masked foliage x1024' }
		.shadowed { 'shadow batch + lit' }
		.sprites { 'sprites x4096' }
		.culled { 'gpu cull x8192 async' }
		.culled_sync { 'gpu cull x8192 sync' }
		.compute { 'compute particles x4096' }
	}
}

// Row is one measured line in the report. Times are milliseconds; fps is the uncapped rate.
struct Row {
	name      string
	draws     int
	instances int
	fps       f32
	frame_avg f32
	frame_p95 f32
	cpu_avg   f32
	cpu_p95   f32
	gpu_avg   f32
	gpu_p95   f32
	prep_avg  f32
	prep_max  f32
}

// Bench owns every mesh, texture, shadow map and scene array the scenarios reuse. Building these
// once keeps upload and allocation cost out of the measured frames.
struct Bench {
mut:
	lit_cube          neomys.LitMeshHandle
	white             neomys.Texture
	quad              neomys.MeshHandle
	cube              neomys.MeshHandle
	cull              neomys.CullSystem
	cull_pipeline     neomys.ComputePipeline
	particles         neomys.ComputeBuffer
	particle_pipeline neomys.ComputePipeline
	particle_count    u32
	cull_instances    []neomys.Instance
	shadow            neomys.ShadowMap
	lit_instances     []neomys.Instance
	masked_instances  []neomys.Instance
	sprites           []neomys.SpriteInstance
	casters           []neomys.ShadowCaster
	view_projection   neomys.Mat4
	shadow_projection neomys.Mat4
	clear             [4]f32
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// pad adds trailing spaces so the plain-text table keeps its columns aligned.
fn pad(text string, size int) string {
	mut out := text.clone()
	for out.len < size {
		out += ' '
	}
	return out
}

// fmt_ms prints a time with a fixed width, or N/A when the device did not report one.
fn fmt_ms(value f32) string {
	return if value > 0 { '${value:6.2f}' } else { '   N/A' }
}

// draw records the selected scenario's normal draw calls. It does no timing itself; measure wraps
// it with the renderer's frame meter.
fn (mut b Bench) draw(mut r neomys.Renderer, mut view neomys.View, scenario Scenario,
	frame int) ! {
	match scenario {
		.instanced {
			// One instanced call for all 2,048 lit cubes.
			r.draw_lit_instanced_handle_textured(&b.lit_cube, b.view_projection, &b.white,
				b.lit_instances)!
		}
		.individual {
			// The same kind of lit cube, but recorded as 512 separate draw calls.
			for i in 0 .. 512 {
				angle := f32(i) * 0.012 + f32(frame) * 0.01
				model := neomys.mat4_translate(f32(math.cos(angle)) * 14.0,
					f32(math.sin(angle * 1.7)) * 2.0, -30.0 + f32(i % 16) * 3.0)
				r.draw_lit_handle_textured(&b.lit_cube, model, b.view_projection, &b.white)!
			}
		}
		.masked {
			// Alpha-tested foliage with culling disabled, so both sides of each card draw.
			r.draw_lit_instanced_handle_textured_masked(&b.lit_cube, b.view_projection,
				&b.white, b.masked_instances)!
		}
		.shadowed {
			// The shadow pass is part of the measured work, not a one-time setup cost.
			r.render_shadow_map_batch(mut view, mut b.shadow, b.shadow_projection, b.casters)!
			r.draw_lit_instanced_handle_textured(&b.lit_cube, b.view_projection, &b.white,
				b.lit_instances)!
		}
		.sprites {
			// The overlay sprite batch runs after the 3D scene.
			r.draw_sprites(&b.white, &b.quad, b.sprites)!
		}
		.culled, .culled_sync {
			// The cull dispatch ran in prepare; this records the indirect draw it produced.
			r.draw_culled(b.cube, b.view_projection, b.cull)!
		}
		.compute {
			// The particle buffer was written by the compute dispatch in prepare.
			r.draw_mesh_instanced_gpu(&b.cube, b.view_projection, &b.particles, b.particle_count)!
		}
	}
}

// Compute work is submitted before the render pass opens, so the draw is queued after it and reads
// its output. The async cull variant does not wait; the sync variant blocks before begin_view.
fn (mut b Bench) prepare(mut r neomys.Renderer, scenario Scenario, frame int) ! {
	match scenario {
		.culled {
			r.dispatch_cull_async(b.cull_pipeline, mut b.cull, b.view_projection)!
		}
		.culled_sync {
			r.dispatch_cull(b.cull_pipeline, mut b.cull, b.view_projection)!
		}
		.compute {
			r.dispatch_particles(b.particle_pipeline, &b.particles, f32(frame) * 0.02)!
		}
		else {}
	}
}

// measure runs a warm-up block, resets the frame meter, then records only the measured block. Each
// frame is prepared, drawn and submitted exactly as a normal application frame would be.
fn measure(mut r neomys.Renderer, mut view neomys.View, mut b Bench, scenario Scenario,
	warmup int, frames int) !Row {
	for frame in 0 .. warmup {
		b.prepare(mut r, scenario, frame)!
		view.clear = b.clear
		if !r.begin_view(mut view)! {
			continue
		}
		b.draw(mut r, mut view, scenario, frame)!
		r.end_view(mut view)!
	}
	// Discard the warm-up samples. reset_frame_timing starts a fresh rolling window for this
	// scenario, so one scenario's slow frames do not leak into the next.
	r.reset_frame_timing()
	mut prep_total := f32(0)
	mut prep_max := f32(0)
	for frame in 0 .. frames {
		prep_start := time.now()
		b.prepare(mut r, scenario, frame)!
		prep_ms := f32(time.since(prep_start).microseconds()) / 1000.0
		prep_total += prep_ms
		if prep_ms > prep_max {
			prep_max = prep_ms
		}
		view.clear = b.clear
		if !r.begin_view(mut view)! {
			continue
		}
		b.draw(mut r, mut view, scenario, frame)!
		r.end_view(mut view)!
	}
	stats := r.stats()
	timing := r.frame_timing()
	return Row{
		name:      scenario.label()
		draws:     stats.draw_calls
		instances: stats.instance_count
		fps:       timing.fps
		frame_avg: timing.avg_ms
		frame_p95: timing.p95_ms
		cpu_avg:   timing.cpu_avg_ms
		cpu_p95:   timing.cpu_p95_ms
		gpu_avg:   timing.gpu_avg_ms
		gpu_p95:   timing.gpu_p95_ms
		prep_avg:  prep_total / f32(if frames > 0 { frames } else { 1 })
		prep_max:  prep_max
	}
}

// memory_line formats the allocator counters before and after the scenarios, so a leak or a large
// high-water mark is visible next to the timings.
fn memory_line(r &neomys.Renderer, label string) string {
	m := r.metrics()
	return '${label}: ${m.memory.live_allocations} device allocations, ${m.memory.live_bytes / 1048576} MiB live (peak ${m.memory.peak_bytes / 1048576} MiB), ${m.buffers.blocks} buffer blocks / ${m.buffers.live} live ranges, staging ${m.staging.buffers} buffers'
}

fn run() ! {
	mut frames := default_frames
	for arg in os.args[1..] {
		if arg.int() > 0 {
			frames = arg.int()
		}
	}
	warmup := if frames >= 20 { frames / 4 } else { 2 }
	// The harness builds and runs every example with a five-frame budget. Keep that pass cheap by
	// shrinking the window and scene; the default run is the full-size audit.
	light := frames <= 5
	frame_width := if light { 640 } else { width }
	frame_height := if light { 360 } else { height }
	instance_count := if light { 512 } else { 2048 }
	masked_count := if light { 256 } else { 1024 }
	cull_count := if light { 1024 } else { 8192 }
	particle_count := if light { 512 } else { 4096 }
	shadow_size := if light { u32(512) } else { u32(2048) }

	mut window := neomys.create_sdl_window('neomys performance audit', u32(frame_width), u32(frame_height))!
	defer {
		window.destroy()
	}
	// Immediate present removes vsync from the measurement. If the surface cannot provide it, the
	// renderer falls back to FIFO and the report says so.
	mut renderer := neomys.create_renderer_from_provider_with_options(&window, neomys.RendererOptions{
		present_mode: .immediate
	})!
	defer {
		renderer.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.03), 0.045, 0.085, 1.0]!
	})!
	caps := renderer.caps()
	present := if neomys.PresentMode.immediate in caps.present_modes {
		'immediate'
	} else {
		'fifo (vsync-capped)'
	}
	println('device: ${caps.device_name}; present: ${present}')

	// Build the shared scene once. The scenarios only change how these objects are drawn.
	mut b := Bench{}
	b.lit_cube = renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	b.white = renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	b.quad = renderer.upload_mesh(sprite_quad())!
	b.cube = renderer.upload_mesh(neomys.cube_mesh())!
	b.shadow = renderer.create_shadow_map(shadow_size)!
	b.cull_instances = grid_instances(cull_count)
	b.cull = renderer.create_cull_system(b.cube, b.cull_instances)!
	b.cull_pipeline = renderer.create_cull_pipeline()!
	b.particle_count = u32(particle_count)
	b.particle_pipeline = renderer.create_compute_pipeline()!
	b.particles = renderer.create_compute_buffer(b.particle_count)!
	defer {
		renderer.destroy_compute_buffer(mut b.particles) or {}
		renderer.destroy_compute_pipeline(mut b.particle_pipeline) or {}
		renderer.destroy_compute_pipeline(mut b.cull_pipeline) or {}
		renderer.destroy_cull_system(mut b.cull) or {}
		renderer.destroy_shadow_map(mut b.shadow) or {}
		renderer.destroy_mesh(mut b.cube) or {}
		renderer.destroy_mesh(mut b.quad) or {}
		renderer.destroy_texture(mut b.white) or {}
		renderer.destroy_lit_mesh(mut b.lit_cube) or {}
	}

	// One sun, ambient fill and fog keep every scenario visually comparable. The shadow map uses
	// the same light direction as the lit draws.
	frame_view.set_ambient([f32(0.20), 0.23, 0.30]!)
	frame_view.set_lights([neomys.directional_light([f32(-0.45), -0.8, -0.4]!, [
		f32(1.0),
		0.88,
		0.72,
	]!, 1.0)])!
	frame_view.set_alpha_cutoff(0.5)!
	frame_view.set_fog([f32(0.055), 0.075, 0.13]!, 0.002, 40.0)!

	eye := [f32(0.0), 26.0, 42.0]!
	target := [f32(0.0), 0.0, -32.0]!
	projection := neomys.mat4_perspective(f32(math.radians(60)), f32(frame_width) / f32(frame_height),
		0.1, 400.0)
	view := neomys.mat4_look_at(eye, target, [f32(0.0), 1.0, 0.0]!)
	b.view_projection = neomys.mat4_mul(projection, view)
	shadow_view := neomys.mat4_look_at([f32(44.0), 62.0, 52.0]!, target, [f32(0.0), 1.0, 0.0]!)
	shadow_projection := neomys.mat4_perspective(f32(math.radians(70)), 1.0, 0.5, 260.0)
	b.shadow_projection = neomys.mat4_mul(shadow_projection, shadow_view)
	b.clear = [f32(0.03), 0.045, 0.085, 1.0]!

	// Lay out lit cubes, masked cards, culling instances and sprites in separate grids. Each
	// scenario gets enough objects to make its narrow path measurable.
	mut instances := []neomys.Instance{cap: instance_count}
	for i in 0 .. instance_count {
		col := i % 32
		row := (i / 32) % 32
		layer := i / 1024
		x := (f32(col) - 15.5) * 3.1
		y := f32(layer) * 2.6
		z := (f32(row) - 15.5) * 3.1 - 24.0
		instances << neomys.Instance{
			transform: neomys.mat4_translate(x, y, z)
			tint:      [f32(1.0), 0.88, 0.72, 1.0]!
		}
	}
	b.lit_instances = instances
	mut masked := []neomys.Instance{cap: masked_count}
	for i in 0 .. masked_count {
		col := i % 32
		row := (i / 32) % 32
		masked << neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate((f32(col) - 15.5) * 3.1, 0.9,
				(f32(row) - 15.5) * 3.1 - 24.0), neomys.mat4_scale(0.9, 0.9, 0.9))
			tint:      [f32(0.55), 0.92, 0.76, 1.0]!
		}
	}
	b.masked_instances = masked
	b.casters = [
		neomys.ShadowCaster{
			mesh:      b.lit_cube
			instances: b.lit_instances
		},
	]
	// The sprite grid covers the screen with small quads so the overlay batch is the bottleneck.
	mut sprites := []neomys.SpriteInstance{cap: 4096}
	for i in 0 .. 4096 {
		col := i % 64
		row := (i / 64) % 64
		x := f32(col) * 18.0
		y := f32(row) * 10.0 + 40.0
		sprites << neomys.SpriteInstance{
			transform: neomys.mat4_mul(neomys.mat4_translate(x, y, 0.0),
				neomys.mat4_scale(8.0, 8.0, 1.0))
			tint:      [f32(0.30) + 0.65 * f32(col % 7) / 6.0, 0.66 + 0.26 * f32(row % 5) / 4.0,
				1.0 - 0.28 * f32(col % 5) / 4.0, 1.0]!
			uv:        [f32(0.0), 0.0, 1.0, 1.0]!
		}
	}
	b.sprites = sprites

	println(memory_line(renderer, 'before'))
	println('')
	println('${pad('scenario', 24)} ${pad('draws', 6)} ${pad('inst', 5)} ${pad('fps', 6)}  ${pad('frame avg/p95', 14)}  ${pad('cpu avg/p95', 13)}  gpu avg/p95  prep avg/max')

	// Run every scenario in a fixed order. Each row comes from the same renderer and frame view,
	// so changes in the numbers come from the draw path rather than from a new scene.
	mut rows := []Row{}
	for scenario in [Scenario.instanced, .individual, .masked, .shadowed, .sprites, .culled,
		.culled_sync, .compute] {
		row := measure(mut renderer, mut frame_view, mut b, scenario, warmup, frames)!
		rows << row
		println('${pad(row.name, 24)} ${pad('${row.draws}', 6)} ${pad('${row.instances}', 5)} ${pad('${row.fps:.0f}', 6)}  ${fmt_ms(row.frame_avg)}/${fmt_ms(row.frame_p95)}  ${fmt_ms(row.cpu_avg)}/${fmt_ms(row.cpu_p95)}  ${fmt_ms(row.gpu_avg)}/${fmt_ms(row.gpu_p95)}  ${fmt_ms(row.prep_avg)}/${fmt_ms(row.prep_max)}')
	}
	// Streaming is separate from frame timing: it measures how many ticks a batch of assets needs
	// and how long each tick blocks the CPU.
	audit_streaming(mut renderer, light)!
	println('')
	println(memory_line(renderer, 'after '))

	m := renderer.metrics()
	if m.memory.total_allocations - m.memory.freed_allocations != u64(m.memory.live_allocations) {
		return error('device memory accounting is unbalanced')
	}
	for row in rows {
		if row.fps <= 0 || row.frame_avg <= 0 {
			return error('${row.name} recorded no frame timing')
		}
	}
	println('ok: ${rows.len} scenarios x ${frames} frames audited')
}

// A cube grid centred on the origin, used by the culling scenario.
fn grid_instances(count int) []neomys.Instance {
	mut out := []neomys.Instance{cap: count}
	// Spread the instances over a 20x20x20-ish grid so many fall outside the view frustum.
	for i in 0 .. count {
		x := f32(i % 20) - 9.5
		y := f32((i / 20) % 20) - 9.5
		z := f32(i / 400) - 9.5
		out << neomys.Instance{
			transform: neomys.mat4_mul(neomys.mat4_translate(x * 3.0, y * 3.0, z * 3.0),
				neomys.mat4_scale(0.8, 0.8, 0.8))
			tint:      [f32(0.5) + 0.5 * f32(i % 7) / 6.0, 0.70 + 0.25 * f32(i % 5) / 4.0,
				0.85 - 0.20 * f32(i % 3) / 2.0, 1.0]!
		}
	}
	return out
}

// Streaming is measured on its own: bytes that cross the transfer path are not tied to a frame, and
// the point is the per-tick CPU cost and how many ticks a batch of assets needs.
fn audit_streaming(mut r neomys.Renderer, light bool) ! {
	jobs := if light { 8 } else { 32 }
	r.set_stream_budget(256 * 1024)!
	for _ in 0 .. jobs {
		r.stream_mesh(neomys.cube_mesh())!
	}
	started := time.now()
	mut ticks := 0
	mut batches := 0
	mut peak := f32(0)
	for ticks < 10000 {
		tick_start := time.now()
		tick := r.stream_tick()!
		elapsed := f32(time.since(tick_start).microseconds()) / 1000.0
		if elapsed > peak {
			peak = elapsed
		}
		if tick.submitted > 0 {
			batches++
		}
		ticks++
		for _ in 0 .. tick.completed {
			if item := r.pop_streamed_mesh() {
				mut handle := item.handle
				r.destroy_mesh(mut handle)!
			}
		}
		if r.stream_stats().queued == 0 && r.stream_idle() {
			break
		}
	}
	if item := r.pop_streamed_mesh() {
		mut handle := item.handle
		r.destroy_mesh(mut handle)!
	}
	total := f32(time.since(started).microseconds()) / 1000.0
	stats := r.stream_stats()
	println('streaming: ${jobs} meshes in ${batches} batch(es), ${total:.2f} ms wall, ${total / f32(if ticks > 0 {
		ticks
	} else {
		1
	}):.3f} ms/tick, peak ${peak:.3f} ms, ${stats.bytes_uploaded} bytes uploaded')
}

// sprite_quad is a unit quad with a full white texture. Sprite scaling and placement come from each
// SpriteInstance, so the mesh itself stays simple.
fn sprite_quad() neomys.Mesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(0.0), 0.0, 0.0]!
				color: white
				uv:    [f32(0.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(1.0), 0.0, 0.0]!
				color: white
				uv:    [f32(1.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(1.0), 1.0, 0.0]!
				color: white
				uv:    [f32(1.0), 1.0]!
			},
			neomys.Vertex{
				pos:   [f32(0.0), 1.0, 0.0]!
				color: white
				uv:    [f32(0.0), 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 2, 3, 0]
	}
}
