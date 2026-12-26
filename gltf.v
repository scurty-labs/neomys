module neomys

import neomys.mathx
import encoding.base64
import json2
import math
import os
import time

// Core glTF 2.0 asset loading. This slice covers triangle primitives, accessors, embedded and
// external buffers, meshopt-compressed views, images, samplers, metallic-roughness materials,
// texture transforms, sparse accessors, node transforms, morph targets,
// linear blend skinning and morph weight animation channels.

// GltfTextureInfo names a texture in GltfModel.textures and its optional KHR_texture_transform.
// index -1 means the slot has no texture.
pub struct GltfTextureInfo {
pub:
	index     int              = -1
	transform TextureTransform = identity_texture_transform
}

// GltfMaterial is one parsed glTF PBR material: factors, texture slots, alpha settings and
// extension values. material_desc copies these values into a MaterialDesc.
pub struct GltfMaterial {
pub:
	name                        string
	base_color                  [4]f32            = [f32(1), 1, 1, 1]!
	metallic                    f32               = 1.0
	roughness                   f32               = 1.0
	emissive                    [3]f32            = [f32(0), 0, 0]!
	emissive_strength           f32               = 1.0
	transmission                f32               = 0.0
	ior                         f32               = 1.5
	clearcoat                   f32               = 0.0
	clearcoat_roughness         f32               = 0.0
	clearcoat_normal_scale      f32               = 1.0
	alpha_mode                  MaterialAlphaMode = .opaque
	alpha_cutoff                f32               = 0.5
	double_sided                bool
	base_color_texture          GltfTextureInfo
	metallic_roughness_texture  GltfTextureInfo
	normal_texture              GltfTextureInfo
	occlusion_texture           GltfTextureInfo
	emissive_texture            GltfTextureInfo
	clearcoat_texture           GltfTextureInfo
	clearcoat_roughness_texture GltfTextureInfo
	clearcoat_normal_texture    GltfTextureInfo
	normal_scale                f32 = 1.0
	occlusion_strength          f32 = 1.0
}

// Copies the glTF factors, UV sets, texture transforms and render state into a MaterialDesc. Texture
// handles are intentionally left unset because the loader returns image bytes and texture indices,
// not renderer resources.
pub fn (material &GltfMaterial) material_desc() MaterialDesc {
	return MaterialDesc{
		base_color:                    material.base_color
		metallic:                      material.metallic
		roughness:                     material.roughness
		normal_scale:                  material.normal_scale
		occlusion_strength:            material.occlusion_strength
		emissive:                      material.emissive
		emissive_strength:             material.emissive_strength
		transmission:                  material.transmission
		ior:                           material.ior
		clearcoat:                     material.clearcoat
		clearcoat_roughness:           material.clearcoat_roughness
		clearcoat_normal_scale:        material.clearcoat_normal_scale
		alpha_mode:                    material.alpha_mode
		alpha_cutoff:                  material.alpha_cutoff
		double_sided:                  material.double_sided
		base_color_transform:          material.base_color_texture.transform
		metal_rough_transform:         material.metallic_roughness_texture.transform
		normal_transform:              material.normal_texture.transform
		occlusion_transform:           material.occlusion_texture.transform
		emissive_transform:            material.emissive_texture.transform
		clearcoat_transform:           material.clearcoat_texture.transform
		clearcoat_roughness_transform: material.clearcoat_roughness_texture.transform
		clearcoat_normal_transform:    material.clearcoat_normal_texture.transform
	}
}

// Returns true when any material texture samples the given UV set.
// Mesh building uses it to reject a texCoord 1 material on a primitive without TEXCOORD_1.
fn (material &GltfMaterial) uses_uv_set(uv_set u8) bool {
	for info in [material.base_color_texture, material.metallic_roughness_texture,
		material.normal_texture, material.occlusion_texture, material.emissive_texture,
		material.clearcoat_texture, material.clearcoat_roughness_texture,
		material.clearcoat_normal_texture] {
		if info.index >= 0 && info.transform.uv_set == uv_set {
			return true
		}
	}
	return false
}

// GltfImage is one glTF image with its MIME type and raw encoded file bytes in data.
// For an image loaded from a GLB bufferView, data is a slice of the loader's backing buffer and
// owner keeps that buffer alive. Keep the GltfImage value or its GltfModel alive while data is
// in use; do not keep a bare copy of data past the image's lifetime.
pub struct GltfImage {
pub:
	name      string
	mime_type string
	data      []u8
mut:
	owner []u8
}

// GltfSampler describes the filtering and wrapping settings for one glTF texture sampler.
pub struct GltfSampler {
pub:
	name       string
	mag_filter TextureFilter = .linear
	min_filter TextureFilter = .linear
	wrap_s     TextureWrap   = .repeat
	wrap_t     TextureWrap   = .repeat
}

// GltfTexture links one image index and one sampler index. source -1 means no image; basisu marks a
// KTX2 image selected through KHR_texture_basisu.
pub struct GltfTexture {
pub:
	name    string
	source  int = -1
	sampler int = -1
	// True when KHR_texture_basisu provided the source; that image is expected to be KTX2.
	basisu bool
}

// GltfMorphTarget is one morph target's dense vertex deltas, parallel to the primitive's
// vertices. Targets only store POSITION, NORMAL and TANGENT deltas; missing semantics stay zero.
pub struct GltfMorphTarget {
pub mut:
	positions [][3]f32
	normals   [][3]f32
	tangents  [][3]f32
}

// GltfSkin is one skin: node indices for the joints, its optional skeleton root and one inverse
// bind matrix per joint. Matrices use the same row-major layout as Mat4.
pub struct GltfSkin {
pub:
	name                  string
	joints                []int
	skeleton              int = -1
	inverse_bind_matrices []Mat4
}

// GltfPrimitive is one drawable primitive: a PBR mesh and its material index, or -1 when the
// primitive has no material. targets holds morph targets, and joints/skin_weights hold JOINTS_0
// and WEIGHTS_0 when the primitive is skinned.
pub struct GltfPrimitive {
pub mut:
	material     int = -1
	mesh         PbrMesh
	targets      []GltfMorphTarget
	joints       [][4]u16
	skin_weights [][4]f32
}

// GltfMesh is a named glTF mesh with one or more primitives and optional default morph weights.
pub struct GltfMesh {
pub:
	name       string
	weights    []f32
	primitives []GltfPrimitive
}

// GltfNode is one node in the scene hierarchy: an optional mesh index, optional skin index, child
// node indices, a parent index, a local transform matrix and a world transform matrix. weights
// overrides the mesh's default morph weights when non-empty.
pub struct GltfNode {
pub:
	name      string
	mesh      int = -1
	skin      int = -1
	weights   []f32
	children  []int
	parent    int = -1
	local     Mat4
	transform Mat4
}

// One animated target: `node` indexes GltfModel.nodes, `path` is the glTF
// target string (translation/rotation/scale), and `times`/`values` are the
// sampler's decoded keyframes. `interpolation` is kept verbatim so a caller can
// tell LINEAR from STEP, and a CUBICSPLINE sampler stores three value rows per
// key (in tangent, value, out tangent).
pub struct GltfAnimationChannel {
pub:
	node          int
	path          string
	times         []f32
	values        [][]f32
	interpolation string
}

// GltfAnimation is a named glTF animation clip with its duration and channels. to_clip converts it
// to an AnimClip for playback.
pub struct GltfAnimation {
pub:
	name     string
	duration f32
	channels []GltfAnimationChannel
}

// Converts a glTF animation to the renderer's playback format. STEP channels
// hold their previous key, CUBICSPLINE keys carry their Hermite tangents, and
// everything else interpolates linearly (rotation is shortest-path slerp in
// AnimClip.sample). A CUBICSPLINE sampler stores three output rows per key:
// in tangent, value, out tangent. Morph weight channels map to AnimPath.weights and
// keep every component in AnimKey.weights for AnimClip.sample_weights.
pub fn (a &GltfAnimation) to_clip() AnimClip {
	mut channels := []AnimChannel{cap: a.channels.len}
	for channel in a.channels {
		path := match channel.path {
			'translation' { AnimPath.translation }
			'rotation' { AnimPath.rotation }
			'weights' { AnimPath.weights }
			else { AnimPath.scale }
		}
		cubic := channel.interpolation == 'CUBICSPLINE'
		mut keys := []AnimKey{cap: channel.times.len}
		for i, time in channel.times {
			value_index := if cubic { i * 3 + 1 } else { i }
			v := gltf_anim_row(channel.values, value_index)
			mut tangent_in := [f32(0), 0, 0, 0]!
			mut tangent_out := [f32(0), 0, 0, 0]!
			mut weights := []f32{}
			mut weights_tangent_in := []f32{}
			mut weights_tangent_out := []f32{}
			if channel.path == 'weights' {
				weights = gltf_anim_weights(channel.values, value_index)
				if cubic {
					weights_tangent_in = gltf_anim_weights(channel.values, i * 3)
					weights_tangent_out = gltf_anim_weights(channel.values, i * 3 + 2)
				}
			}
			if cubic {
				tangent_in = gltf_anim_row(channel.values, i * 3)
				tangent_out = gltf_anim_row(channel.values, i * 3 + 2)
			}
			keys << AnimKey{
				t:                   time
				v:                   v
				tangent_in:          tangent_in
				tangent_out:         tangent_out
				weights:             weights
				weights_tangent_in:  weights_tangent_in
				weights_tangent_out: weights_tangent_out
			}
		}
		channels << AnimChannel{
			node:   channel.node
			path:   path
			keys:   keys
			linear: channel.interpolation != 'STEP'
			cubic:  cubic
		}
	}
	return AnimClip{
		name:     a.name
		duration: a.duration
		channels: channels
	}
}

// Copies one decoded morph weight row, keeping every target weight.
fn gltf_anim_weights(rows [][]f32, index int) []f32 {
	if index < 0 || index >= rows.len {
		return []f32{}
	}
	return rows[index].clone()
}

// Packs one decoded accessor row into an AnimKey vector, dropping components past xyzw.
fn gltf_anim_row(rows [][]f32, index int) [4]f32 {
	mut v := [f32(0), 0, 0, 0]!
	if index < 0 || index >= rows.len {
		return v
	}
	row := rows[index]
	for c in 0 .. row.len {
		if c < 4 {
			v[c] = row[c]
		}
	}
	return v
}

