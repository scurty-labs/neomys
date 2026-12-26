module main

import encoding.base64
import math
import neomys.mathx
import neomys
import os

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

fn run() ! {
	bin := triangle_buffer()
	b64 := base64.encode(bin)
	image_b64 := base64.encode([u8(1), 2, 3, 4, 5])
	text := gltf_text('data:application/octet-stream;base64,${b64}', bin.len, image_b64)
	model := neomys.parse_gltf(text, '')!
	expect(model.materials.len == 1, 'glTF material count')!
	expect(model.meshes.len == 1 && model.meshes[0].primitives.len == 1,
		'glTF mesh and primitive count')!
	primitive := model.meshes[0].primitives[0]
	mesh := primitive.mesh
	expect(mesh.vertices.len == 3 && mesh.indices.len == 3, 'glTF triangle geometry')!
	expect(mesh.vertices[1].pos == [f32(1), 0, 0]!, 'glTF POSITION accessor')!
	expect(mesh.vertices[0].uv == [f32(0), 0]! && mesh.vertices[1].uv == [f32(1), 0]!,
		'glTF TEXCOORD_0 accessor')!
	expect(mesh.vertices[0].normal == [f32(0), 0, 1]!, 'glTF NORMAL accessor')!

	material := model.materials[0]
	expect(material.name == 'Mat', 'glTF material name')!
	expect(material.base_color == [f32(0.2), 0.4, 0.6, 1]!, 'glTF baseColorFactor')!
	expect(material.ior == 1.33, 'glTF KHR_materials_ior')!
	expect(material.metallic == 0.8 && material.roughness == 0.3, 'glTF metallic-roughness factors')!
	expect(material.alpha_mode == .mask && material.alpha_cutoff == 0.25,
		'glTF alpha mode and cutoff')!
	expect(material.double_sided, 'glTF doubleSided')!
	expect(material.base_color_texture.index == 0, 'glTF base colour texture')!
	expect(material.metallic_roughness_texture.index == 0, 'glTF ORM texture')!
	expect(material.normal_texture.index == 0 && material.normal_scale == 0.75,
		'glTF normal texture and scale')!
	expect(material.occlusion_texture.index == 0 && material.occlusion_strength == 0.5,
		'glTF occlusion texture and strength')!
	expect(material.emissive_texture.index == 0, 'glTF emissive texture')!
	expect(material.emissive == [f32(0.1), 0.2, 0.3]!, 'glTF emissiveFactor')!
	expect(model.images.len == 1 && model.images[0].data == [u8(1), 2, 3, 4, 5],
		'glTF data URI image')!
	expect(model.textures[0].source == 0 && model.textures[0].sampler == 0,
		'glTF texture source and sampler')!
	expect(model.samplers[0].mag_filter == .linear, 'glTF magFilter')!
	expect(model.samplers[0].min_filter == .nearest, 'glTF minFilter')!
	expect(model.samplers[0].wrap_s == .clamp && model.samplers[0].wrap_t == .mirror,
		'glTF wrap modes')!

	// minFilter also accepts the standard mipmap modes; each keeps its base minification filter.
	sampler_json := '{"minFilter":9987},{"minFilter":9985},' +
		'{"minFilter":9986},{"minFilter":9984}'
	mipmap_samplers := neomys.parse_gltf(sampler_text(sampler_json), '')!
	expect(mipmap_samplers.samplers[0].min_filter == .linear, 'glTF LINEAR_MIPMAP_LINEAR')!
	expect(mipmap_samplers.samplers[1].min_filter == .linear, 'glTF LINEAR_MIPMAP_NEAREST')!
	expect(mipmap_samplers.samplers[2].min_filter == .nearest, 'glTF NEAREST_MIPMAP_LINEAR')!
	expect(mipmap_samplers.samplers[3].min_filter == .nearest, 'glTF NEAREST_MIPMAP_NEAREST')!
	mut sampler_error := ''
	neomys.parse_gltf(sampler_text('{"magFilter":9987}'), '') or { sampler_error = err.str() }
	expect(sampler_error.contains('magFilter 9987'),
		'mipmap modes are invalid for glTF magFilter')!
	sampler_error = ''
	neomys.parse_gltf(sampler_text('{"minFilter":9980}'), '') or { sampler_error = err.str() }
	expect(sampler_error.contains('minFilter 9980'), 'unknown glTF minFilter is rejected')!
	// KHR_texture_basisu redirects the effective source to the KTX2 image.
	basisu := neomys.parse_gltf('{"asset":{"version":"2.0"},"extensionsRequired":["KHR_texture_basisu"],"images":[{"uri":"data:image/png;base64,AA=="},{"uri":"data:image/ktx2;base64,AA=="}],"textures":[{"source":0,"extensions":{"KHR_texture_basisu":{"source":1}}}]}', '')!
	expect(basisu.textures[0].source == 1 && basisu.textures[0].basisu,
		'KHR_texture_basisu source override')!
	expect(model.nodes.len == 1 && model.nodes[0].mesh == 0, 'glTF node mesh')!
	expect(model.nodes[0].transform[0][3] == 1.0 && model.nodes[0].transform[1][3] == 2.0
		&& model.nodes[0].transform[2][3] == 3.0, 'glTF node translation')!
	expect(model.roots == [0], 'glTF scene roots')!
	multi := neomys.parse_gltf('{"asset":{"version":"2.0"},"scene":1,"scenes":[{"nodes":[0]},{"nodes":[1]}],"nodes":[{"translation":[1,0,0]},{"translation":[2,0,0]}]}',
		'')!
	expect(multi.roots == [1], 'glTF selects the requested scene')!
	expect(multi.nodes[1].transform[0][3] == 2.0, 'glTF multi-node world transform')!
	parented := neomys.parse_gltf('{"asset":{"version":"2.0"},"scenes":[{"nodes":[0]}],"nodes":[{"children":[1],"translation":[1,2,3]},{"translation":[4,5,6]}]}',
		'')!
	expect(parented.roots == [0], 'glTF parented scene root')!
	expect(parented.nodes[1].transform[0][3] == 5.0
		&& parented.nodes[1].transform[1][3] == 7.0
		&& parented.nodes[1].transform[2][3] == 9.0, 'glTF child world transform')!
	expect(parented.nodes[0].parent == -1 && parented.nodes[1].parent == 0,
		'glTF node parent indices')!
	expect(parented.nodes[0].local[0][3] == 1.0 && parented.nodes[0].local[1][3] == 2.0
		&& parented.nodes[0].local[2][3] == 3.0 && parented.nodes[1].local[0][3] == 4.0
		&& parented.nodes[1].local[1][3] == 5.0 && parented.nodes[1].local[2][3] == 6.0,
		'glTF node local transforms')!

	// Sparse accessors replace selected base elements and may also supply an accessor without a
	// bufferView. The second position below is replaced with (2, 3, 4).
	mut sparse_bin := []u8{}
	for value in [f32(0), 0, 0, 1, 0, 0, 0, 1, 0] {
		append_f32(mut sparse_bin, value)
	}
	sparse_bin << u8(1)
	sparse_bin << u8(0)
	for value in [f32(2), 3, 4] {
		append_f32(mut sparse_bin, value)
	}
	sparse_text := '{"asset":{"version":"2.0"},"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","sparse":{"count":1,"indices":{"bufferView":1,"componentType":5123},"values":{"bufferView":2}}}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":2},{"buffer":0,"byteOffset":38,"byteLength":12}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode(sparse_bin)}","byteLength":${sparse_bin.len}}]}'
	sparse := neomys.parse_gltf(sparse_text, '')!
	sparse_mesh := sparse.meshes[0].primitives[0].mesh
	expect(sparse_mesh.vertices.len == 3, 'sparse glTF vertex count')!
	expect(sparse_mesh.vertices[1].pos == [f32(2), 3, 4]!, 'sparse glTF replaces one position')!
	expect(sparse_mesh.vertices[0].pos == [f32(0), 0, 0]!, 'sparse glTF keeps base positions')!
	mut sparse_only_bin := []u8{}
	for index in [u16(0), 1, 2] {
		sparse_only_bin << u8(index & 0xff)
		sparse_only_bin << u8(index >> 8)
	}
	for value in [f32(1), 2, 3, 4, 5, 6, 7, 8, 9] {
		append_f32(mut sparse_only_bin, value)
	}
	sparse_only_text := '{"asset":{"version":"2.0"},"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"accessors":[{"componentType":5126,"count":3,"type":"VEC3","sparse":{"count":3,"indices":{"bufferView":0,"componentType":5123},"values":{"bufferView":1}}}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":6},{"buffer":0,"byteOffset":6,"byteLength":36}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode(sparse_only_bin)}","byteLength":${sparse_only_bin.len}}]}'
	sparse_only := neomys.parse_gltf(sparse_only_text, '')!
	sparse_only_mesh := sparse_only.meshes[0].primitives[0].mesh
	expect(sparse_only_mesh.vertices.len == 3, 'sparse-only glTF vertex count')!
	expect(sparse_only_mesh.vertices[0].pos == [f32(1), 2, 3]!
		&& sparse_only_mesh.vertices[1].pos == [f32(4), 5, 6]!
		&& sparse_only_mesh.vertices[2].pos == [f32(7), 8, 9]!, 'sparse-only glTF positions')!
	normalized_text := '{"asset":{"version":"2.0"},"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"accessors":[{"bufferView":0,"componentType":5120,"normalized":true,"count":3,"type":"VEC3"}],"bufferViews":[{"buffer":0,"byteLength":9}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode([
		u8(0x80),
		0x80,
		0x80,
		0x00,
		0x00,
		0x00,
		0x7f,
		0x7f,
		0x7f,
	])}","byteLength":9}]}'
	normalized := neomys.parse_gltf(normalized_text, '')!
	normalized_mesh := normalized.meshes[0].primitives[0].mesh
	expect(normalized_mesh.vertices[0].pos == [f32(-1), -1, -1]!
		&& normalized_mesh.vertices[2].pos == [f32(1), 1, 1]!, 'normalized signed accessor clamps')!
	ior_required := neomys.parse_gltf('{"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_ior"],"materials":[{"extensions":{"KHR_materials_ior":{"ior":0}}}]}',
		'')!
	expect(ior_required.materials[0].ior == 0, 'required KHR_materials_ior and zero IOR')!
	if _ := neomys.parse_gltf('{"asset":{"version":"2.0"},"materials":[{"extensions":{"KHR_materials_ior":{"ior":0.5}}}]}',
		'') {
		return error('glTF accepted an IOR between 0 and 1')
	}

	// A GLB uses the same geometry without a buffer URI; the BIN chunk backs buffer 0.
	glb_json := gltf_text('', bin.len, image_b64)
	glb := make_glb(glb_json, bin)
	glb_model := neomys.parse_glb(glb)!
	expect(glb_model.meshes[0].primitives[0].mesh.vertices.len == 3, 'GLB mesh loads')!
	expect(glb_model.materials[0].alpha_mode == .mask, 'GLB material loads')!

	// Embedded buffer-view images borrow the loader's backing buffer. The public memory parsers
	// take one owned copy, so reusing the caller's buffer must not change image.data.
	embedded_image_json := '{"asset":{"version":"2.0"},"images":[{"name":"Embedded","mimeType":"image/png","bufferView":0}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":4}],"buffers":[{"byteLength":4}]}'
	mut embedded_glb := make_glb(embedded_image_json, [u8(1), 2, 3, 4])
	embedded_model := neomys.parse_glb(embedded_glb)!
	embedded_glb[embedded_glb.len - 4] = 0
	expect(embedded_model.images.len == 1 && embedded_model.images[0].data == [u8(1), 2, 3, 4],
		'GLB buffer-view image stays owned by parse_glb')!
	mut memory_glb := make_glb(embedded_image_json, [u8(5), 6, 7, 8])
	memory_model := neomys.parse_gltf_memory(memory_glb, '')!
	memory_glb[memory_glb.len - 4] = 0
	expect(memory_model.images.len == 1 && memory_model.images[0].data == [u8(5), 6, 7, 8],
		'GLB buffer-view image stays owned by parse_gltf_memory')!

	// External .bin files resolve relative to the .gltf path.
	temp_dir := os.join_path(os.temp_dir(), 'neomys_gltf_${os.getpid()}')
	os.mkdir_all(temp_dir)!
	defer {
		os.rmdir_all(temp_dir) or {}
	}
	bin_path := os.join_path(temp_dir, 'triangle.bin')
	gltf_path := os.join_path(temp_dir, 'triangle.gltf')
	os.write_file_array(bin_path, bin)!
	os.write_file(gltf_path, gltf_text('triangle.bin', bin.len, image_b64))!
	external := neomys.load_gltf(gltf_path)!
	expect(external.meshes[0].primitives[0].mesh.vertices[2].pos == [f32(0), 1, 0]!,
		'external glTF buffer path')!

	// Unsupported modes fail before any geometry is built.
	mut mode_error := ''
	neomys.parse_gltf('{"asset":{"version":"2.0"},"meshes":[{"primitives":[{"attributes":{},"mode":1}]}]}',
		'') or { mode_error = err.str() }
	expect(mode_error.contains('mode 1'), 'unsupported primitive mode error')!
	mut skin_error := ''
	neomys.parse_gltf('{"asset":{"version":"2.0"},"skins":[{}]}', '') or {
		skin_error = err.str()
	}
	expect(skin_error.contains('no joints'), 'empty skin error is explicit')!
	// Animation: one node, one translation channel with three keyframes. The
	// sampler input is SCALAR time, the output VEC3; both use the normal accessor
	// path, so this also proves animation data shares the geometry reader.
	mut anim_bin := []u8{}
	for value in [f32(0), 1, 2] {
		append_f32(mut anim_bin, value)
	}
	for value in [f32(0), 0, 0, 2, 4, 6, 4, 0, 0] {
		append_f32(mut anim_bin, value)
	}
	anim_text := '{"asset":{"version":"2.0"},"nodes":[{"translation":[0,0,0]}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"SCALAR"},{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":12},{"buffer":0,"byteOffset":12,"byteLength":36}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode(anim_bin)}","byteLength":${anim_bin.len}}],"animations":[{"name":"Hover","samplers":[{"input":0,"output":1,"interpolation":"LINEAR"}],"channels":[{"sampler":0,"target":{"node":0,"path":"translation"}}]}]}'
	animated := neomys.parse_gltf(anim_text, '')!
	expect(animated.animations.len == 1, 'glTF animation count')!
	animation := animated.animations[0]
	expect(animation.name == 'Hover' && animation.channels.len == 1,
		'glTF animation name and channel')!
	expect(animation.duration == 2.0, 'glTF animation duration')!
	anim_channel := animation.channels[0]
	expect(anim_channel.node == 0 && anim_channel.path == 'translation',
		'glTF animation target')!
	expect(anim_channel.times == [f32(0), 1, 2], 'glTF animation key times')!
	expect(anim_channel.values[1] == [f32(2), 4, 6]!, 'glTF animation key values')!
	expect(anim_channel.interpolation == 'LINEAR', 'glTF animation interpolation')!
	anim_clip := animation.to_clip()
	expect(anim_clip.duration == 2.0 && anim_clip.channels.len == 1, 'glTF clip mapping')!
	mid := anim_clip.sample(0, 0.5)
	expect(mid[0] > 0.999 && mid[0] < 1.001 && mid[1] > 1.999 && mid[1] < 2.001
		&& mid[2] > 2.999 && mid[2] < 3.001, 'glTF clip samples the interpolated key')!
	// A weights channel with a valid morph mesh is decoded into one row per key.
	// CUBICSPLINE samplers store three output rows per key (in tangent, value, out tangent).
	mut cubic_bin := []u8{}
	for value in [f32(0), 1] {
		append_f32(mut cubic_bin, value)
	}
	for value in [f32(0), 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0] {
		append_f32(mut cubic_bin, value)
	}
	cubic_text := '{"asset":{"version":"2.0"},"nodes":[{}],"accessors":[{"bufferView":0,"componentType":5126,"count":2,"type":"SCALAR"},{"bufferView":1,"componentType":5126,"count":6,"type":"VEC3"}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":8},{"buffer":0,"byteOffset":8,"byteLength":72}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode(cubic_bin)}","byteLength":${cubic_bin.len}}],"animations":[{"samplers":[{"input":0,"output":1,"interpolation":"CUBICSPLINE"}],"channels":[{"sampler":0,"target":{"node":0,"path":"translation"}}]}]}'
	cubic_model := neomys.parse_gltf(cubic_text, '')!
	cubic_channel := cubic_model.animations[0].channels[0]
	expect(cubic_channel.interpolation == 'CUBICSPLINE' && cubic_channel.values.len == 6,
		'CUBICSPLINE stores three rows per key')!
	cubic_clip := cubic_model.animations[0].to_clip()
	expect(cubic_clip.channels[0].cubic, 'CUBICSPLINE maps to a cubic clip channel')!
	expect(cubic_clip.channels[0].keys[0].tangent_out == [f32(1), 0, 0, 0]!
		&& cubic_clip.channels[0].keys[1].tangent_in == [f32(0), 0, 0, 0]!,
		'CUBICSPLINE tangents land on their keys')!
	cubic_mid := cubic_clip.sample(0, 0.5)
	expect(cubic_mid[0] > 1.124 && cubic_mid[0] < 1.126, 'CUBICSPLINE Hermite samples mid-span')!
	// A CUBICSPLINE sampler must carry three values per key.
	mut cubic_error := ''
	neomys.parse_gltf('{"asset":{"version":"2.0"},"nodes":[{}],"accessors":[{"bufferView":0,"componentType":5126,"count":1,"type":"SCALAR"},{"bufferView":1,"componentType":5126,"count":1,"type":"VEC3"}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":4},{"buffer":0,"byteOffset":4,"byteLength":12}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode(anim_bin)}","byteLength":${anim_bin.len}}],"animations":[{"samplers":[{"input":0,"output":1,"interpolation":"CUBICSPLINE"}],"channels":[{"sampler":0,"target":{"node":0,"path":"translation"}}]}]}',
		'') or { cubic_error = err.str() }
	expect(cubic_error.contains('CUBICSPLINE'), 'malformed CUBICSPLINE error is explicit')!
	mut morph_error := ''
	neomys.parse_gltf('{"asset":{"version":"2.0"},"meshes":[{"primitives":[{"attributes":{"POSITION":0},"targets":[{"TEXCOORD_0":0}]}]}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}],"bufferViews":[{"buffer":0,"byteLength":36}],"buffers":[{"uri":"data:application/octet-stream;base64,${b64}","byteLength":${bin.len}}]}',
		'') or { morph_error = err.str() }
	expect(morph_error.contains('TEXCOORD_0'), 'unsupported morph target attribute error is explicit')!

	// Texture-info validation is explicit: only TEXCOORD_0 and TEXCOORD_1 are supported, a
	// primitive must supply the set its material asks for, and unknown required extensions fail.
	mut uv_error := ''
	neomys.parse_gltf('{"asset":{"version":"2.0"},"images":[{"uri":"data:image/png;base64,${image_b64}"}],"textures":[{"source":0}],"materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0,"texCoord":2}}}]}',
		'') or { uv_error = err.str() }
	expect(uv_error.contains('texCoord 2'), 'unsupported texCoord set error')!
	mut missing_uv1 := ''
	neomys.parse_gltf('{"asset":{"version":"2.0"},"images":[{"uri":"data:image/png;base64,${image_b64}"}],"textures":[{"source":0}],"materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0,"texCoord":1}}}],"meshes":[{"primitives":[{"attributes":{"POSITION":0},"material":0}]}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}],"bufferViews":[{"buffer":0,"byteLength":36}],"buffers":[{"uri":"data:application/octet-stream;base64,${b64}","byteLength":${bin.len}}]}',
		'') or { missing_uv1 = err.str() }
	expect(missing_uv1.contains('no TEXCOORD_1'), 'missing TEXCOORD_1 error')!
	mut extension_error := ''
	neomys.parse_gltf('{"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_volume"]}',
		'') or { extension_error = err.str() }
	expect(extension_error.contains('KHR_materials_volume'), 'unsupported required extension error')!
	clearcoat := neomys.parse_gltf('{"asset":{"version":"2.0"},"extensionsRequired":["KHR_materials_clearcoat"],"images":[{"uri":"data:image/png;base64,${image_b64}"}],"textures":[{"source":0}],"materials":[{"extensions":{"KHR_materials_clearcoat":{"clearcoatFactor":0.75,"clearcoatRoughnessFactor":0.2,"clearcoatTexture":{"index":0},"clearcoatRoughnessTexture":{"index":0},"clearcoatNormalTexture":{"index":0,"scale":0.5}}}}]}',
		'')!
	cc := clearcoat.materials[0]
	expect(cc.clearcoat == 0.75 && cc.clearcoat_roughness == 0.2
		&& cc.clearcoat_normal_scale == 0.5, 'KHR_materials_clearcoat factors')!
	expect(cc.clearcoat_texture.index == 0 && cc.clearcoat_roughness_texture.index == 0
		&& cc.clearcoat_normal_texture.index == 0, 'KHR_materials_clearcoat maps')!
	cc_desc := cc.material_desc()
	expect(cc_desc.clearcoat == 0.75 && cc_desc.clearcoat_roughness == 0.2
		&& cc_desc.clearcoat_normal_scale == 0.5, 'clearcoat reaches MaterialDesc')!
	mut bad_clearcoat := ''
	neomys.parse_gltf('{"asset":{"version":"2.0"},"materials":[{"extensions":{"KHR_materials_clearcoat":{"clearcoatFactor":1.5}}}]}',
		'') or { bad_clearcoat = err.str() }
	expect(bad_clearcoat.contains('clearcoatFactor'), 'out-of-range clearcoatFactor is rejected')!
	test_color_attributes()!
	test_morph_and_weights()!
	test_skinning()!

	render_gltf_maps(bin)!
	render_gltf_transforms()!
	println('ok: glTF 2.0 and GLB geometry, materials, samplers, texture transforms, sparse accessors, UV sets and animation clips')
}

