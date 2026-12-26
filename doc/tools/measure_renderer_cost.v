module main

import neomys
import time

// Measures what one more headless renderer costs, for outlines/neomys/review/05-api-versatility.md §5.2.
//
// Three runs of one and four simultaneous renderers, reporting wall-clock creation time and the live
// device memory that renderer.memory_stats() tracks. It excludes window/swapchain memory and CPU-side
// allocations, so a windowed editor pays more than this number. Run from neomys/:
//
//   v -o /tmp/neomys_renderer_cost doc/tools/measure_renderer_cost.v && /tmp/neomys_renderer_cost
fn main() {
	for count in [1, 4] {
		for _ in 0 .. 3 {
			mut renderers := []neomys.Renderer{cap: count}
			start := time.now()
			for _ in 0 .. count {
				renderers << neomys.create_headless_renderer()!
			}
			elapsed := time.since(start).milliseconds()
			mut live := u64(0)
			mut allocations := 0
			for renderer in renderers {
				stats := renderer.memory_stats()
				live += stats.live_bytes
				allocations += stats.live_allocations
			}
			println('${count} renderers: ${elapsed} ms, ${live} live device bytes, ${allocations} allocations, ${live / u64(count)} per renderer')
			for mut renderer in renderers {
				renderer.destroy()
			}
		}
	}
}
