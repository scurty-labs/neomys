module main

import assets
import gfx
import neomys.mathx
import neomys
import neomys.font as nfont
import os

// The manager packs from JSON, spills to a second page when one does not fit, caches handles and
// reloads a changed image. The draw checks that each page samples its own image, before and after
// the reload.
const width = 128
const height = 128

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn mask_path(file string) string {
	return os.join_path(os.dir(os.dir(os.dir(os.dir(os.dir(os.abs_path(@FILE)))))), 'examples',
		'particles', 'assets', file)
}

fn pixel(pixels []u8, x int, y int) [3]u8 {
	i := (y * width + x) * 4
	return [pixels[i], pixels[i + 1], pixels[i + 2]]!
}

// rejected reports whether a stale handle is refused by the manager.
fn rejected(m &assets.Manager, handle assets.Handle) bool {
	m.texture(handle) or { return true }
	return false
}

// missing reports whether get() returns none for the name.
fn missing(m &assets.Manager, name string) bool {
	m.get(name) or { return true }
	return false
}

// load_rejected reports whether the manifest fails to load.
fn load_rejected(mut d gfx.Draw, path string) bool {
	assets.load_manager(mut d, path) or { return true }
	return false
}

fn draw_quad(mut renderer neomys.Renderer, mut view neomys.View, mut d gfx.Draw,
	texture &gfx.Texture2D, uv [4]f32) ![]u8 {
	renderer.begin_view(mut view)!
	d.textured_quads(texture, [
		gfx.TexturedQuad{
			x:      32.0
			y:      32.0
			width:  64.0
			height: 64.0
			uv:     uv
		},
	], .alpha)!
	renderer.end_view(mut view)!
	return view.pixels()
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

	dir := os.join_path(os.temp_dir(), 'shrew_asset_manager_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	star_path := os.join_path(dir, 'star.png')
	spark_path := os.join_path(dir, 'spark.png')
	os.cp(mask_path('star_04_a.png'), star_path)!
	os.cp(mask_path('spark_02_a.png'), spark_path)!
	manifest := os.join_path(dir, 'assets.json')
	os.write_file(manifest, '{
  "page_size": 1024,
  		"padding": 2,
		"mipmaps": false,
		"filter": "linear",
		"images": [
    {"name": "star", "path": "star.png"},
    {"name": "spark", "path": "spark.png"}
  ]
}
')!

	mut manager := assets.load_manager(mut d, manifest)!
	defer {
		manager.destroy(mut d)
	}
	if manager.page_count() != 2 {
		return error('manager used ${manager.page_count()} pages, want 2 for two 512 images on a 1024 page')
	}
	star := manager.get('star') or { return error('manager lost star') }
	spark := manager.get('spark') or { return error('manager lost spark') }
	if star.page == spark.page {
		return error('both images share page ${star.page}; the packer did not spill')
	}
	if !missing(manager, 'missing') {
		return error('manager returned a name that is not in the manifest')
	}
	star_texture := manager.texture(star)!
	spark_texture := manager.texture(spark)!
	if star_texture.filter != .linear || spark_texture.filter != .linear {
		return error('the default manifest did not use linear filtering')
	}
	// TexturedQuad x/y is the quad centre, so the quad at (32,32) samples its centre there.
	before_star := pixel(draw_quad(mut renderer, mut view, mut d, star_texture, star.uv())!,
		32, 32)
	before_spark := pixel(draw_quad(mut renderer, mut view, mut d, spark_texture, spark.uv())!,
		32, 32)
	if int(before_star[0]) + int(before_star[1]) + int(before_star[2]) < 30 {
		return error('star page sampled an empty pixel: rgb ${before_star}')
	}
	if before_star == before_spark {
		return error('both pages sampled the same image')
	}

	// A bad manifest is an error, not a half-loaded manager.
	bad := os.join_path(dir, 'bad.json')
	os.write_file(bad, '{
  "page_size": 1024,
  "images": [
    {"name": "same", "path": "star.png"},
    {"name": "same", "path": "spark.png"}
  ]
}
')!
	if !load_rejected(mut d, bad) {
		return error('duplicate image names were accepted')
	}
	if !load_rejected(mut d, os.join_path(dir, 'missing.json')) {
		return error('a missing manifest was accepted')
	}
	big := os.join_path(dir, 'big.json')
	os.write_file(big, '{
  "page_size": 256,
  "images": [
    {"name": "star", "path": "star.png"}
  ]
}
')!
	if !load_rejected(mut d, big) {
		return error('an image larger than the page was accepted')
	}

	// Nearest is a manifest choice too; check that it reaches the page texture.
	nearest_manifest := os.join_path(dir, 'nearest.json')
	os.write_file(nearest_manifest, '{
  "page_size": 1024,
  "mipmaps": false,
  "filter": "nearest",
  "images": [
    {"name": "star", "path": "star.png"},
    {"name": "spark", "path": "spark.png"}
  ]
}
')!
	mut nearest := assets.load_manager(mut d, nearest_manifest)!
	defer {
		nearest.destroy(mut d)
	}
	near_star := nearest.get('star') or { return error('nearest manager lost star') }
	if nearest.texture(near_star)!.filter != .nearest {
		return error('nearest manifest did not produce a nearest page')
	}

	// Swap the star file for the spark image: the size changes, so the next check reloads.
	os.cp(spark_path, star_path)!
	if !manager.reload_if_changed(mut d)! {
		return error('changed star.png did not trigger a reload')
	}
	if manager.generation() != 2 {
		return error('reload left generation at ${manager.generation()}')
	}
	if !rejected(manager, star) {
		return error('a handle from before the reload was accepted')
	}
	fresh := manager.get('star') or { return error('manager lost star after reload') }
	after_star := pixel(draw_quad(mut renderer, mut view, mut d, manager.texture(fresh)!,
		fresh.uv())!, 32, 32)
	if after_star == before_star {
		return error('the star page did not change after the file swap')
	}
	if int(after_star[0]) + int(after_star[1]) + int(after_star[2]) < 30 {
		return error('reloaded star page sampled an empty pixel: rgb ${after_star}')
	}
	println('ok: manager packed 2 pages from JSON; star rgb ${before_star}, spark rgb ${before_spark}; linear and nearest filters; reloaded star rgb ${after_star}; stale handle rejected')
}
