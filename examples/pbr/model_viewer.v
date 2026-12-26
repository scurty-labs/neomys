module main

import math
import os
import time
import neomys
import neomys.font as nfont

// Loads an OBJ, uploads it once into device-local memory and draws it with an orbiting camera. The
// default path is PBR (HDR scene, exposure/ACES, standard metallic-roughness material and IBL);
// --ldr uses the direct-LDR PBR path; --legacy keeps the old lit path for comparison.
// Build: v -o model_viewer model_viewer.v
// Run:   xvfb-run -a ./model_viewer [path.obj] [frames] [--legacy]

// Entry point. Errors are printed and turned into a non-zero exit code.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Resolve the bundled sphere from the example directory, the harness ROOT or the repository root,
// so `scripts/test.sh` and a direct run from any working directory both work.
fn default_obj_path() string {
	base := os.dir(os.abs_path(@FILE))
	root := os.getenv('ROOT')
	mut candidates := []string{}
	candidates << os.join_path(base, '..', 'assets', 'sphere.obj')
	if root != '' {
		candidates << os.join_path(root, 'examples', 'assets', 'sphere.obj')
	}
	candidates << 'shrew/neomys/examples/assets/sphere.obj'
	candidates << 'neomys/examples/assets/sphere.obj'
	candidates << 'examples/assets/sphere.obj'
	candidates << 'assets/sphere.obj'
	for candidate in candidates {
		if os.exists(candidate) {
			return candidate
		}
	}
	return candidates[candidates.len - 1]
}

// Reads the arguments, loads the OBJ, and chooses the PBR or legacy render path.
fn run() ! {
	// Command line: an optional .obj path, an optional frame count, --ldr for direct-LDR PBR,
	// and --legacy for the older lit path. HDR PBR is the default because it shows the full
	// material and IBL path.
	mut path := default_obj_path()
	mut limit := 0
	mut use_pbr := true
	mut use_ldr := false
	for arg in os.args[1..] {
		if arg.ends_with('.obj') {
			path = arg
		} else if arg == '--legacy' {
			use_pbr = false
		} else if arg == '--ldr' {
			use_ldr = true
		} else if arg.int() > 0 {
			limit = arg.int()
		}
	}
	if use_ldr && !use_pbr {
		return error('--ldr cannot be combined with --legacy')
	}
	mesh := neomys.load_obj(path)!
	println('loaded ${path}: ${mesh.vertices.len} vertices, ${mesh.indices.len / 3} triangles')
	if use_pbr {
		run_pbr(mesh, limit, use_ldr)!
	} else {
		run_legacy(mesh, limit)!
	}
}

// PBR path: HDR or direct-LDR scene, metallic-roughness material, image-based fill and orbit
// camera.
fn run_pbr(mesh neomys.LitMesh, limit int, use_ldr bool) ! {
	mut window := neomys.create_sdl_window('neomys model viewer', 900, 560)!
	// PBR mode enables the metallic-roughness material path. The default renders through an HDR
	// scene target and tonemap; --ldr renders directly into the LDR swapchain.
	mut renderer := neomys.create_renderer_from_provider_with_options(&window, neomys.RendererOptions{
		pbr:     true
		pbr_ldr: use_ldr
	})!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	// Convert the OBJ mesh to the PBR vertex format and upload it once. The material holds
	// factors and texture handles; the mesh holds only geometry.
	mut model := renderer.upload_pbr_mesh(neomys.pbr_mesh_from_lit(mesh))!
	defer {
		renderer.destroy_pbr_mesh(mut model) or {}
	}
	mut material := renderer.create_material(neomys.MaterialDesc{
		base_color: [f32(0.93), 0.83, 0.72, 1]!
		metallic:   0.15
		roughness:  0.24
	})!
	defer {
		renderer.destroy_material(mut material) or {}
	}

	// A warm key and a cool fill give the sphere shape and colour separation; the twilight sky
	// environment supplies the image-based fill and soft shadows. The environment is generated
	// once, not every frame.
	mut key_light := neomys.directional_light([f32(-0.45), -0.75, -0.5]!,
		[f32(1.7), 1.5, 1.25]!, 1.0)
	// This example has no shadow pass, so keep the default 1x1 shadow resource out of the direct
	// light path. A real scene renders a shadow map/atlas and enables this again.
	key_light.casts_shadow = false
	mut fill_light := neomys.directional_light([f32(0.65), -0.25, -0.3]!,
		[f32(0.35), 0.55, 0.95]!, 0.65)
	fill_light.casts_shadow = false
	frame_view.set_lights([key_light, fill_light])!
	frame_view.set_sky_colors([f32(0.035), 0.055, 0.16]!, [f32(0.48), 0.34, 0.44]!,
		[f32(0.04), 0.045, 0.065]!)
	frame_view.set_sky_params(0.55, 0.12, 0.25, 0.22)
	mut environment := renderer.create_environment_from_sky(frame_view, neomys.EnvironmentSettings{
		width:     64
		height:    32
		intensity: 0.30
	})!
	defer {
		renderer.destroy_environment(mut environment) or {}
	}
	renderer.set_environment(mut frame_view, &environment)!
	renderer.set_exposure(-0.85)
	// One-time uploads are done. Release the reusable staging slots before the frame loop.
	renderer.release_staging()!

	// CameraController turns keyboard input into an orbit camera. The model rotates slowly as
	// well, so the lighting changes even without input.
	mut controls := neomys.CameraController{
		angle:  0.0
		height: 1.5
		radius: 6.0
		target: [f32(0.0), 0.35, 0.0]!
		fov_y:  f32(math.radians(46))
		near:   0.1
		far:    100.0
	}
	model_frame_loop(mut renderer, mut window, mut frame_view, model, material, mut controls, font,
		limit)!
}