// GltfModel is the parsed contents of a glTF or GLB file: meshes, materials, images, textures,
// samplers, nodes, scene roots and animations. buffers and primitives hold parsed counts.
pub struct GltfModel {
pub:
	meshes     []GltfMesh
	materials  []GltfMaterial
	images     []GltfImage
	textures   []GltfTexture
	samplers   []GltfSampler
	skins      []GltfSkin
	nodes      []GltfNode
	roots      []int
	animations []GltfAnimation
	generator  string
	buffers    int
	primitives int
}

// Loads a .gltf or .glb file. External buffers and images are resolved relative to the asset.
pub fn load_gltf(path string) !GltfModel {
	return load_gltf_inner(path) or {
		debug_log('glTF ${path} · ${err}')
		return err
	}
}

fn load_gltf_inner(path string) !GltfModel {
	started := time.now()
	bytes := os.read_bytes(path) or { return error('glTF: cannot read ${path}') }
	is_glb := bytes.len >= 4 && bytes[0..4].bytestr() == 'glTF'
	model := parse_gltf_memory_owned(bytes, os.dir(path))!
	generator := if model.generator == '' { 'unknown' } else { model.generator }
	debug_log('glTF ${path} · ${if is_glb { 'GLB' } else { 'JSON' }} · ${generator} · ${model.buffers} buffers · ${model.meshes.len} meshes · ${model.primitives} primitives · ${model.nodes.len} nodes · ${model.materials.len} materials · ${model.images.len} images · ${model.animations.len} animations · ${bytes.len / 1024} KiB · ${f32(time.since(started).microseconds()) / 1000.0:.2f} ms')
	return model
}

// Parses glTF or GLB bytes already in memory. base_dir resolves external buffers and images;
// use an empty base_dir for a self-contained GLB or data-URI glTF. It does not touch the renderer.
// The public entry point keeps one owned copy of GLB bytes so embedded image slices stay valid
// after the caller reuses or drops the input. load_gltf passes its file buffer directly.
pub fn parse_gltf_memory(bytes []u8, base_dir string) !GltfModel {
	if bytes.len >= 4 && bytes[0..4].bytestr() == 'glTF' {
		owned := bytes.clone()
		return parse_gltf_memory_owned(owned, base_dir)
	}
	return parse_gltf(bytes.bytestr(), base_dir)
}

// Owned-memory variant used by load_gltf: image data may point into bytes, and each returned
// GltfImage keeps the backing array alive through its private owner field.
fn parse_gltf_memory_owned(bytes []u8, base_dir string) !GltfModel {
	if bytes.len >= 4 && bytes[0..4].bytestr() == 'glTF' {
		return parse_glb_with_base(bytes, base_dir, bytes)
	}
	return parse_gltf(bytes.bytestr(), base_dir)
}

// Parses .gltf JSON with a caller-provided base directory for external buffers and images.
pub fn parse_gltf(text string, base_dir string) !GltfModel {
	data := json2.decode[GltfJson](text) or {
		return error('glTF: invalid JSON: ${err}')
	}
	return build_gltf(data, base_dir, []u8{}, []u8{})
}

// Parses a binary glTF container. Embedded GLB chunks are supported; external buffers are rejected
// because there is no asset directory to resolve them from.
pub fn parse_glb(bytes []u8) !GltfModel {
	owned := bytes.clone()
	return parse_glb_with_base(owned, '', owned)
}

// Parses a GLB container, including its JSON and binary chunks, with a base directory for external files.
// load_gltf and parse_glb both use it, so embedded and external resources share one path. owner is
// the full buffer that keeps slices of the binary chunk valid after parsing.
fn parse_glb_with_base(bytes []u8, base_dir string, owner []u8) !GltfModel {
	if bytes.len < 12 {
		return error('glTF: GLB header is truncated')
	}
	if bytes[0..4].bytestr() != 'glTF' {
		return error('glTF: GLB magic is invalid')
	}
	version := read_u32_le(bytes, 4)!
	length := read_u32_le(bytes, 8)!
	if version != 2 {
		return error('glTF: GLB version ${version} is not supported')
	}
	if length > bytes.len || length < 12 {
		return error('glTF: GLB length ${length} is outside the file')
	}
	mut cursor := 12
	mut json_text := ''
	mut bin := []u8{}
	for cursor < int(length) {
		if cursor + 8 > int(length) {
			return error('glTF: GLB chunk header is truncated')
		}
		chunk_length := int(read_u32_le(bytes, cursor)!)
		chunk_type := read_u32_le(bytes, cursor + 4)!
		chunk_start := cursor + 8
		chunk_end := chunk_start + chunk_length
		if chunk_end > int(length) {
			return error('glTF: GLB chunk is truncated')
		}
		if chunk_type == 0x4E4F534A {
			if json_text != '' {
				return error('glTF: GLB has more than one JSON chunk')
			}
			json_text = bytes[chunk_start..chunk_end].bytestr().trim_space()
		} else if chunk_type == 0x004E4942 {
			bin = bytes[chunk_start..chunk_end]
		}
		cursor = chunk_end
	}
	if json_text == '' {
		return error('glTF: GLB has no JSON chunk')
	}
	data := json2.decode[GltfJson](json_text) or {
		return error('glTF: invalid JSON: ${err}')
	}
	return build_gltf(data, base_dir, bin, owner)
}

// Reads a little-endian 32-bit value with a bounds check.
// GLB headers and accessor data use it to reject truncated input.
fn read_u32_le(bytes []u8, offset int) !u32 {
	if offset < 0 || offset + 4 > bytes.len {
		return error('glTF: truncated 32-bit value')
	}
	return u32(bytes[offset]) | (u32(bytes[offset + 1]) << 8) | (u32(bytes[offset + 2]) << 16) |
		(u32(bytes[offset + 3]) << 24)
}

// Reads a little-endian 16-bit value with a bounds check.
// Sparse indices and normalized attributes use it during decoding.
fn read_u16_le(bytes []u8, offset int) !u16 {
	if offset < 0 || offset + 2 > bytes.len {
		return error('glTF: truncated 16-bit value')
	}
	return u16(bytes[offset]) | (u16(bytes[offset + 1]) << 8)
}

// Validates and builds a GltfModel from parsed JSON, a base directory and an optional GLB binary chunk.
// It loads buffers, views, images, samplers, textures, materials, meshes, nodes and animations in order.
fn build_gltf(data GltfJson, base_dir string, glb_bin []u8, glb_owner []u8) !GltfModel {
	if data.asset.version == '' {
		return error('glTF: asset.version is missing')
	}
	if data.asset.version != '2.0' && !data.asset.version.starts_with('2.') {
		return error('glTF: asset.version ${data.asset.version} is not supported')
	}
	for extension in data.extensions_required {
		if extension != 'KHR_texture_transform' && extension != 'KHR_texture_basisu'
			&& extension != 'KHR_mesh_quantization'
			&& extension != 'EXT_meshopt_compression'
			&& extension != 'KHR_materials_emissive_strength'
			&& extension != 'KHR_materials_transmission'
			&& extension != 'KHR_materials_ior'
			&& extension != 'KHR_materials_clearcoat' {
			return error('glTF: unsupported required extension ${extension}')
		}
	}
	fallback_buffers := gltf_meshopt_fallback_buffers(data.buffers)
	buffers := load_gltf_buffers(data.buffers, base_dir, glb_bin, fallback_buffers)!
	mut buffer_owners := [][]u8{cap: buffers.len}
	for i, buffer in data.buffers {
		if buffer.uri == '' {
			// The GLB binary chunk is a slice of the one owned file buffer.
			buffer_owners << glb_owner
		} else if i < buffers.len {
			// Data URI and external buffers are allocated once by the loader.
			buffer_owners << buffers[i]
		} else {
			buffer_owners << []u8{}
		}
	}
	view_bytes := build_gltf_view_bytes(data.buffer_views, buffers)!
	view_owners := build_gltf_view_owners(data.buffer_views, view_bytes, buffer_owners)
	images := load_gltf_images(data.images, view_bytes, view_owners, base_dir)!
	samplers := build_gltf_samplers(data.samplers)!
	textures := build_gltf_textures(data.textures, images.len, samplers.len)!
	materials := build_gltf_materials(data.materials, textures.len)!
	meshes := build_gltf_meshes(data.meshes, data.accessors, data.buffer_views, view_bytes, materials)!
	skins := build_gltf_skins(data.skins, data.accessors, data.buffer_views, view_bytes,
		data.nodes.len)!
	nodes, roots := build_gltf_nodes(data.nodes, data.scenes, data.scene, meshes, skins.len)!
	animations := build_gltf_animations(data.animations, data.accessors, data.buffer_views,
		view_bytes, nodes, meshes)!
	mut primitive_count := 0
	for mesh in meshes {
		primitive_count += mesh.primitives.len
	}
	return GltfModel{
		meshes:     meshes
		materials:  materials
		images:     images
		textures:   textures
		samplers:   samplers
		skins:      skins
		nodes:      nodes
		roots:      roots
		animations: animations
		generator:  data.asset.generator
		buffers:    data.buffers.len
		primitives: primitive_count
	}
}

// Marks buffers whose meshopt extension declares a fallback.
// A fallback buffer may omit its data, so the loader must not require a URI or GLB chunk for it.
fn gltf_meshopt_fallback_buffers(buffers []GltfBufferJson) []bool {
	mut result := []bool{len: buffers.len}
	for i, buffer in buffers {
		result[i] = buffer.extensions.ext_meshopt_compression.fallback
	}
	return result
}

// Loads every glTF buffer from the GLB chunk, a base64 data URI or an external file.
// It checks byteLength and keeps fallback buffers empty when their data is absent.
fn load_gltf_buffers(buffers []GltfBufferJson, base_dir string, glb_bin []u8,
	fallback []bool) ![][]u8 {
	mut result := [][]u8{cap: buffers.len}
	for i, buffer in buffers {
		mut bytes := []u8{}
		is_fallback := i < fallback.len && fallback[i]
		if buffer.uri == '' {
			if i != 0 || glb_bin.len == 0 {
				if !is_fallback {
					return error('glTF: buffer ${i} has no URI and no GLB chunk')
				}
			} else {
				// Borrow the GLB binary chunk. Images that reference it keep the full buffer alive.
				unsafe {
					bytes = glb_bin
				}
			}
		} else if buffer.uri.starts_with('data:') {
			bytes = decode_gltf_data_uri(buffer.uri)!
		} else {
			if base_dir == '' {
				return error('glTF: external buffer ${buffer.uri} needs an asset directory')
			}
			bytes = os.read_bytes(os.join_path(base_dir, buffer.uri)) or {
				return error('glTF: cannot read buffer ${buffer.uri}: ${err}')
			}
		}
		if !is_fallback && buffer.byte_length > 0 && bytes.len < buffer.byte_length {
			return error('glTF: buffer ${i} is shorter than byteLength')
		}
		result << bytes
	}
	return result
}

