module main

import neomys

// Phase 0: the material ABI compiles, texture/shader handles are leases, and destruction order is
// enforced instead of left to documentation.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn expect(ok bool, what string) ! {
	if !ok {
		return error(what)
	}
}

fn expect_error(errored bool, what string) ! {
	if !errored {
		return error('${what} unexpectedly succeeded')
	}
}

fn custom_fragment() []u32 {
	file := $embed_file('../../shaders/desktop/material_procedural.frag.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	return words
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}

	// A material locks every texture it borrows; the texture cannot be destroyed first.
	mut texture := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	texture_handle := texture.handle() or {
		return error('live texture did not produce a handle')
	}
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color_map: texture_handle
	})!
	mut failed := false
	renderer.destroy_texture(mut texture) or { failed = true }
	expect_error(failed, 'destroying a texture referenced by a material')!
	renderer.destroy_material(mut material)!
	renderer.destroy_texture(mut texture)!

	// The copied handle is stale after destruction.
	failed = false
	renderer.create_material(neomys.MaterialDesc{
		base_color_map: texture_handle
	}) or { failed = true }
	expect_error(failed, 'creating a material from a stale texture handle')!

	// A material shader follows the same rule.
	mut shader := renderer.create_material_shader(custom_fragment(),
		neomys.MaterialShaderOptions{})!
	mut shader_material := renderer.create_material(neomys.MaterialDesc{
		shader: shader
	})!
	failed = false
	renderer.destroy_material_shader(mut shader) or { failed = true }
	expect_error(failed, 'destroying a shader referenced by a material')!
	renderer.destroy_material(mut shader_material)!
	renderer.destroy_material_shader(mut shader)!
	failed = false
	renderer.create_material(neomys.MaterialDesc{
		shader: shader
	}) or { failed = true }
	expect_error(failed, 'creating a material from a stale shader')!

	// Render-target textures are borrowed too: the target must outlive the material.
	mut target := renderer.create_render_target(8, 8)!
	target_handle := target.texture.handle() or {
		return error('render-target texture did not produce a handle')
	}
	mut target_material := renderer.create_material(neomys.MaterialDesc{
		base_color_map: target_handle
	})!
	failed = false
	renderer.destroy_render_target(mut target) or { failed = true }
	expect_error(failed, 'destroying a render target referenced by a material')!
	renderer.destroy_material(mut target_material)!
	renderer.destroy_render_target(mut target)!

	// Materials without maps are valid and hold no locks.
	mut plain := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.8), 0.5, 0.2, 1]!
		metallic:   1.0
		roughness:  0.35
	})!
	expect(plain.desc.metallic == 1.0, 'material description kept its factors')!
	renderer.destroy_material(mut plain)!

	// PBR geometry scaffolding compiles and preserves the legacy fields.
	lit := neomys.cube_lit_mesh()
	pbr := neomys.pbr_mesh_from_lit(lit)
	expect(pbr.vertices.len == lit.vertices.len, 'PBR conversion keeps every vertex')!
	expect(pbr.indices.len == lit.indices.len, 'PBR conversion keeps every index')!
	expect(pbr.vertices[0].normal == lit.vertices[0].normal, 'PBR conversion keeps normals')!

	// A shader module must not outlive the renderer that owns the device. The renderer tracks live
	// material shader modules so validation's device-destroy check sees no leak here.
	mut short_lived := neomys.create_headless_renderer()!
	_ := short_lived.create_material_shader(custom_fragment(), neomys.MaterialShaderOptions{})!
	short_lived.destroy()
	println('ok: material ABI and texture/shader lifetime locks')
}
