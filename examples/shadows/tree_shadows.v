module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Dynamic shadows on nature-kit models: a tree and a sparse bush stand on a grass floor while one
// directional light orbits them on a figure-8 path. The shadow map is re-rendered from the light every
// frame, so both shadows sweep across the ground while the models stay put. Opaque parts (the tree's
// bark) cast solid; the alpha-cutout leaf cards — the whole canopy, and every face of the bush — go
// through the masked shadow pipeline (no culling, alpha discard), so they cast leaf shapes instead of
// solid quads. The bush is the easy place to see it: its shadow is sparse enough to show the gaps
// between leaves, which a dense canopy hides inside its own silhouette.
// Build: v -o tree_shadows tree_shadows.v
// Run:   xvfb-run -a ./tree_shadows      (or ./tree_shadows N for N frames)

const shadow_size = 2048
// The lit pass and the masked shadow pass must agree on this, or the silhouette would not match the
// leaves that cast it.
const alpha_cutoff = 0.42
const orbit_radius = 12.0
const orbit_height = 8.5
// The figure-8 is pushed past the centre so the light never points straight down (which would make
// the light camera's up vector degenerate) and the trunks always have some side light.
const orbit_center_z = 3.0
const ground_tile_repeat = 30.0
const fov_degrees = 40.0

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys tree shadows', 1100, 700)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	// The view owns the camera, lights, fog and shadow options for every frame.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.70), 0.72, 0.76, 1.0]!
	})!

	// Load the kit's OBJ parts first. Each placement contributes one or more textured parts, and
	// every part keeps its own mesh, texture and transform.
	asset_root := asset_dir()!
	placements := scene_placements()
	mut parts := []ScenePart{}
	for placement in placements {
		load_model(mut renderer, asset_root, placement, mut parts)!
	}

	// Upload the floor and generate a small seamless grass texture. The shadow map and text face
	// are renderer-owned resources, so the deferred cleanup below releases them with the meshes.
	mut floor_mesh := renderer.upload_lit_mesh(ground_mesh())!
	mut grass_texture := renderer.create_texture_with_options(256, 256, ground_texture(256),
		neomys.TextureOptions{
			mipmaps: true
			wrap:    .repeat
			filter:  .linear
		})!
	mut shadow := renderer.create_shadow_map(shadow_size)!
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	// Release every renderer-owned resource when the frame loop ends. The renderer and window
	// themselves have their own deferred cleanup above.
	defer {
		for i in 0 .. parts.len {
			renderer.destroy_lit_mesh(mut parts[i].mesh) or {}
			renderer.destroy_texture(mut parts[i].texture) or {}
		}
		renderer.destroy_lit_mesh(mut floor_mesh) or {}
		renderer.destroy_texture(mut grass_texture) or {}
		renderer.destroy_shadow_map(mut shadow) or {}
		font.destroy(mut renderer) or {}
	}

	// Build one caster per part. Masked leaf parts use the alpha-tested path; bark and other opaque
	// parts use the normal depth-only path.
	mut casters := []neomys.ShadowCaster{cap: parts.len}
	for i in 0 .. parts.len {
		casters << part_caster(parts[i], &parts[i].texture)
	}

	frame_view.set_alpha_cutoff(alpha_cutoff)!
	frame_view.set_ambient([f32(0.18), 0.20, 0.25]!)
	// A slightly larger normal offset than the cube demo: bark is thin and the light is close, so
	// the trunk would otherwise self-shadow in bands.
	frame_view.set_shadow_options(0.00005, 0.08, 0.75)!
	frame_view.set_sky_colors([f32(0.12), 0.26, 0.54]!, [f32(0.70), 0.72, 0.76]!, [
		f32(0.28),
		0.32,
		0.26,
	]!)
	frame_view.set_sky_params(0.5, 0.0, 0.0, 0.25)
	frame_view.set_fog([f32(0.70), 0.72, 0.76]!, 0.012, 30.0)!

	up := [f32(0.0), 1.0, 0.0]!
	eye := [f32(8.5), 5.2, 10.5]!
	target := [f32(0.0), 3.0, 0.0]!
	frame_view.set_camera_position(eye)

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}
	// One-time uploads are done. Release the reusable staging slots before the frame loop.
	renderer.release_staging()!
	println('loaded ${parts.len} part(s) from ${placements.len} models; window open: close it to quit, or run ./tree_shadows N for N frames')

	mut frame := 0
	started := time.now()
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
		// Move the light on a figure-8. The models never move; only the light and its shadow camera
		// change, which makes the shadows sweep across the grass.
		t := f32(time.since(started).seconds())
		u := f64(t) * 0.4
		orbit_x := f32(orbit_radius * math.cos(u))
		orbit_z := f32(orbit_radius * math.sin(u) * math.cos(u) + orbit_center_z)
		light_position := [orbit_x, f32(orbit_height), orbit_z]!
		light_direction := unit3([-light_position[0], -light_position[1], -light_position[2]]!)
		sun := neomys.Light{
			kind:         .directional
			direction:    light_direction
			color:        [f32(1.0), 0.88, 0.70]!
			intensity:    1.45
			casts_shadow: true
		}
		frame_view.set_lights([sun])!

		// A directional light's shadow camera is orthographic: the same texel size everywhere, so the
		// leaf shadows stay sharp as the light circles the scene.
		light_eye := [f32(light_position[0] * 2.2), light_position[1] * 2.2, light_position[2] * 2.2]!
		mut light_up := [f32(0.0), 1.0, 0.0]!
		if light_direction[1] < -0.97 || light_direction[1] > 0.97 {
			light_up = [f32(1.0), 0.0, 0.0]!
		}
		light_projection := neomys.mat4_ortho(-16.0, 16.0, -16.0, 16.0, 10.0, 70.0)
		light_view := neomys.mat4_look_at(light_eye, [f32(0.0), 2.2, 0.0]!, light_up)
		light_vp := neomys.mat4_mul(light_projection, light_view)

		// Not baked: the depth map is rebuilt every frame from the light's current orbit position and
		// the view picks up the matching light_view_projection for the lit pass.
		renderer.render_shadow_map_batch(mut frame_view, mut shadow, light_vp, casters)!

		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(fov_degrees)), aspect, 0.1, 400.0)
		view := neomys.mat4_look_at(eye, target, up)
		vp := neomys.mat4_mul(projection, view)
		forward := unit3([target[0] - eye[0], target[1] - eye[1], target[2] - eye[2]]!)
		frame_view.set_sky_camera(forward, up, f32(math.tan(math.radians(fov_degrees) * 0.5)),
			aspect)
		frame_view.clear = [f32(0.70), 0.72, 0.76, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_sky()!
		renderer.draw_lit_handle_textured(floor_mesh, neomys.mat4_identity(), vp,
			grass_texture)!
		// Alpha-cutout foliage needs the masked, two-sided pipeline so leaf cards stay visible from
		// both sides. Opaque bark and rock use the cheaper normal lit pipeline.
		for part in parts {
			if part.masked {
				renderer.draw_lit_handle_textured_masked(part.mesh, part.transform, vp,
					part.texture)!
			} else {
				renderer.draw_lit_handle_textured(part.mesh, part.transform, vp, part.texture)!
			}
		}
		draw_hud(mut renderer, font, t, light_direction, light_position)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; ${shadow_size}x${shadow_size} shadow map rebuilt each frame')
}

