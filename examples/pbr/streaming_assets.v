module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Streaming assets: a 10x6 grid of cubes whose textures are queued as CPU data and uploaded a few tens
// of kilobytes at a time. Frames keep presenting while the bytes trickle in, and each tile switches
// from the placeholder to its streamed texture on the frame its transfer fence signals.
//
// The HUD reports queue depth, in-flight jobs, bytes staged and the transfer slots in use. Raise the
// budget (or shrink the textures) to watch the grid fill faster.
// Build: v -o streaming_assets streaming_assets.v
// Run:   xvfb-run -a ./streaming_assets           (or ./streaming_assets N for N frames)

const tile_columns = 10
const tile_rows = 6
const tile_count = tile_columns * tile_rows
const tile_size = 128
const bytes_per_tick = u64(80 * 1024)

const palette = [
	[255, 92, 76]!,
	[255, 168, 62]!,
	[122, 220, 116]!,
	[72, 200, 220]!,
	[94, 140, 255]!,
	[198, 112, 240]!,
]

// One grid cell. The texture stays empty until its streamed upload finishes; until then the
// cell draws the cube with the renderer's white placeholder texture.
struct Tile {
mut:
	texture neomys.Texture
	ready   bool
}

// Entry point. Errors are printed and turned into a non-zero exit code.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// The same pixel-space projection the 2D batch uses, so 3D tiles land on exact screen rectangles.
fn ortho(width f32, height f32) neomys.Mat4 {
	return [
		[f32(2) / width, 0, 0, -1]!,
		[0, f32(2) / height, 0, -1]!,
		[0, 0, 1, 0]!,
		[0, 0, 0, 1]!,
	]!
}

// Generates the CPU bytes for one tile. The streamer copies these bytes to the GPU over several
// frames; no renderer call is needed here.
fn tile_pixels(index int) []u8 {
	color := palette[index % palette.len]
	mut pixels := []u8{len: tile_size * tile_size * 4}
	centre := f32(tile_size) * 0.5
	for y in 0 .. tile_size {
		for x in 0 .. tile_size {
			dx := (f32(x) - centre) / centre
			dy := (f32(y) - centre) / centre
			radius := math.sqrt(f64(dx * dx + dy * dy))
			band := 0.5 + 0.5 * f32(math.sin(radius * 11.0 - f64(index) * 0.45))
			edge := x < 3 || y < 3 || x >= tile_size - 3 || y >= tile_size - 3
			vignette := f32(1.0) - 0.15 * f32(radius)
			factor := if edge {
				f32(1.0)
			} else {
				(0.40 + 0.60 * band) * math.max(f32(0.25), vignette)
			}
			at := (y * tile_size + x) * 4
			pixels[at] = u8(f32(color[0]) * factor)
			pixels[at + 1] = u8(f32(color[1]) * factor)
			pixels[at + 2] = u8(f32(color[2]) * factor)
			pixels[at + 3] = 255
		}
	}
	return pixels
}

// Neutral shaded faces let the streamed tile colours show cleanly with a subtle 3D facet look.
fn soft_cube_mesh() neomys.Mesh {
	base := neomys.cube_mesh()
	shades := [f32(1.0), 0.88, 0.68, 0.78, 0.92, 0.62]!
	mut vertices := []neomys.Vertex{cap: base.vertices.len}
	for i, vertex in base.vertices {
		shade := shades[(i / 4) % shades.len]
		vertices << neomys.Vertex{
			pos:   vertex.pos
			color: [shade, shade, shade, 1.0]!
			uv:    vertex.uv
		}
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  base.indices.clone()
	}
}

