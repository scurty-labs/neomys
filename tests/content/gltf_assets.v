module main

import math
import neomys.mathx
import neomys
import os

// Regression tests for small CC0 Khronos glTF sample assets under tests/assets/khronos.
// Each directory keeps the upstream model files and LICENSE.md from
// https://github.com/KhronosGroup/glTF-Sample-Assets (SimpleSkin, SimpleMorph, AnimatedMorphCube,
// CompareClearcoat).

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

fn khronos_path(dir string, file string) string {
	return os.join_path(os.dir(os.abs_path(@FILE)), '..', 'assets', 'khronos', dir, file)
}

fn max_vertex_delta(a neomys.PbrMesh, b neomys.PbrMesh) f32 {
	mut max_delta := f32(0)
	count := if a.vertices.len < b.vertices.len { a.vertices.len } else { b.vertices.len }
	for i in 0 .. count {
		for c in 0 .. 3 {
			delta := math.abs(a.vertices[i].pos[c] - b.vertices[i].pos[c])
			if delta > max_delta {
				max_delta = delta
			}
		}
	}
	return max_delta
}

// Animation is sampled and applied through the public glTF/Clip helpers: load_gltf does not
// apply animation itself.
fn test_simple_skin() ! {
	model := neomys.load_gltf(khronos_path('SimpleSkin', 'SimpleSkin.gltf'))!
	expect(model.skins.len == 1 && model.skins[0].joints == [1, 2],
		'Khronos SimpleSkin joint list')!
	expect(model.nodes.len == 3 && model.nodes[0].skin == 0 && model.nodes[0].mesh == 0,
		'Khronos SimpleSkin skinned node')!
	expect(model.meshes.len == 1 && model.meshes[0].primitives.len == 1,
		'Khronos SimpleSkin mesh count')!
	expect(model.animations.len == 1 && model.animations[0].channels.len == 1
		&& model.animations[0].channels[0].path == 'rotation',
		'Khronos SimpleSkin animation targets joint rotation')!
	primitive := model.meshes[0].primitives[0]
	expect(primitive.joints.len == 10 && primitive.skin_weights.len == 10,
		'Khronos SimpleSkin JOINTS_0 and WEIGHTS_0')!
	rest_world := [
		neomys.mat4_identity(),
		model.nodes[1].transform,
		model.nodes[2].transform,
	]!
	rest_matrices := model.skins[0].joint_matrices(rest_world)!
	rest_pose := primitive.skinned_mesh([]f32{}, rest_matrices)!
	expect(max_vertex_delta(primitive.mesh, rest_pose) < 0.0001,
		'Khronos SimpleSkin rests at its bind pose')!
	clip := model.animations[0].to_clip()
	expect(clip.duration > 5.4 && clip.duration < 5.6, 'Khronos SimpleSkin clip duration')!
	rotation := clip.sample(0, 1.0)
	expect(math.abs(rotation[2] - 0.7071067) < 0.01
		&& math.abs(rotation[3] - 0.7071067) < 0.01,
		'Khronos SimpleSkin peaking rotation is a quarter turn')!
	angle := f32(2.0 * math.atan2(f64(rotation[2]), f64(rotation[3])))
	animated_node := mathx.mat4_mul(mathx.mat4_translate(0, 1, 0), mathx.mat4_rotate_z(angle))
	animated_world := [
		neomys.mat4_identity(),
		model.nodes[1].transform,
		animated_node,
	]!
	animated_matrices := model.skins[0].joint_matrices(animated_world)!
	animated_pose := primitive.skinned_mesh([]f32{}, animated_matrices)!
	expect(max_vertex_delta(rest_pose, animated_pose) > 0.25,
		'Khronos SimpleSkin animation moves skinned vertices')!
}

fn test_simple_morph() ! {
	model := neomys.load_gltf(khronos_path('SimpleMorph', 'SimpleMorph.gltf'))!
	expect(model.meshes.len == 1 && model.meshes[0].primitives.len == 1,
		'Khronos SimpleMorph mesh count')!
	expect(model.meshes[0].weights == [f32(0.5), 0.5]!, 'Khronos SimpleMorph default weights')!
	expect(model.animations.len == 1 && model.animations[0].channels.len == 1
		&& model.animations[0].channels[0].path == 'weights',
		'Khronos SimpleMorph weights animation')!
	primitive := model.meshes[0].primitives[0]
	expect(primitive.targets.len == 2
		&& primitive.targets[0].positions.len == primitive.mesh.vertices.len
		&& primitive.targets[1].positions.len == primitive.mesh.vertices.len,
		'Khronos SimpleMorph target count and vertex deltas')!
	base := primitive.evaluated_mesh([]f32{})!
	default_pose := primitive.evaluated_mesh(model.meshes[0].weights)!
	expect(max_vertex_delta(base, default_pose) > 0.25,
		'Khronos SimpleMorph default weights deform the mesh')!
	clip := model.animations[0].to_clip()
	expect(clip.duration > 3.9 && clip.duration < 4.1, 'Khronos SimpleMorph clip duration')!
	weights := clip.sample_weights(0, 1.5)
	expect(weights.len == 2 && math.abs(weights[0] - 0.5) < 0.01
		&& math.abs(weights[1] - 1.0) < 0.01,
		'Khronos SimpleMorph sampled weights')!
	animated_pose := primitive.evaluated_mesh(weights)!
	expect(max_vertex_delta(base, animated_pose) > 0.25,
		'Khronos SimpleMorph sampled weights deform the mesh')!
	expect(primitive.mesh.vertices[0].pos == base.vertices[0].pos,
		'Khronos SimpleMorph evaluation leaves the base mesh')!
}

