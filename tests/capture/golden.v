module main

import os
import neomys

// Golden-image regression test: renders a deterministic frame into an offscreen target and compares it
// with tests/golden/frame.ppm. Run with NEOMYS_GOLDEN_UPDATE=1 to rewrite the reference after an
// intentional rendering change. Tolerance is 8 per channel, with at most 0.5% of pixels allowed to
// differ, so float rounding across GPUs does not make the test flaky.

const width = 160
const height = 120

// Defaults stay generous enough for float rounding across drivers. A real-GPU gate can tighten or
// relax them with NEOMYS_GOLDEN_MAX_CHANNEL and NEOMYS_GOLDEN_MAX_DIFF_PERCENT (0.5 by default).
fn env_int(name string, fallback int) int {
	value := os.getenv(name)
	if value.len == 0 {
		return fallback
	}
	return value.int()
}

fn env_f32(name string, fallback f32) f32 {
	value := os.getenv(name)
	if value.len == 0 {
		return fallback
	}
	return value.f32()
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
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
	mut view_target := renderer.create_target_view(target, neomys.ViewDesc{})!
	view_target.clear = [f32(0.04), 0.05, 0.09, 1.0]!
	renderer.begin_view(mut view_target)!
	// Flat, axis-aligned shapes: exact solid fills are identical on every rasterizer.
	renderer.draw_rect(10, 10, 40, 30, [f32(0.9), 0.2, 0.2, 1.0]!)!
	renderer.draw_rect(60, 10, 40, 30, [f32(0.2), 0.9, 0.3, 1.0]!)!
	renderer.draw_rect(120, 80, 30, 30, [f32(0.25), 0.45, 0.95, 1.0]!)!
	renderer.draw_mesh(ndc_quad(), neomys.mat4_identity())!
	renderer.draw_rect(6, 52, 30, 6, [f32(0.95), 0.75, 0.2, 1.0]!)!
	renderer.end_view(mut view_target)!
	pixels := view_target.pixels()

	path := os.join_path(os.dir(@FILE), '..', 'golden', 'frame.ppm')
	output_path := os.getenv('NEOMYS_GOLDEN_OUTPUT')
	if output_path != '' {
		write_ppm(output_path, pixels)!
	}
	if os.getenv('NEOMYS_GOLDEN_UPDATE') == '1' {
		write_ppm(path, pixels)!
		println('updated golden image ${path}')
		return
	}
	golden := read_ppm(path)!
	if golden.len != width * height * 3 {
		return error('${path} holds ${golden.len} colour bytes, want ${width * height * 3}')
	}
	max_channel := env_int('NEOMYS_GOLDEN_MAX_CHANNEL', 8)
	max_diff_percent := env_f32('NEOMYS_GOLDEN_MAX_DIFF_PERCENT', 0.5)
	mut bad := 0
	mut worst := 0
	for i in 0 .. (width * height) {
		i4 := i * 4
		i3 := i * 3
		mut d := channel_difference(pixels[i4], golden[i3])
		e1 := channel_difference(pixels[i4 + 1], golden[i3 + 1])
		if e1 > d {
			d = e1
		}
		e2 := channel_difference(pixels[i4 + 2], golden[i3 + 2])
		if e2 > d {
			d = e2
		}
		if d > max_channel {
			bad++
			if d > worst {
				worst = d
			}
		}
	}
	allowed := int(f32(width * height) * max_diff_percent / 100.0)
	if bad > allowed {
		return error('golden mismatch: ${bad} pixels differ by more than ${max_channel} (allowed ${allowed} at ${max_diff_percent:.2f}%, worst ${worst}); inspect ${path}')
	}
	println('ok: golden image matches (${bad} of ${width * height} pixels beyond tolerance; max channel ${max_channel}, ${max_diff_percent:.2f}%)')
}

fn ndc_quad() neomys.Mesh {
	return neomys.Mesh{
		vertices: [
			neomys.Vertex{
				pos:   [f32(-0.9), -0.9, 0.5]!
				color: [f32(0.85), 0.25, 0.85, 1.0]!
				uv:    [f32(0), 0]!
			},
			neomys.Vertex{
				pos:   [f32(-0.9), 0.9, 0.5]!
				color: [f32(0.85), 0.25, 0.85, 1.0]!
				uv:    [f32(0), 1]!
			},
			neomys.Vertex{
				pos:   [f32(-0.1), 0.9, 0.5]!
				color: [f32(0.85), 0.25, 0.85, 1.0]!
				uv:    [f32(1), 1]!
			},
			neomys.Vertex{
				pos:   [f32(-0.1), -0.9, 0.5]!
				color: [f32(0.85), 0.25, 0.85, 1.0]!
				uv:    [f32(1), 0]!
			},
		]
		indices:  [u32(0), 1, 2, 0, 2, 3]
	}
}

fn write_ppm(path string, pixels []u8) ! {
	header := 'P6\n${width} ${height}\n255\n'
	mut ppm := []u8{cap: header.len + width * height * 3}
	ppm << header.bytes()
	for i := 0; i < pixels.len; i += 4 {
		ppm << pixels[i]
		ppm << pixels[i + 1]
		ppm << pixels[i + 2]
	}
	os.mkdir_all(os.dir(path))!
	os.write_file_array(path, ppm)!
}

fn read_ppm(path string) ![]u8 {
	content := os.read_file(path) or {
		return error('cannot read ${path} (run with NEOMYS_GOLDEN_UPDATE=1 to create it): ${err}')
	}
	raw := content.bytes()
	header := 'P6\n${width} ${height}\n255\n'.bytes()
	if raw.len < header.len || raw[0..header.len] != header {
		return error('${path} is not a ${width}x${height} binary PPM')
	}
	return raw[header.len..].clone()
}

fn channel_difference(a u8, b u8) int {
	d := int(a) - int(b)
	return if d < 0 { -d } else { d }
}