// One OBJ placed on the floor. `scale` is uniform, `yaw` turns the model around +y, and the loader
// lifts each model so its lowest vertex touches the ground.
struct ModelPlacement {
	name  string
	x     f32
	z     f32
	scale f32
	yaw   f32
}

// One drawable part of a placed model: the mesh, the texture it samples, and whether its material is
// alpha cutout (which selects the masked lit and shadow pipelines).
struct ScenePart {
mut:
	mesh      neomys.LitMeshHandle
	texture   neomys.Texture
	masked    bool
	transform neomys.Mat4
}

fn scene_placements() []ModelPlacement {
	return [
		ModelPlacement{
			name:  'CommonTree_1'
			x:     0.0
			z:     0.0
			scale: 0.85
			yaw:   0.0
		},
		// A sparse masked caster next to the tree: two card-only parts (green leaves and flowers) with
		// no solid trunk, so its shadow shows the alpha cutout as separate leaves and petals instead of
		// a filled canopy silhouette. The flowering variant uses the same green leaf texture as the
		// tree; plain Bush_Common is the kit's red-leaf bush.
		ModelPlacement{
			name:  'Bush_Common_Flowers'
			x:     3.45
			z:     2.2
			scale: 1.2
			yaw:   0.7
		},
	]
}

// Loads one OBJ, uploads each textured part, and appends it with the model's placement transform.
// Parts without a texture are skipped, exactly like the nature scene's loader.
fn load_model(mut renderer neomys.Renderer, asset_root string, placement ModelPlacement,
	mut parts []ScenePart) ! {
	cpu := neomys.load_obj_model(os.join_path(asset_root, 'OBJ', '${placement.name}.obj'))!
	mut min_y := f32(1e30)
	for part in cpu.parts {
		for vertex in part.mesh.vertices {
			if vertex.pos[1] < min_y {
				min_y = vertex.pos[1]
			}
		}
	}
	if min_y == f32(1e30) {
		min_y = 0
	}
	transform := neomys.mat4_mul(neomys.mat4_translate(placement.x, -min_y * placement.scale,
		placement.z), neomys.mat4_mul(neomys.mat4_rotate_y(placement.yaw), neomys.mat4_scale(placement.scale, placement.scale, placement.scale)))
	mut loaded := 0
	for part in cpu.parts {
		if part.texture == '' {
			continue
		}
		mut texture := renderer.load_texture_file(os.join_path(asset_root, 'Textures',
			part.texture), neomys.TextureOptions{
			mipmaps: true
			wrap:    .repeat
		})!
		mut mesh := renderer.upload_lit_mesh(part.mesh)!
		parts << ScenePart{
			mesh:      mesh
			texture:   texture
			masked:    is_masked_material(part.material)
			transform: transform
		}
		loaded++
	}
	if loaded == 0 {
		return error('${placement.name} loaded no textured parts')
	}
}

