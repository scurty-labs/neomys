module main

import neomys

// Sprite batching semantics in the LDR overlay path, which `pixels.v` (two instances, one draw) and
// `state_mix` (one instance per pass) do not reach.
//
// Frame 1 samples a 2x2 atlas with one cell per sprite: every instance selects a different uv rectangle,
// so a wrong uv attribute offset, stride or attribute count shows up as the wrong cell (or a
// checkerboard) instead of a validation message.
//
// Frame 2 records three sprite draws into the same pass with different textures. Each draw appends to one
// shared instance stream, so a `first_instance` that restarts at zero paints draw 2 at draw 1's
// transforms, and a descriptor that is not rebound per draw paints draw 2 in draw 1's colour.
const width = 160
const height = 120
const sprite_size = f32(12)

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

struct AtlasCell {
	rect [4]f32
	rgb  [3]u8
}

// atlas_cells is both the selection table and the texture's source, so a cell's colour and its rectangle
// cannot drift apart. The 2x2 texture is laid out row-major from the first byte.
fn atlas_cells() []AtlasCell {
	return [
		AtlasCell{[f32(0.0), 0.0, 0.5, 0.5]!, rgb(255, 0, 0)},
		AtlasCell{[f32(0.5), 0.0, 1.0, 0.5]!, rgb(0, 255, 0)},
		AtlasCell{[f32(0.0), 0.5, 0.5, 1.0]!, rgb(0, 0, 255)},
		AtlasCell{[f32(0.5), 0.5, 1.0, 1.0]!, rgb(255, 255, 255)},
	]
}

fn atlas_rgba(cells []AtlasCell) []u8 {
	mut rgba := []u8{cap: cells.len * 4}
	for cell in cells {
		rgba << cell.rgb[0]
		rgba << cell.rgb[1]
		rgba << cell.rgb[2]
		rgba << 255
	}
	return rgba
}

// sprite_quad is the unit quad the sprite pipeline expects: +-1 around the origin with UV 0..1, so the
// instance transform's scale is the sprite's half-extent.
fn sprite_quad() neomys.Mesh {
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

fn rgb(r u8, g u8, b u8) [3]u8 {
	return [r, g, b]!
}

fn sprite_at(x f32, y f32) neomys.SpriteInstance {
	return sprite_at_uv(x, y, [f32(0), 0, 1, 1]!)
}

fn sprite_at_uv(x f32, y f32, uv [4]f32) neomys.SpriteInstance {
	return neomys.SpriteInstance{
		transform: neomys.mat4_mul(neomys.mat4_translate(x, y, f32(0)), neomys.mat4_scale(sprite_size,
			sprite_size, 1))
		tint:      [f32(1), 1, 1, 1]!
		uv:        uv
	}
}

fn solid_texture(mut renderer neomys.Renderer, colour [3]u8) !neomys.Texture {
	return renderer.create_texture(1, 1, [colour[0], colour[1], colour[2], 255])
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	index := (y * width + x) * 4
	return [pixels[index], pixels[index + 1], pixels[index + 2]]!
}

fn near(got u8, want u8) bool {
	diff := int(got) - int(want)
	return diff < 60 && diff > -60
}

fn expect_colour(pixels []u8, x int, y int, want [3]u8, label string) ! {
	got := pixel(pixels, x, y)
	if !near(got[0], want[0]) || !near(got[1], want[1]) || !near(got[2], want[2]) {
		return error('${label}: (${x}, ${y}) is (${got[0]}, ${got[1]}, ${got[2]}), want (${want[0]}, ${want[1]}, ${want[2]})')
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
	mut view := renderer.create_target_view(target, neomys.ViewDesc{})!
	cells := atlas_cells()
	mut atlas := renderer.create_texture_with_options(2, 2, atlas_rgba(cells), neomys.TextureOptions{
		filter: .nearest
	})!
	defer {
		renderer.destroy_texture(mut atlas) or {}
	}
	mut red := solid_texture(mut renderer, rgb(255, 0, 0))!
	defer {
		renderer.destroy_texture(mut red) or {}
	}
	mut green := solid_texture(mut renderer, rgb(0, 255, 0))!
	defer {
		renderer.destroy_texture(mut green) or {}
	}
	mut blue := solid_texture(mut renderer, rgb(0, 0, 255))!
	defer {
		renderer.destroy_texture(mut blue) or {}
	}
	mut quad := renderer.upload_mesh(sprite_quad())!
	defer {
		renderer.destroy_mesh(mut quad) or {}
	}

	// Frame 1: one draw, four instances, each on a different atlas cell.
	mut sprites := []neomys.SpriteInstance{cap: cells.len}
	for i, cell in cells {
		sprites << sprite_at_uv(f32(30 + i * 30), 60, cell.rect)
	}
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_sprites(atlas, quad, sprites)!
	renderer.end_view(mut view)!
	atlas_pixels := view.pixels()
	stats := renderer.stats()
	if stats.draw_calls != 1 || stats.instance_count != cells.len {
		return error('the atlas frame recorded ${stats.draw_calls} draws and ${stats.instance_count} instances, want 1 and ${cells.len}')
	}
	for i, cell in cells {
		x := f32(30 + i * 30)
		// Two points inside the same cell: a full-0..1 uv regression turns the sprite into the whole
		// 2x2 atlas, so one of the two samples lands on another cell.
		expect_colour(atlas_pixels, int(x - sprite_size * 0.5), int(60 - sprite_size * 0.5), cell.rgb,
			'atlas cell ${i} lower sample')!
		expect_colour(atlas_pixels, int(x + sprite_size * 0.5), int(60 + sprite_size * 0.5), cell.rgb,
			'atlas cell ${i} upper sample')!
	}
	println('ok: four atlas cells sampled through per-instance uv rects')

	// Frame 2: three draws into one pass. Draw 2 must start where draw 1 stopped in the shared instance
	// stream and bind its own texture; draw 3 carries two instances at their own offset.
	view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
	renderer.begin_view(mut view)!
	renderer.draw_sprites(red, quad, [sprite_at(40, 40)])!
	renderer.draw_sprites(green, quad, [sprite_at(100, 40)])!
	renderer.draw_sprites(blue, quad, [sprite_at(40, 90), sprite_at(100, 90)])!
	renderer.end_view(mut view)!
	batch_pixels := view.pixels()
	batch_stats := renderer.stats()
	if batch_stats.draw_calls != 3 || batch_stats.instance_count != 4 {
		return error('the batch frame recorded ${batch_stats.draw_calls} draws and ${batch_stats.instance_count} instances, want 3 and 4')
	}
	expect_colour(batch_pixels, 40, 40, rgb(255, 0, 0), 'first batch')!
	expect_colour(batch_pixels, 100, 40, rgb(0, 255, 0), 'second batch')!
	expect_colour(batch_pixels, 40, 90, rgb(0, 0, 255), 'third batch first instance')!
	expect_colour(batch_pixels, 100, 90, rgb(0, 0, 255), 'third batch second instance')!
	println('ok: three sprite draws in one pass kept their own instances and textures')
	println('ok: 1 draw / 4 instances for the atlas, 3 draws / 4 instances for the batches')
}
