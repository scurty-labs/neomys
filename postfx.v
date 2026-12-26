module neomys

import neomys.vulkan

// ===========================================================================
// Post processing for the PBR window path.
//
// The resolve pass that tonemaps the HDR scene also carries the post chain, so
// there is no intermediate image to allocate and no second full-resolution
// pass: bloom, radial blur and the shockwave displacement are extra taps on the
// scene sampler that the tonemap already reads. Each effect is gated by its
// strength, so a frame with no effects costs exactly what it did before.
//
// Post affects the 3D scene only: sprites, HUD and 2D overlays are recorded in
// the same pass after the resolve draw and keep their literal colours.
// ===========================================================================

// Mirrors the push-constant block in shaders/tonemap.frag. Field order and
// types are the ABI: all four-byte scalars, so there is no padding.
pub struct PostFxPush {
	ev100       f32
	bloom       f32
	radial      f32
	distort     f32
	center      [2]f32
	ring_radius f32
	ring_width  f32
	threshold   f32
	// screen_width/screen_height are the output size in pixels. Shaders map gl_FragCoord through
	// them so a scaled scene target (RendererOptions.render_scale) upscales cleanly in the resolve.
	// They are two scalars, not a vec2: GLSL aligns a vec2 only at 8-byte offsets, which would
	// insert padding after the 36-byte prefix and make the block 48 bytes instead of 44.
	screen_width  f32
	screen_height f32
}

// PostFxShader is the pair of SPIR-V modules the HDR window resolve uses. A zero value uses the
// built-in tonemap shader. The vertex shader must draw one fullscreen triangle from gl_VertexIndex;
// the fragment shader must sample set 0 binding 0 and use the PostFxPush push block.
pub struct PostFxShader {
pub:
	vertex   []u32
	fragment []u32
}

// Neutral settings: every effect off, so the resolve is a single texture fetch.
pub struct PostFxSettings {
pub mut:
	// Bright-pass bloom added after the scene, in scene-referred units.
	bloom f32
	// 0..1 radial smear toward `center`; 0 leaves the frame untouched.
	radial f32
	// 0..1 displacement of a ring around `center`; 0 leaves the frame untouched.
	distort f32
	// Blast centre in uv space (0,0 top-left).
	center [2]f32
	// Wave front radius and band half-width, in uv (x is aspect-corrected).
	ring_radius f32
	ring_width  f32 = 0.02
	// Luminance above which a sample feeds the bloom halo.
	threshold f32 = 1.0
}

// Sets the post chain for the next recorded frame. Values persist until
// changed, so a caller can leave a scene with the neutral default. RendererOptions.pbr_ldr has no
// tonemap pass, so direct-LDR frames ignore these settings.
pub fn (mut r Renderer) set_postfx(settings PostFxSettings) {
	r.postfx = settings
}

// set_postfx_shaders replaces the built-in HDR resolve shaders with a loaded vertex and fragment
// pair. Words must be valid SPIR-V. The pair is copied, so the caller can free its arrays. A later
// resize recreates the resolve pipeline with the same pair. Without an HDR window pass the pair is
// stored for a later view.
pub fn (mut r Renderer) set_postfx_shaders(shader PostFxShader) ! {
	r.check_owner_thread()
	if r.destroyed {
		return error('set_postfx_shaders called after destroy')
	}
	r.check_not_recording('set_postfx_shaders')!
	if shader.vertex.len == 0 || shader.fragment.len == 0 {
		return error('set_postfx_shaders needs vertex and fragment SPIR-V')
	}
	// A renderer without the HDR window pass cannot own the resolve pipeline yet. Store the pair so
	// a later window scene uses it.
	if !r.options.hdr || r.window_scene.tonemap_layout == vulkan.DescriptorSetLayout(0) {
		r.postfx_shader = PostFxShader{
			vertex:   shader.vertex.clone()
			fragment: shader.fragment.clone()
		}
		return
	}
	r.device.wait_idle()!
	next := create_tonemap_pipeline(r.device, r.window_scene.tonemap_target,
		r.window_scene.tonemap_layout, shader)!
	r.window_scene.tonemap_pipeline.destroy(r.device)
	r.window_scene.tonemap_pipeline = next
	r.postfx_shader = PostFxShader{
		vertex:   shader.vertex.clone()
		fragment: shader.fragment.clone()
	}
}

// The post settings currently in effect.
pub fn (r &Renderer) postfx() PostFxSettings {
	return r.postfx
}

// The V struct and the GLSL push block are the same memory in two languages and
// nothing checks them together: this assert is the only guard against a silent
// field reorder, and the size is quoted in shaders/tonemap.frag.
fn init() {
	assert sizeof(PostFxPush) == 44
}

// Packs the current exposure and post settings into the tonemap push-constant block. The fields must
// match shaders/tonemap.frag.
fn (r &Renderer) postfx_push() PostFxPush {
	s := r.postfx
	screen_width := if r.swapchain != unsafe { nil } {
		r.swapchain.extent.width
	} else {
		r.width
	}
	screen_height := if r.swapchain != unsafe { nil } {
		r.swapchain.extent.height
	} else {
		r.height
	}
	return PostFxPush{
		ev100:         r.exposure_ev100
		bloom:         s.bloom
		radial:        s.radial
		distort:       s.distort
		center:        s.center
		ring_radius:   s.ring_radius
		ring_width:    s.ring_width
		threshold:     s.threshold
		screen_width:  f32(screen_width)
		screen_height: f32(screen_height)
	}
}
