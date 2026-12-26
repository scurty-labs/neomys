module main

import math
import neomys
import os

// Acceptance test for the real Blender export in shrew/neomys-examples/assets/SpaceShip. The source GLB is kept
// next to the shipped meshopt-compressed GLB and both are rendered through the same camera. The test
// covers the material extensions the asset uses (KHR_materials_emissive_strength,
// KHR_materials_transmission, KHR_materials_ior), TEXCOORD_1 normal maps, embedded PNG images,
// meshopt decoding, and an
// end-to-end PBR render of both primitives.

fn ship_path(name string) string {
	return os.join_path(os.dir(os.abs_path(@FILE)), '..', '..', '..', 'neomys-examples', 'assets', 'SpaceShip',
		name)
}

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

fn check_ship_model(model neomys.GltfModel, hull_vertices int, texture_count int,
	glass_base_texture int, glass_normal_texture int, label string) ! {
	expect(model.meshes.len == 1, '${label} ship mesh count')!
	expect(model.meshes[0].primitives.len == 2, '${label} ship primitive count')!
	expect(model.materials.len == 2, '${label} ship material count')!
	expect(model.images.len == 4, '${label} ship image count')!
	expect(model.textures.len == texture_count, '${label} ship texture count')!
	expect(model.nodes.len == 1 && model.roots == [0], '${label} ship node hierarchy')!
	expect(model.nodes[0].transform == neomys.mat4_identity(), '${label} ship node transform')!

	hull := model.meshes[0].primitives[0].mesh
	glass := model.meshes[0].primitives[1].mesh
	expect(hull.vertices.len == hull_vertices && hull.indices.len == 857700, '${label} hull geometry')!
	expect(glass.vertices.len == 556 && glass.indices.len == 2136, '${label} glass geometry')!

	ship := model.materials[0]
	expect(ship.name == 'Ship_Baked', '${label} hull material name')!
	expect(ship.emissive_strength == 2.0, '${label} KHR_materials_emissive_strength')!
	expect(ship.base_color_texture.index == 2 && ship.normal_texture.index == 1
		&& ship.metallic_roughness_texture.index == 3 && ship.emissive_texture.index == 0,
		'${label} hull texture slots')!
	expect(ship.normal_texture.transform.uv_set == 1, '${label} normal map uses TEXCOORD_1')!
	expect(ship.double_sided, '${label} hull is double-sided')!

	canopy := model.materials[1]
	expect(canopy.name == 'Ship_Baked_Glass', '${label} glass material name')!
	expect(canopy.transmission == 0.85, '${label} KHR_materials_transmission')!
	expect(math.abs(canopy.ior - 1.45) < 0.0001, '${label} KHR_materials_ior')!
	expect(canopy.base_color_texture.index == glass_base_texture
		&& canopy.normal_texture.index == glass_normal_texture, '${label} glass texture slots')!
	expect(canopy.normal_texture.transform.uv_set == 1, '${label} glass normal map uses TEXCOORD_1')!
	for image in model.images {
		expect(image.mime_type == 'image/png' && image.data.len > 0,
			'${label} image ${image.name}')!
	}
}

fn ship_pixels(mut renderer neomys.Renderer, mut view neomys.View, model neomys.GltfModel,
	image_handles []neomys.TextureHandle, view_projection neomys.Mat4) ![]u8 {
	mut texture_sources := []int{len: model.textures.len}
	for i, texture in model.textures {
		texture_sources[i] = texture.source
	}
	mut meshes := []neomys.PbrMeshHandle{cap: model.meshes[0].primitives.len}
	mut materials := []neomys.Material{cap: model.meshes[0].primitives.len}
	for primitive in model.meshes[0].primitives {
		meshes << renderer.upload_pbr_mesh(primitive.mesh)!
		source := model.materials[primitive.material]
		mut desc := source.material_desc()
		if source.base_color_texture.index >= 0 {
			desc.base_color_map = image_handles[texture_sources[source.base_color_texture.index]]
		}
		if source.metallic_roughness_texture.index >= 0 {
			desc.metal_rough_map = image_handles[texture_sources[source.metallic_roughness_texture.index]]
		}
		if source.normal_texture.index >= 0 {
			desc.normal_map = image_handles[texture_sources[source.normal_texture.index]]
		}
		if source.emissive_texture.index >= 0 {
			desc.emissive_map = image_handles[texture_sources[source.emissive_texture.index]]
		}
		materials << renderer.create_material(desc)!
	}
	view.clear = [f32(0.02), 0.02, 0.03, 1.0]!
	renderer.begin_view(mut view)!
	for i, mesh in meshes {
		renderer.draw_pbr_handle(mesh, model.nodes[0].transform, view_projection, materials[i])!
	}
	renderer.end_view(mut view)!
	pixels := renderer.tonemap_pixels(view, 1.0)
	for mut material in materials {
		renderer.destroy_material(mut material) or {}
	}
	for mut mesh in meshes {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}
	return pixels
}

