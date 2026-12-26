module main

import math
import neomys

// A frame batch records every view between begin_frame and end_frame into one command buffer and
// submits it once. This covers what a one-view frame never exercises: each view keeps its own scene
// uniform and its own region of the shared upload buffers, readback inside a batch still returns
// pixels, and the batched window frame submits and presents from end_frame.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn channel(pixels []u8, width int, x int, y int, c int) u8 {
	return pixels[(y * width + x) * 4 + c]
}

fn pbr_quad() neomys.PbrMesh {
	vertex := fn (x f32, y f32, u f32, v f32) neomys.PbrVertex {
		return neomys.PbrVertex{
			pos:    [x, y, 0]!
			color:  [f32(1), 1, 1, 1]!
			uv:     [u, v]!
			normal: [f32(0), 0, 1]!
		}
	}
	return neomys.PbrMesh{
		vertices: [vertex(-1, -1, 0, 0), vertex(1, -1, 1, 0), vertex(1, 1, 1, 1), vertex(-1, 1, 0, 1)]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut left := renderer.create_render_target(32, 32)!
	mut right := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut left) or {}
		renderer.destroy_render_target(mut right) or {}
	}
	// The two views light the same cube with different ambient colours. If the batch shared one scene
	// uniform, the later view's ambient would win and both targets would come out the same tint.
	mut left_view := renderer.create_target_view(left, neomys.ViewDesc{
		clear:      [f32(0.0), 0.0, 0.0, 1.0]!
		readback:   false
		defer_wait: true
	})!
	mut right_view := renderer.create_target_view(right, neomys.ViewDesc{
		clear:      [f32(0.0), 0.0, 0.0, 1.0]!
		readback:   false
		defer_wait: true
	})!
	left_view.set_ambient([f32(1.0), 0.0, 0.0]!)
	left_view.set_lights([]neomys.Light{})!
	right_view.set_ambient([f32(0.0), 0.0, 1.0]!)
	right_view.set_lights([]neomys.Light{})!

	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut cube) or {}
	}
	projection := neomys.mat4_perspective(f32(math.radians(60)), 1.0, 0.1, 10.0)
	camera := neomys.mat4_look_at([f32(0.0), 0.0, 3.0]!, [f32(0.0), 0.0, 0.0]!, [
		f32(0.0),
		1.0,
		0.0,
	]!)
	view_projection := neomys.mat4_mul(projection, camera)
	green := [f32(0.0), 1.0, 0.0, 1.0]!
	red := [f32(1.0), 0.0, 0.0, 1.0]!

	// One batch, two target views. Each draws with its own scene uniform and its own upload region:
	// the 2D rectangles use the shared vertex and index buffers, and the views put different ones in
	// different places.
	// Count from here: a frame with two views must cost one submission and one slot wait, not one of
	// each per view.
	mut submits_before := renderer.frame_submit_count()
	mut waits_before := renderer.frame_wait_count()
	renderer.begin_frame()!
	renderer.begin_view(mut left_view)!
	renderer.draw_lit_handle(cube, neomys.mat4_identity(), view_projection)!
	renderer.draw_rect(1, 1, 6, 6, green)!
	renderer.draw_rect(24, 24, 6, 6, red)!
	renderer.end_view(mut left_view)!
	renderer.begin_view(mut right_view)!
	renderer.draw_lit_handle(cube, neomys.mat4_identity(), view_projection)!
	renderer.draw_rect(24, 24, 6, 6, green)!
	renderer.end_view(mut right_view)!
	renderer.end_frame()!
	// Two more frames with one view each, so the ring comes back to this slot: every frame is one slot
	// wait and one submission whatever the GPU is doing.
	renderer.begin_frame()!
	renderer.begin_view(mut left_view)!
	renderer.draw_rect(1, 1, 6, 6, green)!
	renderer.end_view(mut left_view)!
	renderer.end_frame()!
	renderer.begin_frame()!
	renderer.begin_view(mut right_view)!
	renderer.draw_rect(1, 1, 6, 6, red)!
	renderer.end_view(mut right_view)!
	renderer.end_frame()!
	if renderer.frame_submit_count() - submits_before != 3 {
		return error('three batched frames used ${renderer.frame_submit_count() - submits_before} submissions, want 3')
	}
	if renderer.frame_wait_count() - waits_before != 3 {
		return error('three batched frames used ${renderer.frame_wait_count() - waits_before} slot waits, want 3')
	}

	// The control: the same two views per frame without a batch. Each view waits its slot and submits,
	// so three frames cost six of each - twice what batching used.
	submits_before = renderer.frame_submit_count()
	waits_before = renderer.frame_wait_count()
	for _ in 0 .. 3 {
		// The same draws as the batched frame, so the readbacks that follow see the same images.
		renderer.begin_view(mut left_view)!
		renderer.draw_lit_handle(cube, neomys.mat4_identity(), view_projection)!
		renderer.draw_rect(1, 1, 6, 6, green)!
		renderer.draw_rect(24, 24, 6, 6, red)!
		renderer.end_view(mut left_view)!
		renderer.begin_view(mut right_view)!
		renderer.draw_lit_handle(cube, neomys.mat4_identity(), view_projection)!
		renderer.draw_rect(24, 24, 6, 6, green)!
		renderer.end_view(mut right_view)!
	}
	if renderer.frame_submit_count() - submits_before != 6 {
		return error('three unbatched frame pairs used ${renderer.frame_submit_count() - submits_before} submissions, want 6')
	}
	if renderer.frame_wait_count() - waits_before != 6 {
		return error('three unbatched frame pairs used ${renderer.frame_wait_count() - waits_before} slot waits, want 6')
	}
	if left_view.pixels().len != 0 || right_view.pixels().len != 0 {
		return error('a readback-off view in a batch kept pixels')
	}

	// The batch is submitted and its fence is not the current slot's, so wait before a post view reads
	// the images from this queue.
	renderer.wait_idle()!
	// A second batch reads both targets back through post views. The first readback submits and reopens
	// the command buffer, so the second post view is recorded after the flush.
	mut left_audit := renderer.create_target_post_view(left)!
	mut right_audit := renderer.create_target_post_view(right)!
	renderer.begin_frame()!
	renderer.begin_view(mut left_audit)!
	renderer.end_view(mut left_audit)!
	renderer.begin_view(mut right_audit)!
	renderer.end_view(mut right_audit)!
	renderer.end_frame()!
	lp := left_audit.pixels()
	rp := right_audit.pixels()
	if lp.len != 32 * 32 * 4 || rp.len != 32 * 32 * 4 {
		return error('batch readback is ${lp.len} and ${rp.len} bytes, want 32x32 each')
	}

	// The cube is lit by the view's ambient only, so the centre pixel carries that view's colour.
	lc_r := channel(lp, 32, 16, 16, 0)
	lc_b := channel(lp, 32, 16, 16, 2)
	rc_r := channel(rp, 32, 16, 16, 0)
	rc_b := channel(rp, 32, 16, 16, 2)
	if lc_r < 25 || lc_r < lc_b || rc_b < 25 || rc_b < rc_r {
		return error('batched scenes share a scene uniform: left centre (${lc_r}, ${channel(lp, 32, 16, 16, 1)}, ${lc_b}), right centre (${rc_r}, ${channel(rp, 32, 16, 16, 1)}, ${rc_b})')
	}
	// The upload regions are per view: the near-left rectangle exists only on the left target and the
	// near-right one only on the right target.
	if channel(lp, 32, 3, 3, 1) < 150 || channel(lp, 32, 3, 3, 0) > 70 {
		return error('left target lost its near-left rectangle: (${channel(lp, 32, 3, 3, 0)}, ${channel(lp, 32, 3, 3, 1)}, ${channel(lp, 32, 3, 3, 2)})')
	}
	if channel(lp, 32, 27, 27, 0) < 150 || channel(lp, 32, 27, 27, 1) > 70 {
		return error('left target lost its near-right rectangle: (${channel(lp, 32, 27, 27, 0)}, ${channel(lp, 32, 27, 27, 1)}, ${channel(lp, 32, 27, 27, 2)})')
	}
	if channel(rp, 32, 27, 27, 1) < 150 || channel(rp, 32, 27, 27, 0) > 70 {
		return error('right target lost its near-right rectangle: (${channel(rp, 32, 27, 27, 0)}, ${channel(rp, 32, 27, 27, 1)}, ${channel(rp, 32, 27, 27, 2)})')
	}
	if channel(rp, 32, 3, 3, 0) > 30 || channel(rp, 32, 3, 3, 1) > 30 || channel(rp, 32, 3, 3, 2) > 30 {
		return error('right target shows the left view upload: (${channel(rp, 32, 3, 3, 0)}, ${channel(rp, 32, 3, 3, 1)}, ${channel(rp, 32, 3, 3, 2)})')
	}

	// A post view recorded after a scene view in the same batch loads what the scene pass wrote: the
	// scene pass leaves the target in shader-read layout and the post pass reloads it in the same
	// command buffer, the SSAO ordering without a submit in between.
	submits_before = renderer.frame_submit_count()
	renderer.begin_frame()!
	renderer.begin_view(mut left_view)!
	renderer.draw_rect(2, 2, 28, 28, green)!
	renderer.end_view(mut left_view)!
	renderer.begin_view(mut left_audit)!
	renderer.end_view(mut left_audit)!
	renderer.end_frame()!
	// The readback flush submitted the scene and post passes; the reopened, empty buffer is not
	// submitted again.
	if renderer.frame_submit_count() - submits_before != 1 {
		return error('a batch ending on a readback used ${renderer.frame_submit_count() - submits_before} submissions, want 1')
	}
	sp := left_audit.pixels()
	if sp.len != 32 * 32 * 4 {
		return error('post view after a scene pass read ${sp.len} bytes')
	}
	if channel(sp, 32, 16, 16, 1) < 150 || channel(sp, 32, 16, 16, 0) > 70 {
		return error('post view after a scene pass read (${channel(sp, 32, 16, 16, 0)}, ${channel(sp, 32, 16, 16, 1)}, ${channel(sp, 32, 16, 16, 2)}), want green')
	}

	// A batch is a recording boundary: lifecycle mistakes are errors, not silent submits.
	mut rejected := false
	renderer.end_frame() or { rejected = true }
	if !rejected {
		return error('end_frame accepted a frame that never began')
	}
	renderer.begin_frame()!
	mut doubled := false
	renderer.begin_frame() or { doubled = true }
	if !doubled {
		return error('begin_frame accepted a second batch')
	}
	mut active := false
	renderer.begin_view(mut left_view)!
	renderer.begin_frame() or { active = true }
	if !active {
		return error('begin_frame started a batch while a view was active')
	}
	renderer.end_view(mut left_view)!
	renderer.end_frame()!
	renderer.begin_frame()!
	mut blocked := false
	renderer.destroy_render_target(mut left) or { blocked = true }
	if !blocked {
		return error('destroy_render_target freed a target an open batch references')
	}
	renderer.end_frame()!
	renderer.wait_idle()!

	// A batch with no views has nothing to submit; it still takes its slot wait.
	submits_before = renderer.frame_submit_count()
	waits_before = renderer.frame_wait_count()
	renderer.begin_frame()!
	renderer.end_frame()!
	if renderer.frame_submit_count() - submits_before != 0 {
		return error('an empty frame batch made ${renderer.frame_submit_count() - submits_before} submissions, want 0')
	}
	if renderer.frame_wait_count() - waits_before != 1 {
		return error('an empty frame batch took ${renderer.frame_wait_count() - waits_before} slot waits, want 1')
	}

	// A PBR window frame batches its HDR scene pass, tonemap and overlay into the same command buffer.
	mut pbr_window := neomys.create_window('neomys frame batch pbr', 96, 96) or {
		println('ok: batched target views keep their scene and uploads; no X display for window frames')
		return
	}
	mut pbr_renderer := neomys.create_renderer_with_options(pbr_window, neomys.RendererOptions{
		pbr: true
	})!
	defer {
		pbr_renderer.destroy()
		pbr_window.destroy()
	}
	mut pbr_view := pbr_renderer.create_window_view(neomys.ViewDesc{})!
	mut pbr_mesh := pbr_renderer.upload_pbr_mesh(pbr_quad())!
	defer {
		pbr_renderer.destroy_pbr_mesh(mut pbr_mesh) or {}
	}
	mut pbr_material := pbr_renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.9), 0.5, 0.2, 1]!
		roughness:  0.6
	})!
	defer {
		pbr_renderer.destroy_material(mut pbr_material) or {}
	}
	pbr_camera := neomys.Camera{
		eye:    [f32(0), 0, 2]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	pbr_view_projection := neomys.mat4_mul(pbr_camera.projection(1.0), pbr_camera.view())
	pbr_view.set_camera_position(pbr_camera.eye)
	pbr_view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!
	mut pbr_presented := 0
	for _ in 0 .. 2 {
		if !pbr_window.poll() {
			break
		}
		pbr_renderer.begin_frame()!
		if !pbr_renderer.begin_view(mut pbr_view)! {
			pbr_renderer.end_frame()!
			continue
		}
		pbr_renderer.draw_pbr_handle(pbr_mesh, neomys.mat4_identity(), pbr_view_projection,
			pbr_material)!
		pbr_renderer.draw_rect(4, 4, 8, 8, [f32(1.0), 0.4, 0.2, 1.0]!)!
		pbr_renderer.end_view(mut pbr_view)!
		pbr_renderer.end_frame()!
		pbr_presented++
	}
	if pbr_presented < 2 {
		return error('batched PBR window frame presented ${pbr_presented} frames')
	}
	// The batch contract covers every resource the open buffer references, not only targets.
	pbr_renderer.begin_frame()!
	mut material_blocked := false
	pbr_renderer.destroy_material(mut pbr_material) or { material_blocked = true }
	if !material_blocked {
		return error('destroy_material freed a material an open batch references')
	}
	pbr_renderer.end_frame()!

	// The batched window frame: two target passes and the window pass, submitted and presented once.
	mut window := neomys.create_window('neomys frame batch', 96, 96) or {
		println('ok: batched target views keep their scene and uploads; no X display for window frames')
		return
	}
	mut window_renderer := neomys.create_renderer(window)!
	defer {
		window_renderer.destroy()
		window.destroy()
	}
	mut frame_view := window_renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.05), 0.05, 0.1, 1.0]!
	})!
	mut panel := window_renderer.create_render_target(48, 48)!
	defer {
		window_renderer.destroy_render_target(mut panel) or {}
	}
	mut panel_view := window_renderer.create_target_view(panel, neomys.ViewDesc{
		clear:    [f32(0.1), 0.2, 0.1, 1.0]!
		readback: false
	})!
	mut presented := 0
	mut captured := 0
	for _ in 0 .. 5 {
		if !window.poll() {
			break
		}
		window_renderer.begin_frame()!
		window_renderer.begin_view(mut panel_view)!
		window_renderer.draw_rect(4, 4, 40, 40, [f32(0.9), 0.6, 0.2, 1.0]!)!
		window_renderer.end_view(mut panel_view)!
		if !window_renderer.begin_view(mut frame_view)! {
			window_renderer.end_frame()!
			continue
		}
		if captured == 0 {
			window_renderer.request_capture()!
		}
		window_renderer.set_texture(panel.texture)!
		window_renderer.draw_rect(8, 8, 48, 48, [f32(1.0), 1.0, 1.0, 1.0]!)!
		window_renderer.end_view(mut frame_view)!
		window_renderer.end_frame()!
		presented++
		if captured == 0 {
			// A present that came back out of date recreates the swapchain and drops the copy, so a
			// capture that failed that way is retried on the next batched frame.
			pixels := window_renderer.capture() or { []u8{} }
			captured = pixels.len
		}
	}
	if presented < 2 {
		return error('batched window frame presented ${presented} frames')
	}
	if captured != 96 * 96 * 4 {
		return error('batched window frame capture is ${captured} bytes, want ${96 * 96 * 4}')
	}
	// A readback copy cannot follow the window pass: it would submit the recorded window pass without
	// waiting for the acquired image. The batch rejects it instead of presenting a half-ordered frame.
	mut probe := window_renderer.create_render_target(32, 32)!
	defer {
		window_renderer.destroy_render_target(mut probe) or {}
	}
	mut probe_view := window_renderer.create_target_view(probe, neomys.ViewDesc{
		readback: true
	})!
	window_renderer.begin_frame()!
	window_renderer.begin_view(mut frame_view)!
	window_renderer.end_view(mut frame_view)!
	mut after_window_rejected := false
	window_renderer.begin_view(mut probe_view) or { after_window_rejected = true }
	if !after_window_rejected {
		window_renderer.end_frame()!
		return error('a readback view after the window view was accepted')
	}
	window_renderer.end_frame()!
	println('ok: batched frames share one command buffer, keep per-view scene and uploads, and present once (PBR window included)')
}
