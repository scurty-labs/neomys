module main

import math
import neomys

// Headless checks for the GPU culling path: visible instances are compacted into indirect commands,
// off-screen instances are rejected, and a zero-visible draw is still legal.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Two triangles that are not a unit cube, used to prove the cull system carries the mesh's real index
// count and bounds instead of assuming cube geometry.
fn post_quad() neomys.Mesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-1.0), -1.0, 0.0]!
				color: white
				uv:    [f32(0.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(1.0), -1.0, 0.0]!
				color: white
				uv:    [f32(1.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(1.0), 1.0, 0.0]!
				color: white
				uv:    [f32(1.0), 1.0]!
			},
			neomys.Vertex{
				pos:   [f32(-1.0), 1.0, 0.0]!
				color: white
				uv:    [f32(0.0), 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 2, 3, 0]
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
	projection := neomys.mat4_perspective(f32(math.radians(55)), 1.5, 0.1, 100.0)
	view := neomys.mat4_look_at([f32(0.0), 1.5, 5.0]!, [f32(0.0), 0.0, 0.0]!,
		[f32(0.0), 1.0, 0.0]!)
	vp := neomys.mat4_mul(projection, view)

	mut cull := renderer.create_cull_system(cube, [
		neomys.Instance{
			transform: neomys.mat4_translate(0, 0, 0)
			tint:      [f32(1.0), 1.0, 1.0, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_translate(1, 0, 0)
			tint:      [f32(1.0), 1.0, 1.0, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_translate(1000, 0, 0)
			tint:      [f32(1.0), 1.0, 1.0, 1.0]!
		},
	])!
	defer {
		renderer.destroy_cull_system(mut cull) or {}
	}
	mut pipeline := renderer.create_cull_pipeline()!
	defer {
		renderer.destroy_compute_pipeline(mut pipeline) or {}
	}
	renderer.dispatch_cull(pipeline, mut cull, vp)!
	if cull.visible != 2 {
		return error('${cull.visible} of ${cull.count} instances visible, want 2')
	}

	mut target := renderer.create_render_target(64, 48)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_culled(cube, vp, cull)!
	renderer.end_view(mut view_target)!

	mut outside := renderer.create_cull_system(cube, [
		neomys.Instance{
			transform: neomys.mat4_translate(5000, 0, 0)
			tint:      [f32(1.0), 1.0, 1.0, 1.0]!
		},
	])!
	defer {
		renderer.destroy_cull_system(mut outside) or {}
	}
	renderer.dispatch_cull(pipeline, mut outside, vp)!
	if outside.visible != 0 {
		return error('${outside.visible} instances visible outside the frustum, want 0')
	}
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_culled(cube, vp, outside)!
	renderer.end_view(mut view_target)!
	// Anything that is not a 36-index cube: the indirect command must carry the mesh's own index count
	// and the cull test must use its real bounds radius.
	mut quad := renderer.upload_mesh(post_quad())!
	defer {
		renderer.destroy_mesh(mut quad) or {}
	}
	if quad.bounds_radius < 1.4 {
		return error('quad bounds radius ${quad.bounds_radius}, want about 1.41')
	}
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	mut quad_cull := renderer.create_cull_system(quad, [
		neomys.Instance{
			transform: neomys.mat4_identity()
			tint:      white
		},
	])!
	defer {
		renderer.destroy_cull_system(mut quad_cull) or {}
	}
	if quad_cull.index_count != 6 {
		return error('cull system kept ${quad_cull.index_count} indices, want 6')
	}
	renderer.dispatch_cull(pipeline, mut quad_cull, vp)!
	if quad_cull.visible != 1 {
		return error('${quad_cull.visible} quad instances visible, want 1')
	}
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_culled(quad, vp, quad_cull)!
	renderer.end_view(mut view_target)!
	pixels := view_target.pixels()
	center := (24 * 64 + 32) * 4
	if pixels.len < center + 4 || pixels[center] < 200 || pixels[center + 1] < 200 {
		return error('the culled quad did not draw its six indices')
	}

	// Instances can be replaced after creation, so moving objects can be culled every frame.
	renderer.update_cull_instances(mut quad_cull, [
		neomys.Instance{
			transform: neomys.mat4_translate(5000, 0, 0)
			tint:      white
		},
	])!
	renderer.dispatch_cull(pipeline, mut quad_cull, vp)!
	if quad_cull.visible != 0 {
		return error('updated instances still culled ${quad_cull.visible} visible, want 0')
	}
	renderer.update_cull_instances(mut quad_cull, [
		neomys.Instance{
			transform: neomys.mat4_identity()
			tint:      white
		},
	])!
	renderer.dispatch_cull(pipeline, mut quad_cull, vp)!
	if quad_cull.visible != 1 {
		return error('restored instances culled ${quad_cull.visible} visible, want 1')
	}

	// Async path: the dispatch is submitted without waiting, the draw goes out first, and the visible
	// count is read back afterwards.
	renderer.dispatch_cull_async(pipeline, mut cull, vp)!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_culled(cube, vp, cull)!
	renderer.end_view(mut view_target)!
	if renderer.read_cull_visible(mut cull)! != 2 {
		return error('async cull readback reported ${cull.visible} visible, want 2')
	}
	if renderer.read_cull_visible(mut cull)! != 2 {
		return error('repeated async readback changed the count')
	}

	// Alternate views past the ring's slot count so a stale slot would show up as the wrong count.
	away := neomys.mat4_mul(projection, neomys.mat4_look_at([f32(0.0), 0.0, -5000.0]!,
		[f32(0.0), 0.0, -6000.0]!, [f32(0.0), 1.0, 0.0]!))
	for i in 0 .. 8 {
		cull_view := if i % 2 == 0 { vp } else { away }
		renderer.dispatch_cull_async(pipeline, mut cull, cull_view)!
	}
	if renderer.read_cull_visible(mut cull)! != 0 {
		return error('async readback kept a stale count after a wrapped ring')
	}
	renderer.dispatch_cull_async(pipeline, mut cull, vp)!
	if renderer.read_cull_visible(mut cull)! != 2 {
		return error('async readback did not follow the newest dispatch')
	}
	println('ok: culling kept 2/3 instances, rejected all off-screen instances and accepted an empty draw')
	println('ok: async culling drew before waiting and read the visible count back across ring reuse')
	println('ok: culled a six-index quad with its own bounds and updated its instances in place')
}