fn test_color_attributes() ! {
	mut vec4_bin := []u8{}
	for value in [f32(0), 0, 0, 1, 0, 0, 0, 1, 0] {
		append_f32(mut vec4_bin, value)
	}
	for value in [f32(0.25), 0.5, 0.75, 1, 0.1, 0.2, 0.3, 0.4, 0.9, 0.8, 0.7, 0.6] {
		append_f32(mut vec4_bin, value)
	}
	vec4_text := '{"asset":{"version":"2.0"},"meshes":[{"primitives":[{"attributes":{"POSITION":0,"COLOR_0":1}}]}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":0,"byteOffset":36,"componentType":5126,"count":3,"type":"VEC4"}],"bufferViews":[{"buffer":0,"byteLength":${vec4_bin.len}}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode(vec4_bin)}","byteLength":${vec4_bin.len}}]}'
	vec4 := neomys.parse_gltf(vec4_text, '')!
	v4 := vec4.meshes[0].primitives[0].mesh.vertices
	expect(v4.len == 3 && v4[0].color == [f32(0.25), 0.5, 0.75, 1]!
		&& v4[1].color == [f32(0.1), 0.2, 0.3, 0.4]!
		&& v4[2].color == [f32(0.9), 0.8, 0.7, 0.6]!, 'glTF VEC4 COLOR_0 accessor')!

	mut vec3_bin := []u8{}
	for value in [f32(0), 0, 0, 1, 0, 0, 0, 1, 0] {
		append_f32(mut vec3_bin, value)
	}
	for value in [f32(0.2), 0.4, 0.6, 0.2, 0.4, 0.6, 0.2, 0.4, 0.6] {
		append_f32(mut vec3_bin, value)
	}
	vec3_text := '{"asset":{"version":"2.0"},"meshes":[{"primitives":[{"attributes":{"POSITION":0,"COLOR_0":1}}]}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":0,"byteOffset":36,"componentType":5126,"count":3,"type":"VEC3"}],"bufferViews":[{"buffer":0,"byteLength":${vec3_bin.len}}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode(vec3_bin)}","byteLength":${vec3_bin.len}}]}'
	vec3 := neomys.parse_gltf(vec3_text, '')!
	v3 := vec3.meshes[0].primitives[0].mesh.vertices
	expect(v3.len == 3 && v3[0].color == [f32(0.2), 0.4, 0.6, 1]!
		&& v3[2].color == [f32(0.2), 0.4, 0.6, 1]!, 'glTF VEC3 COLOR_0 accessor')!
}

