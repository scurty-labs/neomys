module main

import neomys

// PBR-mode geometry growth. The PBR window path records its scene pass through the same
// record_world_draws -> prepare_frame_draws chain as the legacy path, but it has its own instanced
// entry point and a second (tonemap + overlay) pass that reads the frame again after growth. This
// test takes one PBR frame past all three initial capacities - 65,536 vertices and 196,608 indices
// through a legacy mesh, 4,096 instances through PBR instanced draws - then checks the overlay pixel.
// That pixel can only appear if the overlay pass received the frame prepare_frame_draws returned.
//
// The second frame covers the other half of the same hazard: a legacy draw recorded after the PBR
// blocks. Every PBR block binds its own mesh buffers, so an instanced mesh draw - the only draw in
// that frame that reads the shared upload - paints nothing (or fails validation) unless that block
// binds the shared geometry itself. Its red pixel is what proves the bind happened.
const grid = 264 // (grid + 1)^2 = 70,225 vertices, grid^2 * 6 = 418,176 indices
const first_instances = 5_000
const second_instances = 9_000
const width = 320
const height = 200
const overlay_px = 8

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// grid_mesh is a shared-vertex quad grid, so it crosses the old vertex and index budgets at once.
fn grid_mesh(size int) neomys.Mesh {
	stride := size + 1
	mut vertices := []neomys.Vertex{cap: stride * stride}
	for y in 0 .. stride {
		for x in 0 .. stride {
			u := f32(x) / f32(size)
			v := f32(y) / f32(size)
			vertices << neomys.Vertex{
				pos:   [u * 8.0 - 4.0, v * 4.0 - 2.0, f32(0)]!
				color: [f32(1), 1, 1, 1]!
				uv:    [u, v]!
			}
		}
	}
	mut indices := []u32{cap: size * size * 6}
	for y in 0 .. size {
		for x in 0 .. size {
			a := u32(y * stride + x)
			b := a + 1
			c := a + u32(stride)
			d := c + 1
			indices << a
			indices << b
			indices << c
			indices << b
			indices << d
			indices << c
		}
	}
	return neomys.Mesh{
		vertices: vertices
		indices:  indices
	}
}

