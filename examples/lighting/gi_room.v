module main

import math
import neomys
import neomys.font as nfont
import os
import time

// A GI demo: an enclosed room with a white cube and an orange sphere on the floor, lit by one
// ceiling point light. The room walls are red, green and blue, so one-bounce color bleeding is easy
// to see on the floor and the objects.
//
// The GI volume is 4x3x4 = 48 probes over the room interior. It is evaluated once at startup with
// the ceiling point light; the baked probe maps then feed the PBR fragment shader through set 4.
// No environment map is bound, so GI is the only indirect light.
//
// Controls: G toggles GI on/off, I toggles the indirect-only debug view, Esc closes the window.
// Build: v -o gi_room shrew/neomys/examples/lighting/gi_room.v
// Run:   ./gi_room                         (window stays open until closed)
//        ./gi_room 240                     (render 240 frames, then print memory and FPS)
//        ./gi_room --uncapped 240          (no pacing or sleep, for a measured frame rate)
//        ./gi_room --capture /tmp/gi.ppm 60
//        ./gi_room --gi-off --capture /tmp/gi_off.ppm 60
//        ./gi_room --gi-debug --capture /tmp/gi_debug.ppm 60

const width = 1200
const height = 720
const probe_grid_x = 4
const probe_grid_y = 3
const probe_grid_z = 4
const probe_count = probe_grid_x * probe_grid_y * probe_grid_z
const white = [f32(1.0), 1.0, 1.0, 1.0]!
const zero_emission = [f32(0.0), 0.0, 0.0]!
const room_floor = [f32(0.46), 0.43, 0.39, 1.0]!
const room_ceiling = [f32(0.27), 0.27, 0.30, 1.0]!
const room_left = [f32(0.72), 0.22, 0.16, 1.0]!
const room_right = [f32(0.18), 0.36, 0.78, 1.0]!
const room_back = [f32(0.25), 0.58, 0.34, 1.0]!
const room_front = [f32(0.36), 0.36, 0.40, 1.0]!
const cube_color = [f32(0.90), 0.88, 0.84, 1.0]!
const sphere_color = [f32(0.96), 0.62, 0.22, 1.0]!
const lamp_color = [f32(0.06), 0.06, 0.06, 1.0]!
const lamp_emissive = [f32(1.0), 0.86, 0.64]!
const lamp_strength = f32(2.4)
const lamp_position = [f32(0.0), 3.40, -0.40]!
const camera_eye = [f32(0.0), 1.78, 3.25]!
const camera_target = [f32(0.0), 1.12, -1.35]!

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut limit := 0
	mut capture := ''
	mut gi_on := true
	mut debug_only := false
	mut uncapped := false
	mut index := 1
	for index < os.args.len {
		arg := os.args[index]
		if arg == '--capture' && index + 1 < os.args.len {
			capture = os.args[index + 1]
			index += 2
			continue
		}
		if arg == '--gi-off' {
			gi_on = false
		} else if arg == '--gi-debug' {
			debug_only = true
		} else if arg == '--uncapped' {
			uncapped = true
		} else if arg.int() > 0 {
			limit = arg.int()
		}
		index++
	}
	if capture != '' && limit == 0 {
		limit = 60
	}

	// Match the other PBR examples: HDR scene target and tonemap, so GI and the lamp panel can be
	// brighter than the display range. --uncapped asks for immediate present and skips the sleep.
	options := neomys.RendererOptions{
		pbr:          true
		present_mode: if uncapped { neomys.PresentMode.immediate } else { neomys.PresentMode.fifo }
	}
	mut window := neomys.create_sdl_window('neomys GI room - G GI  I debug', width, height)!
	mut renderer := neomys.create_renderer_from_provider_with_options(&window, options)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	renderer.set_exposure(0.55)
	println('device: ${renderer.caps().device_name}  display: ${width}x${height}  GI: ${if gi_on {
		'ON'
	} else {
		'OFF'
	}}')

	// The room, cube, sphere and ceiling lamp are built in world space and uploaded once.
	room_mesh, mut gi_tris := build_room()
	cube_mesh, cube_tris := build_cube([f32(-1.55), 0.55, -1.45]!, 0.55, cube_color)
	sphere_mesh, sphere_tris := build_sphere([f32(1.55), 0.83, -1.65]!, 0.82, sphere_color)
	lamp_mesh, lamp_tris := build_lamp()
	gi_tris << cube_tris
	gi_tris << sphere_tris
	gi_tris << lamp_tris

	mut room := renderer.upload_pbr_mesh(room_mesh)!
	defer {
		renderer.destroy_pbr_mesh(mut room) or {}
	}
	mut cube := renderer.upload_pbr_mesh(cube_mesh)!
	defer {
		renderer.destroy_pbr_mesh(mut cube) or {}
	}
	mut sphere := renderer.upload_pbr_mesh(sphere_mesh)!
	defer {
		renderer.destroy_pbr_mesh(mut sphere) or {}
	}
	mut lamp := renderer.upload_pbr_mesh(lamp_mesh)!
	defer {
		renderer.destroy_pbr_mesh(mut lamp) or {}
	}
	// The shadow atlas path takes lit-format meshes, so the cube and sphere are also uploaded in
	// that layout to cast shadows onto the floor.
	mut shadow_cube := renderer.upload_lit_mesh(pbr_to_lit(cube_mesh))!
	defer {
		renderer.destroy_lit_mesh(mut shadow_cube) or {}
	}
	mut shadow_sphere := renderer.upload_lit_mesh(pbr_to_lit(sphere_mesh))!
	defer {
		renderer.destroy_lit_mesh(mut shadow_sphere) or {}
	}

	// A white texture is the emissive map for the ceiling lamp. The base color map falls back to
	// the renderer's white texture, and vertex colors carry the room and object albedo.
	mut white_tex := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white_tex) or {}
	}
	white_handle := white_tex.handle()
	mut room_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(1.0), 1.0, 1.0, 1.0]!
		metallic:   0.0
		roughness:  0.85
	})!
	defer {
		renderer.destroy_material(mut room_material) or {}
	}
	mut cube_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(1.0), 1.0, 1.0, 1.0]!
		metallic:   0.0
		roughness:  0.55
	})!
	defer {
		renderer.destroy_material(mut cube_material) or {}
	}
	mut sphere_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(1.0), 1.0, 1.0, 1.0]!
		metallic:   0.0
		roughness:  0.42
	})!
	defer {
		renderer.destroy_material(mut sphere_material) or {}
	}
	mut lamp_material := renderer.create_material(neomys.MaterialDesc{
		base_color:        [f32(1.0), 1.0, 1.0, 1.0]!
		emissive:          lamp_emissive
		emissive_strength: lamp_strength
		emissive_map:      white_handle
		metallic:          0.0
		roughness:         0.9
	})!
	defer {
		renderer.destroy_material(mut lamp_material) or {}
	}

	// One ceiling point light drives both PBR direct light and the GI trace. PBR direct light uses a
	// point shadow cube rendered from the cube and sphere casters; the GI trace traces its own
	// shadow rays for the one-bounce lighting.
	mut lamp_light := neomys.point_light(lamp_position, [f32(1.0), 0.86, 0.70]!, 12.0, 14.0)
	lamp_light.casts_shadow = true
	frame_view.set_lights([lamp_light])!
	frame_view.set_camera_position(camera_eye)
	camera := neomys.Camera{
		eye:    camera_eye
		target: camera_target
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  f32(math.radians(58.0))
		near:   0.05
		far:    50.0
	}

	// Measure the memory cost of the GI volume. Small GPU buffers are suballocated inside existing
	// device-memory blocks, so report the exact GI buffer data size and the allocator used bytes
	// alongside the renderer-wide live and peak device-memory totals.
	before_gi := renderer.memory_stats()
	before_buffers := renderer.buffer_allocator_stats()
	// The bounds cover the full room interior so the walls also receive indirect light.
	mut gi_volume := renderer.create_gi_volume(gi_tris, neomys.GiVolumeDesc{
		bounds_min: [f32(-4.0), 0.0, -4.0]!
		bounds_max: [f32(4.0), 4.0, 4.0]!
		grid_x:     probe_grid_x
		grid_y:     probe_grid_y
		grid_z:     probe_grid_z
	})!
	defer {
		renderer.destroy_gi_volume(mut gi_volume) or {}
	}
	renderer.update_gi_volume(mut gi_volume, [lamp_light], 0)!
	after_gi := renderer.memory_stats()
	after_buffers := renderer.buffer_allocator_stats()
	gi_bytes := gi_buffer_bytes(gi_volume)
	gi_used_bytes := if after_buffers.used_bytes > before_buffers.used_bytes {
		after_buffers.used_bytes - before_buffers.used_bytes
	} else {
		u64(0)
	}
	gi_device_bytes := if after_gi.live_bytes > before_gi.live_bytes {
		after_gi.live_bytes - before_gi.live_bytes
	} else {
		u64(0)
	}
	renderer.set_gi_volume(mut frame_view, &gi_volume)!
	expect(gi_volume.probe_count == probe_count)!
	expect(gi_volume.triangle_count == u32(gi_tris.len))!

	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	renderer.release_staging()!
	println('GI volume: ${gi_volume.probe_count} probes, ${gi_volume.triangle_count} triangles, ${gi_volume.node_count} BVH nodes; buffer data ${gi_bytes} bytes (${f32(gi_bytes) / 1024.0:.1f} KiB), allocator used +${gi_used_bytes} bytes, device memory +${gi_device_bytes} bytes')
	println('window open: G = GI on/off, I = indirect debug, Esc closes; pass a frame count to stop')

	// View-projection and the lamp are static, so the point shadow cube is rendered once.
	aspect := f32(width) / f32(height)
	view_projection := neomys.mat4_mul(camera.projection(aspect), camera.view())
	identity := neomys.mat4_identity()
	mut shadow_atlas := renderer.create_shadow_atlas_with_options(1024, 0, 0, 1,
		neomys.ShadowAtlasOptions{
			half_point_faces: true
			depth_16:         true
		})!
	defer {
		renderer.destroy_shadow_atlas(mut shadow_atlas) or {}
	}
	frame_view.set_shadow_options(0.0004, 0.006, 0.82)!
	frame_view.set_shadow_softness(0.2)!
	renderer.render_shadow_atlas(mut frame_view, mut shadow_atlas, camera, aspect, [
		neomys.ShadowCaster{
			mesh:      shadow_cube
			instances: [neomys.Instance{ transform: identity, tint: white }]
		},
		neomys.ShadowCaster{
			mesh:      shadow_sphere
			instances: [neomys.Instance{ transform: identity, tint: white }]
		},
	])!
	mut frame := 0
	mut prev_g := false
	mut prev_i := false
	renderer.reset_frame_timing()
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.key_pressed(.escape) {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			renderer.resize(window.width, window.height)!
		}
		g_down := window.key_pressed(.g)
		if g_down && !prev_g {
			gi_on = !gi_on
		}
		prev_g = g_down
		i_down := window.key_pressed(.i)
		if i_down && !prev_i {
			debug_only = !debug_only
		}
		prev_i = i_down
		renderer.set_gi_volume(mut frame_view, &gi_volume)!
		frame_view.set_gi_strength(if gi_on { f32(1.0) } else { f32(0.0) })!
		frame_view.set_gi_debug(gi_on && debug_only)
		frame_view.set_camera_position(camera_eye)

		capturing := capture != '' && frame + 1 == limit
		if capturing {
			renderer.request_capture()!
		}
		frame_view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_pbr_handle(room, identity, view_projection, room_material)!
		renderer.draw_pbr_handle(cube, identity, view_projection, cube_material)!
		renderer.draw_pbr_handle(sphere, identity, view_projection, sphere_material)!
		renderer.draw_pbr_handle(lamp, identity, view_projection, lamp_material)!
		draw_hud(mut renderer, font, white_tex, gi_on, gi_on && debug_only, gi_bytes)!
		renderer.end_view(mut frame_view)!
		if capturing {
			pixels := renderer.capture()!
			write_ppm(capture, pixels, int(renderer.width), int(renderer.height))!
			println('captured ${renderer.width}x${renderer.height} frame to ${capture}')
		}
		frame++
		// Discard the first two frames so pipeline creation does not skew the reported timing.
		if frame == 2 {
			renderer.reset_frame_timing()
		}
		if !uncapped {
			time.sleep(neomys.example_frame_delay())
		}
	}
	print_stats(renderer, frame, gi_on, gi_bytes)
}