fn test_morph_and_weights() ! {
	mut data := []u8{}
	// Positions: (0,0,0), (1,0,0), (0,1,0).
	for value in [f32(0), 0, 0, 1, 0, 0, 0, 1, 0] {
		append_f32(mut data, value)
	}
	// Target 0 positions: first vertex moves by (0,0,2).
	for value in [f32(0), 0, 2, 0, 0, 0, 0, 0, 0] {
		append_f32(mut data, value)
	}
	// Target 1 positions: first vertex moves by (4,0,0).
	for value in [f32(4), 0, 0, 0, 0, 0, 0, 0, 0] {
		append_f32(mut data, value)
	}
	// Indices 0,1,2.
	for index in [u16(0), 1, 2] {
		data << u8(index & 0xff)
		data << u8(index >> 8)
	}
	data << u8(0)
	data << u8(0)
	for value in [f32(0), 1] {
		append_f32(mut data, value)
	}
	for value in [f32(0), 0, 1, 0.5] {
		append_f32(mut data, value)
	}
	json_text := '{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0,"weights":[0.25,0.5]}],"meshes":[{"weights":[0.5,0],"primitives":[{"attributes":{"POSITION":0},"indices":3,"targets":[{"POSITION":1},{"POSITION":2}]}]}],"animations":[{"samplers":[{"input":4,"output":5,"interpolation":"LINEAR"}],"channels":[{"sampler":0,"target":{"node":0,"path":"weights"}}]}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":2,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"},{"bufferView":4,"componentType":5126,"count":2,"type":"SCALAR"},{"bufferView":5,"componentType":5126,"count":4,"type":"SCALAR"}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":36},{"buffer":0,"byteOffset":72,"byteLength":36},{"buffer":0,"byteOffset":108,"byteLength":6},{"buffer":0,"byteOffset":116,"byteLength":8},{"buffer":0,"byteOffset":124,"byteLength":16}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode(data)}","byteLength":${data.len}}]}'
	model := neomys.parse_gltf(json_text, '')!
	expect(model.meshes[0].weights == [f32(0.5), 0]!, 'glTF mesh morph weights')!
	expect(model.nodes[0].weights == [f32(0.25), 0.5]!, 'glTF node morph weights')!
	primitive := model.meshes[0].primitives[0]
	expect(primitive.targets.len == 2, 'glTF morph target count')!
	expect(primitive.targets[0].positions[0] == [f32(0), 0, 2]!
		&& primitive.targets[0].positions[1] == [f32(0), 0, 0]!,
		'glTF morph target dense deltas')!
	expect(primitive.targets[1].positions[0] == [f32(4), 0, 0]!, 'glTF second morph target')!
	morphed := primitive.evaluated_mesh(model.nodes[0].weights)!
	expect(morphed.vertices[0].pos == [f32(2), 0, 0.5]!, 'glTF morph evaluation uses node weights')!
	expect(primitive.mesh.vertices[0].pos == [f32(0), 0, 0]!, 'morph evaluation leaves the base mesh')!
	base := primitive.evaluated_mesh([]f32{})!
	expect(base.vertices[0].pos == [f32(0), 0, 0]!, 'empty morph weights give the base mesh')!
	mut mismatch := ''
	primitive.evaluated_mesh([f32(1), 2, 3]) or { mismatch = err.str() }
	expect(mismatch.contains('morph weights count'), 'morph weight mismatch is rejected')!
	expect(model.animations.len == 1 && model.animations[0].channels.len == 1,
		'glTF weights animation channel')!
	weights_channel := model.animations[0].channels[0]
	expect(weights_channel.path == 'weights' && weights_channel.values.len == 2
		&& weights_channel.values[1] == [f32(1), 0.5]!, 'glTF weights channel rows')!
	clip := model.animations[0].to_clip()
	expect(clip.channels[0].path == .weights, 'glTF weights maps to AnimPath.weights')!
	sampled := clip.sample_weights(0, 0.5)
	expect(sampled.len == 2 && sampled[0] > 0.499 && sampled[0] < 0.501
		&& sampled[1] > 0.249 && sampled[1] < 0.251, 'AnimClip samples morph weights')!
	scalar_sample := clip.sample(0, 0.5)
	expect(scalar_sample[0] > 0.499 && scalar_sample[0] < 0.501, 'AnimClip.sample exposes weight 0')!
}