// Decodes a base64 data URI into bytes.
// glTF buffers and images can be embedded this way, so no temporary file is needed.
fn decode_gltf_data_uri(uri string) ![]u8 {
	comma := uri.index(',') or { return error('glTF: data URI has no comma') }
	meta := uri[5..comma]
	if !meta.ends_with(';base64') {
		return error('glTF: only base64 data URIs are supported')
	}
	return base64.decode(uri[comma + 1..])
}

// Resolves every glTF image from a buffer view, a data URI or an external file.
// It infers the MIME type when possible and returns the raw encoded image bytes.
fn load_gltf_images(images []GltfImageJson, view_bytes [][]u8, view_owners [][]u8,
	base_dir string) ![]GltfImage {
	mut result := []GltfImage{cap: images.len}
	for i, image in images {
		mut bytes := []u8{}
		mut owner := []u8{}
		mut mime := image.mime_type
		if image.buffer_view >= 0 {
			if image.buffer_view >= view_bytes.len || image.buffer_view >= view_owners.len {
				return error('glTF: image ${i} has an invalid bufferView')
			}
			// Borrow the view and keep its full backing array alive in owner.
			unsafe {
				bytes = view_bytes[image.buffer_view]
				owner = view_owners[image.buffer_view]
			}
			if mime == '' {
				return error('glTF: image ${i} with a bufferView needs mimeType')
			}
		} else if image.uri != '' {
			if image.uri.starts_with('data:') {
				bytes = decode_gltf_data_uri(image.uri)!
				if mime == '' {
					comma := image.uri.index(',') or { -1 }
					if comma > 0 {
						meta := image.uri[5..comma]
						semicolon := meta.index(';') or { meta.len }
						mime = meta[..semicolon]
					}
				}
			} else {
				if base_dir == '' {
					return error('glTF: external image ${image.uri} needs an asset directory')
				}
				bytes = os.read_bytes(os.join_path(base_dir, image.uri)) or {
					return error('glTF: cannot read image ${image.uri}: ${err}')
				}
				if mime == '' {
					mime = image.uri.all_after_last('.')
				}
			}
		} else {
			return error('glTF: image ${i} has no URI or bufferView')
		}
		if bytes.len == 0 {
			return error('glTF: image ${i} is empty')
		}
		result << GltfImage{
			name:      image.name
			mime_type: mime
			data:      bytes
			owner:     owner
		}
	}
	return result
}

// Builds the byte range for every buffer view.
// Normal views are sliced; EXT_meshopt_compression views are decoded first and checked against byteLength.
fn build_gltf_view_bytes(views []GltfBufferViewJson, buffers [][]u8) ![][]u8 {
	mut result := [][]u8{cap: views.len}
	for i, view in views {
		extension := view.extensions.ext_meshopt_compression
		if extension.buffer >= 0 {
			if extension.buffer >= buffers.len {
				return error('glTF: bufferView ${i} has an invalid meshopt buffer')
			}
			if extension.byte_offset < 0 || extension.byte_length <= 0
				|| extension.byte_stride <= 0 || extension.count <= 0 {
				return error('glTF: bufferView ${i} has invalid meshopt fields')
			}
			if view.byte_stride > 0 && view.byte_stride != extension.byte_stride {
				return error('glTF: bufferView ${i} meshopt stride does not match byteStride')
			}
			end := extension.byte_offset + extension.byte_length
			if end > buffers[extension.buffer].len {
				return error('glTF: bufferView ${i} meshopt data exceeds its buffer')
			}
			decoded_size := extension.count * extension.byte_stride
			if view.byte_length > 0 && view.byte_length != decoded_size {
				return error('glTF: bufferView ${i} meshopt size does not match byteLength')
			}
			source := buffers[extension.buffer][extension.byte_offset..end]
			decoded := meshopt_decode_buffer(extension.mode, extension.filter,
				extension.count, extension.byte_stride, source)!
			if decoded.len != decoded_size {
				return error('glTF: bufferView ${i} meshopt decode size is wrong')
			}
			result << decoded
			continue
		}
		if view.buffer < 0 || view.buffer >= buffers.len {
			return error('glTF: bufferView ${i} has an invalid buffer')
		}
		if view.byte_offset < 0 || view.byte_length < 0 {
			return error('glTF: bufferView ${i} has a negative range')
		}
		end := view.byte_offset + view.byte_length
		if end > buffers[view.buffer].len {
			return error('glTF: bufferView ${i} exceeds its buffer')
		}
		result << buffers[view.buffer][view.byte_offset..end]
	}
	return result
}

// Maps each buffer view to the full array that owns its bytes. Embedded images can then point into
// the view without a copy and still keep the loader buffer alive after parsing returns.
fn build_gltf_view_owners(views []GltfBufferViewJson, view_bytes [][]u8,
	buffer_owners [][]u8) [][]u8 {
	mut result := [][]u8{cap: view_bytes.len}
	for i, view in views {
		if view.extensions.ext_meshopt_compression.buffer >= 0 {
			// Meshopt decoding allocates one standalone array per decoded view.
			result << view_bytes[i]
		} else if view.buffer >= 0 && view.buffer < buffer_owners.len {
			result << buffer_owners[view.buffer]
		} else {
			result << []u8{}
		}
	}
	return result
}

// Converts glTF sampler filters and wrap modes into renderer enums.
// The resulting samplers control texture filtering for every texture that references them.
fn build_gltf_samplers(samplers []GltfSamplerJson) ![]GltfSampler {
	mut result := []GltfSampler{cap: samplers.len}
	for sampler in samplers {
		result << GltfSampler{
			name:       sampler.name
			mag_filter: gltf_mag_filter(sampler.mag_filter)!
			min_filter: gltf_min_filter(sampler.min_filter)!
			wrap_s:     gltf_wrap(sampler.wrap_s)!
			wrap_t:     gltf_wrap(sampler.wrap_t)!
		}
	}
	return result
}

// Maps a glTF magFilter value to a texture filter.
// It rejects unknown values so a malformed asset fails at load time.
fn gltf_mag_filter(value int) !TextureFilter {
	return match value {
		0, 9729 { TextureFilter.linear }
		9728 { TextureFilter.nearest }
		else { return error('glTF: unsupported magFilter ${value}') }
	}
}

// The four mipmap minFilter modes reduce to their base filter: the renderer always samples mip
// levels with linear interpolation and derives the level from the texture LOD, so the separate
// NEAREST/LINEAR mip choice has no effect.
fn gltf_min_filter(value int) !TextureFilter {
	return match value {
		0, 9729, 9985, 9987 { TextureFilter.linear }
		9728, 9984, 9986 { TextureFilter.nearest }
		else { return error('glTF: unsupported minFilter ${value}') }
	}
}

// Maps a glTF wrap mode to a texture wrap mode.
// It covers repeat, clamp and mirror and rejects anything else.
fn gltf_wrap(value int) !TextureWrap {
	return match value {
		0, 10497 { TextureWrap.repeat }
		33071 { TextureWrap.clamp }
		33648 { TextureWrap.mirror }
		else { return error('glTF: unsupported wrap mode ${value}') }
	}
}

// Builds glTF textures and resolves their image and sampler indices.
// KHR_texture_basisu takes precedence over the core source and marks the texture as KTX2.
fn build_gltf_textures(textures []GltfTextureJson, image_count int,
	sampler_count int) ![]GltfTexture {
	mut result := []GltfTexture{cap: textures.len}
	for i, texture in textures {
		basisu_source := texture.extensions.khr_texture_basisu.source
		source := if basisu_source >= 0 { basisu_source } else { texture.source }
		if source < 0 || source >= image_count {
			return error('glTF: texture ${i} has an invalid source')
		}
		if texture.sampler >= sampler_count {
			return error('glTF: texture ${i} has an invalid sampler')
		}
		result << GltfTexture{
			name:    texture.name
			source:  source
			sampler: texture.sampler
			basisu:  basisu_source >= 0
		}
	}
	return result
}

// Builds PBR materials from glTF metallic-roughness data.
// It validates factors, alpha mode, IOR and texture indices, and records per-map transforms.
fn build_gltf_materials(materials []GltfMaterialJson, texture_count int) ![]GltfMaterial {
	mut result := []GltfMaterial{cap: materials.len}
	for i, material in materials {
		pbr := material.pbr_metallic_roughness
		mut base_color := [f32(1), 1, 1, 1]!
		if pbr.base_color_factor.len > 0 {
			if pbr.base_color_factor.len != 4 {
				return error('glTF: material ${i} baseColorFactor must have 4 values')
			}
			base_color = [pbr.base_color_factor[0], pbr.base_color_factor[1], pbr.base_color_factor[2],
				pbr.base_color_factor[3]]!
		}
		mut emissive := [f32(0), 0, 0]!
		if material.emissive_factor.len > 0 {
			if material.emissive_factor.len != 3 {
				return error('glTF: material ${i} emissiveFactor must have 3 values')
			}
			emissive = [material.emissive_factor[0], material.emissive_factor[1],
				material.emissive_factor[2]]!
		}
		emissive_strength := material.extensions.emissive_strength.emissive_strength
		if emissive_strength < 0 {
			return error('glTF: material ${i} has negative emissiveStrength')
		}
		transmission := material.extensions.transmission.transmission_factor
		if transmission < 0 || transmission > 1 {
			return error('glTF: material ${i} transmissionFactor must be between 0 and 1')
		}
		ior := material.extensions.ior.ior
		if !math.is_finite(f64(ior)) || (ior != 0 && ior < 1) {
			return error('glTF: material ${i} IOR must be finite and 0 or at least 1')
		}
		clearcoat := material.extensions.clearcoat
		if clearcoat.clearcoat_factor < 0 || clearcoat.clearcoat_factor > 1 {
			return error('glTF: material ${i} clearcoatFactor must be between 0 and 1')
		}
		if clearcoat.clearcoat_roughness_factor < 0
			|| clearcoat.clearcoat_roughness_factor > 1 {
			return error('glTF: material ${i} clearcoatRoughnessFactor must be between 0 and 1')
		}
		alpha_mode := match material.alpha_mode {
			'', 'OPAQUE' { MaterialAlphaMode.opaque }
			'MASK' { MaterialAlphaMode.mask }
			'BLEND' { MaterialAlphaMode.blend }
			else {
				return error('glTF: material ${i} has unsupported alphaMode ${material.alpha_mode}')
			}
		}
		base_info := gltf_texture_info(pbr.base_color_texture, texture_count, i)!
		orm_info := gltf_texture_info(pbr.metallic_roughness_texture, texture_count, i)!
		normal_info := gltf_texture_info(material.normal_texture, texture_count, i)!
		occlusion_info := gltf_texture_info(material.occlusion_texture, texture_count, i)!
		emissive_info := gltf_texture_info(material.emissive_texture, texture_count, i)!
		clearcoat_info := gltf_texture_info(clearcoat.clearcoat_texture, texture_count, i)!
		clearcoat_rough_info := gltf_texture_info(clearcoat.clearcoat_roughness_texture,
			texture_count, i)!
		clearcoat_normal_info := gltf_texture_info(clearcoat.clearcoat_normal_texture,
			texture_count, i)!
		result << GltfMaterial{
			name:                        material.name
			base_color:                  base_color
			metallic:                    pbr.metallic_factor
			roughness:                   pbr.roughness_factor
			emissive:                    emissive
			emissive_strength:           emissive_strength
			transmission:                transmission
			ior:                         ior
			clearcoat:                   clearcoat.clearcoat_factor
			clearcoat_roughness:         clearcoat.clearcoat_roughness_factor
			clearcoat_normal_scale:      clearcoat.clearcoat_normal_texture.scale
			alpha_mode:                  alpha_mode
			alpha_cutoff:                material.alpha_cutoff
			double_sided:                material.double_sided
			base_color_texture:          base_info
			metallic_roughness_texture:  orm_info
			normal_texture:              normal_info
			occlusion_texture:           occlusion_info
			emissive_texture:            emissive_info
			clearcoat_texture:           clearcoat_info
			clearcoat_roughness_texture: clearcoat_rough_info
			clearcoat_normal_texture:    clearcoat_normal_info
			normal_scale:                material.normal_texture.scale
			occlusion_strength:          material.occlusion_texture.strength
		}
	}
	return result
}

