module main

import math
import neomys
import neomys.font as nfont
import os
import time

// Split view: one window, two target views. Both views render the same cube, cone and sphere on a
// floor, but each view owns its own camera position and key light, so the two halves show the same
// geometry from different angles under different light. The window never draws the scene directly; it
// only composites the two targets as textures.
// Build: v -o split_view split_view.v
// Run:   ./split_view             (or ./split_view N for N frames)

const view_w = 520
const view_h = 560
const margin = 8

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}

	mut window := neomys.create_sdl_window('neomys split view', 1080, 680)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.02), 0.028, 0.055, 1.0]!
	})!
	// A 1x1 white texture fills the window background and draws the panel borders. The target
	// textures are bound later for the actual scene images.
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer {
		renderer.destroy_texture(mut white) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}

	// Each half renders into its own fixed-size target, so the two cameras can share one window.
	mut left_target := renderer.create_render_target(view_w, view_h)!
	mut right_target := renderer.create_render_target(view_w, view_h)!
	defer {
		renderer.destroy_render_target(mut left_target) or {}
		renderer.destroy_render_target(mut right_target) or {}
	}
	// The window samples both targets as textures, so neither target needs a CPU readback. The frame
	// batch records both target passes and the window pass into one command buffer, submits it once
	// and waits once per frame.
	mut left_view := renderer.create_target_view(left_target, neomys.ViewDesc{
		clear:    [f32(0.035), 0.045, 0.085, 1.0]!
		readback: false
	})!
	mut right_view := renderer.create_target_view(right_target, neomys.ViewDesc{
		clear:    [f32(0.035), 0.042, 0.09, 1.0]!
		readback: false
	})!

	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	mut cone := renderer.upload_lit_mesh(cone_mesh())!
	mut sphere := renderer.upload_lit_mesh(sphere_mesh())!
	mut floor := renderer.upload_lit_mesh(floor_mesh())!
	defer {
		renderer.destroy_lit_mesh(mut cube) or {}
		renderer.destroy_lit_mesh(mut cone) or {}
		renderer.destroy_lit_mesh(mut sphere) or {}
		renderer.destroy_lit_mesh(mut floor) or {}
	}

	// Both views draw the same scene. The left view sets the shared ambient, then the right view copies
	// that scene with use_scene and only swaps its key light, so the halves differ in light and camera
	// but not in content. Each view keeps its own scene state across frames.
	warm_key := neomys.Light{
		kind:         .directional
		direction:    normalize3([f32(-0.55), -1.0, -0.4]!)
		color:        [f32(1.0), 0.70, 0.38]!
		intensity:    1.35
		casts_shadow: false
	}
	cool_key := neomys.Light{
		kind:         .directional
		direction:    normalize3([f32(0.55), -1.0, -0.4]!)
		color:        [f32(0.36), 0.66, 1.0]!
		intensity:    1.35
		casts_shadow: false
	}
	left_view.set_ambient([f32(0.12), 0.13, 0.18]!)
	left_view.set_lights([warm_key])!
	right_view.use_scene(left_view)
	right_view.set_lights([cool_key])!

	println('window open: close it to quit, or run ./split_view N for N frames')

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
		t := f32(frame) * 0.016
		// One frame batch records both target passes and the final window pass, then submits once.
		renderer.begin_frame()!

		// Pass 1 and 2: the same scene into each target, from a camera on either side.
		draw_scene(mut renderer, mut left_view, cube, cone, sphere, floor,
			orbit_eye(t * 0.35 - 0.5, 5.6, 2.6), t)!
		draw_scene(mut renderer, mut right_view, cube, cone, sphere, floor,
			orbit_eye(t * 0.35 + 0.5, 5.6, 2.6), t)!

		// Pass 3: the window shows the two targets side by side.
		if !renderer.begin_view(mut frame_view)! {
			renderer.end_frame()!
			continue
		}
		w := f32(renderer.width)
		h := f32(renderer.height)
		left_rect := fit_rect(margin, 78, w * 0.5 - margin * 1.5, h - 94,
			f32(view_w), f32(view_h))
		right_rect := fit_rect(w * 0.5 + margin * 0.5, 78, w * 0.5 - margin * 1.5,
			h - 94, f32(view_w), f32(view_h))
		draw_panel(mut renderer, white, left_rect, left_target.texture)!
		draw_panel(mut renderer, white, right_rect, right_target.texture)!
		renderer.set_texture(white)!
		draw_hud(mut renderer, font, left_rect, right_rect)!
		renderer.end_view(mut frame_view)!
		renderer.end_frame()!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} frames; two ${view_w}x${view_h} views on one window')
}