fn append_vertex_bits(mut key []u8, value f32) {
	bits := math.f32_bits(value)
	key << u8(bits & 0xff)
	key << u8((bits >> 8) & 0xff)
	key << u8((bits >> 16) & 0xff)
	key << u8((bits >> 24) & 0xff)
}

// gltfpack may renormalize an attribute by a fraction of a code; compare non-position attributes
// at 1e-2 precision while keeping positions bit-exact.
fn append_vertex_rounded(mut key []u8, value f32) {
	mut rounded := f32(math.round(f64(value) * 100) / 100)
	if rounded == 0 {
		rounded = 0
	}
	append_vertex_bits(mut key, rounded)
}

fn vertex_attribute_key(vertex neomys.PbrVertex, attribute string) string {
	mut key := []u8{cap: 16}
	match attribute {
		'position' {
			for value in vertex.pos {
				append_vertex_bits(mut key, value)
			}
		}
		'normal' {
			for value in vertex.normal {
				append_vertex_rounded(mut key, value)
			}
		}
		'color' {
			for value in vertex.color {
				append_vertex_bits(mut key, value)
			}
		}
		'uv0' {
			for value in vertex.uv {
				append_vertex_bits(mut key, value)
			}
		}
		'uv1' {
			for value in vertex.uv1 {
				append_vertex_bits(mut key, value)
			}
		}
		else { panic('unknown vertex attribute ${attribute}') }
	}
	return key.bytestr()
}

fn triangle_key(mesh neomys.PbrMesh, offset int, attribute string) string {
	mut triangle := []string{cap: 3}
	for i in 0 .. 3 {
		triangle << vertex_attribute_key(mesh.vertices[int(mesh.indices[offset + i])], attribute)
	}
	// Keep the cyclic order so a reversed triangle cannot pass as equal; rotations of the same
	// winding are equivalent and choose the lexicographically smallest one.
	first := triangle[0] + triangle[1] + triangle[2]
	second := triangle[1] + triangle[2] + triangle[0]
	third := triangle[2] + triangle[0] + triangle[1]
	mut result := first
	if second < result {
		result = second
	}
	if third < result {
		result = third
	}
	return result
}

fn triangle_counts(mesh neomys.PbrMesh, attribute string) map[string]int {
	mut counts := map[string]int{}
	for i := 0; i + 2 < mesh.indices.len; i += 3 {
		key := triangle_key(mesh, i, attribute)
		counts[key] = counts[key] + 1
	}
	return counts
}

fn position_key(vertex neomys.PbrVertex) string {
	return vertex_attribute_key(vertex, 'position')
}

fn vertices_by_position(mesh neomys.PbrMesh) map[string][]int {
	mut by_position := map[string][]int{}
	for i, vertex in mesh.vertices {
		by_position[position_key(vertex)] << i
	}
	return by_position
}

fn attribute_delta(a neomys.PbrVertex, b neomys.PbrVertex, attribute string) f32 {
	mut delta := f32(0)
	values_a := attribute_values(a, attribute)
	values_b := attribute_values(b, attribute)
	for i in 0 .. values_a.len {
		component := math.abs(values_a[i] - values_b[i])
		if component > delta {
			delta = component
		}
	}
	return delta
}

