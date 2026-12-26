module main

import neomys

fn custom_vert_words() []u32 {
	file := $embed_file('../../shaders/desktop/custom.vert.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	return words
}

fn custom_frag_words() []u32 {
	file := $embed_file('../../shaders/desktop/custom.frag.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	return words
}

fn batch_instanced_words() []u32 {
	file := $embed_file('../../shaders/desktop/batch_instanced.vert.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	return words
}

// The custom pipeline contract is derived from the vertex entry point's Input variables, not just
// from the fixed Vertex/Instance layout.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	custom := neomys.reflect_vertex_inputs(custom_vert_words())!
	if custom.len != 3 || custom[0].location != 0 || custom[0].format != 'vec3'
		|| custom[1].location != 1 || custom[1].format != 'vec4'
		|| custom[2].location != 2 || custom[2].format != 'vec2' {
		return error('custom.vert reflection was not the expected three vertex attributes: ${custom}')
	}
	instanced := neomys.reflect_vertex_inputs(batch_instanced_words())!
	if instanced.len != 8 || instanced[7].location != 7 || instanced[7].binding != 1 {
		return error('batch_instanced.vert reflection did not include the instance inputs: ${instanced}')
	}

	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(32, 32)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut pipeline := renderer.create_custom_pipeline_for_target(target,
		custom_vert_words(), custom_frag_words(), neomys.CustomPipelineOptions{})!
	defer {
		renderer.destroy_custom_pipeline(mut pipeline) or {}
	}
	reflection := pipeline.reflection()
	if reflection.vertex_attributes.len != 3 || reflection.vertex_bindings != 1 {
		return error('custom pipeline did not record its reflected vertex layout: ${reflection}')
	}
	println('ok: custom vertex layouts are reflected from SPIR-V and used by the pipeline')
}
