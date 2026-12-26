module main

import os
import time
import neomys
import neomys.font as nfont

// A user-authored vertex/fragment pipeline drawing a fullscreen triangle. The vertex shader ignores
// the model-view-projection matrix and emits the triangle directly in NDC; the fragment shader uses
// the same push constant to receive time and aspect ratio.
// Build: v -o custom_shader custom_shader.v
// Run:   xvfb-run -a ./custom_shader          (or ./custom_shader N for N frames)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Loads the two precompiled shader modules and builds a custom pipeline for them. The shaders are
// embedded in the executable, so the example still runs after you copy the binary elsewhere.
fn create_plasma_pipeline(mut renderer neomys.Renderer) !neomys.CustomPipeline {
	vert_file := $embed_file('../../shaders/desktop/custom_plasma.vert.spv')
	frag_file := $embed_file('../../shaders/desktop/custom_plasma.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	return renderer.create_custom_pipeline(vert_words, frag_words, neomys.CustomPipelineOptions{
		blend: false
	})!
}

// A single oversized triangle covers the viewport. Its vertices extend past the NDC box, which is a
// common fullscreen trick: one primitive, no seam between two triangles, and the GPU clips the rest.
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
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}
	mut window := neomys.create_sdl_window('neomys custom shader', 960, 600)!
	// The default renderer is enough: the custom pipeline draws into the normal window pass.
	mut renderer := neomys.create_renderer_from_provider(&window)!
	// Free the renderer and its device before the window that owns the surface.
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	// Upload the fullscreen triangle once. Every frame reuses the same GPU buffers.
	mut triangle := renderer.upload_mesh(fullscreen_triangle())!
	defer {
		renderer.destroy_mesh(mut triangle) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	mut pipeline := create_plasma_pipeline(mut renderer)!
	defer {
		renderer.destroy_custom_pipeline(mut pipeline) or {}
	}

	println('window open: close it to quit, or run ./custom_shader N for N frames')
	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// A custom pipeline is tied to the swapchain pass identity it was created for.
			renderer.destroy_custom_pipeline(mut pipeline)!
			renderer.resize(window.width, window.height)!
			pipeline = create_plasma_pipeline(mut renderer)!
		}
		frame_view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			// An out-of-date acquire can recreate the swapchain and invalidate the pass identity.
			renderer.destroy_custom_pipeline(mut pipeline) or {}
			pipeline = create_plasma_pipeline(mut renderer)!
			continue
		}
		t := f32(frame) * 0.016
		aspect := f32(renderer.width) / f32(renderer.height)
		// Neomys gives custom pipelines one Mat4 push constant. This shader only needs two floats,
		// so they go in the first row; the unused rows stay from the identity matrix.
		mut push := neomys.mat4_identity()
		push[0][0] = t
		push[0][1] = aspect
		renderer.draw_custom_handle(triangle, push, pipeline)!

		// The HUD is ordinary 2D drawing. It is recorded in the same view, after the custom draw, so
		// it appears over the plasma.
		renderer.draw_rect(22, 20, 560, 150, [f32(0.018), 0.028, 0.060, 0.86]!)!
		renderer.draw_rect(22, 20, 220, 3, [f32(1.0), 0.80, 0.48, 1.0])!
		renderer.draw_rect(242, 20, 180, 3, [f32(0.42), 0.80, 1.0, 1.0])!
		renderer.draw_rect(422, 20, 160, 3, [f32(1.0), 0.56, 0.44, 1.0])!
		font.draw_text(mut renderer, 36, 34, 3.8, 'CUSTOM SHADER', [f32(1.0), 0.92, 0.78, 1.0]!)!
		font.draw_text(mut renderer, 36, 72, 2.4, 'FULLSCREEN PLASMA  ·  USER SPIR-V', [
			f32(0.82),
			0.88,
			0.98,
			1.0,
		]!)!
		font.draw_text(mut renderer, 36, 102, 2.2, 'VERTEX POS  ·  COLOR  ·  UV  ·  PUSH CONSTANT', [
			f32(0.68),
			0.80,
			0.94,
			1.0,
		]!)!
		font.draw_text(mut renderer, 36, 132, 2.2, 'RESIZE REBUILDS THE PIPELINE', [
			f32(0.55),
			0.78,
			1.0,
			1.0,
		]!)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} custom-shader frames')
}
