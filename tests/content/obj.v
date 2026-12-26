module main

import neomys

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	triangle := neomys.parse_obj('v 0 0 0
v 1 0 0
v 0 1 0
vn 0 0 1
f 1//1 2//1 3//1
')!
	assert triangle.vertices.len == 3
	assert triangle.indices.len == 3
	assert triangle.indices == [u32(0), 1, 2]
	assert triangle.vertices[0].normal[2] == 1

	// No normals: the loader derives the face normal.
	derived := neomys.parse_obj('v 0 0 0
v 1 0 0
v 0 1 0
f 1 2 3
')!
	assert derived.vertices[0].normal[2] > 0.9

	// Quad fan triangulation and negative (relative) indices.
	quad := neomys.parse_obj('v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
vn 0 0 1
f -4//-1 -3//-1 -2//-1 -1//-1
')!
	assert quad.vertices.len == 4
	assert quad.indices.len == 6

	// Expanded MTL: PBR factors plus base, normal, ORM, occlusion and emissive maps.
	obj := 'v 0 0 0
v 1 0 0
v 0 1 0
vt 0 0
vt 1 0
vt 0 1
vn 0 0 1
usemtl Bark
f 1/1/1 2/2/1 3/3/1
'
	mtl := 'newmtl Bark
Kd 0.2 0.4 0.6 1
Pr 0.35
Pm 0.8
Ke 0.1 0.2 0.3
map_Kd bark.png
norm normal.png
map_Pr orm.png
map_Ao ao.png
map_Ke emit.png
'
	model := neomys.parse_obj_model(obj, mtl)!
	part := model.parts[0]
	assert part.material == 'Bark'
	assert part.texture == 'bark.png'
	assert part.desc.base_color == [f32(0.2), 0.4, 0.6, 1]!
	assert part.desc.metallic == 0.8
	assert part.desc.roughness == 0.35
	assert part.desc.emissive == [f32(0.1), 0.2, 0.3]!
	assert part.desc.normal_map == 'normal.png'
	assert part.desc.metal_rough_map == 'orm.png'
	assert part.desc.roughness_map == 'orm.png'
	assert part.desc.metallic_map == ''
	assert part.desc.occlusion_map == 'ao.png'
	assert part.desc.emissive_map == 'emit.png'

	// Separate map_Pr and map_Pm files stay separate for the image loader to pack into ORM.
	separate := neomys.parse_obj_model(obj, 'newmtl Bark
map_Pr rough.png
map_Pm metal.png
')!
	sep := separate.parts[0].desc
	assert sep.roughness_map == 'rough.png'
	assert sep.metallic_map == 'metal.png'
	assert sep.metal_rough_map == ''
	// Two names for the same image stay a combined ORM map.
	same := neomys.parse_obj_model(obj, 'newmtl Bark
map_Pr orm.png
map_Pm orm.png
')!
	assert same.parts[0].desc.metal_rough_map == 'orm.png'

	neomys.parse_obj('v 0 0 0\nf 1 2 3\n') or {
		println('ok: OBJ parsing and MTL materials')
		return
	}
	assert false, 'a face without positions must fail'
	println('ok: OBJ parsing and MTL materials')
}
