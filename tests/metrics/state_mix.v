module main

import math
import neomys

// Per-block state audit for record_world_draws. Descriptor sets, pipeline layouts and vertex binding 1
// are state a block can inherit from whatever recorded before it. One offscreen frame records every
// state family - PBR (4 sets), 3D, lit (3 sets), lit instanced, legacy instanced, cached, cached
// instanced, GPU instanced (binding 1 = compute buffer), indirect (frame stream), culled (cull buffer),
// transparent, custom, sprites, 2D batch - then the same families in reverse. The harness fails on any
// validation message, which is what a missing or incompatible set or binding produces.
//
// The three GPU-produced buffers are made visible in the pixels, because inheriting the wrong but valid
// instance buffer is not a validation error: each block draws a mesh of its own colour, so an inherited
// buffer is a blob of that colour in the wrong place. Their colours are cyan (particles, centred ring),
// magenta (indirect, top-left) and yellow (culled, bottom-right); the tint the shaders multiply in only
// scales two channels, so each signature keeps its hue.
const width = 160
const height = 120
const overlay_px = 8
const state_families = 15

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn corners() [][2]f32 {
	return [[f32(-1), -1], [1, -1], [1, 1], [-1, 1]]
}

// quad_mesh is a unit quad in one colour: instanced draws tint it per instance, and the instanced
// vertex shader keeps vertex colour times tint, so the colour identifies the block that drew it.
fn quad_mesh(colour [4]f32) neomys.Mesh {
	mut vertices := []neomys.Vertex{cap: 4}
	for corner in corners() {
		vertices << neomys.Vertex{
			pos:   [corner[0], corner[1], f32(0)]!
			color: colour
			uv:    [corner[0] * 0.5 + 0.5, corner[1] * 0.5 + 0.5]!
		}
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn pbr_quad() neomys.PbrMesh {
	mut vertices := []neomys.PbrVertex{cap: 4}
	for corner in corners() {
		vertices << neomys.PbrVertex{
			pos:    [corner[0], corner[1], f32(0)]!
			color:  [f32(1), 1, 1, 1]!
			uv:     [corner[0] * 0.5 + 0.5, corner[1] * 0.5 + 0.5]!
			normal: [f32(0), 0, 1]!
		}
	}
	return neomys.PbrMesh{
		vertices: vertices
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn lit_quad() neomys.LitMesh {
	mut vertices := []neomys.LitVertex{cap: 4}
	for corner in corners() {
		vertices << neomys.LitVertex{
			pos:    [corner[0], corner[1], f32(0)]!
			color:  [f32(1), 1, 1, 1]!
			uv:     [corner[0] * 0.5 + 0.5, corner[1] * 0.5 + 0.5]!
			normal: [f32(0), 0, 1]!
		}
	}
	return neomys.LitMesh{
		vertices: vertices
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn placed(x f32, y f32, scale f32) neomys.Mat4 {
	return neomys.mat4_mul(neomys.mat4_translate(x, y, f32(0)), neomys.mat4_scale(scale, scale,
		scale))
}

fn pair(x f32, y f32) []neomys.Instance {
	return [
		neomys.Instance{
			transform: placed(x - 0.3, y, 0.25)
			tint:      [f32(1), 1, 1, 1]!
		},
		neomys.Instance{
			transform: placed(x + 0.3, y, 0.25)
			tint:      [f32(1), 1, 1, 1]!
		},
	]
}

// solid is a one-colour 8x8 RGBA texture, so two draws with different textures must paint different
// colours: a stale set 0 would show one colour twice.
fn solid(r u8, g u8, b u8) []u8 {
	mut rgba := []u8{len: 8 * 8 * 4}
	for i in 0 .. 8 * 8 {
		rgba[i * 4] = r
		rgba[i * 4 + 1] = g
		rgba[i * 4 + 2] = b
		rgba[i * 4 + 3] = 255
	}
	return rgba
}

fn sprite_at(x f32, y f32, size f32) []neomys.SpriteInstance {
	return [
		neomys.SpriteInstance{
			transform: neomys.mat4_mul(neomys.mat4_translate(x, y, f32(0)), neomys.mat4_scale(size,
				size, 1))
			tint:      [f32(1), 1, 1, 1]!
			uv:        [f32(0), 0, 1, 1]!
		},
	]
}

// Blob is a colour's footprint. add() accumulates pixel coordinates; normalise() turns them into the
// centroid, so one pass over the capture measures every colour.
struct Blob {
mut:
	count int
	x     f32
	y     f32
}

fn (mut b Blob) add(index int) {
	b.count++
	b.x += f32(index % width)
	b.y += f32(index / width)
}

fn (mut b Blob) normalise() {
	if b.count == 0 {
		return
	}
	b.x /= f32(b.count)
	b.y /= f32(b.count)
}

struct Counts {
mut:
	painted int
	red     int
	blue    int
	cyan    Blob
	magenta Blob
	yellow  Blob
	purple  Blob
	lime    Blob
	rose    Blob
}

// Colour classes are dominance rules, not absolute channel values: a pixel belongs to a family by which
// channels carry it, so exposure, ACES and any other monotone mapping leave the class alone. Where two
// channels are meant to be equal (magenta, yellow) the rule allows a 4:3 ratio, and purple is separated
// from magenta by requiring blue to lead red by 1.5x.
fn is_cyan(r u8, g u8, b u8) bool {
	return int(g) > 3 * int(r) && int(b) > 3 * int(r)
}

fn is_magenta(r u8, g u8, b u8) bool {
	return int(r) > 4 * int(g) && int(b) > 4 * int(g) && int(r) * 4 > int(b) * 3
		&& int(b) * 4 > int(r) * 3
}

fn is_yellow(r u8, g u8, b u8) bool {
	return int(r) > 3 * int(b) && int(g) > 3 * int(b) && int(r) * 4 > int(g) * 3
		&& int(g) * 4 > int(r) * 3
}

fn is_purple(r u8, g u8, b u8) bool {
	return int(b) * 2 > int(r) * 3 && int(r) > 2 * int(g)
}

fn is_lime(r u8, g u8, b u8) bool {
	return int(g) * 10 > int(r) * 14 && int(g) > 4 * int(b) && int(r) * 2 > int(g)
}

fn is_rose(r u8, g u8, b u8) bool {
	return int(r) > 3 * int(g) && int(b) > 2 * int(g) && int(r) > 2 * int(b)
}

fn counts(pixels []u8) Counts {
	mut c := Counts{}
	for i in 0 .. width * height {
		r := pixels[i * 4]
		g := pixels[i * 4 + 1]
		b := pixels[i * 4 + 2]
		if r + g + b > 12 {
			c.painted++
		}
		if int(r) > 3 * int(g) && int(r) > 3 * int(b) && int(b) * 8 < int(r) {
			c.red++
		}
		if int(b) > 3 * int(r) && int(b) > 3 * int(g) && int(r) * 4 < int(b) {
			c.blue++
		}
		if is_cyan(r, g, b) {
			c.cyan.add(i)
		}
		if is_magenta(r, g, b) {
			c.magenta.add(i)
		}
		if is_yellow(r, g, b) {
			c.yellow.add(i)
		}
		if is_purple(r, g, b) {
			c.purple.add(i)
		}
		if is_lime(r, g, b) {
			c.lime.add(i)
		}
		if is_rose(r, g, b) {
			c.rose.add(i)
		}
	}
	c.cyan.normalise()
	c.magenta.normalise()
	c.yellow.normalise()
	c.purple.normalise()
	c.lime.normalise()
	c.rose.normalise()
	return c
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
	mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
	vert_file := $embed_file('../../shaders/desktop/custom.vert.spv')
	frag_file := $embed_file('../../shaders/desktop/custom.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	mut custom := renderer.create_custom_pipeline_for_target(target, vert_words, frag_words,
		neomys.CustomPipelineOptions{})!
	defer {
		renderer.destroy_custom_pipeline(mut custom) or {}
	}
	white := [f32(1), 1, 1, 1]!
	mut mesh := renderer.upload_mesh(quad_mesh(white))!
	defer {
		renderer.destroy_mesh(mut mesh) or {}
	}
	mut lit := renderer.upload_lit_mesh(lit_quad())!
	defer {
		renderer.destroy_lit_mesh(mut lit) or {}
	}
	mut patch := renderer.upload_pbr_mesh(pbr_quad())!
	defer {
		renderer.destroy_pbr_mesh(mut patch) or {}
	}
	// One mesh per GPU-produced instance source, in the colour its blob is checked by.
	mut particle_mesh := renderer.upload_mesh(quad_mesh([f32(0), 1, 1, 1]!))!
	defer {
		renderer.destroy_mesh(mut particle_mesh) or {}
	}
	mut indirect_mesh := renderer.upload_mesh(quad_mesh([f32(1), 0, 1, 1]!))!
	defer {
		renderer.destroy_mesh(mut indirect_mesh) or {}
	}
	mut cull_mesh := renderer.upload_mesh(quad_mesh([f32(1), 1, 0, 1]!))!
	defer {
		renderer.destroy_mesh(mut cull_mesh) or {}
	}
	mut cached_mesh := renderer.upload_mesh(quad_mesh([f32(1), 0, 0.2, 1]!))!
	defer {
		renderer.destroy_mesh(mut cached_mesh) or {}
	}
	mut red := renderer.create_texture(8, 8, solid(255, 0, 0))!
	defer {
		renderer.destroy_texture(mut red) or {}
	}
	mut blue := renderer.create_texture(8, 8, solid(0, 0, 255))!
	defer {
		renderer.destroy_texture(mut blue) or {}
	}
	// Scene sprites go through the HDR resolve, so their colour is calibrated rather than exact.
	mut purple := renderer.create_texture(8, 8, solid(128, 0, 255))!
	defer {
		renderer.destroy_texture(mut purple) or {}
	}
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.9), 0.5, 0.2, 1]!
		metallic:   0.0
		roughness:  0.6
	})!
	defer {
		renderer.destroy_material(mut material) or {}
	}
	projection := neomys.mat4_perspective(f32(1.05), f32(width) / f32(height), 0.1, 100.0)
	view := neomys.mat4_look_at([f32(0.0), 0.0, 4.0]!, [f32(0.0), 0.0, 0.0]!, [
		f32(0.0),
		1.0,
		0.0,
	]!)
	vp := neomys.mat4_mul(projection, view)
	tview.set_camera_position([f32(0.0), 0.0, 4.0]!)
	tview.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!

	// The GPU-produced instance sources: a particle compute buffer and a cull system. Both bind their
	// own buffers at binding 1, unlike every other draw family.
	mut particles := renderer.create_compute_buffer(64)!
	defer {
		renderer.destroy_compute_buffer(mut particles) or {}
	}
	mut particle_pipeline := renderer.create_compute_pipeline()!
	defer {
		renderer.destroy_compute_pipeline(mut particle_pipeline) or {}
	}
	renderer.dispatch_particles(particle_pipeline, particles, 0.25)!
	mut cull := renderer.create_cull_system(cull_mesh, [
		neomys.Instance{
			transform: placed(2.4, -1.9, 0.3)
			tint:      white
		},
	])!
	defer {
		renderer.destroy_cull_system(mut cull) or {}
	}
	mut cull_pipeline := renderer.create_cull_pipeline()!
	defer {
		renderer.destroy_compute_pipeline(mut cull_pipeline) or {}
	}
	renderer.dispatch_cull(cull_pipeline, mut cull, vp)!
	assert cull.visible == 1, 'cull system kept ${cull.visible} of ${cull.count} instances, want 1'
	assert particles.count == 64, 'particle buffer holds ${particles.count} instances, want 64'

	commands := [
		neomys.IndirectCommand{
			index_count:    6
			instance_count: 2
			first_instance: 0
		},
	]
	tview.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut tview)!
	// PBR binds four descriptor sets (material, scene, shadow, environment).
	renderer.draw_pbr_handle(patch, placed(-1.9, 0.9, 0.6), vp, material)!
	// Leave sets 1..3 and material set 0 bound for the 3D block, which uses a one-set layout.
	renderer.draw_mesh(quad_mesh(white), placed(-0.7, 1.0, 0.4))!
	// Lit binds three sets after a one-set block, then two draws with different textures: both colours
	// must appear, so set 0 is bound per draw rather than inherited.
	renderer.draw_lit_handle_textured(lit, placed(-1.2, -1.0, 0.4), vp, red)!
	renderer.draw_lit_handle_textured(lit, placed(-2.2, -1.0, 0.4), vp, blue)!
	renderer.draw_lit_instanced_handle(lit, vp, pair(2.0, 1.0))!
	// The legacy instanced block reads the shared upload at binding 0 and instances at binding 1.
	renderer.draw_mesh_instanced(quad_mesh([f32(0.6), 1, 0, 1]!), vp, pair(-2.0, 0.0))!
	renderer.draw_mesh_handle(mesh, placed(-0.7, 0.0, 0.4))!
	renderer.draw_mesh_instanced_handle(cached_mesh, vp, pair(0.7, 0.0))!
	// Binding 1 switches to a compute buffer, then to the frame's, then to the cull buffer.
	renderer.draw_mesh_instanced_gpu(particle_mesh, vp, particles, 64)!
	renderer.draw_mesh_instanced_indirect(indirect_mesh, vp, pair(-2.4, 2.0), commands)!
	renderer.draw_culled(cull_mesh, vp, cull)!
	renderer.draw_mesh_transparent(quad_mesh(white), placed(2.0, 0.0, 0.4), 0.5)!
	renderer.draw_custom_handle(mesh, placed(0.0, -1.0, 0.8), custom)!
	// Sprites bind their own instance stream at binding 1; the 2D batch then follows.
	renderer.draw_sprites(red, mesh, sprite_at(24, 24, 16))!
	renderer.draw_sprites_scene(purple, mesh, sprite_at(72, 30, 12))!
	draw_overlay(mut renderer)!
	renderer.end_view(mut tview)!
	pixels := tview.pixels()
	stats := renderer.stats()
	assert stats.draw_calls == 16, 'forward frame recorded ${stats.draw_calls} draws, want 16'
	forward := counts(pixels)
	check_pixels(pixels, forward, 'forward order', true)!

	// The same draws in exact reverse call order, so every block also records after the family that came
	// before it in the forward frame. The textured lit pair is mirrored too, so set 0 being bound per draw
	// is proved in both orders rather than only forward.
	tview.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut tview)!
	draw_overlay(mut renderer)!
	renderer.draw_sprites_scene(purple, mesh, sprite_at(72, 30, 12))!
	renderer.draw_sprites(red, mesh, sprite_at(24, 24, 16))!
	renderer.draw_custom_handle(mesh, placed(0.0, -1.0, 0.8), custom)!
	renderer.draw_mesh_transparent(quad_mesh(white), placed(2.0, 0.0, 0.4), 0.5)!
	renderer.draw_culled(cull_mesh, vp, cull)!
	renderer.draw_mesh_instanced_indirect(indirect_mesh, vp, pair(-2.4, 2.0), commands)!
	renderer.draw_mesh_instanced_gpu(particle_mesh, vp, particles, 64)!
	renderer.draw_mesh_instanced_handle(cached_mesh, vp, pair(0.7, 0.0))!
	renderer.draw_mesh_handle(mesh, placed(-0.7, 0.0, 0.4))!
	renderer.draw_mesh_instanced(quad_mesh([f32(0.6), 1, 0, 1]!), vp, pair(-2.0, 0.0))!
	renderer.draw_lit_instanced_handle(lit, vp, pair(2.0, 1.0))!
	renderer.draw_lit_handle_textured(lit, placed(-2.2, -1.0, 0.4), vp, blue)!
	renderer.draw_lit_handle_textured(lit, placed(-1.2, -1.0, 0.4), vp, red)!
	renderer.draw_mesh(quad_mesh(white), placed(-0.7, 1.0, 0.4))!
	renderer.draw_pbr_handle(patch, placed(-1.9, 0.9, 0.6), vp, material)!
	renderer.end_view(mut tview)!
	reverse := tview.pixels()
	reverse_stats := renderer.stats()
	assert reverse_stats.draw_calls == 16, 'reverse frame recorded ${reverse_stats.draw_calls} draws, want 16'
	check_pixels(reverse, counts(reverse), 'reverse order', true)!
	println('ok: ${stats.draw_calls} draws forward, ${reverse_stats.draw_calls} reversed, ${state_families} state families')
	println('ok: painted ${forward.painted}, red ${forward.red}, blue ${forward.blue}, cyan ${forward.cyan.count} at (${forward.cyan.x:.1f}, ${forward.cyan.y:.1f}), magenta ${forward.magenta.count} at (${forward.magenta.x:.1f}, ${forward.magenta.y:.1f}), yellow ${forward.yellow.count} at (${forward.yellow.x:.1f}, ${forward.yellow.y:.1f}), purple ${forward.purple.count} at (${forward.purple.x:.1f}, ${forward.purple.y:.1f}), lime ${forward.lime.count} at (${forward.lime.x:.1f}, ${forward.lime.y:.1f}), rose ${forward.rose.count} at (${forward.rose.x:.1f}, ${forward.rose.y:.1f})')
}