// The kit's foliage materials are alpha cutout; bark, rocks and terrain are opaque.
fn is_masked_material(material string) bool {
	return material.contains('Leaves') || material.contains('Leaf') || material.contains('Flowers')
		|| material.contains('Grass')
}

// Leaf parts cast through the alpha-tested two-sided pipeline with the same cutoff the lit pass uses;
// bark casts solid. The texture pointer is passed in separately because the caster keeps it for the whole
// run: it has to address the part list's own texture, not a loop copy.
fn part_caster(part ScenePart, texture &neomys.Texture) neomys.ShadowCaster {
	instance := neomys.Instance{
		transform: part.transform
	}
	if part.masked {
		return neomys.ShadowCaster{
			mesh:      part.mesh
			instances: [instance]
			masked:    true
			texture:   texture
			cutoff:    alpha_cutoff
		}
	}
	return neomys.ShadowCaster{
		mesh:      part.mesh
		instances: [instance]
	}
}

// Draws the status panel over the scene. This is ordinary 2D text and rectangles, recorded after
// the 3D draws in the same view.
fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont, t f32, light_dir [3]f32,
	light_pos [3]f32) ! {
	w := f32(renderer.width)
	panel_w := f32(math.min(920.0, f64(w - 40.0)))
	renderer.draw_rect(20, 18, panel_w, 158, [f32(0.018), 0.028, 0.06, 0.82])!
	renderer.draw_rect(20, 18, 140, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(166, 18, 150, 3, [f32(0.55), 0.92, 0.76, 0.95])!
	renderer.draw_rect(322, 18, panel_w - 312, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 30, 4.0, 'TREE + BUSH SHADOWS', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.4, '2048 SHADOW MAP · ALPHA-TESTED LEAF SHADOWS', [
		f32(0.80),
		0.88,
		0.98,
		1.0,
	]!)!
	font.draw_text(mut renderer, 34, 102, 2.4, 'FIGURE-8 LIGHT · T=${t:.1f} · POS ${light_pos[0]:.1f} ${light_pos[1]:.1f} ${light_pos[2]:.1f}', [
		f32(0.68),
		0.80,
		0.94,
		1.0,
	]!)!
	font.draw_text(mut renderer, 34, 132, 2.2, 'DIR ${light_dir[0]:.2f} ${light_dir[1]:.2f} ${light_dir[2]:.2f} · ORTHO SHADOW CAMERA', [
		f32(0.58),
		0.68,
		0.84,
		1.0,
	]!)!
}

// A 400x400 grass floor. The lit pipeline culls back faces, so the winding has to stay front-facing
// for the scene camera; the UVs tile the ground texture many times across it.
fn ground_mesh() neomys.LitMesh {
	size := f32(200.0)
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	up := [f32(0.0), 1.0, 0.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-size), 0.0, -size]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(size), 0.0, -size]!
				color:  white
				uv:     [ground_tile_repeat, 0.0]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(size), 0.0, size]!
				color:  white
				uv:     [ground_tile_repeat, ground_tile_repeat]!
				normal: up
			},
			neomys.LitVertex{
				pos:    [f32(-size), 0.0, size]!
				color:  white
				uv:     [f32(0.0), ground_tile_repeat]!
				normal: up
			},
		]
		indices:  [u32(0), 2, 1, 0, 3, 2]
	}
}

