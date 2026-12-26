module neomys

import time
import neomys.vulkan

// Budget used to count slow frames when the application does not set one. The default is one frame
// at 60 Hz.
pub const default_frame_budget_ms = f32(16.6667)

// The rolling window keeps four seconds of history at 60 Hz; percentiles describe recent behaviour
// rather than a whole session. total_* counters are cumulative.
const frame_window_size = 240

// FrameTiming is a snapshot of the renderer's built-in frame meter. Every presented window frame and
// every offscreen target frame feeds it:
//   * fps is the uncapped rate implied by the frame's own work - the larger of the CPU record time and
//     the GPU time - so an example paced to 60 Hz still reports the headroom it has;
//   * presented_fps, avg_ms and the percentiles come from the interval between frame starts, so they
//     include pacing and present waiting and describe what the display actually shows;
//   * cpu_* is the time spent building and recording the frame, before submit/present;
//   * gpu_* is the previous frame's timestamp pair when the device supports timestamps.
pub struct FrameTiming {
pub:
	budget_ms         f32
	frames            int
	fps               f32
	presented_fps     f32
	cost_avg_ms       f32
	cost_p95_ms       f32
	avg_ms            f32
	min_ms            f32
	max_ms            f32
	p50_ms            f32
	p95_ms            f32
	p99_ms            f32
	cpu_avg_ms        f32
	cpu_p95_ms        f32
	gpu_avg_ms        f32
	gpu_p95_ms        f32
	gpu_available     bool
	slow_frames       int
	total_frames      u64
	total_slow_frames u64
}

struct FrameMeter {
mut:
	budget_ms    f32 = default_frame_budget_ms
	intervals    [frame_window_size]f32
	costs        [frame_window_size]f32
	cpu          [frame_window_size]f32
	gpu          [frame_window_size]f32
	head         int
	count        int
	last_begin   time.Time
	begin_valid  bool
	pending_cpu  f32
	pending_gpu  f32 = -1
	total_frames u64
	total_slow   u64
}

// frame_cost is what a frame cost to render, without pacing or present waiting: the larger of the CPU
// record time and the GPU time. When neither is available it falls back to the measured interval, so a
// meter never reports a cost of zero.
fn frame_cost(cpu f32, gpu f32, interval f32) f32 {
	mut cost := cpu
	if gpu > cost {
		cost = gpu
	}
	if cost <= 0 {
		cost = interval
	}
	return cost
}

// Records the start of a frame. The interval since the previous start is the presented cadence; the
// work cost stored beside it, and the CPU/GPU values, belong to the frame that just finished.
fn (mut m FrameMeter) begin() {
	now := time.now()
	if m.begin_valid {
		interval := f32(time.since(m.last_begin).microseconds()) / 1000.0
		cost := frame_cost(m.pending_cpu, m.pending_gpu, interval)
		m.intervals[m.head] = interval
		m.costs[m.head] = cost
		m.cpu[m.head] = m.pending_cpu
		m.gpu[m.head] = m.pending_gpu
		m.head = (m.head + 1) % frame_window_size
		if m.count < frame_window_size {
			m.count++
		}
		m.total_frames++
		if cost > m.budget_ms {
			m.total_slow++
		}
	}
	m.last_begin = now
	m.begin_valid = true
	m.pending_cpu = 0
	m.pending_gpu = -1
}

// Called once the frame's commands are recorded, before submit and present waiting.
fn (mut m FrameMeter) record_cpu() {
	if !m.begin_valid {
		return
	}
	m.pending_cpu = f32(time.since(m.last_begin).microseconds()) / 1000.0
}

// Records the GPU time of the frame that just finished, read from its timestamp pair. The meter
// stores it with that frame's CPU time and interval.
fn (mut m FrameMeter) record_gpu(ms f32) {
	m.pending_gpu = ms
}

// Clears the rolling window, pending samples and cumulative counters. Use it between benchmark
// phases so warm-up frames do not affect the reported percentiles.
fn (mut m FrameMeter) reset() {
	m.head = 0
	m.count = 0
	m.begin_valid = false
	m.pending_cpu = 0
	m.pending_gpu = -1
	m.total_frames = 0
	m.total_slow = 0
}

// Returns the sample at `fraction` of a sorted slice, clamped to the last index. It backs the p50,
// p95 and p99 fields in FrameTiming.
fn percentile_f32(sorted []f32, fraction f32) f32 {
	if sorted.len == 0 {
		return 0
	}
	mut index := int(f32(sorted.len) * fraction)
	if index >= sorted.len {
		index = sorted.len - 1
	}
	if index < 0 {
		index = 0
	}
	return sorted[index]
}

// Returns the arithmetic mean of a slice, or zero for an empty slice. It is used for the average
// CPU and GPU times in FrameTiming.
fn mean_f32(values []f32) f32 {
	if values.len == 0 {
		return 0
	}
	mut total := f32(0)
	for value in values {
		total += value
	}
	return total / f32(values.len)
}

