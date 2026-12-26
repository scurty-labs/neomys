module main

import neomys

// Built-in metrics coverage: frame timing/FPS from offscreen frames, device-memory accounting and the
// buffer/staging counters. Allocation tracking has to be symmetric: every allocation the renderer
// makes must be matched by a free, so live_allocations falls back when a resource is destroyed.

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn check_memory_balance(stats neomys.DeviceMemoryStats) ! {
	if stats.total_allocations - stats.freed_allocations != u64(stats.live_allocations) {
		return error('device memory accounting is unbalanced: ${stats.total_allocations} allocated, ${stats.freed_allocations} freed, ${stats.live_allocations} live')
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	base := renderer.memory_stats()
	if base.live_allocations == 0 || base.live_bytes == 0 {
		return error('renderer reported no device memory after creation')
	}
	check_memory_balance(base)!

	mut target := renderer.create_render_target(64, 64)!
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.05), 0.07, 0.1, 1.0]!
	})!
	mut texture := renderer.create_texture(32, 32, []u8{len: 32 * 32 * 4, init: u8(200)})!
	mut mesh := renderer.upload_mesh(neomys.cube_mesh())!

	with_resources := renderer.memory_stats()
	if with_resources.live_bytes <= base.live_bytes {
		return error('creating resources did not increase live device memory')
	}
	if with_resources.live_allocations <= base.live_allocations {
		return error('creating resources did not increase the allocation count')
	}
	check_memory_balance(with_resources)!

	// Six offscreen frames produce five complete intervals.
	for _ in 0 .. 6 {
		renderer.begin_view(mut view)!
		renderer.end_view(mut view)!
	}
	timing := renderer.frame_timing()
	if timing.frames != 5 {
		return error('frame timing recorded ${timing.frames} intervals, want 5')
	}
	if timing.fps <= 0 || timing.avg_ms <= 0 {
		return error('frame timing did not report fps/avg time')
	}
	if timing.presented_fps <= 0 {
		return error('frame timing did not report the presented rate')
	}
	if timing.cost_avg_ms <= 0 || timing.cost_p95_ms <= 0 {
		return error('frame timing did not report the frame work cost')
	}
	if timing.min_ms > timing.p50_ms || timing.p50_ms > timing.p95_ms || timing.p95_ms > timing.max_ms {
		return error('frame time percentiles are unordered')
	}

	// Custom metrics are application numbers, sorted by name in the snapshot.
	renderer.set_metric('zombies', 12.5)
	renderer.set_metric('ammo', 30)
	renderer.add_metric('ammo', -4)
	renderer.add_metric('kills', 3)
	if renderer.metric('ammo') != 26 || renderer.metric('kills') != 3 || renderer.metric('missing') != 0 {
		return error('custom metrics did not keep the values that were set')
	}
	custom := renderer.metrics().custom
	if custom.len != 3 || custom[0].name != 'ammo' || custom[1].name != 'kills'
		|| custom[2].name != 'zombies' {
		return error('custom metrics are not sorted by name: ${custom}')
	}
	if custom[2].value != 12.5 {
		return error('custom metric zombies is ${custom[2].value}, want 12.5')
	}

	// A threshold smaller than any real frame makes every measured interval count as slow.
	renderer.set_slow_frame_threshold(0.001)!
	renderer.reset_frame_timing()
	for _ in 0 .. 3 {
		renderer.begin_view(mut view)!
		renderer.end_view(mut view)!
	}
	budgeted := renderer.frame_timing()
	if budgeted.slow_frames == 0 || budgeted.total_slow_frames == 0 {
		return error('frames over the budget were not counted')
	}

	counters := renderer.metrics()
	if counters.resources == 0 {
		return error('metrics reported no live resources')
	}
	if counters.buffers.allocations == 0 || counters.buffers.block_bytes == 0 {
		return error('buffer allocator counters are empty')
	}
	if counters.staging.allocations == 0 {
		return error('staging counters are empty after uploads')
	}

	// Releasing resources has to give their device memory back.
	renderer.destroy_mesh(mut mesh)!
	renderer.destroy_texture(mut texture)!
	renderer.destroy_render_target(mut target)!
	after := renderer.memory_stats()
	check_memory_balance(after)!
	if after.live_bytes >= with_resources.live_bytes {
		return error('destroying resources did not release device memory')
	}
	if after.live_allocations >= with_resources.live_allocations {
		return error('destroying resources did not release allocations')
	}
	println('ok: ${timing.frames} timed frames at ${timing.fps:.0f} FPS uncapped (${timing.presented_fps:.0f} presented), ${base.live_bytes} bytes tracked, ${after.live_allocations} live allocations after release')
}