fn test_animated_morph_cube() ! {
	model := neomys.load_gltf(khronos_path('AnimatedMorphCube', 'AnimatedMorphCube.glb'))!
	expect(model.meshes.len == 1 && model.meshes[0].primitives.len == 1,
		'Khronos AnimatedMorphCube mesh count')!
	expect(model.nodes.len == 1 && model.nodes[0].mesh == 0,
		'Khronos AnimatedMorphCube node links its mesh')!
	expect(model.meshes[0].weights == [f32(0), 0]!, 'Khronos AnimatedMorphCube default weights')!
	expect(model.materials.len == 1 && model.animations.len == 1
		&& model.animations[0].name == 'Square',
		'Khronos AnimatedMorphCube material and animation')!
	primitive := model.meshes[0].primitives[0]
	expect(primitive.targets.len == 2
		&& primitive.targets[0].positions.len == primitive.mesh.vertices.len
		&& primitive.targets[1].positions.len == primitive.mesh.vertices.len,
		'Khronos AnimatedMorphCube target count and vertex deltas')!
	clip := model.animations[0].to_clip()
	expect(clip.duration > 4.19 && clip.duration < 4.21
		&& clip.channels.len == 1 && clip.channels[0].path == .weights,
		'Khronos AnimatedMorphCube weight clip')!
	start_weights := clip.sample_weights(0, 0)
	first_peak := clip.sample_weights(0, 1.5)
	second_peak := clip.sample_weights(0, 3.5)
	expect(start_weights.len == 2 && first_peak.len == 2 && second_peak.len == 2,
		'Khronos AnimatedMorphCube sampled weights')!
	expect(start_weights[0] < 0.01 && start_weights[1] < 0.01,
		'Khronos AnimatedMorphCube starts at zero weights')!
	expect(first_peak[0] > 0.9 && first_peak[1] < 0.05,
		'Khronos AnimatedMorphCube first target peaks')!
	expect(second_peak[0] < 0.05 && second_peak[1] > 0.9,
		'Khronos AnimatedMorphCube second target peaks')!
	first_pose := primitive.evaluated_mesh(first_peak)!
	second_pose := primitive.evaluated_mesh(second_peak)!
	expect(max_vertex_delta(primitive.mesh, first_pose) > 0.01
		&& max_vertex_delta(primitive.mesh, second_pose) > 0.01,
		'Khronos AnimatedMorphCube weight animation deforms the cube')!
}

fn test_compare_clearcoat() ! {
	model := neomys.load_gltf(khronos_path('CompareClearcoat', 'CompareClearcoat.glb'))!
	expect(model.meshes.len == 3 && model.materials.len == 3 && model.nodes.len == 3,
		'Khronos CompareClearcoat scene counts')!
	expect(model.images.len == 2 && model.textures.len == 2,
		'Khronos CompareClearcoat texture counts')!
	for mesh_index in 0 .. model.meshes.len {
		expect(model.meshes[mesh_index].primitives.len == 1,
			'Khronos CompareClearcoat primitive count')!
		primitive := model.meshes[mesh_index].primitives[0]
		expect(primitive.mesh.vertices.len > 0 && primitive.mesh.indices.len > 0
			&& primitive.material == mesh_index,
			'Khronos CompareClearcoat geometry and material link')!
	}
	expect(model.materials[0].name == 'green glossy' && model.materials[0].roughness == 0.0,
		'Khronos CompareClearcoat glossy material')!
	expect(model.materials[1].name == 'green rough'
		&& math.abs(model.materials[1].roughness - 0.5) < 0.0001
		&& model.materials[1].clearcoat == 0.0, 'Khronos CompareClearcoat rough material')!
	coat := model.materials[2]
	expect(coat.name == 'green clearcoat' && math.abs(coat.clearcoat - 1.0) < 0.0001
		&& math.abs(coat.ior - 1.6) < 0.0001 && coat.clearcoat_texture.index == -1,
		'Khronos CompareClearcoat clearcoat material')!
	expect(coat.base_color_texture.index == 0 && coat.metallic_roughness_texture.index == 1,
		'Khronos CompareClearcoat material texture slots')!
	desc := coat.material_desc()
	expect(math.abs(desc.clearcoat - 1.0) < 0.0001 && math.abs(desc.ior - 1.6) < 0.0001
		&& math.abs(desc.roughness - 0.5) < 0.0001,
		'Khronos CompareClearcoat material_desc copies clearcoat and IOR')!
	for image in model.images {
		expect(image.mime_type == 'image/jpeg' && image.data.len > 0,
			'Khronos CompareClearcoat embedded JPEG')!
		decoded := neomys.decode_image_rgba(image.data)!
		expect(decoded.width > 0 && decoded.height > 0
			&& decoded.rgba.len == decoded.width * decoded.height * 4,
			'Khronos CompareClearcoat JPEG decodes to RGBA')!
	}
}

fn run() ! {
	test_simple_skin()!
	test_simple_morph()!
	test_animated_morph_cube()!
	test_compare_clearcoat()!
	println('ok: Khronos CC0 glTF assets (SimpleSkin, SimpleMorph, AnimatedMorphCube, CompareClearcoat)')
}
