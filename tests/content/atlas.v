module main

import assets
import gfx
import neomys.mathx
import neomys
import neomys.font as nfont
import os

// Two particle masks go through the atlas and into one 2D draw. The test checks the packed regions,
// the missing-name path, and that each region samples its own image: the star and spark centres are
// bright and different colours.
const width = 128
const height = 64

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn image_path(file string) string {
	return os.join_path(os.dir(os.dir(os.dir(os.dir(os.dir(os.abs_path(@FILE)))))), 'examples',
		'particles', 'assets', file)
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	i := (y * width + x) * 4
	return [pixels[i], pixels[i + 1], pixels[i + 2]]!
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
	mut font := nfont.create_bitmap_font(mut renderer)!
	defer {
		renderer.destroy_texture(mut font.texture) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	mut d := gfx.new(renderer, font, mathx.vec2(width, height))
	mut atlas := assets.load(mut d, [
		assets.ImageSpec{
			name: 'star'
			path: image_path('star_04_a.png')
		},
		assets.ImageSpec{
			name: 'spark'
			path: image_path('spark_02_a.png')
		},
	], assets.Options{
		page_size: 2048
		padding:   2
		mipmaps:   false
	})!
	defer {
		atlas.destroy(mut d)
	}
	if !atlas.has('star') || !atlas.has('spark') {
		return error('atlas lost a manifest name')
	}
	if atlas.has('missing') {
		return error('atlas reported a name that was never packed')
	}
	star := atlas.region('star')
	spark := atlas.region('spark')
	if star.u1 <= star.u0 || star.v1 <= star.v0 || spark.u1 <= spark.u0 || spark.v1 <= spark.v0 {
		return error('atlas returned an empty region: star ${star}, spark ${spark}')
	}
	if star.u1 > 1.0 || star.v1 > 1.0 || spark.u1 > 1.0 || spark.v1 > 1.0 {
		return error('atlas region is outside the page: star ${star}, spark ${spark}')
	}
	page_width, page_height := atlas.page()
	if page_width != 2048 || page_height <= 0 {
		return error('atlas page is ${page_width}x${page_height}')
	}

	renderer.begin_view(mut view)!
	d.textured_quads(atlas.texture(), [
		gfx.TexturedQuad{
			x:      32.0
			y:      32.0
			width:  64.0
			height: 64.0
			uv:     star.uv()
		},
		gfx.TexturedQuad{
			x:      96.0
			y:      32.0
			width:  64.0
			height: 64.0
			uv:     spark.uv()
		},
	], .alpha)!
	renderer.end_view(mut view)!
	pixels := view.pixels()
	left := pixel(pixels, 32, 32)
	right := pixel(pixels, 96, 32)
	if int(left[0]) + int(left[1]) + int(left[2]) < 30 {
		return error('star region sampled an empty pixel: rgb ${left}')
	}
	if int(right[0]) + int(right[1]) + int(right[2]) < 30 {
		return error('spark region sampled an empty pixel: rgb ${right}')
	}
	if left == right {
		return error('both regions sampled the same image: rgb ${left}')
	}
	println('ok: atlas packed 2 regions; star rgb ${left}, spark rgb ${right}; missing name rejected')
}