fn append_mat4_column_major(mut data []u8, matrix [4][4]f32) {
	for column in 0 .. 4 {
		for row in 0 .. 4 {
			append_f32(mut data, matrix[row][column])
		}
	}
}

fn test_skinning() ! {
	mut data := []u8{}
	for value in [f32(0), 0, 0, 1, 0, 0, 0, 1, 0] {
		append_f32(mut data, value)
	}
	// JOINTS_0: vertex 0 uses joints 0 and 1 evenly; the other two use one joint.
	data << [u8(0), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0]
	for value in [f32(0.5), 0.5, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0] {
		append_f32(mut data, value)
	}
	for index in [u16(0), 1, 2] {
		data << u8(index & 0xff)
		data << u8(index >> 8)
	}
	data << u8(0)
	data << u8(0)
	mut identity := [4][4]f32{}
	identity[0][0] = 1
	identity[1][1] = 1
	identity[2][2] = 1
	identity[3][3] = 1
	mut inverse_bind_a := identity
	// glTF stores a column-major translation in elements 12..14; after parsing it lands in [0..2][3].
	inverse_bind_a[0][3] = -1
	append_mat4_column_major(mut data, inverse_bind_a)
	append_mat4_column_major(mut data, identity)
	json_text := '{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0,1,2]}],"nodes":[{"name":"Skinned","mesh":0,"skin":0},{"name":"JointA","translation":[1,0,0]},{"name":"JointB","translation":[0,2,0]}],"skins":[{"name":"Skin","joints":[1,2],"skeleton":1,"inverseBindMatrices":4}],"meshes":[{"primitives":[{"attributes":{"POSITION":0,"JOINTS_0":1,"WEIGHTS_0":2},"indices":3}]}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":1,"componentType":5121,"count":3,"type":"VEC4"},{"bufferView":2,"componentType":5126,"count":3,"type":"VEC4"},{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"},{"bufferView":4,"componentType":5126,"count":2,"type":"MAT4"}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":12},{"buffer":0,"byteOffset":48,"byteLength":48},{"buffer":0,"byteOffset":96,"byteLength":6},{"buffer":0,"byteOffset":104,"byteLength":128}],"buffers":[{"uri":"data:application/octet-stream;base64,${base64.encode(data)}","byteLength":${data.len}}]}'
	model := neomys.parse_gltf(json_text, '')!
	expect(model.skins.len == 1 && model.skins[0].name == 'Skin'
		&& model.skins[0].joints == [1, 2] && model.skins[0].skeleton == 1,
		'glTF skin table')!
	expect(model.nodes[0].skin == 0, 'glTF node skin index')!
	expect(model.skins[0].inverse_bind_matrices.len == 2
		&& model.skins[0].inverse_bind_matrices[0][0][3] == -1.0,
		'glTF inverse bind matrix transpose')!
	primitive := model.meshes[0].primitives[0]
	expect(primitive.joints.len == 3 && primitive.joints[0] == [u16(0), 1, 0, 0]!,
		'glTF JOINTS_0 decoded')!
	expect(primitive.skin_weights.len == 3
		&& primitive.skin_weights[0] == [f32(0.5), 0.5, 0, 0]!, 'glTF WEIGHTS_0 decoded')!
	world := [
		neomys.mat4_identity(),
		model.nodes[1].transform,
		model.nodes[2].transform,
	]!
	matrices := model.skins[0].joint_matrices(world)!
	expect(matrices.len == 2, 'skin joint matrix count')!
	point_a := mathx.mat4_transform_point(matrices[0], [f32(0), 0, 0]!)
	point_b := mathx.mat4_transform_point(matrices[1], [f32(0), 0, 0]!)
	expect(math.abs(point_a[0]) < 0.001 && math.abs(point_b[1] - 2.0) < 0.001,
		'skin joint matrices combine world and inverse bind')!
	skinned := primitive.skinned_mesh([]f32{}, matrices)!
	expect(math.abs(skinned.vertices[0].pos[0]) < 0.001
		&& math.abs(skinned.vertices[0].pos[1] - 1.0) < 0.001,
		'linear blend skinning averages two joints')!
	expect(math.abs(skinned.vertices[1].pos[0] - 1.0) < 0.001
		&& math.abs(skinned.vertices[1].pos[1] - 2.0) < 0.001,
		'linear blend skinning applies one joint')!
	expect(skinned.vertices[0].normal[2] > 0.999, 'skinning keeps normals unit length')!
	mut joint_error := ''
	primitive.skinned_mesh([]f32{}, [matrices[0]]) or { joint_error = err.str() }
	expect(joint_error.contains('joint index'), 'out-of-range joint is rejected')!
}