// Queues the streamed assets and runs the render loop while they arrive.
fn run() ! {
	// An optional frame count keeps automated captures bounded.
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}
	mut window := neomys.create_sdl_window('neomys streaming assets', 1060, 680)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	// One view is reused for the whole run. The tile array tracks which textures have finished.
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	mut tiles := []Tile{len: tile_count}
	mut cube := neomys.MeshHandle{}
	mut cube_ready := false
	defer {
		for mut tile in tiles {
			if tile.ready {
				renderer.destroy_texture(mut tile.texture) or {}
			}
		}
		if cube_ready {
			renderer.destroy_mesh(mut cube) or {}
		}
		renderer.destroy()
		window.destroy()
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}

	// The budget caps how many bytes stream_tick may copy per frame. A smaller budget makes
	// the progressive fill easier to see; a larger one finishes sooner.
	renderer.set_stream_budget(bytes_per_tick)!
	// The cube is shared by every tile and has a higher priority than the textures.
	cube_id := renderer.stream_mesh_with_priority(soft_cube_mesh(), 10)!
	// Each queued job gets an id. Remember which grid cell owns each texture id so completed
	// uploads can be placed in the right cell.
	mut tile_of_id := map[u64]int{}
	for index in 0 .. tile_count {
		id := renderer.stream_texture(tile_size, tile_size, tile_pixels(index))!
		tile_of_id[id] = index
	}
	println('queued ${tile_count} textures and one mesh; staging ${bytes_per_tick / 1024} KiB per frame')
	println('window open: close it to quit, or run ./streaming_assets N for N frames')

	mut frame := 0
	mut shown := 0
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
		// Advance the streamer once per frame, then drain every completed texture and mesh.
		// Completion is cheap: it only checks fences that have already signalled.
		tick := renderer.stream_tick()!
		for _ in 0 .. tile_count {
			if entry := renderer.pop_streamed_texture() {
				index := tile_of_id[entry.id] or {
					mut stray := entry.texture
					renderer.destroy_texture(mut stray) or {}
					continue
				}
				tiles[index] = Tile{
					texture: entry.texture
					ready:   true
				}
				shown++
			} else {
				break
			}
		}
		// The shared cube can finish before or after the textures. Draw only after its handle
		// exists; a mismatched id is a programming error, so release it instead of leaking it.
		if entry := renderer.pop_streamed_mesh() {
			if entry.id == cube_id {
				cube = entry.handle
				cube_ready = true
			} else {
				mut stray := entry.handle
				renderer.destroy_mesh(mut stray) or {}
			}
		}
		frame_view.clear = [f32(0.03), 0.045, 0.085, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		width := f32(renderer.width)
		height := f32(renderer.height)
		// Lay the tiles out in a grid. The top strip is reserved for the HUD.
		projection := ortho(width, height)
		cell_width := width / f32(tile_columns)
		cell_height := (height - 160) / f32(tile_rows)
		if cube_ready {
			for index, tile in tiles {
				column := index % tile_columns
				row := index / tile_columns
				cx := cell_width * (f32(column) + 0.5)
				cy := 160 + cell_height * (f32(row) + 0.5)
				spin := f32(frame) * 0.018 + f32(index) * 0.37
				scale := if cell_width < cell_height { cell_width } else { cell_height }
				// The pixel-space ortho projection passes z straight through as clip depth, and the spin
				// mixes the cube's large x/y extent into z. Fit that rotated depth into 0..1 after the
				// rotations; scaling z before them would still leave most of the cube outside clip depth.
				depth_fit := neomys.mat4_scale(f32(1), f32(1), f32(1) / scale)
				model := neomys.mat4_mul(neomys.mat4_translate(cx, cy, 0.55),
					neomys.mat4_mul(depth_fit,
						neomys.mat4_mul(neomys.mat4_rotate_y(spin),
							neomys.mat4_mul(neomys.mat4_rotate_x(spin * 0.7),
								neomys.mat4_scale(scale * 0.36, scale * 0.36, scale * 0.36)))))
				mvp := neomys.mat4_mul(projection, model)
				// A completed tile samples its streamed texture; a pending tile uses the
				// white fallback, so the grid shows progress instead of empty holes.
				if tile.ready {
					renderer.draw_mesh_handle_textured(cube, mvp, tile.texture)!
				} else {
					renderer.draw_mesh_handle(cube, mvp)!
				}
			}
		}
		// The HUD shows queue depth, in-flight work and upload progress. stream_stats is a
		// snapshot; it does not change the streamer's state.
		stats := renderer.stream_stats()
		renderer.draw_rect(18, 18, width - 36, 132, [f32(0.018), 0.028, 0.06, 0.86])!
		renderer.draw_rect(18, 18, 150, 3, [f32(1.0), 0.80, 0.48, 1.0]!)!
		renderer.draw_rect(168, 18, width - 186, 3, [f32(0.42), 0.80, 1.0, 1.0]!)!
		bar := (width - 60) * stats.progress()
		renderer.draw_rect(30, 96, width - 60, 10, [f32(0.05), 0.08, 0.14, 1.0]!)!
		renderer.draw_rect(30, 96, bar, 10, [f32(0.55), 0.92, 0.76, 1.0]!)!
		font.draw_text(mut renderer, 30, 28, 3.8, 'STREAMING ASSETS', [f32(1.0), 0.92, 0.78, 1.0]!)!
		budget_label := 'BUDGET ${bytes_per_tick / 1024} KIB PER FRAME'
		budget_w := font.text_width(budget_label, 2.2)
		font.draw_text(mut renderer, width - 30 - budget_w, 32, 2.2, budget_label, [
			f32(1.0),
			0.80,
			0.48,
			1.0,
		]!)!
		uploaded_kib := int(stats.bytes_uploaded / 1024)
		total_kib := tile_count * tile_size * tile_size * 4 / 1024
		line := 'DONE ${stats.completed}/${stats.total}  QUEUED ${stats.queued}  IN FLIGHT ${stats.in_flight}  SLOTS ${stats.slots_busy}/3  UPLOADED ${uploaded_kib}/${total_kib} KIB'
		font.draw_text(mut renderer, 30, 62, 2.2, line, [f32(0.80), 0.88, 0.98, 1.0]!)!
		if tick.saturated {
			font.draw_text(mut renderer, 30, 116, 2.2, 'TRANSFER SLOTS BUSY - DRAWING WHILE THE GPU DRAINS',
				[f32(1.0), 0.80, 0.48, 1.0]!)!
		}
		renderer.end_view(mut frame_view)!
		frame++
	}
	println('streamed ${shown} textures in ${frame} frames (${renderer.stream_stats().bytes_uploaded} bytes)')
}
