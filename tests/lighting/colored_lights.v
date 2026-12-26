module main

import math
import neomys

// Three coloured lights in one frame, and the visible glow toggle that makes a light source part of
// the picture. The first half proves per-light color (red, green and blue point lights each tint the
// patch under them and add where they meet); the second half proves `Light.glow` draws a tinted,
// local, removable halo at the light's position.
const width = 192
const height = 144

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target(width, height)!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	// The clip-space winding is front-facing under the identity matrix; a perspective projection flips
	// the apparent winding, so the second receiver reverses its triangles. Both are the same quad.
	mut receiver := renderer.upload_lit_mesh(quad(-1.0, 1.0, 0.0, false))!
	mut perspective_receiver := renderer.upload_lit_mesh(quad(-1.0, 1.0, 0.0, true))!
	defer {
		renderer.destroy_lit_mesh(mut receiver) or {}
		renderer.destroy_lit_mesh(mut perspective_receiver) or {}
	}
	view.set_ambient([f32(0.0), 0.0, 0.0]!)
	view.set_alpha_cutoff(0.0)!
	view.set_shadow_options(0.00002, 0.02, 0.8)!

	// Three point lights in a row in front of a white receiver: red left, green centre, blue right.
	// The clip-space quad means world coordinates here are clip coordinates, so the light x is the
	// screen position the tint must appear at.
	red := neomys.point_light([f32(-0.7), 0.0, 1.0]!, [f32(1.0), 0.0, 0.0]!, 3.0, 4.0)
	green := neomys.point_light([f32(0.0), 0.0, 1.0]!, [f32(0.0), 1.0, 0.0]!, 3.0, 4.0)
	blue := neomys.point_light([f32(0.7), 0.0, 1.0]!, [f32(0.0), 0.0, 1.0]!, 3.0, 4.0)
	view.set_lights([red, green, blue])!
	flat_camera := neomys.Camera{
		eye:    [f32(0.0), 0.0, 3.0]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  1.0
		near:   0.1
		far:    20.0
	}
	// The clip-space quad ignores the camera, so any view-projection works for it.
	pixels := render(mut renderer, mut view, receiver, white, neomys.mat4_identity(), flat_camera,
		false)!
	left := pixel(pixels, clip_x(-0.7), height / 2)
	middle := pixel(pixels, clip_x(0.0), height / 2)
	right := pixel(pixels, clip_x(0.7), height / 2)
	if left[0] < 40 || left[0] <= left[1] + 20 || left[0] <= left[2] + 20 {
		return error('red light did not tint the left patch red: ${left}')
	}
	if middle[1] < 40 || middle[1] <= middle[0] + 20 || middle[1] <= middle[2] + 20 {
		return error('green light did not tint the centre patch green: ${middle}')
	}
	if right[2] < 40 || right[2] <= right[0] + 20 || right[2] <= right[1] + 20 {
		return error('blue light did not tint the right patch blue: ${right}')
	}
	// Between the red and green lights both colours are present, so overlapping coloured lights add.
	between := pixel(pixels, clip_x(-0.35), height / 2)
	if between[0] < 10 || between[1] < 10 || between[2] > between[0] {
		return error('red and green light did not add between them: ${between}')
	}

	// Glow: one green light on the camera axis projects to the exact centre pixel, so a halo there is
	// unambiguous. The receiver is drawn with a real perspective projection now.
	aspect := f32(width) / f32(height)
	view_projection := neomys.mat4_mul(neomys.mat4_perspective(flat_camera.fov_y, aspect,
		flat_camera.near, flat_camera.far), neomys.mat4_look_at(flat_camera.eye,
		flat_camera.target, flat_camera.up))
	// A dim light, so the surface under the halo is lit but not clipped to 255: the halo has room to
	// show up on top of the light it belongs to.
	mut halo := neomys.point_light([f32(0.0), 0.0, 0.5]!, [f32(0.0), 1.0, 0.0]!, 0.5, 4.0)
	halo.glow = true
	halo.glow_radius = 0.5
	view.set_lights([halo])!
	off := render(mut renderer, mut view, perspective_receiver, white, view_projection,
		flat_camera, false)!
	on := render(mut renderer, mut view, perspective_receiver, white, view_projection, flat_camera,
		true)!
	center := (height / 2) * width + width / 2
	off_pixel := [off[center * 4], off[center * 4 + 1], off[center * 4 + 2]]!
	on_pixel := [on[center * 4], on[center * 4 + 1], on[center * 4 + 2]]!
	delta_green := int(on_pixel[1]) - int(off_pixel[1])
	delta_red := int(on_pixel[0]) - int(off_pixel[0])
	if off_pixel[1] < 20 {
		return error('the receiver is not lit under the halo: ${off_pixel}')
	}
	if delta_green < 20 {
		return error('glow did not brighten the light position: off=${off_pixel}, on=${on_pixel}')
	}
	if delta_green <= delta_red + 8 {
		return error('glow was not tinted by the light color: off=${off_pixel}, on=${on_pixel}')
	}
	// Additive, never alpha-blended: the halo may only add light to what is behind it. Every channel of
	// every pixel must stay at least as bright as it was without the glow, and the halo itself must
	// raise a real area of the surface rather than a single trick pixel.
	mut first_dimmed := -1
	mut raised := 0
	mut at := 0
	for at < off.len {
		for channel in 0 .. 3 {
			if int(on[at + channel]) < int(off[at + channel]) {
				if first_dimmed < 0 {
					first_dimmed = at + channel
				}
			} else if int(on[at + channel]) > int(off[at + channel]) {
				raised++
			}
		}
		at += 4
	}
	if first_dimmed >= 0 {
		dimmed_pixel := first_dimmed / 4
		x := dimmed_pixel % width
		y := dimmed_pixel / width
		return error('the glow darkened a pixel instead of only adding light: (${x}, ${y}) off=${pixel(off, x, y)} on=${pixel(on, x, y)}')
	}
	if raised < 500 {
		return error('the glow raised only ${raised} channels, too few for a halo')
	}
	// The halo is local: a corner must not change.
	corner := pixel(off, 2, 2)
	corner_on := pixel(on, 2, 2)
	if !close(corner, corner_on, 2) {
		return error('glow reached the corner of the frame: ${corner} -> ${corner_on}')
	}
	if halo.glow_radius <= 0 {
		return error('unreachable')
	}
	// Toggling it off again leaves the frame exactly as it was.
	halo.glow = false
	view.set_lights([halo])!
	again := render(mut renderer, mut view, perspective_receiver, white, view_projection,
		flat_camera, true)!
	if again != off {
		mismatched := first_difference(off, again)
		return error('turning glow off did not restore the frame (first byte ${mismatched})')
	}

	// Per-light style: two sources can share a color and still read apart, because each one carries its
	// own shape, falloff, softness and core rather than draw_light_glows forcing one look on all.
	depth := flat_camera.eye[2] - halo.position[2]
	per_unit := f32(height / 2) / (f32(math.tan(f64(flat_camera.fov_y) * 0.5)) * depth)
	radius_px := halo.glow_radius * per_unit
	// A tight, hard halo makes the silhouettes comparable: outside a circle's core but inside a
	// square's, the square is solid and the circle has already fallen away.
	mut tight_halo := halo
	tight_halo.glow = true
	tight_halo.glow_falloff = 8.0
	tight_halo.glow_softness = 0.0
	corner_sample := [width / 2 + int(radius_px * 0.42), height / 2 - int(radius_px * 0.42)]!
	circle_frame := render_styled(mut renderer, mut view, perspective_receiver, white, view_projection,
		flat_camera, tight_halo)!
	mut square_halo := tight_halo
	square_halo.glow_shape = .square
	square_frame := render_styled(mut renderer, mut view, perspective_receiver, white, view_projection,
		flat_camera, square_halo)!
	circle_corner := pixel(circle_frame, corner_sample[0], corner_sample[1])
	square_corner := pixel(square_frame, corner_sample[0], corner_sample[1])
	if int(square_corner[1]) <= int(circle_corner[1]) + 20 {
		return error('a square light glow did not fill a corner the circle leaves dark: circle=${circle_corner}, square=${square_corner}')
	}
	// falloff per light: a low exponent keeps the halo bright further out than a high one.
	band := [width / 2 + int(radius_px * 0.68), height / 2]!
	mut wide_halo := tight_halo
	wide_halo.glow_falloff = 1.0
	wide_frame := render_styled(mut renderer, mut view, perspective_receiver, white, view_projection,
		flat_camera, wide_halo)!
	mut tight_falloff_halo := tight_halo
	tight_falloff_halo.glow_falloff = 6.0
	tight_frame := render_styled(mut renderer, mut view, perspective_receiver, white, view_projection,
		flat_camera, tight_falloff_halo)!
	wide_band := pixel(wide_frame, band[0], band[1])
	tight_band := pixel(tight_frame, band[0], band[1])
	if int(wide_band[1]) <= int(tight_band[1]) + 15 {
		return error('glow_falloff per light did not change the halo spread: wide=${wide_band}, tight=${tight_band}')
	}
	// core per light: zero leaves only the halo, so the centre is the lit surface and nothing more.
	mut hollow_halo := halo
	hollow_halo.glow = true
	hollow_halo.glow_core = 0.0
	hollow_frame := render_styled(mut renderer, mut view, perspective_receiver, white,
		view_projection, flat_camera, hollow_halo)!
	hollow_center := pixel(hollow_frame, width / 2, height / 2)
	if !close(hollow_center, off_pixel, 2) {
		return error('glow_core = 0 still drew a solid centre: ${hollow_center} vs ${off_pixel}')
	}

	// A directional light has no position, so a glow flag on it draws nothing, and a glowing light
	// without a radius is rejected rather than drawing a zero-size halo.
	mut sun := neomys.directional_light([f32(0.0), 0.0, -1.0]!, [f32(1.0), 1.0, 1.0]!, 1.0)
	sun.glow = true
	view.set_lights([sun])!
	renderer.begin_view(mut view)!
	halos := renderer.draw_light_glows(view, flat_camera, aspect)!
	renderer.end_view(mut view)!
	if halos != 0 {
		return error('a directional light drew ${halos} glows')
	}
	mut bad := neomys.point_light([f32(0.0), 0.0, 0.5]!, [f32(1.0), 1.0, 1.0]!, 1.0, 4.0)
	bad.glow = true
	bad.glow_radius = 0.0
	mut rejected := false
	view.set_lights([bad]) or { rejected = true }
	if !rejected {
		return error('a glowing light with no radius was accepted')
	}

	println('ok: three coloured point lights tint their own patches, add between them, and a glowing light draws a tinted local halo that toggles cleanly')
}