fn triangle_buffer() []u8 {
	mut data := []u8{}
	append_f32(mut data, 0)
	append_f32(mut data, 0)
	append_f32(mut data, 0)
	append_f32(mut data, 1)
	append_f32(mut data, 0)
	append_f32(mut data, 0)
	append_f32(mut data, 0)
	append_f32(mut data, 1)
	append_f32(mut data, 0)
	for _ in 0 .. 3 {
		append_f32(mut data, 0)
		append_f32(mut data, 0)
		append_f32(mut data, 1)
	}
	append_f32(mut data, 0)
	append_f32(mut data, 0)
	append_f32(mut data, 1)
	append_f32(mut data, 0)
	append_f32(mut data, 0)
	append_f32(mut data, 1)
	data << u8(0)
	data << u8(0)
	data << u8(1)
	data << u8(0)
	data << u8(2)
	data << u8(0)
	return data
}

fn append_f32(mut data []u8, value f32) {
	data << u32_to_bytes(math.f32_bits(value))
}

fn u32_to_bytes(value u32) []u8 {
	mut bytes := []u8{len: 4}
	bytes[0] = u8(value & 0xff)
	bytes[1] = u8((value >> 8) & 0xff)
	bytes[2] = u8((value >> 16) & 0xff)
	bytes[3] = u8((value >> 24) & 0xff)
	return bytes
}