// Resolves one texture reference and its KHR_texture_transform values.
// A missing texture returns an empty info; invalid indices, UV sets or vector lengths are errors.
fn gltf_texture_info(info GltfTextureInfoJson, texture_count int,
	material_index int) !GltfTextureInfo {
	if info.index < 0 {
		return GltfTextureInfo{}
	}
	if info.index >= texture_count {
		return error('glTF: material ${material_index} references missing texture ${info.index}')
	}
	transform_json := info.extensions.texture_transform
	uv_set := if transform_json.tex_coord >= 0 {
		transform_json.tex_coord
	} else {
		info.tex_coord
	}
	if uv_set < 0 || uv_set > 1 {
		return error('glTF: material ${material_index} uses unsupported texCoord ${uv_set}')
	}
	mut transform := TextureTransform{
		uv_set:   u8(uv_set)
		rotation: transform_json.rotation
	}
	if transform_json.offset.len > 0 {
		if transform_json.offset.len != 2 {
			return error('glTF: material ${material_index} texture transform offset must have 2 values')
		}
		transform.offset = [transform_json.offset[0], transform_json.offset[1]]!
	}
	if transform_json.scale.len > 0 {
		if transform_json.scale.len != 2 {
			return error('glTF: material ${material_index} texture transform scale must have 2 values')
		}
		transform.scale = [transform_json.scale[0], transform_json.scale[1]]!
	}
	return GltfTextureInfo{
		index:     info.index
		transform: transform
	}
}

// Builds PbrMesh primitives from glTF meshes and accessors.
// It decodes attributes and indices, fills missing normals/tangents, and checks material and UV-set use.
fn build_gltf_meshes(meshes []GltfMeshJson, accessors []GltfAccessorJson,
	views []GltfBufferViewJson, view_bytes [][]u8, materials []GltfMaterial) ![]GltfMesh {
	mut result := []GltfMesh{cap: meshes.len}
	for mesh_index, mesh in meshes {
		mut primitives := []GltfPrimitive{cap: mesh.primitives.len}
		mut mesh_target_count := -1
		for primitive_index, primitive in mesh.primitives {
			if primitive.mode != 4 {
				return error('glTF: mesh ${mesh_index} primitive ${primitive_index} uses unsupported mode ${primitive.mode}')
			}
			pos_index := primitive.attributes['POSITION'] or {
				return error('glTF: mesh ${mesh_index} primitive ${primitive_index} has no POSITION')
			}
			positions := gltf_decode_accessor(accessors, views, view_bytes, pos_index, 'VEC3')!
			if positions.count == 0 {
				return error('glTF: mesh ${mesh_index} primitive ${primitive_index} has no vertices')
			}
			vertex_count := positions.count
			mut vertices := []PbrVertex{len: vertex_count}
			for i in 0 .. vertex_count {
				base := i * 3
				vertices[i] = PbrVertex{
					pos:   [positions.values[base], positions.values[base + 1],
						positions.values[base + 2]]!
					color: [f32(1), 1, 1, 1]!
				}
			}
			normal_index := primitive.attributes['NORMAL'] or { -1 }
			uv_index := primitive.attributes['TEXCOORD_0'] or { -1 }
			uv1_index := primitive.attributes['TEXCOORD_1'] or { -1 }
			color_index := primitive.attributes['COLOR_0'] or { -1 }
			if color_index >= 0 {
				if color_index >= accessors.len {
					return error('glTF: mesh ${mesh_index} primitive ${primitive_index} has an invalid COLOR_0')
				}
				color_type := accessors[color_index].type
				if color_type != 'VEC3' && color_type != 'VEC4' {
					return error('glTF: COLOR_0 must be VEC3 or VEC4, got ${color_type}')
				}
				colors := gltf_decode_accessor(accessors, views, view_bytes, color_index, color_type)!
				limit := if colors.count < vertex_count { colors.count } else { vertex_count }
				for i in 0 .. limit {
					base := i * colors.components
					if colors.components == 4 {
						vertices[i].color = [colors.values[base], colors.values[base + 1],
							colors.values[base + 2], colors.values[base + 3]]!
					} else {
						vertices[i].color = [colors.values[base], colors.values[base + 1],
							colors.values[base + 2], f32(1.0)]!
					}
				}
			}
			if normal_index >= 0 {
				normals := gltf_decode_accessor(accessors, views, view_bytes, normal_index, 'VEC3')!
				limit := if normals.count < vertex_count { normals.count } else { vertex_count }
				for i in 0 .. limit {
					base := i * 3
					vertices[i].normal = [normals.values[base], normals.values[base + 1],
						normals.values[base + 2]]!
				}
			}
			if uv_index >= 0 {
				uvs := gltf_decode_accessor(accessors, views, view_bytes, uv_index, 'VEC2')!
				limit := if uvs.count < vertex_count { uvs.count } else { vertex_count }
				for i in 0 .. limit {
					base := i * 2
					vertices[i].uv = [uvs.values[base], uvs.values[base + 1]]!
				}
			}
			if uv1_index >= 0 {
				uv1s := gltf_decode_accessor(accessors, views, view_bytes, uv1_index, 'VEC2')!
				limit := if uv1s.count < vertex_count { uv1s.count } else { vertex_count }
				for i in 0 .. limit {
					base := i * 2
					vertices[i].uv1 = [uv1s.values[base], uv1s.values[base + 1]]!
				}
			}
			if mesh_target_count < 0 {
				mesh_target_count = primitive.targets.len
			} else if mesh_target_count != primitive.targets.len {
				return error('glTF: mesh ${mesh_index} primitives have different morph target counts')
			}
			mut target_list := []GltfMorphTarget{cap: primitive.targets.len}
			for target_index, target_map in primitive.targets {
				for key, _ in target_map {
					if key != 'POSITION' && key != 'NORMAL' && key != 'TANGENT' {
						return error('glTF: mesh ${mesh_index} primitive ${primitive_index} morph target ${target_index} has unsupported attribute ${key}')
					}
				}
				mut target := GltfMorphTarget{
					positions: [][3]f32{len: vertex_count}
					normals:   [][3]f32{len: vertex_count}
					tangents:  [][3]f32{len: vertex_count}
				}
				if accessor_index := target_map['POSITION'] {
					rows := gltf_decode_accessor(accessors, views, view_bytes, accessor_index,
						'VEC3')!
					if rows.count != vertex_count {
						return error('glTF: mesh ${mesh_index} primitive ${primitive_index} morph target ${target_index} POSITION count ${rows.count}, expected ${vertex_count}')
					}
					for i in 0 .. rows.count {
						base := i * 3
						target.positions[i] = [rows.values[base], rows.values[base + 1],
							rows.values[base + 2]]!
					}
				}
				if accessor_index := target_map['NORMAL'] {
					rows := gltf_decode_accessor(accessors, views, view_bytes, accessor_index,
						'VEC3')!
					if rows.count != vertex_count {
						return error('glTF: mesh ${mesh_index} primitive ${primitive_index} morph target ${target_index} NORMAL count ${rows.count}, expected ${vertex_count}')
					}
					for i in 0 .. rows.count {
						base := i * 3
						target.normals[i] = [rows.values[base], rows.values[base + 1],
							rows.values[base + 2]]!
					}
				}
				if accessor_index := target_map['TANGENT'] {
					rows := gltf_decode_accessor(accessors, views, view_bytes, accessor_index,
						'VEC3')!
					if rows.count != vertex_count {
						return error('glTF: mesh ${mesh_index} primitive ${primitive_index} morph target ${target_index} TANGENT count ${rows.count}, expected ${vertex_count}')
					}
					for i in 0 .. rows.count {
						base := i * 3
						target.tangents[i] = [rows.values[base], rows.values[base + 1],
							rows.values[base + 2]]!
					}
				}
				target_list << target
			}
			joint_index := primitive.attributes['JOINTS_0'] or { -1 }
			weight_index := primitive.attributes['WEIGHTS_0'] or { -1 }
			if (joint_index >= 0) != (weight_index >= 0) {
				return error('glTF: mesh ${mesh_index} primitive ${primitive_index} needs both JOINTS_0 and WEIGHTS_0')
			}
			mut joints := [][4]u16{}
			mut skin_weights := [][4]f32{}
			if joint_index >= 0 {
				if joint_index >= accessors.len || weight_index >= accessors.len {
					return error('glTF: mesh ${mesh_index} primitive ${primitive_index} has an invalid skinning accessor')
				}
				joint_accessor := accessors[joint_index]
				if joint_accessor.type != 'VEC4'
					|| (joint_accessor.component_type != 5121 && joint_accessor.component_type != 5123)
					|| joint_accessor.normalized {
					return error('glTF: mesh ${mesh_index} primitive ${primitive_index} JOINTS_0 must be unsigned byte or short VEC4')
				}
				weight_accessor := accessors[weight_index]
				if weight_accessor.type != 'VEC4'
					|| (weight_accessor.component_type != 5126
						&& weight_accessor.component_type != 5121 && weight_accessor.component_type != 5123) {
					return error('glTF: mesh ${mesh_index} primitive ${primitive_index} WEIGHTS_0 must be float or unsigned normalized VEC4')
				}
				if weight_accessor.component_type != 5126 && !weight_accessor.normalized {
					return error('glTF: mesh ${mesh_index} primitive ${primitive_index} integer WEIGHTS_0 must be normalized')
				}
				joint_rows := gltf_decode_accessor(accessors, views, view_bytes, joint_index, 'VEC4')!
				weight_rows := gltf_decode_accessor(accessors, views, view_bytes, weight_index, 'VEC4')!
				if joint_rows.count != vertex_count || weight_rows.count != vertex_count {
					return error('glTF: mesh ${mesh_index} primitive ${primitive_index} skinning attributes count ${joint_rows.count}/${weight_rows.count}, expected ${vertex_count}')
				}
				for i in 0 .. vertex_count {
					base := i * 4
					joints << [u16(int(joint_rows.values[base])),
						u16(int(joint_rows.values[base + 1])), u16(int(joint_rows.values[base + 2])),
						u16(int(joint_rows.values[base + 3]))]!
					skin_weights << [weight_rows.values[base], weight_rows.values[base + 1],
						weight_rows.values[base + 2], weight_rows.values[base + 3]]!
				}
			}
			mut indices := []u32{cap: vertex_count}
			if primitive.indices >= 0 {
				indices = gltf_accessor_indices(accessors, views, view_bytes, primitive.indices)!
			} else {
				for i in 0 .. vertex_count {
					indices << u32(i)
				}
			}
			if indices.len == 0 || indices.len % 3 != 0 {
				return error('glTF: mesh ${mesh_index} primitive ${primitive_index} has a non-triangle index count')
			}
			for index in indices {
				if int(index) >= vertex_count {
					return error('glTF: mesh ${mesh_index} primitive ${primitive_index} index is out of range')
				}
			}
			mut pbr_mesh := PbrMesh{
				vertices: vertices
				indices:  indices
			}
			if normal_index < 0 {
				fill_gltf_normals(mut pbr_mesh)
			}
			material := primitive.material
			if material >= materials.len {
				return error('glTF: mesh ${mesh_index} primitive ${primitive_index} references missing material ${material}')
			}
			if material >= 0 && uv1_index < 0 && materials[material].uses_uv_set(1) {
				return error('glTF: mesh ${mesh_index} primitive ${primitive_index} material ${material} uses texCoord 1 but the primitive has no TEXCOORD_1')
			}
			primitives << GltfPrimitive{
				material:     material
				mesh:         pbr_mesh
				targets:      target_list
				joints:       joints
				skin_weights: skin_weights
			}
		}
		if mesh.weights.len > 0 {
			target_count := if mesh_target_count > 0 { mesh_target_count } else { 0 }
			if mesh.weights.len != target_count {
				return error('glTF: mesh ${mesh_index} has ${mesh.weights.len} weights for ${target_count} morph targets')
			}
		}
		result << GltfMesh{
			name:       mesh.name
			weights:    mesh.weights.clone()
			primitives: primitives
		}
	}
	return result
}