fn expect(ok bool) ! {
	if !ok {
		return error('gi_room expectation failed')
	}
}

// Copies PBR geometry into the lit vertex layout so it can be used as a shadow caster.
fn pbr_to_lit(mesh neomys.PbrMesh) neomys.LitMesh {
	mut vertices := []neomys.LitVertex{cap: mesh.vertices.len}
	for vertex in mesh.vertices {
		vertices << neomys.LitVertex{
			pos:    vertex.pos
			color:  vertex.color
			uv:     vertex.uv
			normal: vertex.normal
		}
	}
	return neomys.LitMesh{
		vertices: vertices
		indices:  mesh.indices
	}
}

// Adds one quad to both the PBR mesh and the GI triangle list. The corners must be counter-clockwise
// when viewed from the side the normal points toward. Vertex color carries the albedo for both paths.
fn add_quad(mut mesh neomys.PbrMesh, mut tris []neomys.GiTriangle, a [3]f32, b [3]f32, c [3]f32,
	d [3]f32, normal [3]f32, color [4]f32, emission [3]f32) {
	base := u32(mesh.vertices.len)
	mesh.vertices << neomys.PbrVertex{
		pos:    a
		color:  color
		uv:     [f32(0.0), 0.0]!
		normal: normal
	}
	mesh.vertices << neomys.PbrVertex{
		pos:    b
		color:  color
		uv:     [f32(1.0), 0.0]!
		normal: normal
	}
	mesh.vertices << neomys.PbrVertex{
		pos:    c
		color:  color
		uv:     [f32(1.0), 1.0]!
		normal: normal
	}
	mesh.vertices << neomys.PbrVertex{
		pos:    d
		color:  color
		uv:     [f32(0.0), 1.0]!
		normal: normal
	}
	mesh.indices << base
	mesh.indices << base + 1
	mesh.indices << base + 2
	mesh.indices << base
	mesh.indices << base + 2
	mesh.indices << base + 3
	albedo := [color[0], color[1], color[2]]!
	tris << neomys.GiTriangle{
		a:        a
		b:        b
		c:        c
		albedo:   albedo
		emission: emission
	}
	tris << neomys.GiTriangle{
		a:        a
		b:        c
		c:        d
		albedo:   albedo
		emission: emission
	}
}

