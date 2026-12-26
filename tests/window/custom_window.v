module main

import neomys

// Windowed custom-pipeline path: the pipeline is built against the swapchain pass identity, recorded
// in a real acquire/present frame, and captured to check for visible custom-shader output.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// A live resize can leave the swapchain out of date for a frame or two. Retrying lets the renderer
// recreate it; the custom pipeline must be built afterwards, against the new pass identity.
fn begin_capture_frame(mut renderer neomys.Renderer, mut view neomys.View) ! {
	for _ in 0 .. 8 {
		view.clear = [f32(0.02), 0.02, 0.03, 1.0]!
		if renderer.begin_view(mut view)! {
			return
		}
	}
	return error('begin_view kept returning false after the swapchain settled')
}

fn center_is_lit(pixels []u8, width int, height int) bool {
	index := (height / 2 * width + width / 2) * 4
	return int(pixels[index]) + int(pixels[index + 1]) + int(pixels[index + 2]) >= 80
}

fn run() ! {
	mut window := neomys.create_window('neomys custom pipeline', 320, 200)!
	defer { window.destroy() }
	mut renderer := neomys.create_renderer(window)!
	defer { renderer.destroy() }
	mut view := renderer.create_window_view(neomys.ViewDesc{})!
	vert_file := $embed_file('../../shaders/desktop/custom.vert.spv')
	frag_file := $embed_file('../../shaders/desktop/custom.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	mut pipeline := neomys.CustomPipeline{}
	defer { renderer.destroy_custom_pipeline(mut pipeline) or {} }
	mut triangle := renderer.upload_mesh(neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-0.75), -0.75, 0.0]!
				color: [f32(1.0), 0.15, 0.15, 1.0]!
				uv:    [f32(0), 0]!
			},
			neomys.Vertex{
				pos:   [f32(0.75), -0.75, 0.0]!
				color: [f32(0.15), 1.0, 0.2, 1.0]!
				uv:    [f32(1), 0]!
			},
			neomys.Vertex{
				pos:   [f32(0.0), 0.75, 0.0]!
				color: [f32(0.2), 0.3, 1.0, 1.0]!
				uv:    [f32(0.5), 1]!
			},
		]
		indices:  [u32(0), 1, 2]
	})!
	defer { renderer.destroy_mesh(mut triangle) or {} }

	renderer.request_capture()!
	pipeline = renderer.create_custom_pipeline(vert_words, frag_words,
		neomys.CustomPipelineOptions{})!
	// A copy of a destroyed pipeline must fail even when the rebuilt pipeline uses the same pass
	// identity; the identity check alone would accept this old handle.
	stale_pipeline := pipeline
	renderer.destroy_custom_pipeline(mut pipeline)!
	pipeline = renderer.create_custom_pipeline(vert_words, frag_words,
		neomys.CustomPipelineOptions{})!
	begin_capture_frame(mut renderer, mut view)!
	mut stale_rejected := false
	renderer.draw_custom_handle(triangle, neomys.mat4_identity(), stale_pipeline) or {
		stale_rejected = true
	}
	if !stale_rejected {
		return error('destroyed custom pipeline copy was accepted')
	}
	renderer.draw_custom_handle(triangle, neomys.mat4_identity(), pipeline)!
	renderer.end_view(mut view)!
	pixels := renderer.capture()!
	if !center_is_lit(pixels, 320, 200) {
		return error('custom window pipeline produced black pixels')
	}

	// A custom pipeline is tied to the swapchain pass identity. Destroy it before the resize that
	// recreates that pass, then build a fresh one for the identity acquisition settles on.
	renderer.destroy_custom_pipeline(mut pipeline)!
	pipeline = neomys.CustomPipeline{}
	window.resize(360, 240)
	renderer.resize(window.width, window.height)!
	renderer.request_capture()!
	begin_capture_frame(mut renderer, mut view)!
	pipeline = renderer.create_custom_pipeline(vert_words, frag_words,
		neomys.CustomPipelineOptions{})!
	renderer.draw_custom_handle(triangle, neomys.mat4_identity(), pipeline)!
	renderer.end_view(mut view)!
	resized := renderer.capture()!
	if resized.len != 360 * 240 * 4 {
		return error('resized capture has ${resized.len} bytes, want ${360 * 240 * 4}')
	}
	if !center_is_lit(resized, 360, 240) {
		return error('custom window pipeline produced black pixels after resize')
	}

	// Present-side recovery recreates the swapchain too. The old pipeline must not be accepted into
	// the new pass identity; rebuild it and render once more to prove the error is recoverable.
	renderer.simulate_present_out_of_date()
	begin_capture_frame(mut renderer, mut view)!
	renderer.draw_custom_handle(triangle, neomys.mat4_identity(), pipeline)!
	renderer.end_view(mut view)!

	begin_capture_frame(mut renderer, mut view)!
	stale_rejected = false
	renderer.draw_custom_handle(triangle, neomys.mat4_identity(), pipeline) or {
		stale_rejected = true
	}
	renderer.end_view(mut view)!
	if !stale_rejected {
		return error('custom pipeline from the previous pass was accepted')
	}
	renderer.destroy_custom_pipeline(mut pipeline)!
	pipeline = renderer.create_custom_pipeline(vert_words, frag_words,
		neomys.CustomPipelineOptions{})!
	renderer.request_capture()!
	begin_capture_frame(mut renderer, mut view)!
	renderer.draw_custom_handle(triangle, neomys.mat4_identity(), pipeline)!
	renderer.end_view(mut view)!
	recovered := renderer.capture()!
	if recovered.len != 360 * 240 * 4 {
		return error('recovered capture has ${recovered.len} bytes, want ${360 * 240 * 4}')
	}
	if !center_is_lit(recovered, 360, 240) {
		return error('rebuilt custom pipeline produced black pixels')
	}
	println('ok: custom pipeline rendered, captured, resized, rejected a stale pipeline and recovered')
}
