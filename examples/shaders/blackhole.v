module main

import math
import neomys.mathx
import neomys
import neomys.font as nfont
import os
import time

// A Schwarzschild black hole rendered per pixel: gravitational lensing, the photon ring, a thin
// zero-torque Shakura-Sunyaev disk (Newtonian flux profile) with Keplerian Doppler beaming and
// gravitational redshift, and a dark procedural sky. The heavy lifting is in
// shaders/blackhole.frag; this file owns the camera, the HDR window pass and the HUD.
//
// Build: v -o blackhole blackhole.v
// Run:   ./blackhole            (or ./blackhole N for N frames)
//
// Controls: left/right or A/D orbit, up/down change inclination, +/− or W/S change distance,
// Space toggles the slow auto orbit, R resets, H hides the HUD.

const default_width = 1100
const default_height = 660
const fov_y = f32(50.0 * math.pi / 180.0)
const disk_gain = f32(0.65)
const disk_inner = f32(3.0)
const disk_outer = f32(14.0)
const disk_t_peak = f32(4500.0)

struct OrbitState {
mut:
	azimuth   f32  = 0.65
	elevation f32  = 0.21
	distance  f32  = 33.0
	auto      bool = true
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Builds the fullscreen custom pipeline from the precompiled SPIR-V that ships with the example.
// Depth test and culling are off because the fullscreen triangle covers every pixel exactly once.
fn create_pipeline(mut renderer neomys.Renderer) !neomys.CustomPipeline {
	vert_file := $embed_file('../../shaders/desktop/blackhole.vert.spv')
	frag_file := $embed_file('../../shaders/desktop/blackhole.frag.spv')
	mut vert_words := []u32{len: vert_file.len / 4}
	mut frag_words := []u32{len: frag_file.len / 4}
	unsafe {
		vmemcpy(vert_words.data, voidptr(vert_file.data()), vert_file.len)
		vmemcpy(frag_words.data, voidptr(frag_file.data()), frag_file.len)
	}
	return renderer.create_custom_pipeline(vert_words, frag_words, neomys.CustomPipelineOptions{
		blend:       false
		depth_test:  false
		depth_write: false
		cull_back:   false
	})!
}

// One oversized triangle covers the whole viewport. Its vertices sit outside the -1..1 NDC box, so
// the rasterizer clips it to the window and the fragment shader runs once per screen pixel.
fn fullscreen_triangle() neomys.Mesh {
	return neomys.Mesh{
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
	}
}

// Converts the orbit's azimuth, elevation and distance into a world-space camera position. The
// camera always looks at the hole, so this one point plus the field of view defines the view.
fn camera_position(orbit OrbitState) [3]f32 {
	cos_elevation := f32(math.cos(f64(orbit.elevation)))
	return [
		orbit.distance * cos_elevation * f32(math.cos(f64(orbit.azimuth))),
		orbit.distance * f32(math.sin(f64(orbit.elevation))),
		orbit.distance * cos_elevation * f32(math.sin(f64(orbit.azimuth))),
	]!
}

// The shader gets the camera position/right, the field of view, the geodesic budget, the viewport and
// the disk setup. A Mat4 is the renderer's only custom-pipeline push constant; forward and up are
// reconstructed in the shader because the camera always looks at the hole.
fn pack_camera(pos [3]f32, right [3]f32, elapsed f32, tan_half_fov f32, aspect f32, steps int,
	width u32, height u32) neomys.Mat4 {
	mut m := neomys.mat4_identity()
	m[0][0] = pos[0]
	m[0][1] = pos[1]
	m[0][2] = pos[2]
	m[0][3] = elapsed
	m[1][0] = right[0]
	m[1][1] = right[1]
	m[1][2] = right[2]
	m[1][3] = tan_half_fov
	m[2][0] = f32(steps)
	m[2][1] = f32(width)
	m[2][2] = f32(height)
	m[2][3] = aspect
	m[3][0] = disk_inner
	m[3][1] = disk_outer
	m[3][2] = disk_t_peak
	m[3][3] = disk_gain
	return m
}

fn clamp_f32(value f32, lo f32, hi f32) f32 {
	return math.max(lo, math.min(value, hi))
}

// Keep the per-frame RK4 work bounded when the window grows: a fixed pixel-step budget, so resizing
// across a threshold cannot drop a third of the integration in one frame. The default 1100x660 gets
// the full 600 steps; 1080p gets about 390, 1440p about 260, and 4K the floor of 220.
fn geodesic_steps(width u32, height u32) int {
	pixels := f64(width) * f64(height)
	budget := 800_000_000.0 / math.max(pixels, 1.0)
	return int(math.clamp(budget, 220.0, 600.0))
}

fn run() ! {
	mut limit := 0
	for arg in os.args[1..] {
		if arg.int() > 0 {
			limit = arg.int()
		}
	}
	mut window := neomys.create_sdl_window('neomys black hole', default_width, default_height)!
	// pbr:true gives the custom shader a linear RGBA16F scene target. The shader writes HDR radiance;
	// the renderer tonemaps it after the scene pass.
	mut renderer := neomys.create_renderer_from_provider_with_options(&window, neomys.RendererOptions{
		pbr: true
	})!
	// Release GPU resources before the window; defers run when run() returns.
	defer {
		renderer.destroy()
		window.destroy()
	}
	mut frame_view := renderer.create_window_view(neomys.ViewDesc{
		clear: [f32(0.0), 0.0, 0.0, 1.0]!
	})!
	// The triangle is the only geometry; all visible detail comes from the fragment shader.
	mut triangle := renderer.upload_mesh(fullscreen_triangle())!
	defer {
		renderer.destroy_mesh(mut triangle) or {}
	}
	mut font := nfont.load_default_text_font_dynamic(mut renderer)!
	defer {
		font.destroy(mut renderer) or {}
	}
	mut pipeline := create_pipeline(mut renderer)!
	defer {
		renderer.destroy_custom_pipeline(mut pipeline) or {}
	}

	// The shader writes scene-referred radiance; the PBR resolve applies exposure, ACES and bloom.
	renderer.set_exposure(1.0)
	renderer.set_postfx(neomys.PostFxSettings{
		bloom:     0.35
		threshold: 1.2
	})

	mut orbit := OrbitState{}
	mut elapsed := f32(0.0)
	mut last := time.now()
	mut frame := 0
	mut show_hud := true
	mut prev_space := false
	mut prev_reset := false
	mut prev_hud := false
	// A test-only readback so the shader path cannot regress to a black frame unnoticed. The harness
	// sets this and checks the process exit status; normal runs never request a capture.
	check_pixels := os.getenv('NEOMYS_BLACKHOLE_CHECK') != ''
	mut capture_requested := false

	println('Schwarzschild black hole: Rs = 1, disk ${disk_inner:.0f}..${disk_outer:.0f} Rs, ${disk_t_peak:.0f} K peak, lensed star field')
	println('window open: close it to quit, or run ./blackhole N for N frames')
	for limit == 0 || frame < limit {
		if !window.poll() {
			break
		}
		if window.width == 0 || window.height == 0 {
			time.sleep(16 * time.millisecond)
			continue
		}
		if window.take_resize() {
			// A custom pipeline is tied to the swapchain pass identity; rebuild it after resize.
			renderer.destroy_custom_pipeline(mut pipeline)!
			renderer.resize(window.width, window.height)!
			pipeline = create_pipeline(mut renderer)!
		}

		now := time.now()
		dt := clamp_f32(f32(time.since(last).seconds()), 0.001, 0.05)
		last = now
		elapsed += dt

		if window.key_pressed(.left) || window.key_pressed(.a) {
			orbit.azimuth -= dt * 0.45
			orbit.auto = false
		}
		if window.key_pressed(.right) || window.key_pressed(.d) {
			orbit.azimuth += dt * 0.45
			orbit.auto = false
		}
		if window.key_pressed(.up) {
			orbit.elevation += dt * 0.3
		}
		if window.key_pressed(.down) {
			orbit.elevation -= dt * 0.3
		}
		if window.key_pressed(.equals) || window.key_pressed(.numpad_add) || window.key_pressed(.w) {
			orbit.distance *= f32(math.exp(f64(-dt * 1.1)))
		}
		if window.key_pressed(.minus) || window.key_pressed(.numpad_subtract) || window.key_pressed(.s) {
			orbit.distance *= f32(math.exp(f64(dt * 1.1)))
		}
		orbit.elevation = clamp_f32(orbit.elevation, f32(-1.45), f32(1.45))
		// A zero-thickness disk has no visible face at exactly 0 elevation, and a camera and ray that
		// are both coplanar with it never register a crossing. Keep the view a hair off the plane.
		if math.abs(orbit.elevation) < 0.002 {
			orbit.elevation = if orbit.elevation < 0.0 { f32(-0.002) } else { f32(0.002) }
		}
		orbit.distance = clamp_f32(orbit.distance, f32(6.0), f32(80.0))
		if orbit.auto {
			orbit.azimuth += dt * 0.025
		}

		space := window.key_pressed(neomys.Key.space)
		if space && !prev_space {
			orbit.auto = !orbit.auto
		}
		prev_space = space
		reset := window.key_pressed(neomys.Key.r)
		if reset && !prev_reset {
			orbit = OrbitState{}
		}
		prev_reset = reset
		hud := window.key_pressed(neomys.Key.h)
		if hud && !prev_hud {
			show_hud = !show_hud
		}
		prev_hud = hud

		pos := camera_position(orbit)
		forward := mathx.vec3_normalize([-pos[0], -pos[1], -pos[2]]!)
		right := mathx.vec3_normalize(mathx.vec3_cross(forward, [f32(0.0), 1.0, 0.0]!))
		aspect := f32(renderer.width) / f32(renderer.height)
		tan_half_fov := f32(math.tan(f64(fov_y) * 0.5))
		steps := geodesic_steps(renderer.width, renderer.height)
		// Custom pipelines take one Mat4 push constant. pack_camera packs the camera, time, viewport
		// and disk settings into its rows; see the matching unpacking in blackhole.frag.
		push := pack_camera(pos, right, elapsed, tan_half_fov, aspect, steps,
			renderer.width, renderer.height)

		if check_pixels && frame == 1 {
			capture_requested = true
			renderer.request_capture() or {
				println('black hole pixel check skipped: ${err}')
				capture_requested = false
			}
		}
		if !renderer.begin_view(mut frame_view)! {
			renderer.destroy_custom_pipeline(mut pipeline) or {}
			pipeline = create_pipeline(mut renderer)!
			continue
		}
		renderer.draw_custom_handle(triangle, push, pipeline)!
		if show_hud {
			draw_hud(mut renderer, font, orbit, frame)!
		}
		renderer.end_view(mut frame_view)!
		if check_pixels && capture_requested && frame == 1 {
			pixels := renderer.capture()!
			width := int(renderer.width)
			height := int(renderer.height)
			mut lit := 0
			for py in height / 5 .. height * 4 / 5 {
				for px in width / 4 .. width * 3 / 4 {
					index := (py * width + px) * 4
					if int(pixels[index]) + int(pixels[index + 1]) + int(pixels[index + 2]) > 48 {
						lit++
					}
				}
			}
			if lit < 1000 {
				return error('black hole pixel check: only ${lit} lit centre pixels')
			}
			println('black hole pixel check: ${lit} lit centre pixels')
			break
		}
		frame++
		time.sleep(neomys.example_frame_delay())
	}
	println('rendered ${frame} black hole frames at ${renderer.width}x${renderer.height}')
}

// Draws the status panels in the 2D overlay. The overlay is recorded after the HDR scene is
// tonemapped, so the text stays readable regardless of exposure.
fn draw_hud(mut renderer neomys.Renderer, font nfont.TextFont, orbit OrbitState,
	frame int) ! {
	w := f32(renderer.width)
	h := f32(renderer.height)
	timing := renderer.frame_timing()
	// Astronomical inclination: 0 is face-on, 90 is edge-on. The camera's elevation is measured
	// above the disk plane, so inclination = 90 - elevation.
	inclination := 90.0 - orbit.elevation * 180.0 / f32(math.pi)

	top_w := math.min(f32(760), w - 36)
	renderer.draw_rect(18, 16, top_w, 116, [f32(0.018), 0.028, 0.060, 0.78]!)!
	renderer.draw_rect(18, 16, 240, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(258, 16, 280, 3, [f32(0.42), 0.80, 1.0, 1.0])!
	renderer.draw_rect(538, 16, top_w - 520, 3, [f32(1.0), 0.56, 0.44, 1.0])!
	font.draw_text(mut renderer, 30, 28, 3.8, 'SCHWARZSCHILD BLACK HOLE', [f32(1.0), 0.92, 0.78,
		1.0]!)!
	steps := geodesic_steps(renderer.width, renderer.height)
	font.draw_text(mut renderer, 30, 66, 2.2, 'Rs = 1  ·  DISK ${disk_inner:.0f}-${disk_outer:.0f} Rs  ·  T ${disk_t_peak:.0f} K  ·  ${steps}-STEP RK4', [
		f32(0.82),
		0.88,
		0.98,
		1.0,
	]!)!
	font.draw_text(mut renderer, 30, 94, 2.2, 'FRAME ${frame}  ·  ${timing.fps:.0f} FPS  ·  WORK ${timing.cost_avg_ms:.2f} MS', [
		f32(0.68),
		0.80,
		0.94,
		1.0,
	]!)!

	mode := if orbit.auto { 'AUTO' } else { 'MANUAL' }
	bottom_w := math.min(f32(900), w - 36)
	renderer.draw_rect(18, h - 96, bottom_w, 80, [f32(0.018), 0.028, 0.060, 0.76]!)!
	renderer.draw_rect(18, h - 96, 220, 3, [f32(1.0), 0.80, 0.48, 1.0])!
	renderer.draw_rect(238, h - 96, 340, 3, [f32(0.42), 0.80, 1.0, 1.0])!
	font.draw_text(mut renderer, 30, h - 84, 2.2, 'ORBIT ${orbit.azimuth:.2f} RAD  ·  INCLINATION ${inclination:.1f} DEG  ·  DISTANCE ${orbit.distance:.1f} Rs  ·  ${mode}', [
		f32(0.82),
		0.88,
		0.98,
		1.0,
	]!)!
	font.draw_text(mut renderer, 30, h - 56, 2.2, 'ARROWS ORBIT/TILT  ·  +/- ZOOM  ·  SPACE AUTO  ·  R RESET  ·  H HUD', [
		f32(0.62),
		0.74,
		0.92,
		1.0,
	]!)!
}
