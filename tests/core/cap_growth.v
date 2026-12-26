module main

import neomys

// Descriptor, compute, cull and shadow instance capacities grow with the developer's content: more
// than 256 materials, more than 1,024 textures, and more than 1,024 live compute buffers must work;
// their reported budgets must grow, a compute buffer may hold more than the initial 4,096-instance
// geometry capacity, and shadow rendering and GPU culling accept more than 4,096/65,536 instances.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }

	mut compute := renderer.create_compute_buffer(5000)!
	renderer.destroy_compute_buffer(mut compute)!

	// More live compute buffers than the old shared 1,024-set pool: each buffer owns its descriptor
	// pool, so the shared pool cannot cap developer content.
	mut pool_buffers := []neomys.ComputeBuffer{cap: 1030}
	for _ in 0 .. 1030 {
		pool_buffers << renderer.create_compute_buffer(1)!
	}
	for i in 0 .. pool_buffers.len {
		mut buffer := pool_buffers[i]
		renderer.destroy_compute_buffer(mut buffer)!
	}

	// A cull system has no fixed upper instance count: 65,537 instances must be accepted.
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer { renderer.destroy_mesh(mut cube) or {} }
	mut cull_instances := []neomys.Instance{cap: 65537}
	for _ in 0 .. 65537 {
		cull_instances << neomys.Instance{
			transform: neomys.mat4_identity()
			tint:      [f32(1.0), 1.0, 1.0, 1.0]!
		}
	}
	mut cull := renderer.create_cull_system(cube, cull_instances)!
	mut cull_pipeline := renderer.create_cull_pipeline()!
	renderer.dispatch_cull(cull_pipeline, mut cull, neomys.mat4_identity())!
	if cull.visible > cull.count {
		return error('cull visible count ${cull.visible} exceeds instance count ${cull.count}')
	}
	renderer.destroy_compute_pipeline(mut cull_pipeline)!
	renderer.destroy_cull_system(mut cull)!

	mut target := renderer.create_render_target_with_options(64, 64,
		neomys.RenderTargetOptions{})!
	defer { renderer.destroy_render_target(mut target) or {} }
	mut view := renderer.create_target_view(target, neomys.ViewDesc{ readback: false })!
	mut mesh := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer { renderer.destroy_lit_mesh(mut mesh) or {} }
	mut instances := []neomys.Instance{cap: 4200}
	for _ in 0 .. 4200 {
		instances << neomys.Instance{
			transform: neomys.mat4_identity()
			tint:      [f32(1.0), 1.0, 1.0, 1.0]!
		}
	}
	mut shadow := renderer.create_shadow_map(64)!
	renderer.render_shadow_map(mut view, mut shadow, neomys.mat4_identity(), &mesh, instances)!
	renderer.destroy_shadow_map(mut shadow)!
	mut atlas := renderer.create_shadow_atlas(64, 0, 1, 0)!
	mut spot := neomys.spot_light([f32(0.0), 0.0, 2.0]!, [f32(0.0), 0.0, -1.0]!, [
		f32(1.0),
		1.0,
		1.0,
	]!, 4.0, 6.0, 30.0, 45.0)
	spot.casts_shadow = true
	view.set_lights([spot])!
	camera := neomys.Camera{
		eye:    [f32(0.0), 0.0, 3.0]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	renderer.render_shadow_atlas(mut view, mut atlas, camera, 1.0, [
		neomys.ShadowCaster{
			mesh:      mesh
			instances: instances
		},
	])!
	renderer.destroy_shadow_atlas(mut atlas)!

	mut materials := []neomys.Material{cap: 260}
	for _ in 0 .. 260 {
		materials << renderer.create_material(neomys.MaterialDesc{})!
	}
	material_limits := renderer.limits()
	if material_limits.material_descriptors <= 256 {
		return error('material descriptor budget did not grow: ${material_limits.material_descriptors}')
	}
	for i in 0 .. materials.len {
		mut material := materials[i]
		renderer.destroy_material(mut material)!
	}

	pixels := [u8(255), 255, 255, 255]!
	mut textures := []neomys.Texture{cap: 1030}
	for _ in 0 .. 1030 {
		textures << renderer.create_texture(1, 1, pixels)!
	}
	texture_limits := renderer.limits()
	if texture_limits.texture_descriptors <= 1024 {
		return error('texture descriptor budget did not grow: ${texture_limits.texture_descriptors}')
	}
	for i in 0 .. textures.len {
		mut texture := textures[i]
		renderer.destroy_texture(mut texture)!
	}

	println('ok: 260 materials, 1030 textures, 1030 compute buffers, 5000 compute instances, 4200 shadow casters and 65537 cull instances were accepted')
}
