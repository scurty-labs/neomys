module main

import neomys

// Custom pipelines declare the frame's instance binding, so a user vertex shader can draw the same
// mesh many times with one draw call. Two tinted instances must land in their own screen halves.

fn quad() neomys.Mesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-0.5), -0.5, 0.0]!
				color: white
				uv:    [f32(0.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(0.5), -0.5, 0.0]!
				color: white
				uv:    [f32(1.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(0.5), 0.5, 0.0]!
				color: white
				uv:    [f32(1.0), 1.0]!
			},
			neomys.Vertex{
				pos:   [f32(-0.5), 0.5, 0.0]!
				color: white
				uv:    [f32(0.0), 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 2, 3, 0]
	}
}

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
	mut mesh := renderer.upload_mesh(quad())!
	defer {
		renderer.destroy_mesh(mut mesh) or {}
	}
	mut target := renderer.create_render_target(64, 48)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	vert_file := $embed_file('../../shaders/desktop/batch_instanced.vert.spv')
	frag_file := $embed_file('../../shaders/desktop/batch.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	mut pipeline := renderer.create_custom_pipeline_for_target(target, vert_words, frag_words,
		neomys.CustomPipelineOptions{
			blend: false
		})!
	defer {
		renderer.destroy_custom_pipeline(mut pipeline) or {}
	}
	instances := [
		neomys.Instance{
			transform: neomys.mat4_translate(-0.5, 0, 0)
			tint:      [f32(1.0), 0.0, 0.0, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_translate(0.5, 0, 0)
			tint:      [f32(0.0), 1.0, 0.0, 1.0]!
		},
	]
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view_target)!
	renderer.draw_custom_instanced_handle(mesh, neomys.mat4_identity(), instances, pipeline)!
	renderer.end_view(mut view_target)!
	pixels := view_target.pixels()
	if pixels.len < 64 * 48 * 4 {
		return error('render target readback returned ${pixels.len} bytes')
	}
	left := (24 * 64 + 16) * 4
	right := (24 * 64 + 48) * 4
	if pixels[left] < 200 || pixels[left + 1] > 60 || pixels[left + 2] > 60 {
		return error('left instance is not red: ${pixels[left]}, ${pixels[left + 1]}, ${pixels[left + 2]}')
	}
	if pixels[right + 1] < 200 || pixels[right] > 60 || pixels[right + 2] > 60 {
		return error('right instance is not green: ${pixels[right]}, ${pixels[right + 1]}, ${pixels[right + 2]}')
	}
	println('ok: two custom-pipeline instances drew with their own transforms and tints')
}