// Builds the skin table. Joints must name nodes, an inverse bind accessor must be MAT4 with one
// matrix per joint, and a missing inverse bind accessor means identity matrices.
fn build_gltf_skins(skins []GltfSkinJson, accessors []GltfAccessorJson,
	views []GltfBufferViewJson, view_bytes [][]u8, node_count int) ![]GltfSkin {
	mut result := []GltfSkin{cap: skins.len}
	for skin_index, skin in skins {
		if skin.joints.len == 0 {
			return error('glTF: skin ${skin_index} has no joints')
		}
		mut seen := map[int]bool{}
		for joint in skin.joints {
			if joint < 0 || joint >= node_count {
				return error('glTF: skin ${skin_index} references missing joint node ${joint}')
			}
			if joint in seen {
				return error('glTF: skin ${skin_index} lists joint ${joint} more than once')
			}
			seen[joint] = true
		}
		if skin.skeleton >= 0 && skin.skeleton >= node_count {
			return error('glTF: skin ${skin_index} references missing skeleton node ${skin.skeleton}')
		}
		mut inverse_bind := []Mat4{}
		if skin.inverse_bind_matrices >= 0 {
			inverse_bind = gltf_accessor_mat4(accessors, views, view_bytes,
				skin.inverse_bind_matrices)!
			if inverse_bind.len != skin.joints.len {
				return error('glTF: skin ${skin_index} has ${inverse_bind.len} inverse bind matrices for ${skin.joints.len} joints')
			}
		} else {
			inverse_bind = []Mat4{len: skin.joints.len, init: mat4_identity()}
		}
		result << GltfSkin{
			name:                  skin.name
			joints:                skin.joints.clone()
			skeleton:              skin.skeleton
			inverse_bind_matrices: inverse_bind
		}
	}
	return result
}

// Returns one world-space skinning matrix per joint (joint world transform * inverse bind
// matrix). Joint matrices are ready for GltfPrimitive.skinned_mesh.
pub fn (skin &GltfSkin) joint_matrices(world []Mat4) ![]Mat4 {
	if skin.joints.len == 0 {
		return error('glTF: skin has no joints')
	}
	if skin.inverse_bind_matrices.len != skin.joints.len {
		return error('glTF: skin has ${skin.inverse_bind_matrices.len} inverse bind matrices for ${skin.joints.len} joints')
	}
	mut matrices := []Mat4{cap: skin.joints.len}
	for i, joint in skin.joints {
		if joint < 0 || joint >= world.len {
			return error('glTF: skin joint node ${joint} is out of range')
		}
		matrices << mat4_mul(world[joint], skin.inverse_bind_matrices[i])
	}
	return matrices
}

// Applies this primitive's morph targets with the given target weights. Without targets it returns
// a copy of the base mesh; an empty weights list means all target weights are zero.
pub fn (primitive &GltfPrimitive) evaluated_mesh(weights []f32) !PbrMesh {
	return morph_pbr_mesh(primitive.mesh, primitive.targets, weights)
}

// Applies morph targets and then linear blend skinning with joint_matrices (as returned by
// GltfSkin.joint_matrices). The result is in the space of those joint matrices: world space for
// world matrices. Vertices without joints pass through unchanged.
pub fn (primitive &GltfPrimitive) skinned_mesh(weights []f32, joint_matrices []Mat4) !PbrMesh {
	mut mesh := morph_pbr_mesh(primitive.mesh, primitive.targets, weights)!
	if primitive.joints.len == 0 && primitive.skin_weights.len == 0 {
		return mesh
	}
	if primitive.joints.len != mesh.vertices.len
		|| primitive.skin_weights.len != mesh.vertices.len {
		return error('glTF: skinning attributes do not match the vertex count')
	}
	if joint_matrices.len == 0 {
		return error('glTF: skinned mesh needs joint matrices')
	}
	for i in 0 .. mesh.vertices.len {
		joint_row := primitive.joints[i]
		weight_row := primitive.skin_weights[i]
		mut sum_weight := f32(0)
		for k in 0 .. 4 {
			if weight_row[k] < 0 {
				return error('glTF: skin weight ${weight_row[k]} is negative')
			}
			if weight_row[k] > 0 && int(joint_row[k]) >= joint_matrices.len {
				return error('glTF: joint index ${joint_row[k]} is out of range')
			}
			sum_weight += weight_row[k]
		}
		if sum_weight <= 0.0000001 {
			continue
		}
		mut vertex := mesh.vertices[i]
		mut position := [f32(0), 0, 0]!
		mut normal := [f32(0), 0, 0]!
		for k in 0 .. 4 {
			w := weight_row[k]
			if w == 0 {
				continue
			}
			weight := w / sum_weight
			matrix := joint_matrices[int(joint_row[k])]
			p := mathx.mat4_transform_point(matrix, vertex.pos)
			n := mathx.mat4_transform_direction(matrix, vertex.normal)
			for c in 0 .. 3 {
				position[c] += p[c] * weight
				normal[c] += n[c] * weight
			}
		}
		vertex.pos = position
		if mathx.vec3_dot(normal, normal) > 0.0000001 {
			vertex.normal = mathx.vec3_normalize(normal)
		}
		mesh.vertices[i] = vertex
	}
	return mesh
}

// Deforms a copy of base with dense morph targets and target weights. Position and normal deltas
// are summed, then normals are normalized when non-zero. Tangents are derived in the shader.
pub fn morph_pbr_mesh(base PbrMesh, targets []GltfMorphTarget, weights []f32) !PbrMesh {
	if targets.len == 0 {
		return PbrMesh{
			vertices: base.vertices.clone()
			indices:  base.indices.clone()
		}
	}
	if weights.len != 0 && weights.len != targets.len {
		return error('glTF: morph weights count ${weights.len} does not match ${targets.len} targets')
	}
	mut vertices := base.vertices.clone()
	for target_index, target in targets {
		weight := if weights.len == 0 { f32(0) } else { weights[target_index] }
		if weight == 0 {
			continue
		}
		if target.positions.len != 0 && target.positions.len != vertices.len {
			return error('glTF: morph target POSITION count ${target.positions.len} does not match ${vertices.len} vertices')
		}
		if target.normals.len != 0 && target.normals.len != vertices.len {
			return error('glTF: morph target NORMAL count ${target.normals.len} does not match ${vertices.len} vertices')
		}
		if target.tangents.len != 0 && target.tangents.len != vertices.len {
			return error('glTF: morph target TANGENT count ${target.tangents.len} does not match ${vertices.len} vertices')
		}
		for i in 0 .. vertices.len {
			mut vertex := vertices[i]
			if target.positions.len != 0 {
				delta := target.positions[i]
				vertex.pos = [vertex.pos[0] + delta[0] * weight, vertex.pos[1] +
					delta[1] * weight, vertex.pos[2] + delta[2] * weight]!
			}
			if target.normals.len != 0 {
				delta := target.normals[i]
				vertex.normal = [vertex.normal[0] + delta[0] * weight, vertex.normal[1] +
					delta[1] * weight, vertex.normal[2] + delta[2] * weight]!
			}
			vertices[i] = vertex
		}
	}
	for i in 0 .. vertices.len {
		mut vertex := vertices[i]
		if mathx.vec3_dot(vertex.normal, vertex.normal) > 0.0000001 {
			vertex.normal = mathx.vec3_normalize(vertex.normal)
		}
		vertices[i] = vertex
	}
	return PbrMesh{
		vertices: vertices
		indices:  base.indices.clone()
	}
}

