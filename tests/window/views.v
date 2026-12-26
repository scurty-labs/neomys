module main

import neomys

// Phase 3: a view owns its target, clear and pass scope. Two target views run sequentially with
// independent clears, each readback stays with the view that recorded it, a view whose target was
// destroyed is rejected instead of recording into a recycled handle, and a window view uses the same
// boundary when a display exists.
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
	mut first := renderer.create_render_target(16, 16)!
	defer {
		renderer.destroy_render_target(mut first) or {}
	}
	mut second := renderer.create_render_target(16, 16)!
	defer {
		renderer.destroy_render_target(mut second) or {}
	}

	mut blue := renderer.create_target_view(first, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 1.0, 1.0]!
	})!
	names := blue.pass_names()
	if names.len != 1 || names[0] != 'scene' {
		return error('target view scope is ${names}, want [scene]')
	}
	if blue.aspect() != 1.0 {
		return error('16x16 view aspect is ${blue.aspect()}, want 1.0')
	}
	mut red := renderer.create_target_view(second, neomys.ViewDesc{
		clear: [f32(1.0), 0.0, 0.0, 1.0]!
	})!
	// First view: a green rect over its blue clear.
	if !renderer.begin_view(mut blue)! {
		return error('begin_view did not start a target frame')
	}
	if !blue.is_active() {
		return error('view is not active after begin_view')
	}
	renderer.draw_rect(0, 0, 4, 4, [f32(0.0), 1.0, 0.0, 1.0]!)!
	renderer.end_view(mut blue)!
	if blue.is_active() {
		return error('view is still active after end_view')
	}
	blue_pixels := blue.pixels()
	if blue_pixels.len != 16 * 16 * 4 {
		return error('target view readback is ${blue_pixels.len} bytes')
	}
	if blue_pixels[0] != 0 || blue_pixels[1] != 255 || blue_pixels[2] != 0 {
		return error('drawn pixel is (${blue_pixels[0]}, ${blue_pixels[1]}, ${blue_pixels[2]}), want green')
	}
	centre := (8 * 16 + 8) * 4
	if blue_pixels[centre] != 0 || blue_pixels[centre + 1] != 0 || blue_pixels[centre + 2] != 255 {
		return error('clear pixel is (${blue_pixels[centre]}, ${blue_pixels[centre + 1]}, ${blue_pixels[centre + 2]}), want blue')
	}

	// Second view: its own red clear, no draw, and no effect on the first view's readback.
	renderer.begin_view(mut red)!
	renderer.end_view(mut red)!
	red_pixels := red.pixels()
	if red_pixels[centre] != 255 || red_pixels[centre + 1] != 0 || red_pixels[centre + 2] != 0 {
		return error('second view clear is (${red_pixels[centre]}, ${red_pixels[centre + 1]}, ${red_pixels[centre + 2]}), want red')
	}
	if blue.pixels()[0] != 0 || blue.pixels()[1] != 255 || blue.pixels()[2] != 0 {
		return error('a second view overwrote the first view readback')
	}

	// A view with readback off records the same frame and leaves pixels() empty; the image itself is
	// still there for a later pass, and set_readback turns the copy back on before the next frame.
	mut quiet := renderer.create_target_view(second, neomys.ViewDesc{
		clear:    [f32(0.0), 0.5, 0.0, 1.0]!
		readback: false
	})!
	renderer.begin_view(mut quiet)!
	renderer.draw_rect(2, 2, 4, 4, [f32(1.0), 0.0, 1.0, 1.0]!)!
	renderer.end_view(mut quiet)!
	if quiet.pixels().len != 0 {
		return error('readback-off view kept ${quiet.pixels().len} bytes')
	}
	mut audit := renderer.create_target_post_view(second)!
	renderer.begin_view(mut audit)!
	renderer.end_view(mut audit)!
	audit_pixels := audit.pixels()
	if audit_pixels.len != 16 * 16 * 4 {
		return error('post view over a readback-off target read ${audit_pixels.len} bytes')
	}
	audit_centre := (3 * 16 + 3) * 4
	if audit_pixels[audit_centre] < 200 || audit_pixels[audit_centre + 2] < 200
		|| audit_pixels[audit_centre + 1] > 60 {
		return error('readback-off frame lost its drawn pixel: (${audit_pixels[audit_centre]}, ${audit_pixels[audit_centre + 1]}, ${audit_pixels[audit_centre + 2]})')
	}
	quiet.set_readback(true)!
	renderer.begin_view(mut quiet)!
	renderer.end_view(mut quiet)!
	if quiet.pixels().len != 16 * 16 * 4 {
		return error('set_readback(true) view read ${quiet.pixels().len} bytes')
	}
	read_r := quiet.pixels()[centre]
	read_g := quiet.pixels()[centre + 1]
	if read_r > 40 || read_g < 100 {
		return error('readback after set_readback(true) is (${read_r}, ${read_g}), want the green clear')
	}

	// HDR views tonemap their 16-bit readback on the CPU; with the readback off there is no image,
	// so both entry points return an empty slice instead of indexing it.
	mut hdr := renderer.create_render_target_with_options(16, 16, neomys.RenderTargetOptions{
		color_format: .rgba16_sfloat
	})!
	defer {
		renderer.destroy_render_target(mut hdr) or {}
	}
	mut hdr_view := renderer.create_target_view(hdr, neomys.ViewDesc{
		clear:    [f32(0.2), 0.4, 0.6, 1.0]!
		readback: false
	})!
	renderer.begin_view(mut hdr_view)!
	renderer.end_view(mut hdr_view)!
	if hdr_view.tonemap_pixels(0.0).len != 0 {
		return error('readback-off HDR view tonemapped ${hdr_view.tonemap_pixels(0.0).len} bytes')
	}
	if renderer.tonemap_pixels(hdr_view, 0.0).len != 0 {
		return error('readback-off HDR view tonemapped ${renderer.tonemap_pixels(hdr_view, 0.0).len} bytes')
	}
	hdr_view.set_readback(true)!
	renderer.begin_view(mut hdr_view)!
	renderer.end_view(mut hdr_view)!
	if hdr_view.tonemap_pixels(0.0).len != 16 * 16 * 4 {
		return error('HDR view tonemapped ${hdr_view.tonemap_pixels(0.0).len} bytes')
	}

	// defer_wait hands each target frame to the GPU and moves to another frame slot, so two deferred
	// views are in flight at once and neither end_view blocks. Waiting once and reading the images
	// afterwards must show both frames intact: the second view recording must not disturb the first.
	mut deferred_a := renderer.create_render_target(16, 16)!
	defer {
		renderer.destroy_render_target(mut deferred_a) or {}
	}
	mut deferred_b := renderer.create_render_target(16, 16)!
	defer {
		renderer.destroy_render_target(mut deferred_b) or {}
	}
	mut deferred_view_a := renderer.create_target_view(deferred_a, neomys.ViewDesc{
		clear:      [f32(0.0), 0.25, 0.0, 1.0]!
		readback:   false
		defer_wait: true
	})!
	mut deferred_view_b := renderer.create_target_view(deferred_b, neomys.ViewDesc{
		clear:      [f32(0.0), 0.0, 0.25, 1.0]!
		readback:   false
		defer_wait: true
	})!
	renderer.begin_view(mut deferred_view_a)!
	renderer.draw_rect(1, 1, 4, 4, [f32(1.0), 0.8, 0.0, 1.0]!)!
	renderer.end_view(mut deferred_view_a)!
	renderer.begin_view(mut deferred_view_b)!
	renderer.draw_rect(1, 1, 4, 4, [f32(0.2), 0.9, 1.0, 1.0]!)!
	renderer.end_view(mut deferred_view_b)!
	if deferred_view_a.pixels().len != 0 || deferred_view_b.pixels().len != 0 {
		return error('deferred views read pixels back without waiting')
	}
	renderer.wait_idle()!
	mut deferred_audit_a := renderer.create_target_post_view(deferred_a)!
	renderer.begin_view(mut deferred_audit_a)!
	renderer.end_view(mut deferred_audit_a)!
	a_pixels := deferred_audit_a.pixels()
	if a_pixels.len != 16 * 16 * 4 {
		return error('deferred target A read ${a_pixels.len} bytes')
	}
	a_mark := (2 * 16 + 2) * 4
	if a_pixels[a_mark] < 200 || a_pixels[a_mark + 1] < 150 || a_pixels[a_mark + 2] > 80 {
		return error('deferred target A lost its drawn pixel: (${a_pixels[a_mark]}, ${a_pixels[a_mark + 1]}, ${a_pixels[a_mark + 2]})')
	}
	mut deferred_audit_b := renderer.create_target_post_view(deferred_b)!
	renderer.begin_view(mut deferred_audit_b)!
	renderer.end_view(mut deferred_audit_b)!
	b_pixels := deferred_audit_b.pixels()
	if b_pixels.len != 16 * 16 * 4 {
		return error('deferred target B read ${b_pixels.len} bytes')
	}
	if b_pixels[a_mark] > 90 || b_pixels[a_mark + 1] < 180 || b_pixels[a_mark + 2] < 200 {
		return error('deferred target B lost its drawn pixel: (${b_pixels[a_mark]}, ${b_pixels[a_mark + 1]}, ${b_pixels[a_mark + 2]})')
	}
	deferred_view_a.set_defer_wait(false)!
	deferred_view_b.set_defer_wait(false)!

	// PBR pipelines are built by the first PBR draw in a pass, not by begin_view, so target views that
	// draw only 2D geometry never create any. tests/pbr/pbr_pipeline_cache.v covers the per-pass cache.
	lazy_before := renderer.pbr_pipeline_count()
	mut plain_a := renderer.create_render_target(8, 8)!
	defer {
		renderer.destroy_render_target(mut plain_a) or {}
	}
	mut plain_b := renderer.create_render_target(8, 8)!
	defer {
		renderer.destroy_render_target(mut plain_b) or {}
	}
	mut plain_view_a := renderer.create_target_view(plain_a, neomys.ViewDesc{})!
	mut plain_view_b := renderer.create_target_view(plain_b, neomys.ViewDesc{})!
	renderer.begin_view(mut plain_view_a)!
	renderer.draw_rect(0, 0, 2, 2, [f32(1.0), 0.0, 0.0, 1.0]!)!
	renderer.end_view(mut plain_view_a)!
	renderer.begin_view(mut plain_view_b)!
	renderer.end_view(mut plain_view_b)!
	lazy_after := renderer.pbr_pipeline_count()
	if lazy_after != lazy_before {
		return error('non-PBR target views built ${lazy_after - lazy_before} PBR pipelines')
	}

	// A view over a destroyed target must be refused, not recorded into a recycled handle.
	mut doomed := renderer.create_render_target(8, 8)!
	mut doomed_view := renderer.create_target_view(doomed, neomys.ViewDesc{})!
	renderer.destroy_render_target(mut doomed)!
	mut rejected := false
	renderer.begin_view(mut doomed_view) or { rejected = true }
	if !rejected {
		return error('begin_view accepted a view over a destroyed target')
	}
	if doomed_view.is_active() {
		return error('a rejected view is active')
	}

	// A window view uses the same boundary and owns its pass scope.
	mut window := neomys.create_window('neomys views', 64, 64) or {
		println('skip: no X display for the window view; target views passed')
		return
	}
	mut window_renderer := neomys.create_renderer(window)!
	defer {
		window_renderer.destroy()
		window.destroy()
	}
	mut view := window_renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.1), 0.2, 0.3, 1.0]!
	})!
	if view.pass_names().len < 1 || view.pass_names()[0] != 'scene' {
		return error('window view scope starts with ${view.pass_names()}, want scene')
	}
	mut presented := 0
	for _ in 0 .. 3 {
		if !window.poll() {
			break
		}
		if !window_renderer.begin_view(mut view)! {
			continue
		}
		window_renderer.draw_rect(4, 4, 8, 8, [f32(1.0), 0.5, 0.0, 1.0]!)!
		window_renderer.end_view(mut view)!
		presented++
	}
	if presented < 2 {
		return error('window view presented only ${presented} frames')
	}
	println('ok: window and target views own their pass scope, target and clear; readback is opt-out')
}
