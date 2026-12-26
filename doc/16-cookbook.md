# 16 — Cookbook

> **What it is.** Recipes that combine chapters. Each one is a problem, the approach, the code, and
> what to check. They are intentionally small; the full example in each linked chapter shows the
> polished version.

## 1. Pick a point on the ground with a click

**Problem:** turn a click into a world position on the y = 0 plane, with no inverse matrix in the
library.

**Approach:** build the camera basis and a ray by hand. `mat4_look_at` already defines the same
basis; repeat it in three small vector helpers.

```v
fn sub(a [3]f32, b [3]f32) [3]f32 {
	return [a[0] - b[0], a[1] - b[1], a[2] - b[2]]!
}

fn add(a [3]f32, b [3]f32) [3]f32 {
	return [a[0] + b[0], a[1] + b[1], a[2] + b[2]]!
}

fn mul(a [3]f32, s f32) [3]f32 {
	return [a[0] * s, a[1] * s, a[2] * s]!
}

fn cross(a [3]f32, b [3]f32) [3]f32 {
	return [
		a[1] * b[2] - a[2] * b[1],
		a[2] * b[0] - a[0] * b[2],
		a[0] * b[1] - a[1] * b[0],
	]!
}

fn normalize(a [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(a[0] * a[0] + a[1] * a[1] + a[2] * a[2])))
	if length < 0.000001 {
		return [f32(0), 0, 0]!
	}
	return mul(a, 1.0 / length)
}

// Returns the point where the ray through (px, py) meets y = 0.
fn pick_ground(camera neomys.Camera, aspect f32, px int, py int, width int, height int) ?[3]f32 {
	forward := normalize(sub(camera.target, camera.eye))
	right := normalize(cross(forward, camera.up))
	up := cross(right, forward)
	tan_half := f32(math.tan(f64(camera.fov_y) * 0.5))
	ndc_x := (f32(px) / f32(width)) * 2.0 - 1.0
	ndc_y := 1.0 - (f32(py) / f32(height)) * 2.0
	dir := normalize(add(forward,
		add(mul(right, ndc_x * tan_half * aspect), mul(up, ndc_y * tan_half))))
	if f32(math.abs(f64(dir[1]))) < 0.0001 {
		return none   // ray parallel to the plane
	}
	distance := -camera.eye[1] / dir[1]
	if distance <= 0.0 {
		return none   // plane is behind the camera
	}
	return add(camera.eye, mul(dir, distance))
}
```

In the frame loop, after `window.poll()`:

```v
if click := window.take_click() {
	if hit := pick_ground(camera, aspect, click[0], click[1], int(renderer.width),
		int(renderer.height)) {
		markers << neomys.Instance{
			transform: neomys.mat4_translate(hit[0], 0.4, hit[2])
			tint:      [f32(1.0), 0.5, 0.3, 1.0]!
		}
		println('marker at ${hit[0]:.2f}, ${hit[2]:.2f}')
	}
}
```

**Check:** clicks near the horizon should return `none`; clicks above the horizon should be
rejected by `distance <= 0`. `shrew/neomys/examples/rendering/picking.v` is the same idea in a complete program.

## 2. Fixed-timestep simulation with smooth rendering

**Problem:** physics or game logic wants a fixed 60 Hz tick, but rendering runs at monitor rate.

**Approach:** accumulate real time, step in fixed chunks, interpolate render state by the leftover
fraction.

```v
const tick = f32(1.0 / 60.0)

mut accumulator := f32(0)
mut previous_position := [f32(0.0), 0.0, 0.0]!
mut position := [f32(0.0), 0.0, 0.0]!
mut velocity := [f32(2.5), 0.0, 1.0]!

// in the loop:
now := time.now()
dt := math.min(f32(time.since(last).microseconds()) / 1_000_000.0, 0.25)  // clamp tab-out
last = now
accumulator += dt
for accumulator >= tick {
	previous_position = position
	position = [
		position[0] + velocity[0] * tick,
		position[1],
		position[2] + velocity[2] * tick,
	]!
	accumulator -= tick
}
alpha := accumulator / tick
render_position := [
	previous_position[0] + (position[0] - previous_position[0]) * alpha,
	0.0,
	previous_position[2] + (position[2] - previous_position[2]) * alpha,
]!
```

