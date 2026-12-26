module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Indirect instancing: the same 512-cube grid is split into four ranges, written as four
// VkDrawIndexedIndirectCommand records, and issued by one vkCmdDrawIndexedIndirect call.
// Build: v -o indirect_cubes indirect_cubes.v
// Run:   xvfb-run -a ./indirect_cubes          (or ./indirect_cubes N for N frames)

const grid = 8
const spacing = 0.36
const cube_scale = 0.26
const commands = 4

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut window := neomys.create_sdl_window('neomys indirect cubes', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	// The cube geometry is uploaded once and shared by all instances.
	mut cube := renderer.upload_mesh(neomys.cube_mesh())!
	defer {
		renderer.destroy_mesh(mut cube) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}

	mut limit := 0
	for arg in os.args[1..] {
		n := arg.int()
		if n > 0 {
			limit = n
		}
	}
	eye := [f32(2.6), 2.4, 4.6]!
	up := [f32(0.0), 1.0, 0.0]!
	origin := [f32(0.0), 0.0, 0.0]!
	half := f32(grid - 1) * 0.5
	last := f32(grid - 1)
	total := grid * grid * grid
	// Split the instances into equal ranges. Each indirect command below covers one range, and
	// first_instance points at that range inside the shared instance buffer.
	chunk := total / commands
	mut instances := []neomys.Instance{cap: total}
	for z in 0 .. grid {
		for y in 0 .. grid {
			for x in 0 .. grid {
				px := (f32(x) - half) * spacing
				py := (f32(y) - half) * spacing
				pz := (f32(z) - half) * spacing
				spin := f32(x + y * grid + z * grid * grid) * 0.03
				model := neomys.mat4_mul(neomys.mat4_translate(px, py, pz), neomys.mat4_mul(neomys.mat4_rotate_y(spin), neomys.mat4_mul(neomys.mat4_rotate_x(spin * 0.7),
					neomys.mat4_scale(cube_scale, cube_scale, cube_scale))))
				fx := f32(x) / last
				fy := f32(y) / last
				fz := f32(z) / last
				tint := [f32(0.56) + 0.44 * (0.35 + 0.65 * fy), f32(0.64) + 0.36 * (0.35 + 0.65 * fz),
					f32(0.76) + 0.24 * (0.35 + 0.65 * fx), 1.0]!
				instances << neomys.Instance{
					transform: model
					tint:      tint
				}
			}
		}
	}
	// Indirect commands let the GPU read the draw arguments from memory. The four records differ
	// only in their instance range, so one call can draw all 512 cubes.
	mut indirect := []neomys.IndirectCommand{cap: commands}
	for i in 0 .. commands {
		count := if i == commands - 1 { total - chunk * (commands - 1) } else { chunk }
		indirect << neomys.IndirectCommand{
			index_count:    36
			instance_count: u32(count)
			first_index:    0
			vertex_offset:  0
			first_instance: u32(i * chunk)
		}
	}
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
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := neomys.mat4_perspective(f32(math.radians(55)), aspect, 0.1, 100.0)
		view := neomys.mat4_look_at(eye, origin, up)
		frame_view.clear = [f32(0.03), 0.042, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		// One call submits every indirect record; the renderer uploads the records with the frame
		// instances and issues a single indexed-indirect draw.
		renderer.draw_mesh_instanced_indirect(cube, neomys.mat4_mul(projection, view), instances,
			indirect)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		if frame == 0 {
			stats := renderer.stats()
			println('draws=${stats.draw_calls} command_records=${commands} instances=${stats.instance_count}')
		}
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} indirect frames, ${total} instances in one indirect call')
}

fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	renderer.draw_rect(20, 18, 560, 94, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(20, 18, 96, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(122, 18, 438, 3, [f32(0.42), 0.80, 1.0, 0.9])!
	font.draw_text(mut renderer, 34, 32, 3.8, 'INDIRECT CUBES', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 34, 72, 2.3, '512 CUBES · FOUR COMMAND RECORDS', [
		f32(0.76),
		0.84,
		0.96,
		1.0,
	])!
}