// Enclosed 8x8x4 room with inward normals. The left wall is red, the right wall blue and the back
// wall green so the bounced light has a clear color.
fn build_room() (neomys.PbrMesh, []neomys.GiTriangle) {
	mut mesh := neomys.PbrMesh{}
	mut tris := []neomys.GiTriangle{}
	s := f32(4.0)
	h := f32(4.0)
	// Floor (+Y).
	add_quad(mut mesh, mut tris, [f32(-s), 0.0, s]!, [s, 0.0, s]!, [s, 0.0, -s]!, [
		f32(-s),
		0.0,
		-s,
	]!, [f32(0.0), 1.0, 0.0]!, room_floor, zero_emission)
	// Ceiling (-Y).
	add_quad(mut mesh, mut tris, [f32(-s), h, -s]!, [s, h, -s]!, [s, h, s]!, [f32(-s), h, s]!, [
		f32(0.0),
		-1.0,
		0.0,
	]!, room_ceiling, zero_emission)
	// Left wall x = -4 (+X normal).
	add_quad(mut mesh, mut tris, [f32(-s), 0.0, s]!, [f32(-s), 0.0, -s]!, [f32(-s), h, -s]!, [
		f32(-s),
		h,
		s,
	]!, [f32(1.0), 0.0, 0.0]!, room_left, zero_emission)
	// Right wall x = +4 (-X normal).
	add_quad(mut mesh, mut tris, [s, 0.0, -s]!, [s, 0.0, s]!, [s, h, s]!, [s, h, -s]!, [
		f32(-1.0),
		0.0,
		0.0,
	]!, room_right, zero_emission)
	// Back wall z = -4 (+Z normal).
	add_quad(mut mesh, mut tris, [f32(-s), 0.0, -s]!, [s, 0.0, -s]!, [s, h, -s]!, [
		f32(-s),
		h,
		-s,
	]!, [f32(0.0), 0.0, 1.0]!, room_back, zero_emission)
	// Front wall z = +4 (-Z normal), behind the camera.
	add_quad(mut mesh, mut tris, [s, 0.0, s]!, [f32(-s), 0.0, s]!, [f32(-s), h, s]!, [
		s,
		h,
		s,
	]!, [
		f32(0.0),
		0.0,
		-1.0,
	]!, room_front, zero_emission)
	return mesh, tris
}