// draw_scene records one target view: the floor plus the cube, cone and sphere at their fixed spots.
fn draw_scene(mut renderer neomys.Renderer, mut view neomys.View, cube neomys.LitMeshHandle,
	cone neomys.LitMeshHandle, sphere neomys.LitMeshHandle, floor neomys.LitMeshHandle,
	eye [3]f32, t f32) ! {
	view.set_camera_position(eye)
	renderer.begin_view(mut view)!
	aspect := f32(view_w) / f32(view_h)
	projection := neomys.mat4_perspective(f32(math.radians(52)), aspect, 0.1, 60.0)
	camera := neomys.mat4_look_at(eye, [f32(0.0), 0.6, 0.0]!, [f32(0.0), 1.0, 0.0]!)
	view_projection := neomys.mat4_mul(projection, camera)
	renderer.draw_lit_handle(floor, neomys.mat4_identity(), view_projection)!
	renderer.draw_lit_handle(cube, neomys.mat4_mul(neomys.mat4_translate(-1.35, 0.5, 0.0),
		neomys.mat4_rotate_y(t * 0.9)), view_projection)!
	renderer.draw_lit_handle(cone, neomys.mat4_rotate_y(-t * 0.7), view_projection)!
	bob := 0.6 + f32(math.sin(f64(t * 1.7))) * 0.08
	renderer.draw_lit_handle(sphere, neomys.mat4_translate(1.35, bob, 0.0), view_projection)!
	renderer.end_view(mut view)!
}

