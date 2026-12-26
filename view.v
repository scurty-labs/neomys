module neomys

import math
import neomys.vulkan

// ViewKind selects whether a view renders into the swapchain window or into an offscreen
// RenderTarget.
pub enum ViewKind {
	window
	target
}

// FramePassKind names the work one pass does and the marker the recorder writes for it. The renderer
// dispatches on it when it walks a view's pass scope at the end of the frame.
pub enum FramePassKind {
	scene
	overlay
	ssao
	post
}

// name is the pass's GPU marker name.
fn (kind FramePassKind) name() string {
	return match kind {
		.scene { 'scene' }
		.overlay { 'overlay' }
		.ssao { 'ssao' }
		.post { 'post' }
	}
}

// PassScope is the ordered pass list one view records. The view owns it: the renderer walks it to
// decide what to finish, and the recorder writes each pass marker from the entry, so pass order is
// view state instead of a branch in the renderer.
pub struct PassScope {
pub mut:
	passes []FramePassKind
}

// window_pass_scope is a window frame's pass order. The HDR PBR path lists the AO pass first because
// it runs after the current-frame depth prepass and before the scene; the HDR path without PBR lists
// it after the scene because the tonemap samples it. The pass loop skips the HDR SSAO entry because
// the renderer records it explicitly. The legacy SSAO entry stays in the scope even when SSAO is
// inactive, which keeps its (empty) marker pair in the pass timings. Direct-LDR PBR has no SSAO or
// tonemap pass: it renders PBR and the 2D overlay in the single swapchain scene pass.
fn window_pass_scope(hdr bool, pbr bool, pbr_ldr bool) PassScope {
	mut passes := []FramePassKind{cap: 3}
	if pbr_ldr {
		passes << .scene
	} else if hdr {
		if pbr {
			passes << .ssao
			passes << .scene
		} else {
			passes << .scene
			passes << .ssao
		}
		passes << .overlay
	} else {
		passes << .scene
		passes << .ssao
	}
	return PassScope{
		passes: passes
	}
}

// target_pass_scope returns the single scene pass used by an offscreen target view.
fn target_pass_scope() PassScope {
	return PassScope{
		passes: [FramePassKind.scene]
	}
}

// target_post_pass_scope returns the single post pass used by a target post view.
fn target_post_pass_scope() PassScope {
	return PassScope{
		passes: [FramePassKind.post]
	}
}

// has reports whether the scope records a pass of this kind. The scene pass uses it to tell whether
// a later pass samples its colour (overlay) instead of presenting it.
fn (s &PassScope) has(kind FramePassKind) bool {
	for pass in s.passes {
		if pass == kind {
			return true
		}
	}
	return false
}

// ViewDesc configures a view created by create_window_view or create_target_view: the first clear
// colour and the target readback and deferred-wait flags. Window views ignore readback and
// defer_wait.
pub struct ViewDesc {
pub mut:
	clear [4]f32
	// readback asks a target view to copy its colour image to CPU memory on end_view. It is on by
	// default so pixels() works; a target that a later pass samples as a texture can turn it off and
	// skip the submit, wait and copy, which dominate a small offscreen frame. create_target_view
	// takes the flag from this desc; a post view starts with it on and switches with set_readback.
	// Window views never read back.
	readback bool = true
	// defer_wait asks a target view to hand its frame to the GPU without waiting for it. The next
	// view records into another frame slot, so this submission stays in flight and its fence is
	// waited only when the slot is reused. Use it when a later pass samples this target as a
	// texture; a readback needs the pixels on the CPU and always waits, ignoring this flag. Window
	// views present and never defer.
	defer_wait bool
}