// Fills missing vertex normals from triangle face normals.
// Degenerate vertices fall back to an up vector instead of a zero normal.
fn fill_gltf_normals(mut mesh PbrMesh) {
	mut normals := [][3]f32{len: mesh.vertices.len}
	for i := 0; i + 2 < mesh.indices.len; i += 3 {
		i0 := int(mesh.indices[i])
		i1 := int(mesh.indices[i + 1])
		i2 := int(mesh.indices[i + 2])
		p0 := mesh.vertices[i0].pos
		p1 := mesh.vertices[i1].pos
		p2 := mesh.vertices[i2].pos
		e1 := [p1[0] - p0[0], p1[1] - p0[1], p1[2] - p0[2]]!
		e2 := [p2[0] - p0[0], p2[1] - p0[1], p2[2] - p0[2]]!
		n := mathx.vec3_cross(e1, e2)
		for index in [i0, i1, i2] {
			normals[index] = [normals[index][0] + n[0], normals[index][1] + n[1],
				normals[index][2] + n[2]]!
		}
	}
	for i, normal in normals {
		mut vertex := mesh.vertices[i]
		vertex.normal = if mathx.vec3_dot(normal, normal) > 0.0000001 {
			mathx.vec3_normalize(normal)
		} else {
			[f32(0), 1, 0]!
		}
		mesh.vertices[i] = vertex
	}
}

// GltfDecodedAccessor is one accessor decoded into a flat row-major f32 array. Row `i` starts at
// values[i * components]. A flat array avoids one heap allocation per vertex and attribute.
struct GltfDecodedAccessor {
	count      int
	components int
	values     []f32
}

// Decodes an accessor into a flat array of floating-point components.
// It honors byte stride, normalized integers and sparse overrides for geometry and animation data.
fn gltf_decode_accessor(accessors []GltfAccessorJson, views []GltfBufferViewJson,
	view_bytes [][]u8, index int, expected_type string) !GltfDecodedAccessor {
	if index < 0 || index >= accessors.len {
		return error('glTF: accessor ${index} is out of range')
	}
	accessor := accessors[index]
	if accessor.type != expected_type {
		return error('glTF: accessor ${index} is ${accessor.type}, expected ${expected_type}')
	}
	components := gltf_component_count(accessor.type)!
	component_size := gltf_component_size(accessor.component_type)!
	element_size := components * component_size
	if accessor.count < 0 {
		return error('glTF: accessor ${index} has a negative count')
	}
	mut bytes := []u8{}
	mut stride := element_size
	mut start := accessor.byte_offset
	if accessor.buffer_view >= 0 {
		if accessor.buffer_view >= views.len || accessor.buffer_view >= view_bytes.len {
			return error('glTF: accessor ${index} has an invalid bufferView')
		}
		view := views[accessor.buffer_view]
		bytes = view_bytes[accessor.buffer_view]
		stride = if view.byte_stride > 0 { view.byte_stride } else { element_size }
		if stride < element_size {
			return error('glTF: accessor ${index} byteStride is too small')
		}
		if start < 0 || accessor.count > 0
			&& start + stride * (accessor.count - 1) + element_size > bytes.len {
			return error('glTF: accessor ${index} exceeds its buffer view')
		}
	}
	mut values := []f32{len: accessor.count * components}
	if accessor.buffer_view >= 0 {
		for element in 0 .. accessor.count {
			base := element * components
			for component in 0 .. components {
				offset := start + element * stride + component * component_size
				values[base + component] = gltf_component_value(bytes, offset,
					accessor.component_type, accessor.normalized)!
			}
		}
	}
	if accessor.sparse.count > 0 {
		gltf_apply_sparse_values(accessor, components, component_size, view_bytes,
			mut values)!
	}
	return GltfDecodedAccessor{
		count:      accessor.count
		components: components
		values:     values
	}
}

// Applies sparse index/value overrides to a flat decoded accessor array.
// Sparse accessors store only changed elements, which saves space in large meshes.
fn gltf_apply_sparse_values(accessor GltfAccessorJson, component_count int, component_size int,
	view_bytes [][]u8, mut values []f32) ! {
	sparse := accessor.sparse
	if sparse.count > accessor.count {
		return error('glTF: sparse count exceeds accessor count')
	}
	if sparse.indices.buffer_view < 0 || sparse.indices.buffer_view >= view_bytes.len
		|| sparse.values.buffer_view < 0 || sparse.values.buffer_view >= view_bytes.len {
		return error('glTF: sparse accessor has an invalid bufferView')
	}
	if sparse.indices.component_type != 5121 && sparse.indices.component_type != 5123
		&& sparse.indices.component_type != 5125 {
		return error('glTF: sparse indices have an unsupported component type')
	}
	index_size := gltf_component_size(sparse.indices.component_type)!
	index_start := sparse.indices.byte_offset
	indices := view_bytes[sparse.indices.buffer_view]
	if index_start < 0 || sparse.count * index_size > indices.len - index_start {
		return error('glTF: sparse indices exceed their buffer view')
	}
	value_start := sparse.values.byte_offset
	value_element_size := component_count * component_size
	value_bytes := view_bytes[sparse.values.buffer_view]
	if value_start < 0 || sparse.count * value_element_size > value_bytes.len - value_start {
		return error('glTF: sparse values exceed their buffer view')
	}
	for element in 0 .. sparse.count {
		index_offset := index_start + element * index_size
		sparse_index := match sparse.indices.component_type {
			5121 { int(indices[index_offset]) }
			5123 { int(read_u16_le(indices, index_offset)!) }
			else { int(read_u32_le(indices, index_offset)!) }
		}
		if sparse_index < 0 || sparse_index >= accessor.count {
			return error('glTF: sparse index ${sparse_index} is out of range')
		}
		base := sparse_index * component_count
		for component in 0 .. component_count {
			offset := value_start + element * value_element_size + component * component_size
			values[base + component] = gltf_component_value(value_bytes, offset,
				accessor.component_type, accessor.normalized)!
		}
	}
}

// Decodes a MAT4 accessor into row-major matrices. glTF stores matrix elements column-major,
// matching the transpose used for node matrices.
fn gltf_accessor_mat4(accessors []GltfAccessorJson, views []GltfBufferViewJson,
	view_bytes [][]u8, index int) ![]Mat4 {
	if index < 0 || index >= accessors.len {
		return error('glTF: matrix accessor ${index} is out of range')
	}
	accessor := accessors[index]
	if accessor.type != 'MAT4' {
		return error('glTF: matrix accessor ${index} must be MAT4')
	}
	if accessor.component_type != 5126 || accessor.normalized {
		return error('glTF: matrix accessor ${index} must be unnormalized FLOAT')
	}
	decoded := gltf_decode_accessor(accessors, views, view_bytes, index, 'MAT4')!
	mut result := []Mat4{cap: decoded.count}
	for element in 0 .. decoded.count {
		base := element * 16
		mut matrix := mat4_identity()
		for r in 0 .. 4 {
			for c in 0 .. 4 {
				matrix[r][c] = decoded.values[base + c * 4 + r]
			}
		}
		result << matrix
	}
	return result
}

// Converts a flat accessor into the row slices exposed by public animation channels.
fn gltf_flat_rows(data GltfDecodedAccessor) [][]f32 {
	mut rows := [][]f32{cap: data.count}
	for element in 0 .. data.count {
		mut row := []f32{len: data.components}
		base := element * data.components
		for component in 0 .. data.components {
			row[component] = data.values[base + component]
		}
		rows << row
	}
	return rows
}

// Decodes an index accessor into unsigned 32-bit indices.
// It accepts 8-, 16- and 32-bit indices and applies sparse overrides.
fn gltf_accessor_indices(accessors []GltfAccessorJson, views []GltfBufferViewJson,
	view_bytes [][]u8, index int) ![]u32 {
	if index < 0 || index >= accessors.len {
		return error('glTF: index accessor ${index} is out of range')
	}
	accessor := accessors[index]
	if accessor.type != 'SCALAR' {
		return error('glTF: index accessor ${index} must be SCALAR')
	}
	if accessor.normalized {
		return error('glTF: index accessor ${index} must not be normalized')
	}
	if accessor.component_type != 5121 && accessor.component_type != 5123
		&& accessor.component_type != 5125 {
		return error('glTF: index accessor ${index} has an unsupported component type')
	}
	component_size := gltf_component_size(accessor.component_type)!
	mut values := []u32{len: accessor.count}
	if accessor.buffer_view >= 0 {
		if accessor.buffer_view >= views.len || accessor.buffer_view >= view_bytes.len {
			return error('glTF: index accessor ${index} has an invalid bufferView')
		}
		view := views[accessor.buffer_view]
		bytes := view_bytes[accessor.buffer_view]
		stride := if view.byte_stride > 0 { view.byte_stride } else { component_size }
		if stride < component_size {
			return error('glTF: index accessor ${index} byteStride is too small')
		}
		start := accessor.byte_offset
		if start < 0 || accessor.count > 0
			&& start + stride * (accessor.count - 1) + component_size > bytes.len {
			return error('glTF: index accessor ${index} exceeds its buffer view')
		}
		for element in 0 .. accessor.count {
			offset := start + element * stride
			values[element] = match accessor.component_type {
				5121 { u32(bytes[offset]) }
				5123 { u32(read_u16_le(bytes, offset)!) }
				else { read_u32_le(bytes, offset)! }
			}
		}
	}
	if accessor.sparse.count > 0 {
		gltf_apply_sparse_indices(accessor, view_bytes, mut values)!
	}
	return values
}