// Builds a FrameTiming snapshot from the rolling window: cadence, cost, CPU/GPU percentiles and
// slow-frame counts. `frame_timing` and `metrics` call it.
fn (m &FrameMeter) snapshot() FrameTiming {
	if m.count == 0 {
		return FrameTiming{
			budget_ms: m.budget_ms
		}
	}
	mut intervals := []f32{cap: m.count}
	mut costs := []f32{cap: m.count}
	mut cpu := []f32{cap: m.count}
	mut gpu := []f32{cap: m.count}
	mut total := f32(0)
	mut slow := 0
	for i in 0 .. m.count {
		interval := m.intervals[i]
		cost := m.costs[i]
		intervals << interval
		costs << cost
		total += interval
		if cost > m.budget_ms {
			slow++
		}
		if m.cpu[i] > 0 {
			cpu << m.cpu[i]
		}
		if m.gpu[i] >= 0 {
			gpu << m.gpu[i]
		}
	}
	intervals.sort()
	costs.sort()
	cpu.sort()
	gpu.sort()
	avg := total / f32(m.count)
	cost_avg := mean_f32(costs)
	return FrameTiming{
		budget_ms:         m.budget_ms
		frames:            m.count
		fps:               if cost_avg > 0 { 1000.0 / cost_avg } else { 0 }
		presented_fps:     if avg > 0 { 1000.0 / avg } else { 0 }
		cost_avg_ms:       cost_avg
		cost_p95_ms:       percentile_f32(costs, 0.95)
		avg_ms:            avg
		min_ms:            intervals[0]
		max_ms:            intervals[intervals.len - 1]
		p50_ms:            percentile_f32(intervals, 0.50)
		p95_ms:            percentile_f32(intervals, 0.95)
		p99_ms:            percentile_f32(intervals, 0.99)
		cpu_avg_ms:        mean_f32(cpu)
		cpu_p95_ms:        percentile_f32(cpu, 0.95)
		gpu_avg_ms:        mean_f32(gpu)
		gpu_p95_ms:        percentile_f32(gpu, 0.95)
		gpu_available:     gpu.len > 0
		slow_frames:       slow
		total_frames:      m.total_frames
		total_slow_frames: m.total_slow
	}
}

// DeviceMemoryStats describes every VkDeviceMemory allocation the renderer has made. The renderer
// funnels all of its device allocations (swapchain images, depth buffers, textures, render targets,
// shadow maps, buffer blocks) through GpuDevice.allocate_memory, so these counters cover the real
// footprint and a leak shows up as live_allocations/live_bytes that never fall back.
pub struct DeviceMemoryStats {
pub:
	live_allocations  int
	live_bytes        u64
	peak_allocations  int
	peak_bytes        u64
	total_allocations u64
	total_bytes       u64
	freed_allocations u64
}

struct DeviceMemoryTracker {
mut:
	live              map[u64]u64
	live_bytes        u64
	peak_allocations  int
	peak_bytes        u64
	total_allocations u64
	total_bytes       u64
	freed_allocations u64
}

// Allocates the tracker that records live and peak device-memory use. GpuDevice creates one so
// memory_stats can report the real footprint.
fn new_device_memory_tracker() &DeviceMemoryTracker {
	return &DeviceMemoryTracker{}
}

// allocate_memory is the only device-memory allocation path inside neomys. It records the handle and
// size so free_memory can account for it without callers passing the size around.
fn (d &GpuDevice) allocate_memory(size u64, memory_type_index u32) !vulkan.DeviceMemory {
	allocate := vulkan.MemoryAllocateInfo{
		s_type:            .memory_allocate_info
		allocation_size:   size
		memory_type_index: memory_type_index
	}
	mut memory := vulkan.DeviceMemory(0)
	if vulkan.allocate_memory(d.handle, &allocate, unsafe { nil }, &memory) != .success {
		return error('vkAllocateMemory failed')
	}
	if d.memory_tracker != unsafe { nil } {
		mut tracker := unsafe { &DeviceMemoryTracker(d.memory_tracker) }
		tracker.live[memory] = size
		tracker.live_bytes += size
		tracker.total_allocations++
		tracker.total_bytes += size
		if tracker.live.len > tracker.peak_allocations {
			tracker.peak_allocations = tracker.live.len
		}
		if tracker.live_bytes > tracker.peak_bytes {
			tracker.peak_bytes = tracker.live_bytes
		}
	}
	return memory
}

// Frees a device allocation and removes it from the live tracker. This is the only free path, so the
// tracker stays accurate and leaks show as live bytes.
fn (d &GpuDevice) free_memory(memory vulkan.DeviceMemory) {
	if memory == vulkan.DeviceMemory(0) {
		return
	}
	if d.memory_tracker != unsafe { nil } {
		mut tracker := unsafe { &DeviceMemoryTracker(d.memory_tracker) }
		if size := tracker.live[memory] {
			tracker.live.delete(memory)
			if tracker.live_bytes >= size {
				tracker.live_bytes -= size
			} else {
				tracker.live_bytes = 0
			}
			tracker.freed_allocations++
		}
	}
	vulkan.free_memory(d.handle, memory, unsafe { nil })
}

