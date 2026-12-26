module main

import math
import neomys

// The signed-distance-field glow: one shader, several knobs. Each check renders a single glow on a
// black frame and reads back pixels, so a wrong SDF, falloff, core, shape or intensity shows up as a
// number instead of a look. The last section does the same in pixel space, which is the 2D path.
const width = 200
const height = 160
const eye_z = 3.0
const fov = 1.0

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
	camera := neomys.Camera{
		eye:    [f32(0.0), 0.0, eye_z]!
		target: [f32(0.0), 0.0, 0.0]!
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  fov
		near:   0.1
		far:    30.0
	}
	aspect := f32(width) / f32(height)
	view_projection := neomys.mat4_mul(neomys.mat4_perspective(fov, aspect, camera.near,
		camera.far), neomys.mat4_look_at(camera.eye, camera.target, camera.up))
	// Half the frame height covers tan(fov/2) * eye distance at the glow's depth, so a world radius
	// maps to this many pixels there.
	pixels_per_unit := f32(height / 2) / (f32(math.tan(f64(fov) * 0.5)) * f32(eye_z))
	center := [width / 2, height / 2]!

	base := neomys.GlowStyle{
		color:     [f32(0.0), 1.0, 0.0]!
		intensity: 1.0
		radius:    0.8
		falloff:   2.5
		softness:  0.35
		core:      1.0
		shape:     .circle
	}
	// radius_px is the glow's visible half-extent (the quad), not its solid core: the core covers 45%
	// of it and the halo fills the band out to the rim.
	radius_px := base.radius * pixels_per_unit
	halo_x := int(f32(center[0]) + radius_px * 0.75)

	glow := render_world(mut renderer, mut view, camera, view_projection, base)!
	core_pixel := pixel(glow, center[0], center[1])
	if core_pixel[1] < 150 {
		return error('the glow core did not light the centre: ${core_pixel}')
	}
	if core_pixel[0] > 12 || core_pixel[2] > 12 {
		return error('the glow leaked its color into other channels: ${core_pixel}')
	}
	halo_pixel := pixel(glow, halo_x, center[1])
	if halo_pixel[1] < 8 {
		return error('the halo band between the core and the rim is empty: ${halo_pixel}')
	}
	// The quad is the visible extent: one radius out there is nothing.
	outside := int(f32(center[0]) + radius_px * 1.15)
	if outside < width && pixel(glow, outside, center[1])[1] != 0 {
		return error('the glow reached past its radius')
	}

	// A camera that does not look down an axis checks the billboard basis: written as matrix rows
	// instead of columns, the quad only lands correctly when every axis is axis-aligned.
	side_camera := neomys.Camera{
		eye:    [f32(2.5), 1.4, 3.2]!
		target: [f32(0.35), 0.1, 0.0]!
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  fov
		near:   0.1
		far:    30.0
	}
	side_vp := neomys.mat4_mul(neomys.mat4_perspective(fov, aspect, side_camera.near,
		side_camera.far), neomys.mat4_look_at(side_camera.eye, side_camera.target,
		side_camera.up))
	// The glow sits on the camera's aim point, so the projection below is the whole expectation.
	side := render_world_at(mut renderer, mut view, side_camera, side_vp, side_camera.target,
		base)!
	// Project the centre through the very same matrix the draw uses, so this checks the billboard's
	// placement and not a second, hand-rolled projection.
	clip := project(side_vp, side_camera.target)
	expected_x := int((clip[0] / clip[3] + 1.0) * 0.5 * f32(width))
	expected_y := int((1.0 - clip[1] / clip[3]) * 0.5 * f32(height))
	// The centre of the lit region, not its brightest pixel: the core saturates, so the first 255 in
	// scan order is the top edge of the plateau.
	box := lit_box(side, 40)
	if box[2] < 0 {
		return error('the off-axis glow did not render')
	}
	got_x := (box[0] + box[2]) / 2
	got_y := (box[1] + box[3]) / 2
	if abs_diff(got_x, expected_x) > 4 || abs_diff(got_y, expected_y) > 4 {
		return error('the billboard is off its projected centre: got (${got_x}, ${got_y}), expected (${expected_x}, ${expected_y})')
	}

	// falloff: a low exponent spreads the halo further, so the same sample is brighter.
	mut wide := base
	wide.falloff = 1.0
	mut tight := base
	tight.falloff = 6.0
	wide_pixels := render_world(mut renderer, mut view, camera, view_projection, wide)!
	tight_pixels := render_world(mut renderer, mut view, camera, view_projection, tight)!
	wide_halo := pixel(wide_pixels, halo_x, center[1])
	tight_halo := pixel(tight_pixels, halo_x, center[1])
	if int(wide_halo[1]) <= int(tight_halo[1]) + 20 {
		return error('falloff did not change the halo: wide=${wide_halo}, tight=${tight_halo}')
	}

	// core: the solid centre can be turned off, leaving only the halo.
	mut hollow := base
	hollow.core = 0.0
	hollow_pixels := render_world(mut renderer, mut view, camera, view_projection, hollow)!
	if pixel(hollow_pixels, center[0], center[1])[1] != 0 {
		return error('core = 0 did not remove the solid centre')
	}

	// intensity scales the added light.
	mut doubled := base
	doubled.intensity = 2.0
	doubled_pixels := render_world(mut renderer, mut view, camera, view_projection, doubled)!
	if int(pixel(doubled_pixels, halo_x, center[1])[1]) <= int(halo_pixel[1]) + 12 {
		return error('intensity did not brighten the halo')
	}

	// shape: a square fills its corner where a circle and a diamond leave only a thin halo. The
	// falloff is tightened so the circle's halo does not blur the comparison.
	corner_x := int(f32(center[0]) + radius_px * 0.40)
	corner_y := int(f32(center[1]) - radius_px * 0.40)
	mut tight_falloff := base
	tight_falloff.falloff = 8.0
	// A hard core keeps the silhouettes readable: with a soft core the square's corner is already
	// fading into its own halo by the time it leaves the circle's.
	tight_falloff.softness = 0.0
	circle_corner := pixel(render_world(mut renderer, mut view, camera, view_projection,
		tight_falloff)!, corner_x, corner_y)
	mut square := tight_falloff
	square.shape = .square
	square_corner := pixel(render_world(mut renderer, mut view, camera, view_projection, square)!,
		corner_x, corner_y)
	mut diamond := tight_falloff
	diamond.shape = .diamond
	diamond_corner := pixel(render_world(mut renderer, mut view, camera, view_projection, diamond)!,
		corner_x, corner_y)
	if square_corner[1] < 120 {
		return error('the square glow did not fill its corner: ${square_corner}')
	}
	if int(circle_corner[1]) > 80 || int(diamond_corner[1]) > 20 {
		return error('a non-square shape filled the square corner: circle=${circle_corner}, diamond=${diamond_corner}')
	}

	// radius: the same style with half the radius is a smaller glow.
	mut small := base
	small.radius = 0.4
	small_pixels := render_world(mut renderer, mut view, camera, view_projection, small)!
	if pixel(small_pixels, halo_x, center[1])[1] != 0 {
		return error('the smaller glow still reached the wide sample')
	}

	// 2D: the same style in pixel space, in the overlay and in the scene pass.
	mut style_2d := base
	style_2d.color = [f32(1.0), 0.35, 0.0]!
	style_2d.radius = 18.0
	style_2d.falloff = 2.0
	style_2d.softness = 0.4
	plain := render_2d(mut renderer, mut view, 60, 50, style_2d, false)!
	pip := pixel(plain, 60, 50)
	if pip[0] < 150 || pip[2] > 40 {
		return error('the 2D glow did not light its pixel: ${pip}')
	}
	if pixel(plain, 60 + 13, 50)[0] == 0 {
		return error('the 2D glow has no halo band')
	}
	if pixel(plain, 60 + 30, 50)[0] != 0 {
		return error('the 2D glow reached past its radius')
	}
	scene_2d := render_2d(mut renderer, mut view, 60, 50, style_2d, true)!
	if pixel(scene_2d, 60, 50)[0] < 150 {
		return error('draw_glow_2d_scene did not light its pixel')
	}

	// Over a lit frame: the same 2D glows must only add light, so every channel of every pixel has to
	// stay at least as bright as the surface alone, in the overlay and in the scene pass alike.
	view.set_ambient([f32(0.25), 0.22, 0.2]!)
	mut surface := renderer.upload_lit_mesh(lit_quad())!
	defer {
		renderer.destroy_lit_mesh(mut surface) or {}
	}
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	surface_only := render_2d_over(mut renderer, mut view, surface, white, style_2d, .none)!
	if pixel(surface_only, 60, 50)[0] < 20 {
		return error('the lit surface under the 2D glow is not lit: ${pixel(surface_only, 60, 50)}')
	}
	overlay_glow := render_2d_over(mut renderer, mut view, surface, white, style_2d, .overlay)!
	check_only_adds(surface_only, overlay_glow, '2D overlay glow')!
	scene_glow := render_2d_over(mut renderer, mut view, surface, white, style_2d, .scene)!
	check_only_adds(surface_only, scene_glow, '2D scene glow')!

	// Batching: consecutive glows that share the pass and the projection are one instanced draw, so a
	// frame of lights costs the same draw calls as a single light, and the merged draw still renders
	// every instance. A different projection cannot share the batch.
	renderer.begin_view(mut view)!
	renderer.draw_glow([f32(0.0), 0.0, 0.0]!, camera, view_projection, base)!
	renderer.end_view(mut view)!
	single := renderer.stats()
	renderer.begin_view(mut view)!
	for x in [f32(-0.6), 0.0, 0.6] {
		renderer.draw_glow([x, 0.0, 0.0]!, camera, view_projection, base)!
	}
	renderer.end_view(mut view)!
	triple := renderer.stats()
	if triple.draw_calls != single.draw_calls || triple.instance_count != single.instance_count + 2 {
		return error('three glows should merge into one instanced draw: single ${single.draw_calls} draw(s)/${single.instance_count} instance(s), triple ${triple.draw_calls}/${triple.instance_count}')
	}
	merged_pixels := view.pixels()
	for x in [f32(-0.6), 0.0, 0.6] {
		lit_x := int(f32(center[0]) + x * pixels_per_unit)
		lit := pixel(merged_pixels, lit_x, center[1])
		if lit[1] < 150 {
			return error('the merged instanced draw dropped the glow at x=${x}: ${lit}')
		}
	}
	other_projection := neomys.mat4_mul(neomys.mat4_perspective(fov * 0.8, aspect, camera.near,
		camera.far), neomys.mat4_look_at(camera.eye, camera.target, camera.up))
	renderer.begin_view(mut view)!
	renderer.draw_glow([f32(-0.3), 0.0, 0.0]!, camera, view_projection, base)!
	renderer.draw_glow([f32(0.3), 0.0, 0.0]!, camera, other_projection, base)!
	renderer.end_view(mut view)!
	split := renderer.stats()
	if split.draw_calls != single.draw_calls + 1 {
		return error('a second projection must split the batch: ${split.draw_calls} draws for two glows')
	}
	renderer.begin_view(mut view)!
	renderer.draw_glow_2d(60, 50, base)!
	renderer.draw_glow_2d(120, 50, base)!
	renderer.end_view(mut view)!
	merged_2d := renderer.stats()
	if merged_2d.draw_calls != single.draw_calls
		|| merged_2d.instance_count != single.instance_count + 1 {
		return error('two 2D glows should merge into one draw: ${merged_2d.draw_calls} draw(s)/${merged_2d.instance_count} instance(s)')
	}

	// A zero radius is a caller bug, not a glow.
	mut bad := base
	bad.radius = 0.0
	mut rejected := false
	renderer.begin_view(mut view)!
	renderer.draw_glow([f32(0.0), 0.0, 0.0]!, camera, view_projection, bad) or { rejected = true }
	renderer.end_view(mut view)!
	if !rejected {
		return error('a zero-radius glow was accepted')
	}

	println('ok: SDF glow core and halo, falloff, core strength, intensity, radius and three shapes, one instanced draw per batch, and both pixel-space paths only adding light over a lit frame')
}

