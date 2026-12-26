module main

import math
import os
import time
import neomys

// PBR model and material tutorial.
// Loads cube.obj and cube.mtl from this directory, builds a metallic-roughness material, adds a
// procedural base colour texture, a key light and a sky-based environment, and turns the model.
// Build: v -d x11 -o /tmp/tutorial-06 shrew/neomys/tutorials/files/06-pbr/main.v
// Run:   /tmp/tutorial-06          (or /tmp/tutorial-06 120 for 120 frames)

const width = 900
const height = 560
const texture_size = 64

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Finds an asset in the current directory first, then beside this source file. That makes the
// tutorial work from its own folder and from the repository root.
fn asset_path(name string) string {
	if os.exists(name) {
		return name
	}
	return os.join_path(os.dir(os.abs_path(@FILE)), name)
}

// Builds a 64x64 checkerboard. The texture is sRGB because it is a base colour map. Linear data
// maps such as normals and ORM textures must leave sRGB off.
fn checker_pixels(size int) []u8 {
	mut pixels := []u8{len: size * size * 4}
	for y in 0 .. size {
		for x in 0 .. size {
			light := ((x / 8) + (y / 8)) % 2 == 0
			i := (y * size + x) * 4
			pixels[i] = if light { u8(226) } else { u8(72) }
			pixels[i + 1] = if light { u8(222) } else { u8(82) }
			pixels[i + 2] = if light { u8(214) } else { u8(96) }
			pixels[i + 3] = 255
		}
	}
	return pixels
}

fn run() ! {
	mut limit := 0
	for arg in os.args[1..] {
		if arg == '--' {
			continue
		}
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}

	// Parse the OBJ and its MTL. load_obj_model keeps each usemtl group as a part with its mesh
	// and material factors. It does not read texture image files; the caller binds those.
	model_path := asset_path('cube.obj')
	model := neomys.load_obj_model(model_path)!
	if model.parts.len == 0 {
		return error('${model_path} has no drawable material groups')
	}
	for part in model.parts {
		println('part ${part.material}: metallic ${part.desc.metallic:.2f}, roughness ${part.desc.roughness:.2f}')
	}

	// PBR mode renders through an HDR scene target and tonemap, then draws with the
	// metallic-roughness material pipeline.
	mut window := neomys.create_window('neomys tutorial 06 - PBR', width, height)!
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		pbr: true
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.01), 0.012, 0.02, 1.0]!
	})!

	// Convert each OBJ part to the PBR vertex layout and upload it once.
	mut meshes := []neomys.PbrMeshHandle{cap: model.parts.len}
	for part in model.parts {
		meshes << renderer.upload_pbr_mesh(part.pbr_mesh())!
	}
	defer {
		for mut mesh in meshes {
			renderer.destroy_pbr_mesh(mut mesh) or {}
		}
	}

	// A small procedural base colour map. Materials borrow textures by handle; keep the texture
	// alive until every material that uses it is destroyed.
	mut base_texture := renderer.create_texture_with_options(texture_size, texture_size,
		checker_pixels(texture_size), neomys.TextureOptions{
			filter:  .linear
			wrap:    .repeat
			mipmaps: true
			srgb:    true
		})!
	defer {
		renderer.destroy_texture(mut base_texture) or {}
	}
	base_handle := base_texture.handle() or { return error('base colour texture has no handle') }

	// material_desc() copies the MTL factors: base colour, metallic, roughness and emissive.
	// Bind the base colour map, and leave the other maps unset so their neutral defaults apply.
	mut materials := []neomys.Material{cap: model.parts.len}
	for part in model.parts {
		mut desc := part.desc.material_desc()
		desc.base_color_map = base_handle
		materials << renderer.create_material(desc)!
	}
	defer {
		for mut material in materials {
			renderer.destroy_material(mut material) or {}
		}
	}

	// One warm key light shapes the model. Point and spot lights use the same set_lights list.
	// No shadow map is rendered here, so the key light does not cast a shadow.
	mut key_light := neomys.directional_light([f32(-0.45), -0.8, -0.5]!,
		[f32(1.6), 1.45, 1.3]!, 1.1)
	key_light.casts_shadow = false
	cool_fill := neomys.point_light([f32(2.4), 1.8, 2.6]!, [f32(0.35), 0.55, 1.0]!,
		1.2, 9.0)
	frame_view.set_lights([key_light, cool_fill])!
	frame_view.set_ambient([f32(0.05), 0.06, 0.08]!)

	// A procedural sky gives the PBR path soft image-based fill. Bake the environment once at
	// setup, not every frame, and set the camera exposure for the HDR scene.
	frame_view.set_sky_colors([f32(0.03), 0.05, 0.12]!, [f32(0.18), 0.24, 0.36]!, [
		f32(0.03),
		0.025,
		0.03,
	]!)
	mut environment := renderer.create_environment_from_sky(frame_view,
		neomys.EnvironmentSettings{
			width:     64
			height:    32
			intensity: 0.4
		})!
	defer {
		renderer.destroy_environment(mut environment) or {}
	}
	renderer.set_environment(mut frame_view, &environment)!
	renderer.set_exposure(-0.7)

	started := time.now()
	mut frame := 0
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}

		t := f32(time.since(started).seconds())
		// The camera orbits slowly, and the model turns around its up axis.
		angle := t * 0.35 + 0.6
		eye := [f32(math.cos(f64(angle)) * 3.6), 2.0, f32(math.sin(f64(angle)) * 3.6)]!
		camera := neomys.Camera{
			eye:    eye
			target: [f32(0.0), 0.0, 0.0]!
			up:     [f32(0.0), 1.0, 0.0]!
			fov_y:  f32(math.radians(46))
			near:   0.1
			far:    50.0
		}
		aspect := f32(renderer.width) / f32(renderer.height)
		vp := neomys.mat4_mul(camera.projection(aspect), camera.view())
		model_matrix := neomys.mat4_mul(neomys.mat4_rotate_y(t * 0.6),
			neomys.mat4_rotate_x(0.25))
		frame_view.set_camera_position(eye)

		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// Each part draws with its own mesh and material.
		for i, mesh in meshes {
			renderer.draw_pbr_handle(mesh, model_matrix, vp, materials[i])!
		}
		renderer.end_view(mut frame_view)!

		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} PBR frames')
}
