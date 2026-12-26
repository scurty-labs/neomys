module main

import os
import time
import neomys

// Tutorial 08: a custom pipeline with your own vertex and fragment shaders.
// The vertex shader draws one fullscreen triangle; the fragment shader paints an
// animated ripple pattern from the UVs, time and aspect ratio.
//
// Build (from the repository root):
//   v -d x11 -o /tmp/tutorial08 shrew/neomys/tutorials/files/08-pipelines/main.v
// Run on a desktop:
//   /tmp/tutorial08 60
//
// The shader files are embedded at compile time. To change them, edit the .vert or .frag
// file and rebuild the matching .spv (see the tutorial for the exact glslangValidator
// commands), then rebuild the program.

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Copies an embedded SPIR-V file into the u32 word array the renderer expects.
fn embedded_words(data &u8, byte_len int) []u32 {
	if byte_len == 0 || byte_len % 4 != 0 {
		panic('SPIR-V file is empty or not a multiple of four bytes')
	}
	mut words := []u32{len: byte_len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(data), byte_len)
	}
	return words
}

// Builds the custom pipeline for the current window swapchain. A custom pipeline is tied
// to the window pass, so call this again after a resize.
fn create_ripple_pipeline(mut renderer neomys.Renderer) !neomys.CustomPipeline {
	vert_file := $embed_file('shaders/desktop/ripple.vert.spv')
	frag_file := $embed_file('shaders/desktop/ripple.frag.spv')
	vert_words := embedded_words(vert_file.data(), vert_file.len)
	frag_words := embedded_words(frag_file.data(), frag_file.len)
	return renderer.create_custom_pipeline(vert_words, frag_words, neomys.CustomPipelineOptions{
		blend: false // Opaque fullscreen effect: no alpha blending needed.
	})!
}

// One triangle larger than the viewport covers every pixel. The GPU clips the parts
// outside the -1..1 box, so no seam appears between two triangles.
fn fullscreen_triangle() neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-1.0), -1.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(3.0), -1.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(2.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(-1.0), 3.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 2.0]!
			},
		]
		indices:  [u32(0), 1, 2]
	}
}

fn run() ! {
	// Optional frame limit so the example can run unattended: `main 60`.
	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	// Open the window and the renderer that owns the Vulkan device and swapchain.
	mut window := neomys.create_window('neomys tutorial 08 - custom pipeline', 960, 600)!
	mut renderer := neomys.create_renderer(window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	// The view records the frame; it is reused across every frame and resize.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.01), 0.02, 0.04, 1.0]!
	})!

	// Custom draws use a cached mesh handle, never a streaming draw. Upload once.
	mut triangle := renderer.upload_mesh(fullscreen_triangle())!
	defer {
		renderer.destroy_mesh(mut triangle) or {}
	}
	// Build the pipeline once for the initial window pass.
	mut pipeline := create_ripple_pipeline(mut renderer)!
	defer {
		renderer.destroy_custom_pipeline(mut pipeline) or {}
	}

	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			// A minimised window has a zero-sized drawable. Wait and try again.
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// A resize recreates the swapchain. The old pipeline belongs to the old
			// window pass and cannot be used again, so destroy it and rebuild it.
			renderer.destroy_custom_pipeline(mut pipeline)!
			renderer.resize(window.width, window.height)!
			pipeline = create_ripple_pipeline(mut renderer)!
		}
		if !renderer.begin_view(mut frame_view)! {
			// An out-of-date acquire can also rebuild the swapchain behind the scenes.
			// The pipeline is stale now, so rebuild it before the next frame.
			renderer.destroy_custom_pipeline(mut pipeline) or {}
			pipeline = create_ripple_pipeline(mut renderer)!
			continue
		}

		t := f32(frame) * 0.016
		aspect := f32(renderer.width) / f32(renderer.height)
		// Neomys pushes one Mat4 to the shaders. Start from identity and put the two
		// scalar inputs in the first row, as both shaders expect.
		mut push := neomys.mat4_identity()
		push[0][0] = t
		push[0][1] = aspect
		renderer.draw_custom_handle(triangle, push, pipeline)!

		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} custom-pipeline frames')
}