// View is one frame boundary: it records a target or window pass scope, owns the clear value and
// scene state, and borrows its RenderTarget when it renders offscreen. Open it with
// Renderer.begin_view and finish it with end_view.
pub struct View {
pub mut:
	kind    ViewKind
	width   u32
	height  u32
	samples u32
	// clear is the colour the first pass clears with.
	clear [4]f32
mut:
	// scene is the camera, light, fog, sky and shadow state this view renders with. A new view starts
	// from default_scene_data(); the setters below are the only way to fill it, and use_scene copies a
	// configured one into another view.
	scene SceneData
	// sky_*_unit keep the un-scaled camera basis. The sky ray builder needs the drawable aspect, so a
	// window resize refreshes sky_right and sky_up without losing the camera aim.
	sky_forward_unit [3]f32
	sky_right_unit   [3]f32
	sky_up_unit      [3]f32
	sky_tan_half     f32
	sky_aspect       f32
	// lights is the CPU light list the shadow passes consume. write_scene packs it into the GPU
	// SceneLights storage buffer.
	lights []Light
	// light_shadows holds each light's shadow atlas tile (start, faces, enabled, unused). It is
	// packed after the light fields in the SceneLights storage buffer.
	light_shadows [][4]f32
	// light_culling fills 2D light tiles before the scene pass records. Off by default.
	light_culling bool
	// environment_id is the renderer environment this view samples, or 0 for the black fallback. The
	// descriptor set is resolved from the renderer when the frame is recorded, so an environment
	// destroyed after the view named it falls back instead of binding a freed set.
	environment_id u64
	// gi_volume_id is the renderer GI volume this view samples, or 0 for the zero fallback. Like
	// environment_id it is resolved at record time, so destroying the volume falls back safely.
	gi_volume_id u64
	// shadow_source is the shadow map or atlas this view samples; shadow_kind says which registry has to
	// still be live at record time. A zero id means the renderer's 1x1 default shadow texture.
	shadow_source     ResourceToken
	shadow_kind       ResourceKind
	shadow_descriptor vulkan.DescriptorSet
	// target is the offscreen target this view renders into; nil for a window view. The target is the
	// owner: the view borrows it and must not outlive it. target_id is the resource id it was created
	// for, so begin_view/end_view can tell that the borrowed pointer still names the same target.
	target    &RenderTarget = unsafe { nil }
	target_id u64
	// hdr marks a float target, whose readback is RGBA16F and is usually tonemapped by the caller.
	hdr        bool
	readback   bool
	defer_wait bool
	scope      PassScope
	active     bool
	// readback_pixels is the last target readback; pixels() exposes it.
	readback_pixels []u8
}

// is_active reports whether begin_view opened this view and end_view has not closed it.
pub fn (v &View) is_active() bool {
	return v.active
}

// pass_names lists the view's pass scope in recording order.
pub fn (v &View) pass_names() []string {
	mut names := []string{cap: v.scope.passes.len}
	for pass in v.scope.passes {
		names << pass.name()
	}
	return names
}

// set_readback turns the CPU readback of a target view on or off. It must be called before
// begin_view, and does nothing for a window view, which never reads back. A target whose result a
// later pass samples as a texture can switch it off to skip a submit, a wait and a full-image copy.
pub fn (mut v View) set_readback(enabled bool) ! {
	if v.active {
		return error('set_readback must be called before begin_view')
	}
	if v.kind == .window {
		return
	}
	v.readback = enabled
}

// set_defer_wait turns off the blocking fence wait in a target view's end_view. It must be called
// before begin_view, and does nothing for a window view. A readback view ignores the flag, because
// the CPU copy needs the finished image.
pub fn (mut v View) set_defer_wait(enabled bool) ! {
	if v.active {
		return error('set_defer_wait must be called before begin_view')
	}
	if v.kind == .window {
		return
	}
	v.defer_wait = enabled
}

// pixels is the last readback of a target view. It is empty for a window view, before the first
// end_view, and for a view whose readback is off. The next target frame replaces the slice, so copy
// it to keep it longer.
pub fn (v &View) pixels() []u8 {
	return v.readback_pixels
}

// tonemap_pixels converts the last HDR readback to RGBA8 with the ACES curve at this exposure. A
// non-HDR view returns its readback unchanged, and a view with readback off (no image) returns an
// empty slice.
pub fn (v &View) tonemap_pixels(ev100 f32) []u8 {
	if !v.hdr {
		return v.readback_pixels
	}
	if v.readback_pixels.len == 0 {
		return []u8{}
	}
	return tonemap_hdr_rgba8(v.readback_pixels, v.width, v.height, ev100)
}

// set_light_culling turns on 2D tiled light lists for the next recorded frame. A 128 px tile lists
// the sun and every local light whose range reaches it, with no per-tile entry cap. Off by default,
// which keeps the plain loop over every light.
pub fn (mut v View) set_light_culling(enabled bool) {
	v.light_culling = enabled
}

