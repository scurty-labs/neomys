module main

import neomys
import os

// Renderer features added for the nature scene: material-split OBJs, file PNGs, alpha-tested
// two-sided foliage, textured instancing, distance fog and one batched shadow map for several meshes.

const width = 128
const height = 128
const asset_dir = 'shrew/neomys-examples/assets/StylizedNatureMegaKit'

// Resolve assets from the harness ROOT when it is set, relative to this source file, or from the
// repository root. The fallbacks keep a directly run binary working from either supported directory.
fn asset_root() string {
	root := os.getenv('ROOT')
	if root != '' {
		candidate := os.join_path(root, '..', 'neomys-examples', 'assets', 'StylizedNatureMegaKit')
		if os.exists(candidate) {
			return candidate
		}
	}
	near_source := os.join_path(os.dir(os.abs_path(@FILE)), '..', '..', '..', 'neomys-examples',
		'assets', 'StylizedNatureMegaKit')
	for candidate in [near_source, '../neomys-examples/assets/StylizedNatureMegaKit', asset_dir] {
		if os.exists(candidate) {
			return candidate
		}
	}
	return asset_dir
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	assets := asset_root()
	model := neomys.load_obj_model('${assets}/OBJ/CommonTree_1.obj')!
	assert model.parts.len == 2, 'tree should split into bark and leaves, got ${model.parts.len}'
	mut materials := []string{}
	for part in model.parts {
		assert part.mesh.vertices.len > 0 && part.mesh.indices.len > 0
		for index in part.mesh.indices {
			assert int(index) < part.mesh.vertices.len
		}
		materials << part.material
		assert part.texture.ends_with('.png'), 'every material should have a diffuse map'
	}
	assert 'Bark_NormalTree' in materials
	assert 'Leaves_NormalTree' in materials

	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut leaf_texture := renderer.load_texture_file('${assets}/Textures/Leaves_NormalTree_C.png',
		neomys.TextureOptions{
			mipmaps: true
			wrap:    .repeat
		})!
	assert leaf_texture.width == 1024 && leaf_texture.height == 1024
	assert leaf_texture.mip_levels > 1, 'PNG loader must build the requested mip chain'
	renderer.destroy_texture(mut leaf_texture)!

	mut target := renderer.create_render_target(width, height)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	view.set_ambient([f32(1.0), 1.0, 1.0]!)
	view.set_light([f32(0.0), -1.0, -0.5]!, [f32(0.0), 0.0, 0.0]!)!

	// Alpha cutoff: the left texel is opaque red, the right is transparent green.
	mut alpha_texture := renderer.create_texture_with_options(2, 1, [
		u8(255),
		0,
		0,
		255,
		u8(0),
		255,
		0,
		0,
	], neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut alpha_texture) or {}
	}
	mut full_quad := renderer.upload_lit_mesh(lit_quad_at([f32(0.0), 0.0, 1.0]!, -1.0, 1.0, 0.5))!
	defer {
		renderer.destroy_lit_mesh(mut full_quad) or {}
	}
	view.set_alpha_cutoff(0.5)!
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle_textured_masked(full_quad, neomys.mat4_identity(),
		neomys.mat4_identity(), alpha_texture)!
	renderer.end_view(mut view)!
	alpha_pixels := view.pixels()
	check(alpha_pixels, 32, 64, 'opaque alpha texel is drawn', 255, 0, 0)!
	check(alpha_pixels, 96, 64, 'transparent texel is discarded', 0, 0, 255)!

	// Textured instancing: two red quads use the per-draw texture, not the renderer's white fallback.
	mut red_texture := renderer.create_texture(1, 1, [u8(255), 0, 0, 255])!
	defer {
		renderer.destroy_texture(mut red_texture) or {}
	}
	mut small_quad := renderer.upload_lit_mesh(lit_quad_at([f32(0.0), 0.0, 1.0]!, -0.25,
		0.25, 0.5))!
	defer {
		renderer.destroy_lit_mesh(mut small_quad) or {}
	}
	instances := [
		neomys.Instance{
			transform: neomys.mat4_translate(-0.5, 0, 0)
			tint:      [f32(1.0), 1.0, 1.0, 1.0]!
		},
		neomys.Instance{
			transform: neomys.mat4_translate(0.5, 0, 0)
			tint:      [f32(1.0), 1.0, 1.0, 1.0]!
		},
	]
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_lit_instanced_handle_textured(small_quad, neomys.mat4_identity(), red_texture,
		instances)!
	renderer.end_view(mut view)!
	instanced_pixels := view.pixels()
	check(instanced_pixels, 32, 64, 'first textured instance', 255, 0, 0)!
	check(instanced_pixels, 96, 64, 'second textured instance', 255, 0, 0)!

	// Alpha-tested instancing uses the same per-draw texture and the no-culling pipeline.
	masked_identity := [neomys.Instance{
		transform: neomys.mat4_identity()
		tint:      [f32(1.0), 1.0, 1.0, 1.0]!
	}]
	view.clear = [f32(0.0), 0.0, 1.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_lit_instanced_handle_textured_masked(full_quad, neomys.mat4_identity(),
		alpha_texture, masked_identity)!
	renderer.end_view(mut view)!
	masked_pixels := view.pixels()
	check(masked_pixels, 32, 64, 'masked instance keeps opaque texels', 255, 0, 0)!
	check(masked_pixels, 96, 64, 'masked instance discards clear texels', 0, 0, 255)!

	// Distance fog: a red quad 9.5 units from the camera with density 1 becomes the fog colour.
	view.set_camera_position([f32(0.0), 0.0, 10.0]!)
	view.set_fog([f32(0.0), 0.0, 1.0]!, 1.0, 0.0)!
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle_textured(full_quad, neomys.mat4_identity(), neomys.mat4_identity(),
		alpha_texture)!
	renderer.end_view(mut view)!
	fog_pixels := view.pixels()
	fog := pixel(fog_pixels, 32, 64)
	assert fog[2] > 150, 'dense fog should read blue, got ${fog}'
	view.set_fog([f32(0.0), 0.0, 0.0]!, 0.0, 0.0)!
	view.set_camera_position([f32(0.0), 0.0, 0.0]!)

	// Batched shadows: two caster meshes at different x positions share one depth map. Both receiver
	// regions must darken, which a one-caster override could not do.
	mut receiver := renderer.upload_lit_mesh(lit_quad_at([f32(0.0), 0.0, 1.0]!, -1.0, 1.0, 0.5))!
	defer {
		renderer.destroy_lit_mesh(mut receiver) or {}
	}
	mut caster_left := renderer.upload_lit_mesh(lit_quad_at([f32(0.0), 0.0, 1.0]!, -0.8,
		-0.2, 0.3))!
	defer {
		renderer.destroy_lit_mesh(mut caster_left) or {}
	}
	mut caster_right := renderer.upload_lit_mesh(lit_quad_at([f32(0.0), 0.0, 1.0]!, 0.2, 0.8,
		0.3))!
	defer {
		renderer.destroy_lit_mesh(mut caster_right) or {}
	}
	identity_instance := [neomys.Instance{
		transform: neomys.mat4_identity()
		tint:      [f32(1.0), 1.0, 1.0, 1.0]!
	}]
	view.set_ambient([f32(0.2), 0.2, 0.2]!)
	view.set_light([f32(0.0), -1.0, -0.5]!, [f32(1.0), 1.0, 1.0]!)!
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle(receiver, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut view)!
	lit_receiver := view.pixels()
	baseline_left := pixel(lit_receiver, 32, 64)
	baseline_right := pixel(lit_receiver, 96, 64)
	mut shadow := renderer.create_shadow_map(64)!
	defer {
		renderer.destroy_shadow_map(mut shadow) or {}
	}
	renderer.render_shadow_map_batch(mut view, mut shadow, neomys.mat4_identity(), [
		neomys.ShadowCaster{
			mesh:      caster_left
			instances: identity_instance
		},
		neomys.ShadowCaster{
			mesh:      caster_right
			instances: identity_instance
		},
	])!
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle(receiver, neomys.mat4_identity(), neomys.mat4_identity())!
	renderer.end_view(mut view)!
	shadowed := view.pixels()
	assert pixel(shadowed, 32, 64)[0] < baseline_left[0] - 10, 'left caster did not darken the receiver'
	assert pixel(shadowed, 96, 64)[0] < baseline_right[0] - 10, 'right caster did not darken the receiver'

	println('ok: material OBJ, PNG, alpha cutoff, textured/masked instancing, fog, batched shadows')
}

// A lit quad in NDC at the given x span and z. Counter-clockwise from +z.
fn lit_quad_at(normal [3]f32, x0 f32, x1 f32, z f32) neomys.LitMesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [x0, -1.0, z]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: normal
			},
			neomys.LitVertex{
				pos:    [x0, 1.0, z]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: normal
			},
			neomys.LitVertex{
				pos:    [x1, 1.0, z]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: normal
			},
			neomys.LitVertex{
				pos:    [x1, -1.0, z]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: normal
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	index := (y * width + x) * 4
	return [pixels[index], pixels[index + 1], pixels[index + 2]]!
}

fn check(pixels []u8, x int, y int, what string, r u8, g u8, b u8) ! {
	got := pixel(pixels, x, y)
	if difference(got[0], r) > 20 || difference(got[1], g) > 20
		|| difference(got[2], b) > 20 {
		return error('${what}: (${x}, ${y}) is (${got[0]}, ${got[1]}, ${got[2]})')
	}
}

fn difference(a u8, b u8) int {
	d := int(a) - int(b)
	return if d < 0 { -d } else { d }
}