// Applies sparse index/value overrides to a decoded index array.
// This keeps sparse index accessors correct without a separate decode path.
fn gltf_apply_sparse_indices(accessor GltfAccessorJson, view_bytes [][]u8, mut values []u32) ! {
	sparse := accessor.sparse
	if sparse.count > values.len {
		return error('glTF: sparse count exceeds accessor count')
	}
	if sparse.indices.buffer_view < 0 || sparse.indices.buffer_view >= view_bytes.len
		|| sparse.values.buffer_view < 0 || sparse.values.buffer_view >= view_bytes.len {
		return error('glTF: sparse accessor has an invalid bufferView')
	}
	if sparse.indices.component_type != 5121 && sparse.indices.component_type != 5123
		&& sparse.indices.component_type != 5125 {
		return error('glTF: sparse indices have an unsupported component type')
	}
	index_size := gltf_component_size(sparse.indices.component_type)!
	index_start := sparse.indices.byte_offset
	indices := view_bytes[sparse.indices.buffer_view]
	if index_start < 0 || sparse.count * index_size > indices.len - index_start {
		return error('glTF: sparse indices exceed their buffer view')
	}
	component_size := gltf_component_size(accessor.component_type)!
	value_start := sparse.values.byte_offset
	value_bytes := view_bytes[sparse.values.buffer_view]
	if value_start < 0 || sparse.count * component_size > value_bytes.len - value_start {
		return error('glTF: sparse values exceed their buffer view')
	}
	for element in 0 .. sparse.count {
		index_offset := index_start + element * index_size
		sparse_index := match sparse.indices.component_type {
			5121 { int(indices[index_offset]) }
			5123 { int(read_u16_le(indices, index_offset)!) }
			else { int(read_u32_le(indices, index_offset)!) }
		}
		if sparse_index < 0 || sparse_index >= values.len {
			return error('glTF: sparse index ${sparse_index} is out of range')
		}
		value_offset := value_start + element * component_size
		values[sparse_index] = match accessor.component_type {
			5121 { u32(value_bytes[value_offset]) }
			5123 { u32(read_u16_le(value_bytes, value_offset)!) }
			else { read_u32_le(value_bytes, value_offset)! }
		}
	}
}

// Returns the component count for a glTF accessor type.
// Geometry, animation and sparse decoding all use it to size rows.
fn gltf_component_count(type_name string) !int {
	return match type_name {
		'SCALAR' { 1 }
		'VEC2' { 2 }
		'VEC3' { 3 }
		'VEC4' { 4 }
		'MAT4' { 16 }
		else { return error('glTF: unsupported accessor type ${type_name}') }
	}
}

// Returns the byte size of one glTF component type.
// It rejects types the renderer does not decode.
fn gltf_component_size(component_type int) !int {
	return match component_type {
		5120, 5121 { 1 }
		5122, 5123 { 2 }
		5125, 5126 { 4 }
		else { return error('glTF: unsupported component type ${component_type}') }
	}
}

// Reads one accessor component and converts it to float.
// Normalized signed and unsigned integers are scaled to their glTF ranges.
fn gltf_component_value(bytes []u8, offset int, component_type int, normalized bool) !f32 {
	if component_type == 5126 {
		return math.f32_from_bits(read_u32_le(bytes, offset)!)
	}
	raw := match component_type {
		5120 {
			value := f32(i8(bytes[offset]))
			if normalized { math.max(value / 127.0, -1.0) } else { value }
		}
		5121 {
			value := f32(bytes[offset])
			if normalized { value / 255.0 } else { value }
		}
		5122 {
			value := f32(i16(read_u16_le(bytes, offset)!))
			if normalized { math.max(value / 32767.0, -1.0) } else { value }
		}
		5123 {
			value := f32(read_u16_le(bytes, offset)!)
			if normalized { value / 65535.0 } else { value }
		}
		5125 {
			value := f32(read_u32_le(bytes, offset)!)
			if normalized { value / 4294967295.0 } else { value }
		}
		else { return error('glTF: unsupported component type ${component_type}') }
	}
	return raw
}

// Decodes every animation sampler through the same accessor path the geometry uses. Input is
// SCALAR time; output is VEC3 for translation/scale, VEC4 for rotation and SCALAR rows for morph
// weights. Each decoded weights key stores every target weight in one row.
fn build_gltf_animations(animations []GltfAnimationJson, accessors []GltfAccessorJson,
	views []GltfBufferViewJson, view_bytes [][]u8, nodes []GltfNode, meshes []GltfMesh) ![]GltfAnimation {
	mut result := []GltfAnimation{cap: animations.len}
	for anim_index, animation in animations {
		mut channels := []GltfAnimationChannel{cap: animation.channels.len}
		mut duration := f32(0)
		for channel_index, channel in animation.channels {
			if channel.sampler < 0 || channel.sampler >= animation.samplers.len {
				return error('glTF: animation ${anim_index} channel ${channel_index} references missing sampler ${channel.sampler}')
			}
			target_path := channel.target.path
			if target_path != 'translation' && target_path != 'rotation'
				&& target_path != 'scale' && target_path != 'weights' {
				return error('glTF: animation ${anim_index} has unsupported target path "${target_path}"')
			}
			if channel.target.node < 0 || channel.target.node >= nodes.len {
				return error('glTF: animation ${anim_index} channel ${channel_index} targets missing node ${channel.target.node}')
			}
			mut target_count := 0
			if target_path == 'weights' {
				node := nodes[channel.target.node]
				if node.mesh < 0 || node.mesh >= meshes.len {
					return error('glTF: animation ${anim_index} weights channel targets node ${channel.target.node} without a mesh')
				}
				for primitive in meshes[node.mesh].primitives {
					if target_count == 0 {
						target_count = primitive.targets.len
					}
				}
				if target_count == 0 {
					return error('glTF: animation ${anim_index} weights channel targets a mesh with no morph targets')
				}
			}
			sampler := animation.samplers[channel.sampler]
			interpolation := if sampler.interpolation == '' {
				'LINEAR'
			} else {
				sampler.interpolation
			}
			if interpolation != 'LINEAR' && interpolation != 'STEP'
				&& interpolation != 'CUBICSPLINE' {
				return error('glTF: animation ${anim_index} uses unsupported interpolation "${interpolation}"')
			}
			time_data := gltf_decode_accessor(accessors, views, view_bytes, sampler.input,
				'SCALAR')!
			value_type := if target_path == 'rotation' {
				'VEC4'
			} else if target_path == 'weights' {
				'SCALAR'
			} else {
				'VEC3'
			}
			value_data := gltf_decode_accessor(accessors, views, view_bytes, sampler.output,
				value_type)!
			if time_data.count == 0 {
				return error('glTF: animation ${anim_index} sampler has no keyframes')
			}
			mut value_rows := [][]f32{}
			if target_path == 'weights' {
				phases := if interpolation == 'CUBICSPLINE' { 3 } else { 1 }
				expected := time_data.count * phases * target_count
				if value_data.count != expected {
					return error('glTF: animation ${anim_index} weights sampler has ${value_data.count} values for ${time_data.count} keys and ${target_count} targets (expected ${expected})')
				}
				value_rows = [][]f32{cap: time_data.count * phases}
				for key in 0 .. time_data.count * phases {
					mut row := []f32{len: target_count}
					start := key * target_count
					for t in 0 .. target_count {
						row[t] = value_data.values[start + t]
					}
					value_rows << row
				}
			} else {
				if interpolation == 'CUBICSPLINE' {
					if value_data.count != time_data.count * 3 {
						return error('glTF: animation ${anim_index} CUBICSPLINE sampler has ${value_data.count} values for ${time_data.count} keys (expected ${time_data.count * 3})')
					}
				} else if time_data.count != value_data.count {
					return error('glTF: animation ${anim_index} sampler has ${time_data.count} times but ${value_data.count} values')
				}
				value_rows = gltf_flat_rows(value_data)
			}
			mut times := []f32{cap: time_data.count}
			for i in 0 .. time_data.count {
				times << time_data.values[i]
			}
			for i in 1 .. times.len {
				if times[i] < times[i - 1] {
					return error('glTF: animation ${anim_index} sampler times are not increasing')
				}
			}
			if times[times.len - 1] > duration {
				duration = times[times.len - 1]
			}
			channels << GltfAnimationChannel{
				node:          channel.target.node
				path:          target_path
				times:         times
				values:        value_rows
				interpolation: interpolation
			}
		}
		result << GltfAnimation{
			name:     animation.name
			duration: duration
			channels: channels
		}
	}
	return result
}

// Builds the node table and world transforms for a scene.
// It validates mesh and child indices, detects multiple parents and cycles, and returns the scene roots.
fn build_gltf_nodes(nodes []GltfNodeJson, scenes []GltfSceneJson, scene_index int,
	meshes []GltfMesh, skin_count int) !([]GltfNode, []int) {
	mut parents := []int{len: nodes.len, init: -1}
	mut local := []Mat4{len: nodes.len}
	for i, node in nodes {
		if node.mesh >= meshes.len {
			return error('glTF: node ${i} references missing mesh ${node.mesh}')
		}
		if node.skin >= skin_count {
			return error('glTF: node ${i} references missing skin ${node.skin}')
		}
		if node.mesh >= 0 && node.weights.len > 0 {
			target_count := if meshes[node.mesh].primitives.len > 0 {
				meshes[node.mesh].primitives[0].targets.len
			} else {
				0
			}
			if node.weights.len != target_count {
				return error('glTF: node ${i} has ${node.weights.len} weights for ${target_count} morph targets')
			}
		}
		local[i] = gltf_node_matrix(node)!
		for child in node.children {
			if child < 0 || child >= nodes.len {
				return error('glTF: node ${i} has an invalid child ${child}')
			}
			if parents[child] != -1 {
				return error('glTF: node ${child} has more than one parent')
			}
			parents[child] = i
		}
	}
	mut scene_roots := []int{}
	if scene_index >= 0 {
		if scene_index >= scenes.len {
			return error('glTF: default scene ${scene_index} is out of range')
		}
		for root in scenes[scene_index].nodes {
			if root < 0 || root >= nodes.len {
				return error('glTF: scene has an invalid node ${root}')
			}
			scene_roots << root
		}
	}
	mut all_roots := []int{}
	for i in 0 .. nodes.len {
		if parents[i] < 0 {
			all_roots << i
		}
	}
	if nodes.len > 0 && all_roots.len == 0 {
		return error('glTF: node hierarchy contains a cycle')
	}
	if scene_roots.len == 0 {
		scene_roots = all_roots.clone()
	}
	mut world := []Mat4{len: nodes.len}
	mut visiting := []bool{len: nodes.len}
	for root in all_roots {
		compute_gltf_world(root, mat4_identity(), nodes, local, mut world, mut visiting)!
	}
	mut result := []GltfNode{cap: nodes.len}
	for i, node in nodes {
		result << GltfNode{
			name:      node.name
			mesh:      node.mesh
			skin:      node.skin
			weights:   node.weights.clone()
			children:  node.children.clone()
			parent:    parents[i]
			local:     local[i]
			transform: world[i]
		}
	}
	return result, scene_roots
}