// default_view_lights is the CPU light list that matches default_scene_data's warm sun. New views
// own an explicit entry so the shader never reads stale light storage from a reused frame slot.
fn default_view_lights() []Light {
	return [default_directional_light()]
}

// use_scene copies other's scene, light list and environment/shadow bindings into this view, so a
// second view renders the same scene without repeating the setter and resource calls. The copy is a
// snapshot: later setter calls on either view do not affect the other, and the other view's target is
// not read, so its target may already be gone. The shadow binding keeps the other view's token, so a
// shadow map destroyed later still falls back to the default instead of a freed descriptor set.
pub fn (mut v View) use_scene(other &View) {
	v.scene = other.scene
	v.sky_forward_unit = other.sky_forward_unit
	v.sky_right_unit = other.sky_right_unit
	v.sky_up_unit = other.sky_up_unit
	v.sky_tan_half = other.sky_tan_half
	v.sky_aspect = other.sky_aspect
	v.lights = other.lights.clone()
	v.light_shadows = other.light_shadows.clone()
	v.light_culling = other.light_culling
	v.environment_id = other.environment_id
	v.gi_volume_id = other.gi_volume_id
	v.shadow_source = other.shadow_source
	v.shadow_kind = other.shadow_kind
	v.shadow_descriptor = other.shadow_descriptor
}

// aspect is the render area's width/height ratio, for callers that build their projection from the
// view instead of the renderer.
pub fn (v &View) aspect() f32 {
	if v.height == 0 {
		return 1.0
	}
	return f32(v.width) / f32(v.height)
}

// create_window_view builds a view over the swapchain. Its size, sample count and pass scope follow
// the renderer each time it begins, so a resize or a pass-timing change does not invalidate it.
pub fn (mut r Renderer) create_window_view(desc ViewDesc) !View {
	r.check_owner_thread()
	if r.destroyed {
		return error('create_window_view called after destroy')
	}
	if !r.has_swapchain() {
		return error('create_window_view needs a window renderer; use create_target_view')
	}
	return View{
		kind:          .window
		width:         r.width
		height:        r.height
		samples:       r.window_samples()
		clear:         desc.clear
		readback:      false
		defer_wait:    false
		scene:         default_scene_data()
		lights:        default_view_lights()
		light_shadows: [][4]f32{len: 1}
		scope:         window_pass_scope(r.options.hdr, r.options.pbr, r.options.pbr_ldr)
	}
}

// create_target_view builds a view over an offscreen target. The target remains the owner: the view
// borrows it and must not outlive it, and begin_view/end_view reject the view once the target is
// destroyed or its stack slot names a different target.
pub fn (mut r Renderer) create_target_view(target &RenderTarget, desc ViewDesc) !View {
	r.check_owner_thread()
	if r.destroyed {
		return error('create_target_view called after destroy')
	}
	if target.destroyed {
		return error('create_target_view: render target was destroyed')
	}
	if !r.resources.valid(target.token(), .render_target) {
		return error('create_target_view: render target handle is stale')
	}
	return View{
		kind:          .target
		width:         target.width
		height:        target.height
		samples:       target.samples
		clear:         desc.clear
		readback:      desc.readback
		defer_wait:    desc.defer_wait
		target:        unsafe { target }
		target_id:     target.resource_id
		hdr:           target.color_format == .rgba16_sfloat
		scene:         default_scene_data()
		lights:        default_view_lights()
		light_shadows: [][4]f32{len: 1}
		scope:         target_pass_scope()
	}
}

// create_target_post_view builds a view that records only a post pass into the target's colour image:
// the image is loaded, not cleared, and custom fullscreen draws run against the target's depth. It
// reads back by default; call set_readback(false) before begin_view when a later pass samples the
// result instead.
pub fn (mut r Renderer) create_target_post_view(target &RenderTarget) !View {
	r.check_owner_thread()
	if r.destroyed {
		return error('create_target_post_view called after destroy')
	}
	if target.destroyed {
		return error('create_target_post_view: render target was destroyed')
	}
	if !r.resources.valid(target.token(), .render_target) {
		return error('create_target_post_view: render target handle is stale')
	}
	return View{
		kind:          .target
		width:         target.width
		height:        target.height
		samples:       target.samples
		readback:      true
		target:        unsafe { target }
		target_id:     target.resource_id
		hdr:           target.color_format == .rgba16_sfloat
		scene:         default_scene_data()
		lights:        default_view_lights()
		light_shadows: [][4]f32{len: 1}
		scope:         target_post_pass_scope()
	}
}