// Axis-aligned cube sitting on the floor. All six faces are in the PBR mesh and the GI triangle set.
fn build_cube(center [3]f32, half f32, color [4]f32) (neomys.PbrMesh, []neomys.GiTriangle) {
	mut mesh := neomys.PbrMesh{}
	mut tris := []neomys.GiTriangle{}
	x0 := center[0] - half
	x1 := center[0] + half
	y0 := center[1] - half
	y1 := center[1] + half
	z0 := center[2] - half
	z1 := center[2] + half
	// Front (+Z), back (-Z), right (+X), left (-X), top (+Y), bottom (-Y).
	add_quad(mut mesh, mut tris, [x0, y0, z1]!, [x1, y0, z1]!, [x1, y1, z1]!, [x0, y1, z1]!, [
		f32(0.0),
		0.0,
		1.0,
	]!, color, zero_emission)
	add_quad(mut mesh, mut tris, [x1, y0, z0]!, [x0, y0, z0]!, [x0, y1, z0]!, [x1, y1, z0]!, [
		f32(0.0),
		0.0,
		-1.0,
	]!, color, zero_emission)
	add_quad(mut mesh, mut tris, [x1, y0, z1]!, [x1, y0, z0]!, [x1, y1, z0]!, [x1, y1, z1]!, [
		f32(1.0),
		0.0,
		0.0,
	]!, color, zero_emission)
	add_quad(mut mesh, mut tris, [x0, y0, z0]!, [x0, y0, z1]!, [x0, y1, z1]!, [x0, y1, z0]!, [
		f32(-1.0),
		0.0,
		0.0,
	]!, color, zero_emission)
	add_quad(mut mesh, mut tris, [x0, y1, z1]!, [x1, y1, z1]!, [x1, y1, z0]!, [x0, y1, z0]!, [
		f32(0.0),
		1.0,
		0.0,
	]!, color, zero_emission)
	add_quad(mut mesh, mut tris, [x0, y0, z0]!, [x1, y0, z0]!, [x1, y0, z1]!, [x0, y0, z1]!, [
		f32(0.0),
		-1.0,
		0.0,
	]!, color, zero_emission)
	return mesh, tris
}