fn draw_overlay(mut r neomys.Renderer) ! {
	r.draw_rect(f32(width - overlay_px), f32(height - overlay_px), overlay_px, overlay_px, [
		f32(0),
		1,
		0,
		1,
	]!)!
}

// centred and away_from_centre are direction-agnostic: the camera's up sign is not part of what this
// test asserts, only that each blob sits where its own buffer puts it.
// Tolerances are fractions of the frame, so they mean the same thing at any resolution.
fn centred(b Blob) bool {
	return math.abs(b.x - f32(width) / 2) < f32(width) * 0.12
		&& math.abs(b.y - f32(height) / 2) < f32(height) * 0.2
}

fn away_from_centre(b Blob) bool {
	return math.abs(b.x - f32(width) / 2) > f32(width) * 0.3
		|| math.abs(b.y - f32(height) / 2) > f32(height) * 0.3
}

fn at(b Blob, x f32, y f32) bool {
	return math.abs(b.x - x) < f32(width) * 0.04 && math.abs(b.y - y) < f32(height) * 0.04
}

struct Region {
	x0 int
	y0 int
	x1 int
	y1 int
}

// count_in counts one colour class inside a box. The legacy and cached instance pairs are pinned to
// their own footprints, so a wrong instance buffer moves them out of the box even if the same class
// also appears elsewhere in the frame.
fn count_in(pixels []u8, region Region, classifies fn (u8, u8, u8) bool) int {
	mut count := 0
	for y in region.y0 .. region.y1 {
		for x in region.x0 .. region.x1 {
			i := (y * width + x) * 4
			if classifies(pixels[i], pixels[i + 1], pixels[i + 2]) {
				count++
			}
		}
	}
	return count
}

