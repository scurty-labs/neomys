module main

import neomys

// Two-pass post chain across render targets, and the boundary of what the current target/post API can
// express. A scene goes into target A; a post pass built for B samples A and moves red into green; a
// post pass built for C samples B and copies it. C being green proves the second pass sampled B, not
// the scene directly. The same test records what fails: pipelines are tied to one target's post render
// pass, and post passes reject MSAA or RGBA16F targets.

const width = 64
const height = 48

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
	mut a := renderer.create_render_target(width, height)!
	defer {
		renderer.destroy_render_target(mut a) or {}
	}
	mut b := renderer.create_render_target(width, height)!
	defer {
		renderer.destroy_render_target(mut b) or {}
	}
	mut c := renderer.create_render_target(width, height)!
	defer {
		renderer.destroy_render_target(mut c) or {}
	}
	mut a_view := renderer.create_target_view(a, neomys.ViewDesc{})!
	mut b_view := renderer.create_target_post_view(b)!
	mut c_view := renderer.create_target_post_view(c)!

	vert_file := $embed_file('../../shaders/desktop/post.vert.spv')
	swap_file := $embed_file('../../shaders/desktop/post_swap.frag.spv')
	copy_file := $embed_file('../../shaders/desktop/post_copy.frag.spv')
	vert := words(vert_file.data(), vert_file.len)
	swap_frag := words(swap_file.data(), swap_file.len)
	copy_frag := words(copy_file.data(), copy_file.len)
	options := neomys.CustomPipelineOptions{
		blend: false
	}
	mut swap := renderer.create_custom_pipeline_for_target_post(b, vert, swap_frag, options)!
	defer {
		renderer.destroy_custom_pipeline(mut swap) or {}
	}
	mut copy_pass := renderer.create_custom_pipeline_for_target_post(c, vert, copy_frag, options)!
	defer {
		renderer.destroy_custom_pipeline(mut copy_pass) or {}
	}
	mut quad := renderer.upload_mesh(fullscreen_quad())!
	defer {
		renderer.destroy_mesh(mut quad) or {}
	}
	identity := neomys.mat4_identity()

	// B and C are never rendered into: creation clears them and leaves them in SHADER_READ_ONLY, so
	// their post passes are valid immediately. The validation check at the end catches a regression to
	// the old UNDEFINED layout, which used to require an empty target pass per destination.

	// A post pipeline records only into the post pass it was built for, even when the two targets have
	// identical size and format.
	renderer.begin_view(mut b_view)!
	mut wrong_pass := ''
	renderer.draw_custom_textured_handle(quad, identity, &a.texture, copy_pass) or {
		wrong_pass = err.msg()
	}
	renderer.end_view(mut b_view)!
	if !wrong_pass.contains('different pass') {
		return error('a pipeline built for another target post pass was accepted')
	}

	// Post passes need a single-sample RGBA8 destination.
	mut msaa := renderer.create_render_target_samples(width, height, 4)!
	defer {
		renderer.destroy_render_target(mut msaa) or {}
	}
	mut msaa_rejected := false
	renderer.create_custom_pipeline_for_target_post(msaa, vert, copy_frag, options) or {
		msaa_rejected = err.msg().contains('single-sample')
	}
	if !msaa_rejected {
		return error('a post pipeline was created for a 4x MSAA target')
	}
	mut hdr := renderer.create_render_target_with_options(width, height, neomys.RenderTargetOptions{
		color_format: .rgba16_sfloat
	})!
	defer {
		renderer.destroy_render_target(mut hdr) or {}
	}
	mut hdr_rejected := false
	mut hdr_view := renderer.create_target_post_view(hdr)!
	renderer.begin_view(mut hdr_view) or {
		hdr_rejected = err.msg().contains('RGBA8')
	}
	if !hdr_rejected {
		return error('a post pass started on an RGBA16F target')
	}

	// The chain: red scene -> swap red into green -> copy green.
	a_view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut a_view)!
	renderer.draw_rect(0, 0, width, height, [f32(1.0), 0.0, 0.0, 1.0]!)!
	renderer.end_view(mut a_view)!
	renderer.begin_view(mut b_view)!
	renderer.draw_custom_textured_handle(quad, identity, &a.texture, swap)!
	renderer.end_view(mut b_view)!
	first := b_view.pixels()
	renderer.begin_view(mut c_view)!
	renderer.draw_custom_textured_handle(quad, identity, &b.texture, copy_pass)!
	renderer.end_view(mut c_view)!
	second := c_view.pixels()
	check(first, width / 2, height / 2, 0, 255, 0, 'the first post pass sampled the scene target')!
	check(second, width / 2, height / 2, 0, 255, 0, 'the second post pass sampled the first post target')!
	check(second, 8, 8, 0, 255, 0, 'the chain covers the whole target')!

	mut errors := 0
	for message in renderer.validation_messages() {
		if message.severity == 'error' {
			errors++
			eprintln(message.message)
		}
	}
	if errors > 0 {
		return error('the post chain recorded ${errors} validation error(s)')
	}

	println('ok: two chained post passes, and the target/post pipeline, MSAA and RGBA8 limits')
}

fn words(source voidptr, len int) []u32 {
	mut data := []u32{len: len / 4}
	unsafe {
		vmemcpy(data.data, source, len)
	}
	return data
}

fn fullscreen_quad() neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-1), -1, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(0), 0]!
			},
			neomys.Vertex{
				pos:   [f32(1), -1, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(1), 0]!
			},
			neomys.Vertex{
				pos:   [f32(1), 1, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(1), 1]!
			},
			neomys.Vertex{
				pos:   [f32(-1), 1, 0]!
				color: [f32(1), 1, 1, 1]!
				uv:    [f32(0), 1]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn check(pixels []u8, x int, y int, r u8, g u8, b u8, what string) ! {
	index := (y * width + x) * 4
	got_r := pixels[index]
	got_g := pixels[index + 1]
	got_b := pixels[index + 2]
	if difference(got_r, r) > 8 || difference(got_g, g) > 8 || difference(got_b, b) > 8 {
		return error('${what}: pixel (${x}, ${y}) is (${got_r}, ${got_g}, ${got_b}), want (${r}, ${g}, ${b})')
	}
}

fn difference(a u8, b u8) int {
	return if a > b { int(a) - int(b) } else { int(b) - int(a) }
}