// Appends one sphere triangle to the PBR mesh and the GI triangle list.
fn add_sphere_tri(mut mesh neomys.PbrMesh, mut tris []neomys.GiTriangle, i0 u32, i1 u32, i2 u32,
	albedo [3]f32) {
	mesh.indices << i0
	mesh.indices << i1
	mesh.indices << i2
	tris << neomys.GiTriangle{
		a:        mesh.vertices[int(i0)].pos
		b:        mesh.vertices[int(i1)].pos
		c:        mesh.vertices[int(i2)].pos
		albedo:   albedo
		emission: zero_emission
	}
}

// Smooth UV sphere sitting on the floor. Normals point radially outward, so the lamp gives the
// sphere a lit top and a self-shadowed dark side, and the PBR mesh and GI triangles share the same
// closed surface.
fn build_sphere(center [3]f32, radius f32, color [4]f32) (neomys.PbrMesh, []neomys.GiTriangle) {
	mut mesh := neomys.PbrMesh{}
	mut tris := []neomys.GiTriangle{}
	segments := 48
	rings := 24
	albedo := [color[0], color[1], color[2]]!
	mesh.vertices << neomys.PbrVertex{
		pos:    [center[0], center[1] + radius, center[2]]!
		color:  color
		uv:     [f32(0.5), 0.0]!
		normal: [f32(0.0), 1.0, 0.0]!
	}
	for ring in 1 .. rings {
		phi := math.pi * f64(ring) / f64(rings)
		sy := f32(math.cos(phi))
		sr := f32(math.sin(phi))
		for seg in 0 .. segments {
			theta := 2.0 * math.pi * f64(seg) / f64(segments)
			nx := sr * f32(math.cos(theta))
			nz := sr * f32(math.sin(theta))
			mesh.vertices << neomys.PbrVertex{
				pos:    [center[0] + nx * radius, center[1] + sy * radius, center[2] + nz * radius]!
				color:  color
				uv:     [f32(seg) / f32(segments), f32(ring) / f32(rings)]!
				normal: [nx, sy, nz]!
			}
		}
	}
	bottom := u32(mesh.vertices.len)
	mesh.vertices << neomys.PbrVertex{
		pos:    [center[0], center[1] - radius, center[2]]!
		color:  color
		uv:     [f32(0.5), 1.0]!
		normal: [f32(0.0), -1.0, 0.0]!
	}
	// Top cap: pole, next segment on ring 1, then this segment.
	for seg in 0 .. segments {
		next := u32((seg + 1) % segments)
		add_sphere_tri(mut mesh, mut tris, u32(0), u32(1) + next, u32(1) + u32(seg), albedo)
	}
	// Middle bands, two counter-clockwise triangles per quad seen from outside.
	for ring in 1 .. (rings - 1) {
		upper := u32(1 + (ring - 1) * segments)
		lower := upper + u32(segments)
		for seg in 0 .. segments {
			next := u32((seg + 1) % segments)
			add_sphere_tri(mut mesh, mut tris, upper + u32(seg), upper + next, lower + next,
				albedo)
			add_sphere_tri(mut mesh, mut tris, upper + u32(seg), lower + next, lower + u32(seg),
				albedo)
		}
	}
	// Bottom cap: last ring segment, next segment, then the pole.
	last := u32(1 + (rings - 2) * segments)
	for seg in 0 .. segments {
		next := u32((seg + 1) % segments)
		add_sphere_tri(mut mesh, mut tris, last + u32(seg), last + next, bottom, albedo)
	}
	return mesh, tris
}