fn attribute_values(vertex neomys.PbrVertex, attribute string) []f32 {
	return match attribute {
		'normal' { [vertex.normal[0], vertex.normal[1], vertex.normal[2]] }
		'color' { [vertex.color[0], vertex.color[1], vertex.color[2], vertex.color[3]] }
		'uv0' { [vertex.uv[0], vertex.uv[1]] }
		'uv1' { [vertex.uv1[0], vertex.uv1[1]] }
		else { panic('unknown vertex attribute ${attribute}') }
	}
}

fn max_attribute_delta(source neomys.PbrMesh, compressed neomys.PbrMesh, attribute string) !f32 {
	compressed_by_position := vertices_by_position(compressed)
	mut max_delta := f32(0)
	for vertex in source.vertices {
		candidates := compressed_by_position[position_key(vertex)]
		if candidates.len == 0 {
			return error('no compressed vertex at ${vertex.pos}')
		}
		mut nearest := f32(1e30)
		for candidate in candidates {
			delta := attribute_delta(vertex, compressed.vertices[candidate], attribute)
			if delta < nearest {
				nearest = delta
			}
		}
		if nearest > max_delta {
			max_delta = nearest
		}
	}
	return max_delta
}

fn check_triangle_geometry(source neomys.GltfModel, compressed neomys.GltfModel) ! {
	for primitive in 0 .. source.meshes[0].primitives.len {
		source_mesh := source.meshes[0].primitives[primitive].mesh
		compressed_mesh := compressed.meshes[0].primitives[primitive].mesh
		source_counts := triangle_counts(source_mesh, 'position')
		compressed_counts := triangle_counts(compressed_mesh, 'position')
		expect(source_counts.len == compressed_counts.len,
			'meshopt position triangle count changed in primitive ${primitive}')!
		for key, count in source_counts {
			expect(compressed_counts[key] == count,
				'meshopt position geometry changed in primitive ${primitive}')!
		}
		for attribute in ['normal', 'color', 'uv0', 'uv1'] {
			forward := max_attribute_delta(source_mesh, compressed_mesh, attribute)!
			reverse := max_attribute_delta(compressed_mesh, source_mesh, attribute)!
			delta := if forward > reverse { forward } else { reverse }
			expect(delta <= 0.001,
				'meshopt ${attribute} delta ${delta} exceeds 1e-3 in primitive ${primitive}')!
		}
	}
}

fn render_stats(pixels []u8) (int, int) {
	mut lit := 0
	mut cyan := 0
	for pixel in 0 .. pixels.len / 4 {
		red := int(pixels[pixel * 4])
		green := int(pixels[pixel * 4 + 1])
		blue := int(pixels[pixel * 4 + 2])
		if red > 20 || green > 20 || blue > 20 {
			lit++
		}
		if green > 80 && blue > 80 && red < 80 {
			cyan++
		}
	}
	return lit, cyan
}