// Seamless mottled grass: every term is periodic in 2*pi over the tile, so it repeats without a
// visible seam across the tiled floor.
fn ground_texture(size int) []u8 {
	mut pixels := []u8{len: size * size * 4}
	tau := 2.0 * math.pi
	for y in 0 .. size {
		for x in 0 .. size {
			fx := f64(x) / f64(size)
			fy := f64(y) / f64(size)
			// A single diagonal wave plus a few fine ripples: a product of two sines would read as a
			// checkerboard once the tile repeats across the floor.
			wave := math.sin((fx * 2.0 + fy) * tau + 0.6) * 0.025
			ripple := math.sin((fx * 13.0 - fy * 11.0) * tau + 0.9) * 0.018
			speckle := fract(math.sin(f64(x) * 12.9898 + f64(y) * 78.233) * 43758.5453)
			luma := 0.40 + wave + ripple + 0.06 * speckle
			i := (y * size + x) * 4
			pixels[i] = u8(clampf(luma * 0.58, 0.0, 1.0) * 255.0)
			pixels[i + 1] = u8(clampf(luma * 1.02, 0.0, 1.0) * 255.0)
			pixels[i + 2] = u8(clampf(luma * 0.46, 0.0, 1.0) * 255.0)
			pixels[i + 3] = 255
		}
	}
	return pixels
}

// Keeps a floating-point value inside a closed range. Used while generating the grass texture.
fn clampf(value f64, low f64, high f64) f64 {
	if value < low {
		return low
	}
	if value > high {
		return high
	}
	return value
}

// Returns the fractional part of a value, in 0..1. The grass speckle uses it as a cheap hash.
fn fract(value f64) f64 {
	return value - math.floor(value)
}

// Returns a unit-length copy of a 3D vector. Light directions and camera bases must be normalized.
fn unit3(v [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])))
	if length == 0 {
		return [f32(0), 0, 0]!
	}
	return [v[0] / length, v[1] / length, v[2] / length]!
}

// The example lives under neomys/examples/shadows, while the nature kit stays in the sibling
// neomys-examples/assets tree. Check paths relative to this source file and the repository root.
fn asset_dir() !string {
	base := os.dir(os.abs_path(@FILE))
	candidates := [
		os.join_path(base, '..', '..', '..', 'neomys-examples', 'assets', 'StylizedNatureMegaKit'),
		os.join_path(base, '..', 'assets', 'StylizedNatureMegaKit'),
		os.join_path(base, 'assets', 'StylizedNatureMegaKit'),
		'shrew/neomys-examples/assets/StylizedNatureMegaKit',
		'../neomys-examples/assets/StylizedNatureMegaKit',
		'neomys-examples/assets/StylizedNatureMegaKit',
	]
	for candidate in candidates {
		if os.exists(os.join_path(candidate, 'OBJ', 'CommonTree_1.obj')) {
			return candidate
		}
	}
	return error('could not find shrew/neomys-examples/assets/StylizedNatureMegaKit')
}