// Small ceiling panel below the point light. It is emissive in PBR so the lamp is visible, and a
// dark occluder in GI: the point light represents the lamp's emitted light for the one-bounce trace.
fn build_lamp() (neomys.PbrMesh, []neomys.GiTriangle) {
	mut mesh := neomys.PbrMesh{}
	mut tris := []neomys.GiTriangle{}
	y := f32(3.97)
	h := f32(0.75)
	z := f32(-0.40)
	add_quad(mut mesh, mut tris, [f32(-h), y, z - h]!, [h, y, z - h]!, [h, y, z + h]!, [
		f32(-h),
		y,
		z + h,
	]!, [f32(0.0), -1.0, 0.0]!, lamp_color, zero_emission)
	return mesh, tris
}

// Bytes held by the GI volume's own buffers: two vec4 arrays per probe direction texel (rays and
// maps), one vec4 of metadata per probe, 80 bytes per triangle, 32 bytes per BVH node, and one
// 48-byte PBR uniform block at set 4 binding 0.
fn gi_buffer_bytes(volume neomys.GiVolume) u64 {
	probes := u64(volume.probe_count)
	direction_bytes := probes * u64(neomys.gi_probe_texels) * 16
	return direction_bytes * 2 + probes * 16 + u64(volume.triangle_count) * 80 +
		u64(volume.node_count) * 32 + 48
}