fn run() ! {
	source_path := ship_path('spaceship_source.glb')
	compressed_path := ship_path('spaceship.glb')
	source := neomys.load_gltf(source_path)!
	compressed := neomys.load_gltf(compressed_path)!
	check_ship_model(source, 546563, 6, 5, 4, 'source')!
	check_ship_model(compressed, 425669, 4, 2, 1, 'meshopt')!

	source_size := os.file_size(source_path)
	compressed_size := os.file_size(compressed_path)
	compressed_bytes := os.read_bytes(compressed_path)!
	expect(compressed_bytes.bytestr().contains('"EXT_meshopt_compression"'),
		'meshopt ship GLB does not use EXT_meshopt_compression')!
	expect(f64(compressed_size) < f64(source_size) * 0.6,
		'meshopt ship is not substantially smaller: ${compressed_size} vs ${source_size}')!
	expect(compressed.images.len == source.images.len, 'meshopt image count')!
	for i, image in compressed.images {
		expect(image.data == source.images[i].data, 'meshopt image ${i} changed')!
	}
	check_triangle_geometry(source, compressed)!

	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target_with_options(256, 256, neomys.RenderTargetOptions{
		color_format: .rgba16_sfloat
	})!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!

	mut images := []neomys.Texture{len: source.images.len}
	for i, image in source.images {
		images[i] = renderer.load_texture_memory(image.data, image.name, neomys.TextureOptions{
			srgb:    i == 0 || i == 2
			mipmaps: true
			wrap:    .repeat
		})!
	}
	defer {
		for mut image in images {
			renderer.destroy_texture(mut image) or {}
		}
	}
	mut image_handles := []neomys.TextureHandle{len: images.len}
	for i, image in images {
		image_handles[i] = image.handle() or { return error('ship image ${i} has no handle') }
	}
	mut min := [f32(1e30), 1e30, 1e30]!
	mut max := [f32(-1e30), -1e30, -1e30]!
	for primitive in source.meshes[0].primitives {
		for vertex in primitive.mesh.vertices {
			for axis in 0 .. 3 {
				if vertex.pos[axis] < min[axis] {
					min[axis] = vertex.pos[axis]
				}
				if vertex.pos[axis] > max[axis] {
					max[axis] = vertex.pos[axis]
				}
			}
		}
	}
	center := [f32((min[0] + max[0]) / 2), (min[1] + max[1]) / 2, (min[2] + max[2]) / 2]!
	mut radius := max[0] - min[0]
	if max[1] - min[1] > radius {
		radius = max[1] - min[1]
	}
	if max[2] - min[2] > radius {
		radius = max[2] - min[2]
	}
	eye := [f32(center[0] + radius * 1.9), center[1] + radius * 0.35, center[2] + radius * 0.35]!
	camera := neomys.Camera{
		eye:    eye
		target: center
		up:     [f32(0), 1, 0]!
		fov_y:  0.8
		near:   radius * 0.01
		far:    radius * 20.0
	}
	view_projection := neomys.mat4_mul(camera.projection(1.0), camera.view())
	view.set_camera_position(eye)
	view.set_light([f32(-1.0), -0.4, -0.2]!, [f32(4.0), 4.0, 4.0]!)!

	source_pixels := ship_pixels(mut renderer, mut view, source, image_handles, view_projection)!
	compressed_pixels := ship_pixels(mut renderer, mut view, compressed, image_handles,
		view_projection)!
	expect(source_pixels.len == 256 * 256 * 4, 'source render readback size')!
	expect(compressed_pixels.len == source_pixels.len, 'meshopt render readback size')!

	source_lit, source_cyan := render_stats(source_pixels)
	compressed_lit, compressed_cyan := render_stats(compressed_pixels)
	expect(source_lit > 500 && compressed_lit > 500, 'ship hull renders visible pixels')!
	expect(source_cyan > 4 && compressed_cyan > 4, 'ship emissive engine glow renders')!

	mut changed := 0
	mut max_delta := 0
	mut sum_delta := i64(0)
	for i in 0 .. source_pixels.len {
		a := int(source_pixels[i])
		b := int(compressed_pixels[i])
		delta := if a > b { a - b } else { b - a }
		if delta > 0 {
			changed++
		}
		if delta > max_delta {
			max_delta = delta
		}
		sum_delta += delta
	}
	mean_delta := f64(sum_delta) / f64(source_pixels.len)
	println('meshopt render diff: changed=${changed} max=${max_delta} mean=${mean_delta:.6f}')
	// Reordering/merging identical vertices during meshopt compression can change a handful of
	// rasterization tie-breaks, and software Vulkan rounds them slightly differently. The decoded
	// float data is unchanged and the visible render stays the same.
	expect(max_delta <= 8, 'meshopt render changed by ${max_delta}/255')!
	expect(changed <= 16, 'meshopt render changed ${changed} channels')!
	expect(mean_delta < 0.001, 'meshopt render mean delta ${mean_delta:.6f}')!

	println('ok: ship GLB geometry, material extensions, textures and PBR render')
	println('ok: EXT_meshopt_compression decodes ${compressed_size} bytes vs ${source_size} source (${changed} channels differ by <= ${max_delta})')
}