// draw_panel draws the target texture inside rect, with a small border behind it.
fn draw_panel(mut renderer neomys.Renderer, white neomys.Texture, rect [4]f32,
	texture neomys.Texture) ! {
	renderer.set_texture(white)!
	border := [f32(0.26), 0.34, 0.52, 1.0]!
	renderer.draw_rect(rect[0] - 6.0, rect[1] - 6.0, rect[2] + 12.0, rect[3] + 12.0,
		[f32(0.018), 0.028, 0.06, 0.9])!
	renderer.draw_rect(rect[0] - 2.0, rect[1] - 2.0, rect[2] + 4.0, rect[3] + 4.0, border)!
	renderer.set_texture(texture)!
	renderer.draw_rect(rect[0], rect[1], rect[2], rect[3], [f32(1.0), 1.0, 1.0, 1.0]!)!
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont, left [4]f32, right [4]f32) ! {
	renderer.draw_rect(20, 16, 600, 52, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 16, 112, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(138, 16, 474, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 32, 26, 3.4, 'SPLIT VIEW', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 242, 32, 2.2, 'ONE SCENE · TWO LIGHTS · TWO CAMERAS', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
	side_label(mut renderer, font, left[0] + 14, left[1] + 14, 'WARM KEY', [f32(1.0), 0.80, 0.48,
		1.0])!
	side_label(mut renderer, font, right[0] + 14, right[1] + 14, 'COOL KEY', [
		f32(0.62),
		0.86,
		1.0,
		1.0,
	])!
}

fn side_label(mut renderer neomys.Renderer, font nfont.TextFont, x f32, y f32, text string,
	color [4]f32) ! {
	renderer.draw_rect(x, y, 172, 42, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(x, y, 4, 42, color)!
	font.draw_text(mut renderer, x + 16, y + 10, 2.5, text, color)!
}

// fit_rect centres a src_w x src_h image inside the box at x, y without changing its aspect.
fn fit_rect(x f32, y f32, w f32, h f32, src_w f32, src_h f32) [4]f32 {
	scale := f32(math.min(f64(w / src_w), f64(h / src_h)))
	dw := src_w * scale
	dh := src_h * scale
	return [x + (w - dw) * 0.5, y + (h - dh) * 0.5, dw, dh]!
}

// orbit_eye returns a camera position that circles the origin at a fixed radius and height.
fn orbit_eye(angle f32, radius f32, height f32) [3]f32 {
	return [radius * f32(math.sin(f64(angle))), height, radius * f32(math.cos(f64(angle)))]!
}

// cone_mesh is a 24-segment cone with a flat-shaded side and a closed base, base at y = 0.
fn cone_mesh() neomys.LitMesh {
	segments := 24
	radius := f32(0.5)
	height := f32(1.0)
	color := [f32(1.0), 0.50, 0.36, 1.0]!
	mut vertices := []neomys.LitVertex{cap: segments * 6}
	mut indices := []u32{cap: segments * 6}
	for i in 0 .. segments {
		a0 := f32(i) * 2.0 * f32(math.pi) / f32(segments)
		a1 := f32(i + 1) * 2.0 * f32(math.pi) / f32(segments)
		mid := (a0 + a1) * 0.5
		side_normal := normalize3([f32(math.cos(f64(mid))), 0.55, f32(math.sin(f64(mid)))]!)
		apex := neomys.LitVertex{
			pos:    [f32(0.0), height, 0.0]!
			color:  color
			uv:     [f32(0.5), 0.0]!
			normal: side_normal
		}
		base0 := neomys.LitVertex{
			pos:    [radius * f32(math.cos(f64(a0))), 0.0, radius * f32(math.sin(f64(a0)))]!
			color:  color
			uv:     [f32(0.0), 1.0]!
			normal: side_normal
		}
		base1 := neomys.LitVertex{
			pos:    [radius * f32(math.cos(f64(a1))), 0.0, radius * f32(math.sin(f64(a1)))]!
			color:  color
			uv:     [f32(1.0), 1.0]!
			normal: side_normal
		}
		push_triangle(mut vertices, mut indices, apex, base0, base1)
		down := [f32(0.0), -1.0, 0.0]!
		center := neomys.LitVertex{
			pos:    [f32(0.0), 0.0, 0.0]!
			color:  color
			uv:     [f32(0.5), 0.5]!
			normal: down
		}
		cap0 := neomys.LitVertex{
			pos:    base0.pos
			color:  color
			uv:     [f32(0.0), 0.0]!
			normal: down
		}
		cap1 := neomys.LitVertex{
			pos:    base1.pos
			color:  color
			uv:     [f32(1.0), 0.0]!
			normal: down
		}
		push_triangle(mut vertices, mut indices, center, cap0, cap1)
	}
	return neomys.LitMesh{
		vertices: vertices
		indices:  indices
	}
}

// sphere_mesh is a 32 x 16 UV sphere with smooth normals, centred on the origin.
fn sphere_mesh() neomys.LitMesh {
	rings := 16
	segments := 32
	radius := f32(0.6)
	color := [f32(0.34), 0.80, 0.95, 1.0]!
	mut vertices := []neomys.LitVertex{cap: rings * segments * 6}
	mut indices := []u32{cap: rings * segments * 6}
	for ring in 0 .. rings {
		v0 := f32(ring) / f32(rings)
		v1 := f32(ring + 1) / f32(rings)
		for seg in 0 .. segments {
			u0 := f32(seg) / f32(segments)
			u1 := f32(seg + 1) / f32(segments)
			p00 := sphere_vertex(radius, color, u0, v0)
			p10 := sphere_vertex(radius, color, u1, v0)
			p01 := sphere_vertex(radius, color, u0, v1)
			p11 := sphere_vertex(radius, color, u1, v1)
			push_triangle(mut vertices, mut indices, p00, p10, p11)
			push_triangle(mut vertices, mut indices, p00, p11, p01)
		}
	}
	return neomys.LitMesh{
		vertices: vertices
		indices:  indices
	}
}

// sphere_vertex converts a UV grid point into a position on the sphere and uses the position as a
// smooth outward normal.
fn sphere_vertex(radius f32, color [4]f32, u f32, v f32) neomys.LitVertex {
	theta := v * f32(math.pi)
	phi := u * 2.0 * f32(math.pi)
	sin_theta := f32(math.sin(f64(theta)))
	pos := [
		radius * sin_theta * f32(math.cos(f64(phi))),
		radius * f32(math.cos(f64(theta))),
		radius * sin_theta * f32(math.sin(f64(phi))),
	]!
	return neomys.LitVertex{
		pos:    pos
		color:  color
		uv:     [u, v]!
		normal: normalize3(pos)
	}
}

fn floor_mesh() neomys.LitMesh {
	// Beyond the far plane, so the floor's border never shows: the visible ground ends on the far
	// plane's straight horizon instead of the quad's cornered border.
	size := f32(120.0)
	color := [f32(0.42), 0.46, 0.56, 1.0]!
	up := [f32(0.0), 1.0, 0.0]!
	mut vertices := []neomys.LitVertex{cap: 4}
	mut indices := []u32{cap: 6}
	a := neomys.LitVertex{
		pos:    [f32(-size), 0.0, -size]!
		color:  color
		uv:     [f32(0.0), 0.0]!
		normal: up
	}
	b := neomys.LitVertex{
		pos:    [f32(size), 0.0, -size]!
		color:  color
		uv:     [f32(1.0), 0.0]!
		normal: up
	}
	c := neomys.LitVertex{
		pos:    [f32(size), 0.0, size]!
		color:  color
		uv:     [f32(1.0), 1.0]!
		normal: up
	}
	d := neomys.LitVertex{
		pos:    [f32(-size), 0.0, size]!
		color:  color
		uv:     [f32(0.0), 1.0]!
		normal: up
	}
	push_triangle(mut vertices, mut indices, a, b, c)
	push_triangle(mut vertices, mut indices, a, c, d)
	return neomys.LitMesh{
		vertices: vertices
		indices:  indices
	}
}

// push_triangle appends the triangle with counter-clockwise winding as seen from outside, so the
// generated cones, spheres and floor survive the lit pipeline's back-face culling.
fn push_triangle(mut vertices []neomys.LitVertex, mut indices []u32, a neomys.LitVertex,
	b neomys.LitVertex, c neomys.LitVertex) {
	edge1 := [b.pos[0] - a.pos[0], b.pos[1] - a.pos[1], b.pos[2] - a.pos[2]]!
	edge2 := [c.pos[0] - a.pos[0], c.pos[1] - a.pos[1], c.pos[2] - a.pos[2]]!
	face := cross3(edge1, edge2)
	facing := face[0] * a.normal[0] + face[1] * a.normal[1] + face[2] * a.normal[2]
	base := u32(vertices.len)
	vertices << a
	if facing >= 0 {
		vertices << b
		vertices << c
	} else {
		vertices << c
		vertices << b
	}
	indices << base
	indices << base + 1
	indices << base + 2
}

// cross3 returns the cross product, used to test each generated triangle's winding.
fn cross3(a [3]f32, b [3]f32) [3]f32 {
	return [
		a[1] * b[2] - a[2] * b[1],
		a[2] * b[0] - a[0] * b[2],
		a[0] * b[1] - a[1] * b[0],
	]!
}

// normalize3 scales a vector to unit length; a zero vector stays zero instead of dividing by zero.
fn normalize3(v [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])))
	if length <= 0.000001 {
		return [f32(0.0), 0.0, 0.0]!
	}
	return [v[0] / length, v[1] / length, v[2] / length]!
}