Draw the object at `render_position`, not `position`. No interpolation is needed for anything that
does not move, and the clamp prevents a 5-second stall from running 300 simulation steps at once.

**Check:** at 30 fps you get two ticks per frame; at 144 fps some frames run zero ticks and just
interpolate.

## 3. A loading screen the streamer drives

**Problem:** you queued a scene with `stream_mesh`, but the first frame should show progress, not a
frozen window.

**Approach:** tick the streamer outside the frame, drain completions, draw a bar from
`stream_stats().progress()`, and start the scene when `stream_idle()` is true.

```v
// frame_view: the window view, created once after the renderer.
mut loaded := 0
while !renderer.stream_idle() {
	if !window.poll() {
		break
	}
	renderer.stream_tick()!
	for {
		mut entry := renderer.pop_streamed_mesh() or { break }
		renderer.destroy_mesh(mut entry.handle) or {}
		loaded++
	}
	if window.width == 0 || window.height == 0 {
		time.sleep(16 * time.millisecond)
		continue
	}
	if window.take_resize() {
		renderer.resize(window.width, window.height)!
	}
	stats := renderer.stream_stats()
	progress := stats.progress()
	if !renderer.begin_view(mut frame_view)! {
		continue
	}
	bar_width := 520.0
	renderer.draw_rect(40, f32(renderer.height) * 0.5, bar_width, 18,
		[f32(0.12), 0.14, 0.18, 1.0]!)!
	renderer.draw_rect(40, f32(renderer.height) * 0.5, bar_width * progress, 18,
		[f32(0.35), 0.75, 0.95, 1.0]!)!
	font.draw_text(mut renderer, 40, f32(renderer.height) * 0.5 - 34, 2.0,
		'LOADING ${int(progress * 100)}%  ${loaded}/${stats.total}', [f32(0.9), 0.95, 1.0, 1.0]!)!
	renderer.end_view(mut frame_view)!
}
```

**Check:** the bar reaches 100% exactly when `stream_idle()` flips; `saturated` ticks mean the bar
stalls momentarily while transfer slots drain, which is expected.

## 4. Render, occlude, then present

**Problem:** the scene needs SSAO, but the window pass cannot post-process itself.

**Approach:** draw the scene into a single-sample target, `record_ssao` into it (GPU only), present
the target's colour as a fullscreen textured rect.

```v
mut target := renderer.create_render_target(1280, 720)!
defer {
	renderer.destroy_render_target(mut target) or {}
}
ssao_pipeline := renderer.create_ssao_pipeline(target)!
defer {
	renderer.destroy_custom_pipeline(mut ssao_pipeline) or {}
}
mut quad := renderer.upload_mesh(neomys.Mesh{
	vertices: [
		neomys.Vertex{ pos: [f32(-1), -1, 0]!, color: [f32(1), 1, 1, 1]!,
			uv: [f32(0.0), 0.0]! },
		neomys.Vertex{ pos: [f32(1), -1, 0]!, color: [f32(1), 1, 1, 1]!,
			uv: [f32(1.0), 0.0]! },
		neomys.Vertex{ pos: [f32(1), 1, 0]!, color: [f32(1), 1, 1, 1]!,
			uv: [f32(1.0), 1.0]! },
		neomys.Vertex{ pos: [f32(-1), 1, 0]!, color: [f32(1), 1, 1, 1]!,
			uv: [f32(0.0), 1.0]! },
	]
	indices: [u32(0), 1, 2, 2, 3, 0]
})!

// Per frame, target first. target_view and frame_view are created once with
// create_target_view(target, neomys.ViewDesc{ readback: false }) and create_window_view(...).
target_view.clear = [f32(0.05), 0.06, 0.08, 1.0]!
renderer.begin_view(mut target_view)!
renderer.draw_lit_instanced_handle(tree, vp, trees)!
renderer.end_view(mut target_view)!
renderer.record_ssao(mut target, &quad, ssao_pipeline,
	neomys.SsaoSettings{ radius: 0.5, bias: 0.02, intensity: 0.9 },
	f32(math.tan(math.radians(27.5))), 1280.0 / 720.0, 0.1, 120.0)!

// Then the window, showing the composited target:
if !renderer.begin_view(mut frame_view)! {
	continue
}
renderer.set_texture(&target.texture)!
renderer.draw_rect(0, 0, f32(renderer.width), f32(renderer.height),
	[f32(1.0), 1.0, 1.0, 1.0]!)!
renderer.end_view(mut frame_view)!
```

