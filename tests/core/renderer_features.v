module main

import neomys

// Phase 2 feature flags: valid existing configurations keep working, unsupported dependencies
// return a clear error, and the optional depth/readback/pipeline paths run.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn expect_error(options neomys.RendererOptions, want string) ! {
	mut message := ''
	neomys.create_headless_renderer_with_options(options) or { message = err.msg() }
	if message == '' {
		return error('options unexpectedly succeeded')
	}
	if !message.contains(want) {
		return error('error "${message}" does not contain "${want}"')
	}
}

fn run() ! {
	// Compatibility: pbr alone still works; it enables hdr internally.
	mut compat := neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		pbr: true
	})!
	compat.destroy()

	// Explicit flags are accepted too.
	mut explicit := neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		pbr:   true
		hdr:   true
		depth: true
	})!
	explicit.destroy()

	// PBR with 4x MSAA runs SSAO on the HDR scene; SSAO without 4x MSAA still falls back.
	mut pbr_ssao := neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		pbr:          true
		ssao:         true
		sample_count: 4
	})!
	pbr_ssao.destroy()
	mut ssao_fallback := neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		ssao:         true
		sample_count: 1
	})!
	ssao_fallback.destroy()

	// Phase 2: a headless renderer has no window depth or world pipelines, so both flags are valid.
	mut no_depth := neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		depth: false
	})!
	no_depth.destroy()
	mut lazy := neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		precompile_pipelines: false
	})!
	lazy.destroy()
	mut hdr_only := neomys.create_headless_renderer_with_options(neomys.RendererOptions{
		hdr: true
	})!
	hdr_only.destroy()

	expect_error(neomys.RendererOptions{
		pbr:   true
		depth: false
	}, 'pbr requires depth')!
	expect_error(neomys.RendererOptions{
		hdr:   true
		depth: false
	}, 'hdr requires depth')!
	expect_error(neomys.RendererOptions{
		ssao:         true
		sample_count: 4
		depth:        false
	}, 'ssao requires depth')!

	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}

	// A target without depth still renders 2D geometry and returns pixels.
	mut no_depth_target := renderer.create_render_target_with_options(8, 8,
		neomys.RenderTargetOptions{
			depth: false
		})!
	mut no_depth_view := renderer.create_target_view(no_depth_target, neomys.ViewDesc{})!
	renderer.begin_view(mut no_depth_view)!
	renderer.draw_rect(0, 0, 8, 8, [f32(1.0), 0.0, 0.0, 1.0]!)!
	renderer.end_view(mut no_depth_view)!
	if no_depth_view.pixels().len != 8 * 8 * 4 {
		return error('depth-less target returned ${no_depth_view.pixels().len} bytes')
	}
	renderer.destroy_render_target(mut no_depth_target)!

	// A target that starts without a readback buffer allocates one on demand.
	mut lazy_target := renderer.create_render_target_with_options(8, 8,
		neomys.RenderTargetOptions{
			readback: false
		})!
	mut lazy_view := renderer.create_target_view(lazy_target, neomys.ViewDesc{})!
	renderer.begin_view(mut lazy_view)!
	renderer.draw_rect(0, 0, 8, 8, [f32(0.0), 1.0, 0.0, 1.0]!)!
	renderer.end_view(mut lazy_view)!
	if lazy_view.pixels().len != 8 * 8 * 4 {
		return error('lazy readback returned ${lazy_view.pixels().len} bytes')
	}
	renderer.destroy_render_target(mut lazy_target)!

	// With readback off, the target allocates nothing and the view returns no pixels.
	mut sampled_target := renderer.create_render_target_with_options(8, 8,
		neomys.RenderTargetOptions{
			readback: false
		})!
	mut sampled_view := renderer.create_target_view(sampled_target, neomys.ViewDesc{
		readback: false
	})!
	renderer.begin_view(mut sampled_view)!
	renderer.draw_rect(0, 0, 8, 8, [f32(0.0), 0.0, 1.0, 1.0]!)!
	renderer.end_view(mut sampled_view)!
	if sampled_view.pixels().len != 0 {
		return error('readback-off view returned ${sampled_view.pixels().len} bytes')
	}
	renderer.destroy_render_target(mut sampled_target)!

	println('ok: renderer feature dependencies and optional paths work')
}