// A full-frame lit surface in clip space, so a 2D glow can be drawn over something lit instead of
// over the clear colour.
fn lit_quad() neomys.LitMesh {
	white := [f32(1.0), 1.0, 1.0, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-1.0), -1.0, 0.0]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [f32(-1.0), 1.0, 0.0]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [f32(1.0), 1.0, 0.0]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
			neomys.LitVertex{
				pos:    [f32(1.0), -1.0, 0.0]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 0.0, 1.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]!
	}
}

// Which 2D glow, if any, the lit frame carries.
enum GlowPass {
	none
	overlay
	scene
}

// A lit surface with one 2D glow on top, in the overlay pass or in the scene pass. The clip-space
// quad means the identity view-projection covers the whole frame.
fn render_2d_over(mut renderer neomys.Renderer, mut view neomys.View, mesh neomys.LitMeshHandle,
	texture neomys.Texture, style neomys.GlowStyle, pass GlowPass) ![]u8 {
	renderer.begin_view(mut view)!
	renderer.draw_lit_handle_textured(mesh, neomys.mat4_identity(), neomys.mat4_identity(),
		texture)!
	match pass {
		.none {}
		.overlay {
			renderer.draw_glow_2d(60, 50, style)!
		}
		.scene {
			renderer.draw_glow_2d_scene(60, 50, style)!
		}
	}
	renderer.end_view(mut view)!
	return view.pixels()
}