// The older lit path. It is useful for comparing the PBR result with the lighting model that
// neomys used before materials and IBL existed.
fn run_legacy(mesh neomys.LitMesh, limit int) ! {
	mut window := neomys.create_sdl_window('neomys model viewer', 900, 560)!
	mut renderer := neomys.create_renderer_from_provider(&window)!
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut model := renderer.upload_lit_mesh(mesh)!
	defer {
		renderer.destroy_lit_mesh(mut model) or {}
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{})!
	// The legacy path uses the older single-light API instead of a material and environment.
	frame_view.set_light([f32(-0.4), -0.8, -0.5]!, [f32(1.0), 0.95, 0.85]!)!
	// CameraController turns keyboard input into an orbit camera. The model rotates slowly as
	// well, so the lighting changes even without input.
	mut controls := neomys.CameraController{
		angle:  0.0
		height: 1.5
		radius: 6.0
		target: [f32(0.0), 0.35, 0.0]!
		fov_y:  f32(math.radians(46))
		near:   0.1
		far:    100.0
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
		// A fixed 16 ms step is enough for a demo. A real game should use the measured frame
		// time so the orbit speed does not depend on the frame rate.
		t := f32(frame) * 0.012
		controls.update_sdl(&window, 0.016)
		orbit := controls.camera()
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := orbit.projection(aspect)
		view := orbit.view()
		frame_view.clear = [f32(0.03), 0.04, 0.08, 1.0]!
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		model_matrix := neomys.mat4_mul(neomys.mat4_rotate_y(t * 0.6), neomys.mat4_scale(1.35,
			1.35, 1.35))
		renderer.draw_lit_handle(model, model_matrix, neomys.mat4_mul(projection, view))!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} model frames')
}

// Shared frame loop for both paths. Input updates the orbit camera, the model turns slowly,
// and the draw call receives the combined projection and view matrix.
fn model_frame_loop(mut renderer neomys.Renderer, mut window neomys.SdlWindow, mut frame_view neomys.View,
	model neomys.PbrMeshHandle, material neomys.Material, mut controls neomys.CameraController,
	font nfont.TextFont, limit int) ! {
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
		// A fixed 16 ms step is enough for a demo. A real game should use the measured frame
		// time so the orbit speed does not depend on the frame rate.
		t := f32(frame) * 0.012
		controls.update_sdl(&window, 0.016)
		orbit := controls.camera()
		aspect := f32(renderer.width) / f32(renderer.height)
		projection := orbit.projection(aspect)
		view := orbit.view()
		frame_view.set_camera_position(orbit.eye)
		frame_view.clear = [f32(0.04), 0.06, 0.12, 1.0]!
		forward := unit3([orbit.target[0] - orbit.eye[0], orbit.target[1] - orbit.eye[1],
			orbit.target[2] - orbit.eye[2]]!)
		frame_view.set_sky_camera(forward, orbit.up, f32(math.tan(f64(orbit.fov_y) * 0.5)), aspect)
		if !renderer.begin_view(mut frame_view)! {
			continue
		}
		renderer.draw_sky()!
		model_matrix := neomys.mat4_mul(neomys.mat4_rotate_y(t * 0.6), neomys.mat4_scale(1.35,
			1.35, 1.35))
		renderer.draw_pbr_handle(model, model_matrix, neomys.mat4_mul(projection, view),
			material)!
		draw_hud(mut renderer, font)!
		renderer.end_view(mut frame_view)!
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} model frames')
}

// Returns a unit-length copy of a 3D vector for the sky camera basis.
fn unit3(v [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])))
	if length == 0 {
		return [f32(0), 0, 0]!
	}
	return [v[0] / length, v[1] / length, v[2] / length]!
}

// draw_hud overlays the shared glass panel style with a readable title and subtitle.
fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont) ! {
	w := f32(renderer.width)
	panel_w := math.min(f32(540), w - 48)
	renderer.draw_rect(24, 22, panel_w, 116, [f32(0.018), 0.028, 0.06, 0.86])!
	renderer.draw_rect(24, 22, 132, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(164, 22, panel_w - 140, 3, [f32(0.42), 0.80, 1.0, 1.0])!
	font.draw_text(mut renderer, 40, 36, 3.8, 'MODEL VIEWER', [f32(1.0), 0.92, 0.78, 1.0])!
	font.draw_text(mut renderer, 40, 78, 2.4, 'PBR SPHERE / IMAGE-BASED LIGHT', [
		f32(0.80),
		0.88,
		0.98,
		1.0,
	]!)!
	font.draw_text(mut renderer, 40, 106, 2.2, 'WARM KEY + COOL RIM / ORBIT CAMERA', [
		f32(0.62),
		0.74,
		0.92,
		1.0,
	]!)!
}