// PPM P6 writer: the capture buffer is RGBA8, so the alpha byte is dropped.
fn write_ppm(path string, pixels []u8, w int, h int) ! {
	mut ppm := []u8{cap: 16 + w * h * 3}
	ppm << 'P6\n${w} ${h}\n255\n'.bytes()
	for i in 0 .. w * h {
		ppm << pixels[i * 4]
		ppm << pixels[i * 4 + 1]
		ppm << pixels[i * 4 + 2]
	}
	os.write_file(path, ppm.bytestr())!
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont, white_tex neomys.Texture, gi_on bool,
	debug bool, gi_bytes u64) ! {
	timing := renderer.frame_timing()
	memory := renderer.memory_stats()
	live_mib := f32(memory.live_bytes) / 1048576.0
	peak_mib := f32(memory.peak_bytes) / 1048576.0
	gi_kib := f32(gi_bytes) / 1024.0
	gi_text := if gi_on { 'ON ' } else { 'OFF' }
	debug_text := if debug { 'ON ' } else { 'OFF' }
	renderer.set_texture(white_tex)!
	renderer.draw_rect(16, 14, 820, 150, [f32(0.018), 0.028, 0.060, 0.88]!)!
	renderer.draw_rect(16, 14, 260, 3, [f32(1.0), 0.80, 0.48, 1.0]!)!
	renderer.draw_rect(280, 14, 300, 3, [f32(0.42), 0.80, 1.0, 1.0])!
	renderer.draw_rect(584, 14, 252, 3, [f32(1.0), 0.56, 0.44, 1.0])!
	font.draw_text(mut renderer, 30, 26, 3.8, 'GI ROOM  ·  CUBE + SPHERE', [
		f32(1.0),
		0.72,
		0.32,
		1.0,
	]!)!
	font.draw_text(mut renderer, 30, 64, 2.3, 'GI ${gi_text}[G]  ·  DEBUG ${debug_text}[I]  ·  ${probe_count} PROBES', [
		f32(0.82),
		0.88,
		0.98,
		1.0,
	]!)!
	font.draw_text(mut renderer, 30, 94, 2.2, 'FPS ${timing.fps:.0f}  PRESENTED ${timing.presented_fps:.0f}  COST ${timing.cost_avg_ms:.2f} MS  P95 ${timing.cost_p95_ms:.2f} MS', [
		f32(0.68),
		0.80,
		0.94,
		1.0,
	]!)!
	font.draw_text(mut renderer, 30, 124, 2.2, 'MEM LIVE ${live_mib:.1f} MIB  ·  PEAK ${peak_mib:.1f} MIB  ·  GI ${gi_kib:.0f} KIB', [
		f32(0.68),
		0.80,
		0.94,
		1.0,
	]!)!
}

fn print_stats(renderer &neomys.Renderer, frames int, gi_on bool, gi_bytes u64) {
	timing := renderer.frame_timing()
	memory := renderer.memory_stats()
	live_mib := f32(memory.live_bytes) / 1048576.0
	peak_mib := f32(memory.peak_bytes) / 1048576.0
	total_mib := f32(memory.total_bytes) / 1048576.0
	gpu_text := if timing.gpu_available {
		'${timing.gpu_avg_ms:.2f} ms'
	} else {
		'N/A'
	}
	gi_text := if gi_on { 'ON' } else { 'OFF' }
	println('gi_room: ${frames} frames shown, GI ${gi_text}, device ${renderer.caps().device_name}')
	println('gi_room memory: live ${live_mib:.2f} MiB (${memory.live_allocations} allocations), peak ${peak_mib:.2f} MiB, total allocated ${total_mib:.2f} MiB; GI buffers ${f32(gi_bytes) / 1024.0:.1f} KiB')
	println('gi_room fps: work ${timing.fps:.1f}, presented ${timing.presented_fps:.1f}, cost avg ${timing.cost_avg_ms:.3f} ms p95 ${timing.cost_p95_ms:.3f} ms, cpu avg ${timing.cpu_avg_ms:.3f} ms, gpu avg ${gpu_text}')
}