fn render_gltf_maps(bin []u8) ! {
	text := gltf_map_text('data:application/octet-stream;base64,${base64.encode(bin)}', bin.len)
	model := neomys.parse_gltf(text, '')!
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target_with_options(32, 32, neomys.RenderTargetOptions{
		color_format: .rgba16_sfloat
	})!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	primitive := model.meshes[0].primitives[0]
	mut mesh := renderer.upload_pbr_mesh(primitive.mesh)!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}
	mut base := renderer.load_texture_memory(model.images[0].data, 'base', neomys.TextureOptions{
		srgb: true
	})!
	mut orm := renderer.load_texture_memory(model.images[1].data, 'orm', neomys.TextureOptions{})!
	mut normal := renderer.load_texture_memory(model.images[2].data, 'normal',
		neomys.TextureOptions{})!
	mut emissive := renderer.load_texture_memory(model.images[3].data, 'emissive',
		neomys.TextureOptions{
			srgb: true
		})!
	defer {
		renderer.destroy_texture(mut emissive) or {}
		renderer.destroy_texture(mut normal) or {}
		renderer.destroy_texture(mut orm) or {}
		renderer.destroy_texture(mut base) or {}
	}
	material := model.materials[0]
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.set_camera_position([f32(0.333), 0.333, 2]!)
	view_target.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!
	mut desc := material.material_desc()
	desc.base_color_map = base.handle()
	desc.metal_rough_map = orm.handle()
	desc.normal_map = normal.handle()
	desc.occlusion_map = orm.handle()
	desc.emissive_map = emissive.handle()
	mut mat := renderer.create_material(desc)!
	defer {
		renderer.destroy_material(mut mat) or {}
	}
	view_target.clear = [f32(0), 0, 0, 1]!
	renderer.begin_view(mut view_target)!
	camera := neomys.Camera{
		eye:    [f32(0.333), 0.333, 2]!
		target: [f32(0.333), 0.333, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	view_projection := neomys.mat4_mul(camera.projection(1.0), camera.view())
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection, mat)!
	renderer.end_view(mut view_target)!
	pixels := renderer.tonemap_pixels(view_target, 0.0)
	center := (16 * 32 + 16) * 4
	expect(int(pixels[center]) > 40, 'glTF base colour map reaches the PBR shader')!
	expect(int(pixels[center]) > int(pixels[center + 1]) * 2,
		'glTF base colour map tints the rendered triangle')!
}

const base_png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=='
const orm_png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z/D/PwAG/gL+DHWJ3gAAAABJRU5ErkJggg=='
const normal_png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNoaPj/HwAGggL/s75RMwAAAABJRU5ErkJggg=='
const emissive_png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGD4DwABBAEAX+XDSwAAAABJRU5ErkJggg=='

fn sampler_text(samplers string) string {
	return '{"asset":{"version":"2.0"},"samplers":[${samplers}]}'
}