**Check:** `apply_ssao` requires a single-sample target; `create_render_target_samples(..., 4)`
fails the pipeline creation. The quad's winding is irrelevant (the SSAO pipeline disables culling),
but its UVs must be 0..1.

## 5. A shadowed instanced scene without per-frame uploads

**Problem:** many lit trees, one shadow map, no re-uploading geometry or transforms every frame.

**Approach:** upload each mesh once, keep instances in a slice, render the shadow map from the light
before `begin_view`, then one instanced lit draw. `render_shadow_map_batch` puts several meshes in
the same map.

```v
// setup: frame_view is the window view created once after the renderer
mut trunk := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
mut canopy := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
mut shadow := renderer.create_shadow_map(2048)!
frame_view.set_light([f32(-0.35), -1.0, -0.25]!, [f32(1.0), 0.93, 0.8]!)!
frame_view.set_shadow_options(0.00002, 0.04, 0.7)!

// per frame, before begin_view
light_projection := neomys.mat4_perspective(f32(math.radians(60)), 1.0, 0.1, 60.0)
light_view := neomys.mat4_look_at([f32(-6.0), 14.0, -4.0]!, [f32(0.0), 0.0, 0.0]!,
	[f32(0.0), 1.0, 0.0]!)
light_vp := neomys.mat4_mul(light_projection, light_view)
renderer.render_shadow_map_batch(mut frame_view, mut shadow, light_vp, [
	neomys.ShadowCaster{ mesh: trunk, instances: trunks },
	neomys.ShadowCaster{ mesh: canopy, instances: canopies },
])!
renderer.use_shadow_map(mut frame_view, shadow)!

if !renderer.begin_view(mut frame_view)! {
	continue
}
renderer.draw_lit_instanced_handle(trunk, vp, trunks)!
renderer.draw_lit_instanced_handle(canopy, vp, canopies)!
renderer.end_view(mut frame_view)!
```

**Check:** `use_shadow_map` must run every frame, after the shadow submission and before the lit
draws. If shadows lag one frame behind a moving light, that is expected: the map is sampled from
the previous submission.

## 6. Resize without stale pipelines

**Problem:** custom pipelines and targets outlive a window resize, and a pipeline built for the old
render pass errors after it.

**Approach:** treat resize as a rebuild event. `create_material_pipeline` below stands for your own
builder from [chapter 08](08-custom-pipelines.md).

```v
if window.take_resize() {
	renderer.resize(window.width, window.height)!
	// The old pipeline references the old render pass: free it before building the replacement.
	renderer.destroy_custom_pipeline(mut pipeline) or {}
	pipeline = create_material_pipeline(mut renderer)!
	// Targets keep their size; recreate them only if you want them window-sized.
}
```

**Check:** resize twice quickly; the second rebuild must use the pass from the latest
`renderer.resize`. Meshes, textures and shadow maps survive.

## Where to go next

* Every system chapter ends with the failure modes that matter; read the "Rules and gotchas" of the
  system you are integrating before debugging.
* The generated [API reference](15-api-reference.md) is the complete signature list, including
  helpers not shown in chapters.
* `shrew/neomys/examples/benchmarks/perf_audit.v` prints timings for every draw path; use it to see which recipe is the right
  one for your object count.