// begin_view starts this view's frame: it records the first pass into the frame recorder and makes
// any later draw call in this renderer belong to the view. A window view returns false when the
// frame could not start (out-of-date swapchain or acquire timeout).
pub fn (mut r Renderer) begin_view(mut view View) !bool {
	r.check_owner_thread()
	if view.kind == .window {
		return r.begin_window_view(mut view)
	}
	if view.scope.passes.len == 0 {
		return error('begin_view needs a view with a pass scope')
	}
	return r.begin_target_view(mut view)
}

// end_view finishes the view's frame: it walks the view's pass scope, records the readback and
// submits. A target view stores its pixels on the view; pixels() and tonemap_pixels() return them.
pub fn (mut r Renderer) end_view(mut view View) ! {
	r.check_owner_thread()
	if !view.active {
		return error('end_view called on a view that is not active')
	}
	if view.kind == .window {
		r.end_window_view(mut view)!
		return
	}
	_ := r.end_target_view(mut view)!
}

// begin_target_view dispatches a target view to its scene or post recording path.
fn (mut r Renderer) begin_target_view(mut view View) !bool {
	if r.destroyed {
		return error('begin_view called after destroy')
	}
	if view.target == unsafe { nil } {
		return error('begin_view: target view has no render target')
	}
	// The view borrows its target across frames. Checking the borrowed struct's id against the one
	// the view was created for catches a view whose target went out of scope and whose slot was
	// reused by another target, before any of its handles are recorded.
	if view.target_id != 0 && view.target.resource_id != view.target_id {
		return error('begin_view: view was created for a different render target')
	}
	if view.target.destroyed {
		return error('begin_view: render target was destroyed')
	}
	if !r.resources.valid(view.target.token(), .render_target) {
		return error('begin_view: render target handle is stale')
	}
	view.width = view.target.width
	view.height = view.target.height
	view.samples = view.target.samples
	if view.scope.has(.post) {
		r.begin_target_post_view(mut view)!
	} else {
		r.begin_target_scene_view(mut view)!
	}
	return true
}

// end_target_view dispatches a target view to its scene or post finish path and returns its pixels.
fn (mut r Renderer) end_target_view(mut view View) ![]u8 {
	if view.target == unsafe { nil } {
		return error('end_view: target view has no render target')
	}
	if view.target_id != 0 && view.target.resource_id != view.target_id {
		return error('end_view: view was created for a different render target')
	}
	if view.scope.has(.post) {
		return r.end_target_post_view(mut view)
	}
	return r.end_target_scene_view(mut view)
}

// Sets the first directional light, preserving any additional point/spot lights. direction is the
// direction the light travels. Kept as the single-light convenience API; new code can use set_lights.
pub fn (mut v View) set_light(direction [3]f32, color [3]f32) ! {
	if direction[0] == 0 && direction[1] == 0 && direction[2] == 0 {
		return error('set_light needs a non-zero direction')
	}
	mut light := directional_light(direction, color, 1.0)
	light.casts_shadow = true
	validate_light(light)!
	if v.lights.len == 0 {
		v.lights << light
		v.light_shadows << [f32(0), 0, 0, 0]!
	} else {
		v.lights[0] = light
	}
	if int(v.scene.light_count[0]) < 1 {
		v.scene.light_count = [f32(1), 0, 0, 0]!
	}
	v.scene.light_dir = [direction[0], direction[1], direction[2], 0.0]!
	v.scene.light_color = [color[0], color[1], color[2], 1.0]!
}

