module main

import math
import neomys
import os

const width = 240
const height = 180

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }
	mut target := renderer.create_render_target(width, height)!
	defer { renderer.destroy_render_target(mut target) or {} }
	mut tview := renderer.create_target_view(target, neomys.ViewDesc{})!
	mut floor := renderer.upload_lit_mesh(plane())!
	defer { renderer.destroy_lit_mesh(mut floor) or {} }
	mut cube := renderer.upload_lit_mesh(neomys.cube_lit_mesh())!
	defer { renderer.destroy_lit_mesh(mut cube) or {} }
	mut white := renderer.create_texture(1, 1, [u8(255), 255, 255, 255])!
	defer { renderer.destroy_texture(mut white) or {} }
	mut fullscreen := renderer.upload_mesh(neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-1.0), -1.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(3.0), -1.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(2.0), 0.0]!
			},
			neomys.Vertex{
				pos:   [f32(-1.0), 3.0, 0.0]!
				color: [f32(1.0), 1.0, 1.0, 1.0]!
				uv:    [f32(0.0), 2.0]!
			},
		]
		indices:  [u32(0), 1, 2]
	})!
	defer { renderer.destroy_mesh(mut fullscreen) or {} }
	mut ssao_pipeline := renderer.create_ssao_pipeline(target)!
	defer { renderer.destroy_custom_pipeline(mut ssao_pipeline) or {} }

	tview.set_ambient([f32(0.24), 0.26, 0.3]!)
	tview.set_lights([neomys.directional_light([f32(-0.5), -0.8, -0.35]!, [
		f32(1.0),
		0.95,
		0.85,
	]!, 1.0)])!
	tview.set_alpha_cutoff(0)!
	tview.set_fog([f32(0.0), 0.0, 0.0]!, 0.0, 0.0)!

	eye := [f32(3.2), 2.8, 4.2]!
	target_point := [f32(0.0), 0.55, 0.0]!
	up := [f32(0.0), 1.0, 0.0]!
	fov := f32(math.radians(50))
	aspect := f32(width) / f32(height)
	projection := neomys.mat4_perspective(fov, aspect, 0.1, 60.0)
	view := neomys.mat4_look_at(eye, target_point, up)
	vp := neomys.mat4_mul(projection, view)
	tview.clear = [f32(0.55), 0.68, 0.82, 1.0]!
	renderer.begin_view(mut tview)!
	renderer.draw_lit_handle_textured(floor, neomys.mat4_identity(), vp, white)!
	renderer.draw_lit_handle_textured(cube, neomys.mat4_translate(0, 0.5, 0), vp, white)!
	renderer.end_view(mut tview)!
	baseline := tview.pixels()

	tan_half := f32(math.tan(f64(fov) * 0.5))
	ssao := renderer.apply_ssao(mut target, fullscreen, ssao_pipeline, neomys.SsaoSettings{
		radius:    0.55
		bias:      0.025
		intensity: 1.0
	}, tan_half, aspect, 0.1, 60.0)!

	write_ppm('/tmp/neomys_ssao_before.ppm', baseline)
	write_ppm('/tmp/neomys_ssao_after.ppm', ssao)
	mut darker := 0
	mut unchanged := 0
	mut total_before := u64(0)
	mut total_after := u64(0)
	for i in 0 .. width * height {
		index := i * 4
		before := int(baseline[index]) + int(baseline[index + 1]) + int(baseline[index + 2])
		after := int(ssao[index]) + int(ssao[index + 1]) + int(ssao[index + 2])
		total_before += u64(before)
		total_after += u64(after)
		if after < before - 6 {
			darker++
		}
		if after > before - 3 {
			unchanged++
		}
	}
	if darker < 80 {
		return error('SSAO did not darken enough pixels: ${darker}')
	}
	if unchanged < width * height / 3 {
		return error('SSAO darkened too much of the image: ${unchanged} unchanged')
	}
	if total_after >= total_before {
		return error('SSAO did not reduce total brightness')
	}

	// record_ssao leaves the result in the target instead of reading it back: re-render the scene,
	// record, then read the target through a colour-loading post view to prove it was composited.
	renderer.begin_view(mut tview)!
	renderer.draw_lit_handle_textured(floor, neomys.mat4_identity(), vp, white)!
	renderer.draw_lit_handle_textured(cube, neomys.mat4_translate(0, 0.5, 0), vp, white)!
	renderer.end_view(mut tview)!
	recorded_baseline := tview.pixels()
	renderer.record_ssao(mut target, fullscreen, ssao_pipeline, neomys.SsaoSettings{
		radius:    0.55
		bias:      0.025
		intensity: 1.0
	}, tan_half, aspect, 0.1, 60.0)!
	mut recorded := renderer.create_target_post_view(target)!
	renderer.begin_view(mut recorded)!
	renderer.end_view(mut recorded)!
	recorded_pixels := recorded.pixels()
	if recorded_pixels.len != recorded_baseline.len {
		return error('record_ssao readback is ${recorded_pixels.len} bytes')
	}
	mut recorded_darker := 0
	for i in 0 .. width * height {
		index := i * 4
		before := int(recorded_baseline[index]) + int(recorded_baseline[index + 1]) +
			int(recorded_baseline[index + 2])
		after := int(recorded_pixels[index]) + int(recorded_pixels[index + 1]) +
			int(recorded_pixels[index + 2])
		if after < before - 6 {
			recorded_darker++
		}
	}
	if recorded_darker < 80 {
		return error('record_ssao did not darken enough pixels: ${recorded_darker}')
	}
	println('ok: depth SSAO darkened ${darker} pixels, record_ssao ${recorded_darker}; images in /tmp/neomys_ssao_before.ppm and /tmp/neomys_ssao_after.ppm')
}

fn plane() neomys.LitMesh {
	white := [f32(0.62), 0.64, 0.60, 1.0]!
	return neomys.LitMesh{
		vertices: [
			neomys.LitVertex{
				pos:    [f32(-8.0), 0.0, -8.0]!
				color:  white
				uv:     [f32(0.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(-8.0), 0.0, 8.0]!
				color:  white
				uv:     [f32(0.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(8.0), 0.0, 8.0]!
				color:  white
				uv:     [f32(1.0), 1.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
			neomys.LitVertex{
				pos:    [f32(8.0), 0.0, -8.0]!
				color:  white
				uv:     [f32(1.0), 0.0]!
				normal: [f32(0.0), 1.0, 0.0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn write_ppm(path string, pixels []u8) {
	mut data := 'P6\n${width} ${height}\n255\n'.bytes()
	for i in 0 .. width * height {
		data << pixels[i * 4]
		data << pixels[i * 4 + 1]
		data << pixels[i * 4 + 2]
	}
	os.write_file(path, data.bytestr()) or {}
}