// Fails unless `after` is at least as bright as `before` in every channel and a real area of the
// frame got brighter: the additive contract a glow has to keep.
fn check_only_adds(before []u8, after []u8, what string) ! {
	mut first_dimmed := -1
	mut raised := 0
	mut at := 0
	for at < before.len {
		for channel in 0 .. 3 {
			if int(after[at + channel]) < int(before[at + channel]) {
				if first_dimmed < 0 {
					first_dimmed = at + channel
				}
			} else if int(after[at + channel]) > int(before[at + channel]) {
				raised++
			}
		}
		at += 4
	}
	if first_dimmed >= 0 {
		index := first_dimmed / 4
		x := index % width
		y := index / width
		return error('the ${what} darkened a pixel instead of only adding light: (${x}, ${y}) ${pixel(before, x, y)} -> ${pixel(after, x, y)}')
	}
	if raised < 100 {
		return error('the ${what} raised only ${raised} channels, too few for a halo')
	}
}

fn render_world_at(mut renderer neomys.Renderer, mut view neomys.View, camera neomys.Camera,
	view_projection neomys.Mat4, center [3]f32, style neomys.GlowStyle) ![]u8 {
	renderer.begin_view(mut view)!
	renderer.draw_glow(center, camera, view_projection, style)!
	renderer.end_view(mut view)!
	return view.pixels()
}