fn check_pixels(pixels []u8, c Counts, label string, textured bool) ! {
	assert pixels.len == width * height * 4, '${label} capture is ${pixels.len} bytes, not RGBA8 ${width}x${height}'
	overlay := ((height - overlay_px / 2) * width + (width - overlay_px / 2)) * 4
	assert pixels[overlay + 1] > 200 && pixels[overlay] < 40, '${label} overlay rect is (${pixels[overlay]}, ${pixels[overlay + 1]}, ${pixels[overlay + 2]}), not green'
	frame_pixels := width * height
	assert c.painted > frame_pixels / 4, '${label}: only ${c.painted} of ${frame_pixels} pixels were painted'
	if textured {
		assert c.red > frame_pixels / 100, '${label}: the red-textured lit draw painted ${c.red} red pixels'
		assert c.blue > frame_pixels / 100, '${label}: the blue-textured lit draw painted ${c.blue} blue pixels, so set 0 is bound per draw'
	}
	check_blobs(pixels, c, label)!
}

// check_blobs locates each GPU-produced instance source by colour. A block that inherited another
// valid instance buffer still paints its own colour, but at the other buffer's transforms, so the
// colour's centroid moves: the particle ring is centred, the indirect pair sits top-left and the
// culled instance bottom-right. Distances are from the frame centre, so they hold either way up.
fn check_blobs(pixels []u8, c Counts, label string) ! {
	assert c.cyan.count > width * height / 200, '${label}: the GPU-instanced draw painted ${c.cyan.count} cyan pixels'
	assert centred(c.cyan), '${label}: the particle ring is centred at (${c.cyan.x:.1f}, ${c.cyan.y:.1f}), not near the middle - it may be reading a staler instance buffer'
	assert c.magenta.count > width * height / 300, '${label}: the indirect draw painted ${c.magenta.count} magenta pixels'
	assert away_from_centre(c.magenta), '${label}: the indirect pair is at (${c.magenta.x:.1f}, ${c.magenta.y:.1f}), near the middle - it may be reading the particle buffer'
	assert c.yellow.count > width * height / 150, '${label}: the culled draw painted ${c.yellow.count} yellow pixels'
	assert away_from_centre(c.yellow), '${label}: the culled instance is at (${c.yellow.x:.1f}, ${c.yellow.y:.1f}), near the middle - it may be reading the frame stream'
	assert c.purple.count > width * height / 60, '${label}: the scene sprite painted ${c.purple.count} purple pixels'
	assert at(c.purple, 72, 30), '${label}: the scene sprite is at (${c.purple.x:.1f}, ${c.purple.y:.1f}), not at its own placement - it may be reading a staler instance buffer'
	// The two pairs the eye cannot separate by hue alone: each is pinned to its own footprint instead.
	lime := count_in(pixels, Region{
		x0: 6
		y0: 52
		x1: 50
		y1: 68
	}, is_lime)
	assert lime > width * height / 300, '${label}: the legacy instanced pair painted ${lime} lime pixels in its footprint'
	rose := count_in(pixels, Region{
		x0: 80
		y0: 52
		x1: 116
		y1: 68
	}, is_rose)
	assert rose > width * height / 300, '${label}: the cached instanced pair painted ${rose} rose pixels in its footprint'
}