fn quad() neomys.PbrMesh {
	return neomys.PbrMesh{
		vertices: [
			neomys.PbrVertex{
				pos:    [f32(-1), -1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 0]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(1), -1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 0]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(1), 1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(1), 1]!
				normal: [f32(0), 0, 1]!
			},
			neomys.PbrVertex{
				pos:    [f32(-1), 1, 0]!
				color:  [f32(1), 1, 1, 1]!
				uv:     [f32(0), 1]!
				normal: [f32(0), 0, 1]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn rows(count int) []neomys.Instance {
	mut instances := []neomys.Instance{cap: count}
	for i in 0 .. count {
		x := f32(i % 100) * 0.05 - 2.5
		y := f32((i / 100) % 50) * 0.05 - 1.25
		model := neomys.mat4_mul(neomys.mat4_translate(x, y, 1.0), neomys.mat4_scale(0.02,
			0.02, 0.02))
		instances << neomys.Instance{
			transform: model
			tint:      [f32(0.9), 0.5, 0.2, 1.0]!
		}
	}
	return instances
}

fn run() ! {
	mut window := neomys.create_window('neomys pbr growth', width, height) or {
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
	mut view := renderer.create_window_view(neomys.ViewDesc{})!
	initial := renderer.limits()
	assert initial.grows_on_demand, 'limits() does not report on-demand growth'
	assert initial.max_instances < first_instances, 'test starts at ${initial.max_instances} instances, not below ${first_instances}'
	assert initial.max_vertices < (grid + 1) * (grid + 1), 'test starts with room for its ${(grid + 1) * (grid + 1)} vertices'
	println('initial capacity: ${initial.max_vertices}v ${initial.max_indices}i ${initial.max_instances} instances')

	mesh := grid_mesh(grid)
	mut patch := renderer.upload_pbr_mesh(quad())!
	defer {
		renderer.destroy_pbr_mesh(mut patch) or {}
	}
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.9), 0.5, 0.2, 1]!
		metallic:   0.0
		roughness:  0.6
	})!
	defer {
		renderer.destroy_material(mut material) or {}
	}
	camera := neomys.Camera{
		eye:    [f32(0), 0, 4]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.05
		near:   0.1
		far:    100.0
	}
	view_projection := neomys.mat4_mul(camera.projection(f32(width) / f32(height)), camera.view())
	view.set_camera_position(camera.eye)
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!

	mut presented := 0
	mut pixels := []u8{}
	mut instanced_pixels := []u8{}
	for frame in 0 .. 2 {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			continue
		}
		renderer.request_capture()!
		view.clear = [f32(0.0), 0.0, 0.0, 1.0]!
		if !renderer.begin_view(mut view)! {
			continue
		}
		if frame == 0 {
			// A legacy mesh is the only draw that fills the frame's shared vertex/index buffers; PBR
			// meshes keep their own device buffers. Drawing both is what a mixed scene records.
			renderer.draw_mesh(mesh, view_projection)!
			renderer.draw_pbr_handle(patch, neomys.mat4_identity(), view_projection, material)!
			renderer.draw_pbr_instanced_handle(patch, view_projection, material, rows(first_instances))!
			// Recorded in the tonemap/overlay pass, after growth. Its pixels prove that pass received
			// the frame whose buffers prepare_frame_draws grew.
			renderer.draw_rect(f32(width - overlay_px), f32(height - overlay_px), overlay_px, overlay_px, [
				f32(0),
				1,
				0,
				1,
			]!)!
		} else {
			renderer.draw_pbr_instanced_handle(patch, view_projection, material, rows(second_instances))!
			// No legacy mesh draw in this frame: the instanced block is the first and only shared-buffer
			// draw after the PBR blocks, so it has to restore that bind itself.
			// 1.05 is in front of the PBR instance band at z = 1, so the grid covers every pixel it is
			// sampled at regardless of how the tiny quads are laid out.
			renderer.draw_mesh_instanced(mesh, view_projection, [
				neomys.Instance{
					transform: neomys.mat4_translate(0, 0, 1.05)
					tint:      [f32(1.0), 0.05, 0.05, 1.0]!
				},
			])!
		}
		renderer.end_view(mut view)!
		stats := renderer.stats()
		limits := renderer.limits()
		if frame == 0 {
			assert stats.instance_count == first_instances, 'frame 0 recorded ${stats.instance_count} instances, want ${first_instances}'
			assert stats.vertex_count >= mesh.vertices.len, 'frame 0 recorded ${stats.vertex_count} shared vertices, want at least ${mesh.vertices.len}'
			assert limits.max_vertices > initial.max_vertices, 'vertex capacity stayed at ${limits.max_vertices}'
			assert limits.max_indices > initial.max_indices, 'index capacity stayed at ${limits.max_indices}'
			assert limits.max_instances >= first_instances, 'instance capacity ${limits.max_instances} did not grow to hold ${first_instances}'
			assert renderer.deferred_buffer_count() > 0, 'the resize kept no old buffer set for the retire queue'
			println('after frame 0: ${limits.max_vertices}v ${limits.max_indices}i ${limits.max_instances} instances, ${stats.vertex_count} shared vertices')
			pixels = renderer.capture()!
		} else {
			assert stats.instance_count == second_instances + 1, 'frame 1 recorded ${stats.instance_count} instances, want ${second_instances} PBR rows plus one legacy instanced draw'
			assert limits.max_instances >= second_instances + 1, 'instance capacity ${limits.max_instances} did not grow again to hold ${second_instances + 1}'
			instanced_pixels = renderer.capture()!
			println('after frame 1: ${limits.max_instances} instances capacity, ${stats.instance_count} instances recorded')
		}
		presented++
	}
	assert presented == 2, 'presented ${presented} frames instead of 2'

	assert pixels.len == width * height * 4, 'PBR capture is ${pixels.len} bytes, not RGBA8 ${width}x${height}'
	overlay := ((height - overlay_px / 2) * width + (width - overlay_px / 2)) * 4
	assert int(pixels[overlay + 1]) > 200 && int(pixels[overlay]) < 40, 'overlay rect after growth is (${pixels[overlay]}, ${pixels[overlay + 1]}, ${pixels[overlay + 2]}), not green'
	center := (height / 2 * width + width / 2) * 4
	assert int(pixels[center]) + int(pixels[center + 1]) + int(pixels[center + 2]) > 30, 'grown PBR scene is black at the centre'

	// Frame 1's grid instance sits in front of every other draw, so the centre pixel is the legacy
	// instanced draw, red from its tint - unless it read another mesh's buffers.
	assert instanced_pixels.len == width * height * 4, 'frame 1 capture is ${instanced_pixels.len} bytes'
	assert int(instanced_pixels[center]) > 90 && int(instanced_pixels[center + 1]) < int(instanced_pixels[center]), 'legacy instanced draw after the PBR blocks did not paint the frame: pixel is (${instanced_pixels[center]}, ${instanced_pixels[center + 1]}, ${instanced_pixels[center + 2]})'
	println('ok: ${mesh.vertices.len} shared vertices, ${mesh.indices.len} shared indices, ${second_instances} PBR instances and a shared-buffer instanced draw grew the frame')
}