fn gltf_map_text(buffer_uri string, byte_length int) string {
	return '{
"asset":{"version":"2.0"},
"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0}]}],
"materials":[{"name":"Mapped","pbrMetallicRoughness":{"baseColorTexture":{"index":0},"metallicRoughnessTexture":{"index":1},"metallicFactor":1,"roughnessFactor":1},"normalTexture":{"index":2},"occlusionTexture":{"index":1},"emissiveTexture":{"index":3}}],
"textures":[{"source":0},{"source":1},{"source":2},{"source":3}],
"images":[{"uri":"data:image/png;base64,${base_png}"},{"uri":"data:image/png;base64,${orm_png}"},{"uri":"data:image/png;base64,${normal_png}"},{"uri":"data:image/png;base64,${emissive_png}"}],
"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"}],
"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":36},{"buffer":0,"byteOffset":72,"byteLength":24},{"buffer":0,"byteOffset":96,"byteLength":6}],
"buffers":[{"uri":"${buffer_uri}","byteLength":${byte_length}}]
}'
}

fn gltf_text(buffer_uri string, byte_length int, image_b64 string) string {
	buffer := if buffer_uri == '' {
		'{"byteLength":${byte_length}}'
	} else {
		'{"uri":"${buffer_uri}","byteLength":${byte_length}}'
	}
	return '{
"asset":{"version":"2.0"},
"scene":0,
"scenes":[{"nodes":[0]}],
"nodes":[{"name":"Root","mesh":0,"translation":[1,2,3]}],
"meshes":[{"name":"Tri","primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":3,"material":0}]}],
"materials":[{"name":"Mat","pbrMetallicRoughness":{"baseColorFactor":[0.2,0.4,0.6,1],"metallicFactor":0.8,"roughnessFactor":0.3,"baseColorTexture":{"index":0},"metallicRoughnessTexture":{"index":0}},"normalTexture":{"index":0,"scale":0.75},"occlusionTexture":{"index":0,"strength":0.5},"emissiveTexture":{"index":0},"emissiveFactor":[0.1,0.2,0.3],"extensions":{"KHR_materials_ior":{"ior":1.33}},"alphaMode":"MASK","alphaCutoff":0.25,"doubleSided":true}],
"textures":[{"source":0,"sampler":0}],
"images":[{"name":"Pixel","mimeType":"image/png","uri":"data:image/png;base64,${image_b64}"}],
"samplers":[{"magFilter":9729,"minFilter":9728,"wrapS":33071,"wrapT":33648}],
"accessors":[
{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},
{"bufferView":1,"componentType":5126,"count":3,"type":"VEC3"},
{"bufferView":2,"componentType":5126,"count":3,"type":"VEC2"},
{"bufferView":3,"componentType":5123,"count":3,"type":"SCALAR"}
],
"bufferViews":[
{"buffer":0,"byteOffset":0,"byteLength":36},
{"buffer":0,"byteOffset":36,"byteLength":36},
{"buffer":0,"byteOffset":72,"byteLength":24},
{"buffer":0,"byteOffset":96,"byteLength":6}
],
"buffers":[${buffer}]
}'
}

fn make_glb(json string, bin []u8) []u8 {
	mut json_bytes := json.bytes()
	for json_bytes.len % 4 != 0 {
		json_bytes << u8(` `)
	}
	mut bin_bytes := bin.clone()
	for bin_bytes.len % 4 != 0 {
		bin_bytes << u8(0)
	}
	total := 12 + 8 + json_bytes.len + 8 + bin_bytes.len
	mut result := 'glTF'.bytes()
	result << u32_to_bytes(2)
	result << u32_to_bytes(u32(total))
	result << u32_to_bytes(u32(json_bytes.len))
	result << u32_to_bytes(0x4E4F534A)
	result << json_bytes
	result << u32_to_bytes(u32(bin_bytes.len))
	result << u32_to_bytes(0x004E4942)
	result << bin_bytes
	return result
}

// 4x1 sRGB bands: red, green, blue, white. Repeat wrapping keeps transformed UVs in range.
const bands_png = 'iVBORw0KGgoAAAANSUhEUgAAAAQAAAABCAYAAAD5PA/NAAAAEklEQVR4nGP4z8DwHwwZ/oMBAEXLCfcNg/1WAAAAAElFTkSuQmCC'

fn transformed_quad_buffer() []u8 {
	mut data := []u8{}
	corners := [
		[f32(-1), -1, 0]!,
		[f32(1), -1, 0]!,
		[f32(1), 1, 0]!,
		[f32(-1), 1, 0]!,
	]
	for corner in corners {
		for value in corner {
			append_f32(mut data, value)
		}
	}
	for _ in 0 .. 4 {
		append_f32(mut data, 0)
		append_f32(mut data, 0)
		append_f32(mut data, 1)
	}
	for _ in 0 .. 4 {
		append_f32(mut data, 0.125)
		append_f32(mut data, 0.2)
	}
	for _ in 0 .. 4 {
		append_f32(mut data, 0.625)
		append_f32(mut data, 0.5)
	}
	for index in [u32(0), 1, 2, 0, 2, 3] {
		data << u8(index & 0xff)
		data << u8((index >> 8) & 0xff)
	}
	return data
}

fn gltf_transform_text(buffer_uri string, byte_length int) string {
	return '{
"asset":{"version":"2.0"},
"extensionsUsed":["KHR_texture_transform"],
"extensionsRequired":["KHR_texture_transform"],
"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2,"TEXCOORD_1":3},"indices":4,"material":0}]}],
"materials":[
{"name":"uv0","pbrMetallicRoughness":{"baseColorTexture":{"index":0},"metallicFactor":0,"roughnessFactor":1}},
{"name":"uv1","pbrMetallicRoughness":{"baseColorTexture":{"index":0,"texCoord":1},"metallicFactor":0,"roughnessFactor":1}},
{"name":"rotate","pbrMetallicRoughness":{"baseColorTexture":{"index":0,"extensions":{"KHR_texture_transform":{"rotation":1.5707963267948966}}},"metallicFactor":0,"roughnessFactor":1}},
{"name":"scale_offset","pbrMetallicRoughness":{"baseColorTexture":{"index":0,"extensions":{"KHR_texture_transform":{"offset":[0.4,0],"scale":[1.5,1]}}},"metallicFactor":0,"roughnessFactor":1}},
{"name":"override","pbrMetallicRoughness":{"baseColorTexture":{"index":0,"texCoord":0,"extensions":{"KHR_texture_transform":{"texCoord":1}}},"metallicFactor":0,"roughnessFactor":1}}
],
"textures":[{"source":0,"sampler":0}],
"images":[{"uri":"data:image/png;base64,${bands_png}"}],
"samplers":[{"wrapS":10497,"wrapT":10497,"minFilter":9729,"magFilter":9729}],
"accessors":[
{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3"},
{"bufferView":1,"componentType":5126,"count":4,"type":"VEC3"},
{"bufferView":2,"componentType":5126,"count":4,"type":"VEC2"},
{"bufferView":3,"componentType":5126,"count":4,"type":"VEC2"},
{"bufferView":4,"componentType":5123,"count":6,"type":"SCALAR"}
],
"bufferViews":[
{"buffer":0,"byteOffset":0,"byteLength":48},
{"buffer":0,"byteOffset":48,"byteLength":48},
{"buffer":0,"byteOffset":96,"byteLength":32},
{"buffer":0,"byteOffset":128,"byteLength":32},
{"buffer":0,"byteOffset":160,"byteLength":12}
],
"buffers":[{"uri":"${buffer_uri}","byteLength":${byte_length}}]
}'
}

