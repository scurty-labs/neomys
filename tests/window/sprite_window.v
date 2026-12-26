module main

import math
import neomys

// Window HDR path: `draw_sprites_scene` must be resolved through exposure and the post chain like the
// rest of the scene, while `draw_sprites` keeps its literal colour in the overlay pass. Every frame draws
// both, so comparing the two regions proves which pass each landed in without any absolute colour value:
// exposure, bloom, radial smear and the shockwave ring must all reach the scene sprite and none of them
// may touch the overlay sprite. A final frame clips the scene sprite against the left edge.
const width = 160
const height = 120
const scene_size = f32(24)
const overlay_size = f32(12)
const scene_x = f32(48)
const scene_y = f32(48)
const overlay_x = f32(140)
const overlay_y = f32(100)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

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

fn quad_mesh() neomys.Mesh {
	mut vertices := []neomys.Vertex{cap: 4}
	for corner in [[f32(-1), -1], [1, -1], [1, 1], [-1, 1]] {
		vertices << neomys.Vertex{
			pos:   [corner[0], corner[1], f32(0)]!
			color: [f32(1), 1, 1, 1]!
			uv:    [corner[0] * 0.5 + 0.5, corner[1] * 0.5 + 0.5]!
		}
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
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

struct Region {
	x0 int
	y0 int
	x1 int
	y1 int
}

fn region(x0 f32, y0 f32, x1 f32, y1 f32) Region {
	return Region{
		x0: int(x0)
		y0: int(y0)
		x1: int(x1)
		y1: int(y1)
	}
}

// inner samples the middle of a sprite. Every other box in this test is built from the same centre and
// half-extent, so moving or resizing a sprite moves its sample boxes with it.
fn inner(cx f32, cy f32, half f32) Region {
	return region(cx - half * 0.8, cy - half * 0.8, cx + half * 0.8, cy + half * 0.8)
}

// radius_from_centre is the sprite's distance from the blast in the post chain's uv units, where x is
// aspect-corrected. The shockwave ring is placed at that radius so its band crosses the sprite's centre
// line.
fn radius_from_centre(centre [2]f32, cx f32, cy f32) f32 {
	dx := (centre[0] - cx / f32(width)) * (f32(width) / f32(height))
	dy := centre[1] - cy / f32(height)
	return f32(math.sqrt(f64(dx * dx + dy * dy)))
}

fn mean(pixels []u8, region Region) f32 {
	mut total := 0
	mut count := 0
	for y in region.y0 .. region.y1 {
		for x in region.x0 .. region.x1 {
			i := (y * width + x) * 4
			total += int(pixels[i]) + int(pixels[i + 1]) + int(pixels[i + 2])
			count += 3
		}
	}
	return f32(total) / f32(count)
}

fn exceeds(a u8, b u8, threshold int) bool {
	return int(a) > int(b) + threshold || int(b) > int(a) + threshold
}

fn changed_count(pixels []u8, other []u8, region Region, threshold int) int {
	mut changed := 0
	for y in region.y0 .. region.y1 {
		for x in region.x0 .. region.x1 {
			i := (y * width + x) * 4
			if exceeds(pixels[i], other[i], threshold)
				|| exceeds(pixels[i + 1], other[i + 1], threshold)
				|| exceeds(pixels[i + 2], other[i + 2], threshold) {
				changed++
			}
		}
	}
	return changed
}

fn run() ! {
	mut window := neomys.create_window('neomys sprite window', width, height) or {
		if err.msg().starts_with('no X display') {
			println('no X display (run under xvfb-run)')
			return
		}
		return err
	}
	mut renderer := neomys.create_renderer_with_options(window, neomys.RendererOptions{
		pbr: true
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut scene_texture := renderer.create_texture(8, 8, solid(255, 255, 255))!
	defer {
		renderer.destroy_texture(mut scene_texture) or {}
	}
	mut overlay_texture := renderer.create_texture(8, 8, solid(0, 255, 0))!
	defer {
		renderer.destroy_texture(mut overlay_texture) or {}
	}
	mut quad := renderer.upload_mesh(quad_mesh())!
	defer {
		renderer.destroy_mesh(mut quad) or {}
	}

	// size is the half-extent of the unit quad, so the scene sprite covers centre +- scene_size.
	left := scene_x - scene_size
	right := scene_x + scene_size
	top := scene_y - scene_size
	bottom := scene_y + scene_size
	scene_region := inner(scene_x, scene_y, scene_size)
	overlay_region := inner(overlay_x, overlay_y, overlay_size)
	// Each effect lands in a different place relative to the quad: bloom spills above it, the radial
	// smear drags it outward into the band left of it; the ring displaces the whole sprite but a flat white
	// quad only shows a change where its edge moves.
	halo_region := region(left, top - 20, right, top - 4)
	left_band := region(left - 10, top + 4, left - 1, bottom - 4)
	edges := region(left - 4, top - 4, right + 4, bottom + 4)
	blast := [f32(0.5), 0.5]!
	ring := radius_from_centre(blast, scene_x, scene_y)

	neutral := draw(mut renderer, scene_texture, overlay_texture, quad, 0.0,
		neomys.PostFxSettings{}, scene_x)!
	// ev100 is an EV offset: +2 is two stops darker.
	exposed := draw(mut renderer, scene_texture, overlay_texture, quad, 2.0,
		neomys.PostFxSettings{}, scene_x)!
	bloomed := draw(mut renderer, scene_texture, overlay_texture, quad, 0.0,
		neomys.PostFxSettings{
			bloom:     2.0
			threshold: 0.0
		}, scene_x)!
	radial := draw(mut renderer, scene_texture, overlay_texture, quad, 0.0,
		neomys.PostFxSettings{
			radial: 0.6
			center: blast
		}, scene_x)!
	distorted := draw(mut renderer, scene_texture, overlay_texture, quad, 0.0,
		neomys.PostFxSettings{
			distort:     0.6
			center:      blast
			ring_radius: ring
			ring_width:  ring * 0.5
		}, scene_x)!
	// Clipped: the sprite's centre sits 40% of its half-extent inside the frame, so its left part is
	// off-screen and the visible right edge lands at centre + scene_size.
	clip_x := scene_size * 0.4
	clipped := draw(mut renderer, scene_texture, overlay_texture, quad, 0.0,
		neomys.PostFxSettings{}, clip_x)!
	visible_end := clip_x + scene_size
	clipped_edge := region(0, top + 4, visible_end - 4, bottom - 4)
	first_column := region(0, top + 4, 3, bottom - 4)
	// The column containing the real boundary: a sprite drawn smaller than requested stops short of it,
	// while a sprite shifted fully on-screen is caught by first_column/past_clip instead.
	edge_column := region(visible_end - 0.5, top + 4, visible_end + 0.5, bottom - 4)
	past_clip := region(visible_end + 1, top + 4, visible_end + 48, bottom - 4)

	scene := mean(neutral, scene_region)
	overlay := mean(neutral, overlay_region)
	neutral_halo := mean(neutral, halo_region)
	neutral_band := mean(neutral, left_band)
	clipped_mean := mean(clipped, clipped_edge)
	first_mean := mean(clipped, first_column)
	column_mean := mean(clipped, edge_column)
	past_mean := mean(clipped, past_clip)
	if scene < 20 || overlay < 20 {
		return error('sprites did not draw: scene ${scene:.1f}, overlay ${overlay:.1f}')
	}
	if neutral_halo > scene * 0.2 {
		return error('the neutral frame already has light beside the scene sprite: halo ${neutral_halo:.1f}, scene ${scene:.1f}')
	}
	// Exposure is applied by the resolve, which runs after the scene pass: a scene sprite darkens, an
	// overlay sprite drawn after the resolve does not change by a single byte.
	darker := mean(exposed, scene_region)
	if darker > scene * 0.7 {
		return error('exposure did not darken the scene sprite: ${scene:.1f} -> ${darker:.1f}')
	}
	check_overlay_literal(neutral, exposed, overlay_region, 'exposure')!
	// The post chain is carried by the same resolve pass, so a bright scene sprite blooms into pixels
	// beside its own quad; the overlay sprite never does.
	halo := mean(bloomed, halo_region)
	if halo < neutral_halo + 1.5 {
		return error('bloom did not raise the halo beside the scene sprite: ${halo:.1f}')
	}
	check_overlay_literal(neutral, bloomed, overlay_region, 'bloom')!
	// The smear samples toward the blast, so the sprite drags outward: the band just left of it, black in
	// the neutral frame, picks up its light.
	spread := mean(radial, left_band)
	if spread < neutral_band + 10.0 {
		return error('radial did not smear the scene sprite outward: band ${neutral_band:.1f} -> ${spread:.1f}')
	}
	check_overlay_literal(neutral, radial, overlay_region, 'radial')!
	// The ring warps by a few pixels; a flat white sprite changes only where the ring moves its edge, so
	// sample a box that includes the edges.
	shifted := changed_count(neutral, distorted, edges, 8)
	if shifted < 40 {
		return error('distort displaced only ${shifted} scene sprite pixels')
	}
	check_overlay_literal(neutral, distorted, overlay_region, 'distort')!

	// Clipped against the left edge: light reaches the first column (the sprite really crosses the edge),
	// and stops at its own visible boundary instead of smearing across the frame.
	if clipped_mean < 80 {
		return error('the clipped scene sprite did not paint: ${clipped_mean:.1f}')
	}
	if first_mean < 80 {
		return error('the clipped scene sprite stopped at the edge instead of crossing it: ${first_mean:.1f}')
	}
	if column_mean < 80 {
		return error('the clipped scene sprite stopped short of its own edge: ${column_mean:.1f}')
	}
	if past_mean > 4 {
		return error('the clipped scene sprite painted past its own edge: ${past_mean:.1f}')
	}
	check_overlay_literal(neutral, clipped, overlay_region, 'clipping')!

	println('ok: window HDR scene sprites follow exposure, bloom, radial and distort; clipped sprites stay in frame')
	println('ok: radial band ${neutral_band:.1f} -> ${spread:.1f}, distort moved ${shifted} edge pixels, clipped edge ${clipped_mean:.1f} and first column ${first_mean:.1f}, edge column ${column_mean:.1f}, past clip ${past_mean:.1f}')
}

fn check_overlay_literal(neutral []u8, frame []u8, box Region, effect string) ! {
	if changed_count(neutral, frame, box, 0) != 0 {
		return error('${effect} reached the overlay sprite')
	}
}

fn draw(mut renderer neomys.Renderer, scene_texture neomys.Texture, overlay_texture neomys.Texture,
	quad neomys.MeshHandle, ev100 f32, settings neomys.PostFxSettings, scene_at f32) ![]u8 {
	renderer.set_exposure(ev100)
	renderer.set_postfx(settings)
	mut view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	renderer.request_capture()!
	if !renderer.begin_view(mut view)! {
		return error('sprite frame did not start')
	}
	renderer.draw_sprites_scene(scene_texture, quad, sprite_at(scene_at, scene_y, scene_size))!
	renderer.draw_sprites(overlay_texture, quad, sprite_at(overlay_x, overlay_y, overlay_size))!
	renderer.end_view(mut view)!
	return renderer.capture()!
}