// Replaces every light used by the lit shader. The list grows as large as the caller needs.
pub fn (mut v View) set_lights(lights []Light) ! {
	// Validate the whole list before changing the scene, so one bad light cannot leave a partial rig.
	for light in lights {
		validate_light(light)!
	}
	v.lights = lights.clone()
	v.light_shadows = [][4]f32{len: lights.len}
	v.scene.light_count = [f32(lights.len), 0, 0, 0]!
	// Keep the legacy first-light fields useful for the sky shader and callers inspecting the scene.
	if lights.len > 0 {
		first := lights[0]
		v.scene.light_dir = [first.direction[0], first.direction[1], first.direction[2], 0.0]!
		v.scene.light_color = [first.color[0], first.color[1], first.color[2], 1.0]!
	}
}

// Appends one light. This is convenient for point/spot lights added while keeping the sun first.
pub fn (mut v View) add_light(light Light) ! {
	validate_light(light)!
	v.lights << light
	v.light_shadows << [f32(0), 0, 0, 0]!
	v.scene.light_count = [f32(v.lights.len), 0, 0, 0]!
}

// clear_lights removes every light from this view and resets its light count. It is useful when a
// view is reused for a new scene.
pub fn (mut v View) clear_lights() {
	v.scene.light_count = [f32(0), 0, 0, 0]!
	v.lights.clear()
	v.light_shadows.clear()
}

// Selects the indirect-only GI debug output for this view's PBR draws. When enabled, PBR writes
// only the GI diffuse bounce (still tonemapped on direct-LDR windows); direct, IBL and emission
// are hidden. GI strength and the bound GI volume still apply.
pub fn (mut v View) set_gi_debug(enabled bool) {
	v.scene.gi_params[0] = if enabled { f32(1.0) } else { f32(0.0) }
}

// Scales the GI diffuse contribution for this view's PBR draws. The default is 1.0; zero disables
// the indirect term while keeping the bound volume. The value must be finite and non-negative.
pub fn (mut v View) set_gi_strength(strength f32) ! {
	if !finite(strength) || strength < 0 {
		return error('set_gi_strength needs a finite non-negative strength')
	}
	v.scene.gi_params[1] = strength
}

// Ambient fill used by the lit shader. The default is a cool indoor fill; outdoor scenes usually
// want a stronger sky-coloured value.
pub fn (mut v View) set_ambient(color [3]f32) {
	v.scene.ambient = [color[0], color[1], color[2], 1.0]!
}

// World-space camera position for distance fog. Call it before begin_view, or while the view's frame
// is open; defaults to the origin with fog density zero.
pub fn (mut v View) set_camera_position(position [3]f32) {
	v.scene.camera_position = [position[0], position[1], position[2], 1.0]!
}

// Exponential distance fog for the lit pipeline. density 0 disables it; start_distance keeps nearby
// geometry clear. The fog colour is separate from the renderer clear colour so a sky dome can blend
// into the horizon.
pub fn (mut v View) set_fog(color [3]f32, density f32, start_distance f32) ! {
	if density < 0 || start_distance < 0 {
		return error('set_fog needs non-negative density and start distance')
	}
	v.scene.fog_color = [color[0], color[1], color[2], 1.0]!
	v.scene.scene_params[1] = density
	v.scene.scene_params[2] = start_distance
}

// Alpha-test threshold for the lit shader, 0..1. Opaque textures are unaffected (their alpha is 1);
// foliage pipelines use it to discard the transparent parts of leaf and flower atlases.
pub fn (mut v View) set_alpha_cutoff(cutoff f32) ! {
	if cutoff < 0 || cutoff > 1 {
		return error('set_alpha_cutoff must be between 0 and 1')
	}
	v.scene.scene_params[0] = cutoff
}

// Shadow receiver offset and comparison bias for the lit shader. The defaults are tuned for a
// distant sun shadow map: normal offset removes most acne and the small depth bias keeps contact
// shadows attached instead of pushing them metres away.
pub fn (mut v View) set_shadow_options(depth_bias f32, normal_offset f32, darkness f32) ! {
	if depth_bias < 0 || normal_offset < 0 || darkness < 0 || darkness > 1 {
		return error('shadow options need non-negative bias/offset and darkness in 0..1')
	}
	// Keep the active cascade count appended in shadow_params.w when tuning bias.
	v.scene.shadow_params = [depth_bias, normal_offset, darkness, v.scene.shadow_params[3]]!
}