// Recursively multiplies parent and local matrices into a node's world transform.
// The visiting array detects a cycle before it can recurse forever.
fn compute_gltf_world(index int, parent Mat4, nodes []GltfNodeJson, local []Mat4,
	mut world []Mat4, mut visiting []bool) ! {
	if visiting[index] {
		return error('glTF: node hierarchy contains a cycle')
	}
	visiting[index] = true
	world[index] = mat4_mul(parent, local[index])
	for child in nodes[index].children {
		compute_gltf_world(child, world[index], nodes, local, mut world, mut visiting)!
	}
	visiting[index] = false
}

// Builds a node's local transform from a column-major matrix or from translation, rotation and scale.
// Mixing matrix and TRS, or using the wrong component count, is an error.
fn gltf_node_matrix(node GltfNodeJson) !Mat4 {
	if node.matrix.len > 0 {
		if node.matrix.len != 16 {
			return error('glTF: node matrix must have 16 values')
		}
		if node.translation.len > 0 || node.rotation.len > 0 || node.scale.len > 0 {
			return error('glTF: node must not combine matrix and TRS')
		}
		mut matrix := mat4_identity()
		// glTF stores matrices in column-major order; Mat4 and the shaders are row-major.
		for row in 0 .. 4 {
			for column in 0 .. 4 {
				matrix[row][column] = node.matrix[column * 4 + row]
			}
		}
		return matrix
	}
	if node.translation.len > 0 && node.translation.len != 3 {
		return error('glTF: node translation must have 3 values')
	}
	if node.rotation.len > 0 && node.rotation.len != 4 {
		return error('glTF: node rotation must have 4 values')
	}
	if node.scale.len > 0 && node.scale.len != 3 {
		return error('glTF: node scale must have 3 values')
	}
	translation := if node.translation.len == 3 {
		[f32(node.translation[0]), node.translation[1], node.translation[2]]!
	} else {
		[f32(0), 0, 0]!
	}
	rotation := if node.rotation.len == 4 {
		[f32(node.rotation[0]), node.rotation[1], node.rotation[2], node.rotation[3]]!
	} else {
		[f32(0), 0, 0, 1]!
	}
	scale := if node.scale.len == 3 {
		[f32(node.scale[0]), node.scale[1], node.scale[2]]!
	} else {
		[f32(1), 1, 1]!
	}
	return mat4_mul(mat4_translate(translation[0], translation[1], translation[2]),
		mat4_mul(quaternion_matrix(rotation), mat4_scale(scale[0], scale[1], scale[2])))
}

// Converts a quaternion in xyzw order to a row-major rotation matrix.
// Node TRS transforms use it before the parent transform is applied.
fn quaternion_matrix(q [4]f32) Mat4 {
	x := q[0]
	y := q[1]
	z := q[2]
	w := q[3]
	return [
		[f32(1) - 2.0 * (y * y + z * z), 2.0 * (x * y - z * w), 2.0 * (x * z + y * w), 0.0]!,
		[2.0 * (x * y + z * w), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z - x * w), 0.0]!,
		[2.0 * (x * z - y * w), 2.0 * (y * z + x * w), 1.0 - 2.0 * (x * x + y * y), 0.0]!,
		[f32(0), 0, 0, 1]!,
	]!
}

struct GltfJson {
	asset               GltfAssetJson
	scene               int = -1
	scenes              []GltfSceneJson
	nodes               []GltfNodeJson
	meshes              []GltfMeshJson
	materials           []GltfMaterialJson
	textures            []GltfTextureJson
	images              []GltfImageJson
	samplers            []GltfSamplerJson
	accessors           []GltfAccessorJson
	buffer_views        []GltfBufferViewJson @[json: 'bufferViews']
	buffers             []GltfBufferJson
	animations          []GltfAnimationJson
	skins               []GltfSkinJson
	extensions_required []string @[json: 'extensionsRequired']
}

struct GltfAnimationJson {
	name     string
	channels []GltfAnimationChannelJson
	samplers []GltfAnimationSamplerJson
}

struct GltfAnimationChannelJson {
	sampler int = -1
	target  GltfAnimationTargetJson
}

struct GltfAnimationTargetJson {
	node int = -1
	path string
}

struct GltfAnimationSamplerJson {
	input         int = -1
	output        int = -1
	interpolation string
}

struct GltfSkinJson {
	name                  string
	inverse_bind_matrices int = -1 @[json: 'inverseBindMatrices']
	skeleton              int = -1
	joints                []int
}

struct GltfAssetJson {
	version   string
	generator string
}

struct GltfSceneJson {
	nodes []int
}

struct GltfNodeJson {
	name        string
	mesh        int = -1
	skin        int = -1
	weights     []f32
	children    []int
	matrix      []f32
	translation []f32
	rotation    []f32
	scale       []f32
}

struct GltfMeshJson {
	name       string
	weights    []f32
	primitives []GltfPrimitiveJson
}

struct GltfPrimitiveJson {
	attributes map[string]int
	indices    int = -1
	material   int = -1
	mode       int = 4
	targets    []map[string]int
}

struct GltfMaterialJson {
	name                   string
	pbr_metallic_roughness GltfPbrJson         @[json: 'pbrMetallicRoughness']
	normal_texture         GltfTextureInfoJson @[json: 'normalTexture']
	occlusion_texture      GltfTextureInfoJson @[json: 'occlusionTexture']
	emissive_texture       GltfTextureInfoJson @[json: 'emissiveTexture']
	emissive_factor        []f32               @[json: 'emissiveFactor']
	alpha_mode             string = 'OPAQUE'   @[json: 'alphaMode']
	alpha_cutoff           f32    = 0.5        @[json: 'alphaCutoff']
	double_sided           bool                @[json: 'doubleSided']
	extensions             GltfMaterialExtensionsJson
}

struct GltfMaterialExtensionsJson {
	emissive_strength GltfEmissiveStrengthJson @[json: 'KHR_materials_emissive_strength']
	transmission      GltfTransmissionJson     @[json: 'KHR_materials_transmission']
	ior               GltfIorJson              @[json: 'KHR_materials_ior']
	clearcoat         GltfClearcoatJson        @[json: 'KHR_materials_clearcoat']
}

struct GltfClearcoatJson {
	clearcoat_factor            f32                 @[json: 'clearcoatFactor']
	clearcoat_texture           GltfTextureInfoJson @[json: 'clearcoatTexture']
	clearcoat_roughness_factor  f32                 @[json: 'clearcoatRoughnessFactor']
	clearcoat_roughness_texture GltfTextureInfoJson @[json: 'clearcoatRoughnessTexture']
	clearcoat_normal_texture    GltfTextureInfoJson @[json: 'clearcoatNormalTexture']
}

struct GltfEmissiveStrengthJson {
	emissive_strength f32 = 1.0 @[json: 'emissiveStrength']
}

struct GltfTransmissionJson {
	transmission_factor f32 @[json: 'transmissionFactor']
}

struct GltfIorJson {
	ior f32 = 1.5
}

struct GltfPbrJson {
	base_color_factor          []f32               @[json: 'baseColorFactor']
	metallic_factor            f32 = 1.0           @[json: 'metallicFactor']
	roughness_factor           f32 = 1.0           @[json: 'roughnessFactor']
	base_color_texture         GltfTextureInfoJson @[json: 'baseColorTexture']
	metallic_roughness_texture GltfTextureInfoJson @[json: 'metallicRoughnessTexture']
}

// Shared by every material texture slot. Base colour, ORM and emissive only read the index,
// texCoord and transform; normal and occlusion also read their extra scale/strength field.
struct GltfTextureInfoJson {
	index      int = -1
	tex_coord  int @[json: 'texCoord']
	scale      f32 = 1.0
	strength   f32 = 1.0
	extensions GltfTextureInfoExtensionsJson
}

struct GltfTextureInfoExtensionsJson {
	texture_transform GltfTextureTransformJson @[json: 'KHR_texture_transform']
}

struct GltfTextureTransformJson {
	offset    []f32
	rotation  f32
	scale     []f32
	tex_coord int = -1 @[json: 'texCoord']
}

struct GltfTextureJson {
	name       string
	source     int = -1
	sampler    int = -1
	extensions GltfTextureExtensionsJson
}

struct GltfTextureExtensionsJson {
	khr_texture_basisu GltfTextureBasisuJson @[json: 'KHR_texture_basisu']
}

struct GltfTextureBasisuJson {
	source int = -1
}

struct GltfImageJson {
	name        string
	uri         string
	mime_type   string   @[json: 'mimeType']
	buffer_view int = -1 @[json: 'bufferView']
}

struct GltfSamplerJson {
	name       string
	mag_filter int @[json: 'magFilter']
	min_filter int @[json: 'minFilter']
	wrap_s     int @[json: 'wrapS']
	wrap_t     int @[json: 'wrapT']
}

struct GltfAccessorJson {
	buffer_view    int = -1 @[json: 'bufferView']
	byte_offset    int      @[json: 'byteOffset']
	component_type int      @[json: 'componentType']
	normalized     bool
	count          int
	type           string
	sparse         GltfAccessorSparseJson
}

struct GltfAccessorSparseJson {
	count   int
	indices GltfAccessorSparseIndicesJson
	values  GltfAccessorSparseValuesJson
}

struct GltfAccessorSparseIndicesJson {
	buffer_view    int = -1 @[json: 'bufferView']
	byte_offset    int      @[json: 'byteOffset']
	component_type int      @[json: 'componentType']
}

struct GltfAccessorSparseValuesJson {
	buffer_view int = -1 @[json: 'bufferView']
	byte_offset int      @[json: 'byteOffset']
}

struct GltfBufferViewJson {
	buffer      int = -1
	byte_offset int @[json: 'byteOffset']
	byte_length int @[json: 'byteLength']
	byte_stride int @[json: 'byteStride']
	extensions  GltfBufferViewExtensionsJson
}

struct GltfBufferViewExtensionsJson {
	ext_meshopt_compression GltfMeshoptJson @[json: 'EXT_meshopt_compression']
}

struct GltfMeshoptJson {
	buffer      int = -1
	byte_offset int @[json: 'byteOffset']
	byte_length int @[json: 'byteLength']
	byte_stride int @[json: 'byteStride']
	count       int
	mode        string
	filter      string
}

struct GltfBufferJson {
	uri         string
	byte_length int @[json: 'byteLength']
	extensions  GltfBufferExtensionsJson
}

struct GltfBufferExtensionsJson {
	ext_meshopt_compression GltfMeshoptFallbackJson @[json: 'EXT_meshopt_compression']
}

struct GltfMeshoptFallbackJson {
	fallback bool
}