// A column-vector multiply with the engine's Mat4 layout, matching what the vertex shader evaluates.
fn project(m neomys.Mat4, p [3]f32) [4]f32 {
	mut out := [f32(0), 0, 0, 0]!
	for row in 0 .. 4 {
		out[row] = m[row][0] * p[0] + m[row][1] * p[1] + m[row][2] * p[2] + m[row][3]
	}
	return out
}

fn abs_diff(a int, b int) int {
	return if a > b { a - b } else { b - a }
}

fn render_world(mut renderer neomys.Renderer, mut view neomys.View, camera neomys.Camera,
	view_projection neomys.Mat4, style neomys.GlowStyle) ![]u8 {
	return render_world_at(mut renderer, mut view, camera, view_projection, [f32(0.0), 0.0, 0.0]!,
		style)
}

// The bounding box of every pixel above `threshold` in the green channel, as (min x, min y, max x,
// max y) with max x left negative when nothing matched.
fn lit_box(pixels []u8, threshold u8) [4]int {
	mut box := [9999, 9999, -1, -1]!
	for y in 0 .. height {
		for x in 0 .. width {
			if pixel(pixels, x, y)[1] > threshold {
				if x < box[0] {
					box[0] = x
				}
				if y < box[1] {
					box[1] = y
				}
				if x > box[2] {
					box[2] = x
				}
				if y > box[3] {
					box[3] = y
				}
			}
		}
	}
	return box
}

fn render_2d(mut renderer neomys.Renderer, mut view neomys.View, x int, y int,
	style neomys.GlowStyle, scene bool) ![]u8 {
	renderer.begin_view(mut view)!
	if scene {
		renderer.draw_glow_2d_scene(f32(x), f32(y), style)!
	} else {
		renderer.draw_glow_2d(f32(x), f32(y), style)!
	}
	renderer.end_view(mut view)!
	return view.pixels()
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	index := (y * width + x) * 4
	return [pixels[index], pixels[index + 1], pixels[index + 2]]!
}