// Returns a snapshot of device-memory counters: live, peak, total and freed allocations. A missing
// tracker reports an all-zero snapshot instead of failing.
fn (d &GpuDevice) memory_stats() DeviceMemoryStats {
	if d.memory_tracker == unsafe { nil } {
		return DeviceMemoryStats{}
	}
	tracker := unsafe { &DeviceMemoryTracker(d.memory_tracker) }
	return DeviceMemoryStats{
		live_allocations:  tracker.live.len
		live_bytes:        tracker.live_bytes
		peak_allocations:  tracker.peak_allocations
		peak_bytes:        tracker.peak_bytes
		total_allocations: tracker.total_allocations
		total_bytes:       tracker.total_bytes
		freed_allocations: tracker.freed_allocations
	}
}

// Everything the renderer knows about where time and memory went. HUDs and automated benchmarks can
// read one struct instead of each subsystem separately.
pub struct RendererMetrics {
pub:
	timing           FrameTiming
	memory           DeviceMemoryStats
	buffers          BufferAllocatorStats
	staging          StagingStats
	frame            FrameStats
	resources        int
	deferred_buffers int
	stream_enqueued  int
	stream_completed int
	stream_cancelled int
	stream_bytes     u64
	// custom holds the numbers the application reports with set_metric/add_metric, sorted by name.
	custom []CustomMetric
}

// A developer-defined number carried alongside the renderer's own metrics. Use counters for events
// (draws skipped, chunks loaded) and gauges for current state (visible units, queued jobs).
pub struct CustomMetric {
pub:
	name  string
	value f64
}

// Records a named value. It replaces any value with the same name, so a gauge can be set every frame.
pub fn (mut r Renderer) set_metric(name string, value f64) {
	r.custom_metrics[name] = value
}

// Adds to a named counter, creating it at zero first. Use this for events that accumulate.
pub fn (mut r Renderer) add_metric(name string, delta f64) {
	r.custom_metrics[name] = (r.custom_metrics[name] or { f64(0) }) + delta
}

// Returns the current value of one custom metric, or zero when it has never been set.
pub fn (r &Renderer) metric(name string) f64 {
	return r.custom_metrics[name] or { f64(0) }
}

// Copies the renderer's custom metrics sorted by name. RendererMetrics uses it so callers get a
// stable, easy-to-display list.
fn (r &Renderer) custom_metric_list() []CustomMetric {
	mut names := r.custom_metrics.keys()
	names.sort()
	mut out := []CustomMetric{cap: names.len}
	for name in names {
		out << CustomMetric{
			name:  name
			value: r.custom_metrics[name]
		}
	}
	return out
}

// Returns the renderer's frame meter snapshot: cadence, cost, CPU/GPU percentiles and slow-frame
// counts. Use it for HUDs and benchmark reports.
pub fn (r &Renderer) frame_timing() FrameTiming {
	return r.frame_meter.snapshot()
}

// Sets the threshold that counts a frame as slow. It does not pace or cap the frame rate; use
// RendererOptions.target_fps or set_target_fps for that. The default is 16.67 ms.
pub fn (mut r Renderer) set_slow_frame_threshold(ms f32) ! {
	if ms <= 0 {
		return error('set_slow_frame_threshold needs a positive millisecond value')
	}
	r.frame_meter.budget_ms = ms
}

// Kept for existing callers. Prefer set_slow_frame_threshold, which says what the number does.
pub fn (mut r Renderer) set_frame_budget(ms f32) ! {
	return r.set_slow_frame_threshold(ms)
}

// Clears the rolling window and cumulative counters. Benchmarks call this between phases so a fast
// phase is not hidden by a slow warm-up.
pub fn (mut r Renderer) reset_frame_timing() {
	r.frame_meter.reset()
}

// Returns device-memory allocation counters for this renderer. Live bytes that never fall back show a
// leak; peak bytes show the high-water mark.
pub fn (r &Renderer) memory_stats() DeviceMemoryStats {
	return r.device.memory_stats()
}

// Collects timing, device memory, buffer and staging stats, frame counters, stream counters and
// custom metrics into one struct. Use it for a HUD or a single benchmark report.
pub fn (r &Renderer) metrics() RendererMetrics {
	return RendererMetrics{
		timing:           r.frame_meter.snapshot()
		memory:           r.memory_stats()
		buffers:          r.buffer_allocator_stats()
		staging:          r.staging.stats()
		frame:            r.frame_stats
		resources:        r.resources.count()
		deferred_buffers: r.device.retired_buffers.len
		stream_enqueued:  r.stream_enqueued
		stream_completed: r.stream_completed
		stream_cancelled: r.stream_cancelled
		stream_bytes:     r.stream_bytes
		custom:           r.custom_metric_list()
	}
}
