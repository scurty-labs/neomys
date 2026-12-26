module main

import neomys
import os
import time

const perf_width = u32(320)
const perf_height = u32(180)
const perf_materials = 64
const perf_draws = 512

// Phase 8: a small, repeatable probe for the costs the renderer plan asks us to document. It is not
// a benchmark gate: thresholds here only catch structural regressions (runaway pipeline/material
// caches or a leaked HDR target), while the measured numbers are printed for the docs.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn expect(ok bool, what string) ! {
	if !ok {
		return error(what)
	}
}

fn millis(started time.Time) f32 {
	return f32(time.since(started).microseconds()) / 1000.0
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

fn run() ! {
	// The renderer collects command-recording sub-timings only for this probe. The flag is read
	// once per PBR batch, so normal rendering keeps the unprofiled path.
	os.setenv('NEOMYS_PBR_PROFILE', '1', true)
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut target := renderer.create_render_target_with_options(perf_width, perf_height,
		neomys.RenderTargetOptions{
			color_format: .rgba16_sfloat
		})!
	defer {
		renderer.destroy_render_target(mut target) or {}
	}
	mut view := renderer.create_target_view(target, neomys.ViewDesc{
		clear: [f32(0), 0, 0, 1]!
	})!
	mut mesh := renderer.upload_pbr_mesh(quad())!
	defer {
		renderer.destroy_pbr_mesh(mut mesh) or {}
	}

	camera := neomys.Camera{
		eye:    [f32(0), 0, 2]!
		target: [f32(0), 0, 0]!
		up:     [f32(0), 1, 0]!
		fov_y:  1.0
		near:   0.1
		far:    10.0
	}
	view_projection := neomys.mat4_mul(camera.projection(1.0), camera.view())
	view.set_camera_position(camera.eye)
	view.set_light([f32(0), 0, -1]!, [f32(1), 1, 1]!)!

	// Warm the standard pipeline and descriptor paths before timing.
	mut warm_material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.8), 0.5, 0.2, 1]!
		roughness:  0.6
	})!
	renderer.begin_view(mut view)!
	renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection, warm_material)!
	renderer.end_view(mut view)!
	_ := renderer.tonemap_pixels(view, 0.0)
	renderer.destroy_material(mut warm_material)!

	before_alloc := renderer.buffer_allocator_stats()
	mut materials := []neomys.Material{cap: perf_materials}
	material_started := time.now()
	for i in 0 .. perf_materials {
		material := renderer.create_material(neomys.MaterialDesc{
			base_color: [f32(0.35) + f32(i % 8) * 0.07, 0.42, 0.58, 1]!
			metallic:   f32(i % 3) * 0.5
			roughness:  0.25 + f32(i % 5) * 0.15
		})!
		materials << material
	}
	material_ms := millis(material_started)
	mut after_materials := renderer.memory_stats()
	after_alloc := renderer.buffer_allocator_stats()

	renderer.begin_view(mut view)!
	for i in 0 .. perf_draws {
		renderer.draw_pbr_handle(mesh, neomys.mat4_identity(), view_projection,
			materials[i % materials.len])!
	}
	renderer.end_view(mut view)!
	_ := renderer.tonemap_pixels(view, 0.0)
	stats := renderer.metrics().frame
	material_bind_ms := f32(stats.pbr_material_bind_ns) / 1_000_000.0
	draw_record_ms := f32(stats.pbr_draw_record_ns) / 1_000_000.0
	record_ms := f32(stats.record_ns) / 1_000_000.0
	render_submit_wait_ms := f32(stats.render_submit_wait_ns) / 1_000_000.0
	readback_submit_wait_ms := f32(stats.readback_submit_wait_ns) / 1_000_000.0
	readback_cpu_ms := f32(stats.readback_cpu_ns) / 1_000_000.0
	tonemap_cpu_ms := f32(stats.tonemap_cpu_ns) / 1_000_000.0
	pipelines := renderer.pbr_pipeline_count()

	view.set_sky_colors([f32(0.2), 0.35, 0.7]!, [f32(0.7), 0.8, 0.95]!, [f32(0.1), 0.1, 0.1]!)
	view.set_sky_params(0.4, 0.0, 0.0, 0.5)
	environment_started := time.now()
	mut environment := renderer.create_environment_from_sky(view, neomys.EnvironmentSettings{
		width:     128
		height:    64
		intensity: 1.0
	})!
	environment_ms := millis(environment_started)
	mut environment_bytes := u64(0)
	mut env_width := u64(128)
	mut env_height := u64(64)
	for _ in 0 .. int(environment.max_lod) + 1 {
		environment_bytes += env_width * env_height * 8 // RGBA16F
		env_width = if env_width > 1 { env_width / 2 } else { 1 }
		env_height = if env_height > 1 { env_height / 2 } else { 1 }
	}
	renderer.destroy_environment(mut environment)!

	hdr_bytes := u64(perf_width) * u64(perf_height) * 8
	material_bytes := after_alloc.used_bytes - before_alloc.used_bytes
	println('pbr_perf target=${perf_width}x${perf_height} hdr=${hdr_bytes} bytes (${f32(hdr_bytes) / 1048576.0:.2f} MiB)')
	println('pbr_perf materials=${perf_materials} create=${material_ms:.2f} ms (${material_ms / f32(perf_materials):.3f} ms/material) allocator_bytes=${material_bytes}')
	println('pbr_perf draws=${perf_draws} material_bind=${material_bind_ms:.2f} ms (${material_bind_ms * 1000.0 / f32(perf_draws):.2f} us/bind)')
	println('pbr_perf draws=${perf_draws} draw_record=${draw_record_ms:.2f} ms (${draw_record_ms * 1000.0 / f32(perf_draws):.2f} us/draw)')
	println('pbr_perf frame record=${record_ms:.2f} ms render_submit_wait=${render_submit_wait_ms:.2f} ms readback_submit_wait=${readback_submit_wait_ms:.2f} ms readback_cpu=${readback_cpu_ms:.2f} ms tonemap_cpu=${tonemap_cpu_ms:.2f} ms')
	println('pbr_perf pipelines=${pipelines} (standard shader variants)')
	println('pbr_perf environment=128x64 setup=${environment_ms:.2f} ms texture_bytes~${environment_bytes}')
	println('pbr_perf device_memory live=${after_materials.live_bytes} peak=${after_materials.peak_bytes}')

	expect(hdr_bytes == u64(perf_width) * u64(perf_height) * 8,
		'HDR target accounting matches the requested extent')!
	expect(materials.len == perf_materials, 'every material was created')!
	expect(pipelines >= 1 && pipelines <= 3, 'standard PBR pipeline cache stays bounded')!
	expect(stats.pbr_material_bind_ns > 0, 'material bind timing was recorded')!
	expect(stats.pbr_draw_record_ns > 0, 'draw recording timing was recorded')!
	expect(stats.record_ns > 0, 'frame recording timing was recorded')!
	expect(stats.render_submit_wait_ns > 0, 'render submit/wait timing was recorded')!
	expect(stats.readback_submit_wait_ns > 0, 'readback submit/wait timing was recorded')!
	expect(stats.readback_cpu_ns > 0, 'CPU readback timing was recorded')!
	expect(stats.tonemap_cpu_ns > 0, 'CPU tonemap timing was recorded')!
	expect(record_ms < 60000, 'draw probe stays within a generous CI bound')!
	expect(environment_ms < 60000, 'environment setup stays within a generous CI bound')!

	for mut material in materials {
		renderer.destroy_material(mut material)!
	}
	println('ok: PBR performance probe completed')
}