fn render(mut renderer neomys.Renderer, mut view neomys.View, receiver &neomys.LitMeshHandle,
	texture &neomys.Texture, view_projection neomys.Mat4, camera neomys.Camera,
	glow bool) ![]u8 {
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle_textured(receiver, neomys.mat4_identity(), view_projection,
		texture)!
	if glow {
		renderer.draw_light_glows(view, camera, view.aspect())!
	}
	renderer.end_view(mut view)!
	return view.pixels()
}

// One frame with a single styled light, so a style change is a value change rather than a mutation
// the view would have to be told about.
fn render_styled(mut renderer neomys.Renderer, mut view neomys.View, receiver &neomys.LitMeshHandle,
	texture &neomys.Texture, view_projection neomys.Mat4, camera neomys.Camera,
	light neomys.Light) ![]u8 {
	view.set_lights([light])!
	return render(mut renderer, mut view, receiver, texture, view_projection, camera, true)
}

fn clip_x(clip f32) int {
	x := int((clip + 1.0) * 0.5 * f32(width))
	return if x < 0 {
		0
	} else if x > width - 1 {
		width - 1
	} else {
		x
	}
}

fn close(a [3]u8, b [3]u8, tolerance int) bool {
	for channel in 0 .. 3 {
		difference := int(a[channel]) - int(b[channel])
		if difference > tolerance || difference < -tolerance {
			return false
		}
	}
	return true
}

fn first_difference(a []u8, b []u8) int {
	for i in 0 .. a.len {
		if a[i] != b[i] {
			return i
		}
	}
	return -1
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	index := (y * width + x) * 4
	return [pixels[index], pixels[index + 1], pixels[index + 2]]!
}

fn quad(x0 f32, x1 f32, z f32, flip bool) neomys.LitMesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [x0, -1.0, z]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [x0, 1.0, z]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [x1, 1.0, z]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [x1, -1.0, z]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
		]
		indices:  if flip { [u32(0), 2, 1, 0, 3, 2]! } else { [u32(0), 1, 2, 0, 2, 3]! }
	}
}