// Shadow edge softness, 0..1. Zero keeps the 3x3 PCF footprint; higher values use a wider
// Gaussian-weighted filter across the shadow tile, so the penumbra grows without a second blur pass.
pub fn (mut v View) set_shadow_softness(softness f32) ! {
	if softness < 0 || softness > 1 {
		return error('shadow softness must be between 0 and 1')
	}
	v.scene.shadow_style[0] = softness
}

// Colored shadow strength, 0..1. A shadow keeps this fraction of the casting light's color in its
// darkest part, so a warm lamp casts a warm shadow and a blue lamp a blue one. Zero is neutral black.
pub fn (mut v View) set_shadow_color_strength(strength f32) ! {
	if strength < 0 || strength > 1 {
		return error('shadow color strength must be between 0 and 1')
	}
	v.scene.shadow_style[1] = strength
}

// forward and up are world-space camera axes. tan_half_fov is tan(fov_y / 2); aspect widens the
// horizontal ray. The scene's existing camera code already has all of these values. Invalid input
// leaves the previous sky basis unchanged, so a NaN or zero camera can never poison the shader.
pub fn (mut v View) set_sky_camera(forward [3]f32, up [3]f32, tan_half_fov f32, aspect f32) {
	if !math.is_finite(f64(tan_half_fov)) || !math.is_finite(f64(aspect)) || tan_half_fov <= 0.0
		|| aspect <= 0.0 {
		return
	}
	if !finite_vec3(forward) || !finite_vec3(up) {
		return
	}
	f := normalize3(forward)
	if vec3_length_squared(f) < 0.0000001 {
		return
	}
	rgh := normalize3(cross3(f, up))
	if vec3_length_squared(rgh) < 0.0000001 {
		return
	}
	u := cross3(rgh, f)
	v.sky_forward_unit = f
	v.sky_right_unit = rgh
	v.sky_up_unit = u
	v.sky_tan_half = tan_half_fov
	v.sky_aspect = aspect
	v.write_sky_basis()
}

// write_sky_basis copies the stored camera basis to the shader values with the requested aspect.
fn (mut v View) write_sky_basis() {
	f := v.sky_forward_unit
	rgh := v.sky_right_unit
	u := v.sky_up_unit
	tan_half := v.sky_tan_half
	aspect := v.sky_aspect
	v.scene.sky_forward = [f[0], f[1], f[2], 0.0]!
	v.scene.sky_right = [rgh[0] * tan_half * aspect, rgh[1] * tan_half * aspect,
		rgh[2] * tan_half * aspect, 0.0]!
	v.scene.sky_up = [u[0] * tan_half, u[1] * tan_half, u[2] * tan_half, 0.0]!
}

// refresh_sky_aspect updates the horizontal sky ray after a window resize. A view that never set a
// sky camera keeps the default scene values.
fn (mut v View) refresh_sky_aspect() {
	if v.sky_tan_half <= 0.0 || v.height == 0 {
		return
	}
	aspect := f32(v.width) / f32(v.height)
	if !math.is_finite(f64(aspect)) || aspect == v.sky_aspect {
		return
	}
	v.sky_aspect = aspect
	v.write_sky_basis()
}

fn finite_vec3(v [3]f32) bool {
	return math.is_finite(f64(v[0])) && math.is_finite(f64(v[1])) && math.is_finite(f64(v[2]))
}

fn vec3_length_squared(v [3]f32) f32 {
	return v[0] * v[0] + v[1] * v[1] + v[2] * v[2]
}

// set_sky_colors sets the zenith, horizon and ground colours used by the procedural sky. The
// defaults give a cool daytime gradient.
pub fn (mut v View) set_sky_colors(zenith [3]f32, horizon [3]f32, ground [3]f32) {
	v.scene.sky_zenith = [zenith[0], zenith[1], zenith[2], 1.0]!
	v.scene.sky_horizon = [horizon[0], horizon[1], horizon[2], 1.0]!
	v.scene.sky_ground = [ground[0], ground[1], ground[2], 1.0]!
}

// glow controls the sun halo, stars the night star field, night the moon and sky darkness, and
// clouds the procedural cloud coverage. Each is in 0..1.
pub fn (mut v View) set_sky_params(glow f32, stars f32, night f32, clouds f32) {
	v.scene.sky_params = [glow, stars, night, clouds]!
}