fn render_gltf_transforms() ! {
	buffer := transformed_quad_buffer()
	text := gltf_transform_text('data:application/octet-stream;base64,${base64.encode(buffer)}',
		buffer.len)
	model := neomys.parse_gltf(text, '')!
	primitive := model.meshes[0].primitives[0]
	expect(primitive.mesh.vertices[0].uv1 == [f32(0.625), 0.5]!,
		'glTF TEXCOORD_1 accessor')!
	expect(model.materials[1].base_color_texture.transform.uv_set == 1, 'glTF texCoord 1')!
	rotation := model.materials[2].base_color_texture.transform.rotation
	expect(rotation > 1.57 && rotation < 1.58, 'glTF texture transform rotation')!
	expect(model.materials[3].base_color_texture.transform.offset == [f32(0.4), 0]!
		&& model.materials[3].base_color_texture.transform.scale == [f32(1.5), 1]!,
		'glTF texture transform offset and scale')!
	expect(model.materials[4].base_color_texture.transform.uv_set == 1,
		'KHR_texture_transform texCoord overrides textureInfo')!
	expect(model.materials[3].material_desc().base_color_transform.scale == [f32(1.5), 1]!,
		'glTF material_desc copies the base colour transform')!
	identity := neomys.MaterialDesc{}.base_color_transform
	expect(identity.uv_set == 0 && identity.offset == [f32(0), 0]!
		&& identity.rotation == 0 && identity.scale == [f32(1), 1]!,
		'MaterialDesc defaults to an identity texture transform')!

	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target_with_options(32, 32, neomys.RenderTargetOptions{
		color_format: .rgba16_sfloat
	})!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut mesh := renderer.upload_pbr_mesh(primitive.mesh)!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}
	mut bands := renderer.load_texture_memory(model.images[0].data, 'bands', neomys.TextureOptions{
		srgb: true
		wrap: .repeat
	})!
	defer {
		renderer.destroy_texture(mut bands) or {}
	}
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.set_camera_position([f32(0), 0, 2]!)
	view_target.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!
	center := (16 * 32 + 16) * 4
	// uv0 samples the red band, uv1 the blue one. A 90-degree rotation wraps uv0 to x=0.8 (white),
	// and uv * scale + offset maps uv0 to x=0.59 (blue); offset-then-scale would be x=0.79 (white).
	expected := ['red', 'blue', 'white', 'blue', 'blue']
	for i, band in expected {
		mut desc := model.materials[i].material_desc()
		desc.base_color_map = bands.handle()
		pixels := shade_pbr(mut renderer, mut view_target, target, mesh, desc)!
		red := int(pixels[center])
		green := int(pixels[center + 1])
		blue := int(pixels[center + 2])
		match band {
			'red' {
				expect(red > 40 && red > green * 2 && red > blue * 2,
					'glTF texCoord 0 samples uv0')!
			}
			'blue' {
				expect(blue > 40 && blue > red * 2 && blue > green * 2,
					'glTF UV transform and set sample the blue band (${i})')!
			}
			else {
				expect(red > 40 && green > 40 && blue > 40,
					'glTF 90-degree UV rotation samples the white band')!
			}
		}
	}
	default_pixels := shade_pbr(mut renderer, mut view_target, target, mesh, neomys.MaterialDesc{
		base_color_map: bands.handle()
		metallic:       0
		roughness:      1
	})!
	expect(int(default_pixels[center]) > 40
		&& int(default_pixels[center]) > int(default_pixels[center + 1]) * 2,
		'MaterialDesc defaults to TEXCOORD_0 with an identity transform')!
	// 0.85 transmission leaves 15% alpha, so a red clear dominates this blue glass.
	glass_pixels := shade_pbr_clear(mut renderer, mut view_target, target, mesh, neomys.MaterialDesc{
		base_color:   [f32(0.0), 0.05, 1.0, 1.0]!
		metallic:     0
		roughness:    0.2
		transmission: 0.85
	}, [f32(1.0), 0, 0, 1.0]!)!
	glass_red := int(glass_pixels[center])
	glass_green := int(glass_pixels[center + 1])
	glass_blue := int(glass_pixels[center + 2])
	expect(glass_red > 150 && glass_red > glass_green && glass_red > glass_blue,
		'KHR_materials_transmission blends the background through the glass: r=${glass_red} g=${glass_green} b=${glass_blue}')!
}

fn shade_pbr(mut renderer neomys.Renderer, mut view neomys.View, target neomys.RenderTarget,
	mesh neomys.PbrMeshHandle, desc neomys.MaterialDesc) ![]u8 {
	return shade_pbr_clear(mut renderer, mut view, target, mesh, desc, [f32(0), 0, 0, 1]!)
}

fn shade_pbr_clear(mut renderer neomys.Renderer, mut view neomys.View,
	target neomys.RenderTarget, mesh neomys.PbrMeshHandle, desc neomys.MaterialDesc,
	clear [4]f32) ![]u8 {
	mut material := renderer.create_material(desc)!
	defer {
		renderer.destroy_material(mut material) or {}
	}
	view.clear = clear
	renderer.begin_view(mut view)!
	camera := neomys.Camera{
		eye:    [f32(0), 0, 2]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	view_projection := neomys.mat4_mul(camera.projection(1.0), camera.view())
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection, material)!
	renderer.end_view(mut view)!
	return renderer.tonemap_pixels(view, 0.0)
}
