module neomys

import math
import neomys.vulkan

// The silhouette a glow's signed distance field describes. All three are evaluated per fragment from
// the quad-local coordinate, so the shape stays sharp at any size and every style option applies to
// all of them.
pub enum GlowShape {
	circle
	square
	diamond
}

// How a glow looks. Every field is independent, so a tight white bloom, a wide color haze, a solid
// ball or a square marker are all the same shader with different numbers.
pub struct GlowStyle {
pub mut:
	// color is the light the glow adds to the frame, in linear RGB; intensity multiplies it, so a
	// value above 1 is a brighter halo.
	color     [3]f32 = [f32(1.0), 1.0, 1.0]!
	intensity f32    = 1.0
	// radius is the glow's half-extent: world units for draw_glow, pixels for draw_glow_2d.
	radius f32 = 0.5
	// falloff is the exponent of the halo's decay: low values spread a wide haze, high values keep a
	// tight bloom around the silhouette.
	falloff f32 = 2.5
	// softness is how wide the core blends into the halo, as a fraction of the radius.
	softness f32 = 0.35
	// core is the solid centre's strength, 0..1. Zero leaves a hollow halo, one gives a solid bright
	// ball.
	core  f32       = 1.0
	shape GlowShape = .circle
}

// One recorded glow batch: the instances live in the frame's sprite buffer, so a batch is just where
// its instances start and how many there are. Consecutive glows that share the projection extend the
// last batch instead of adding a draw, so a frame of lights costs one instanced draw each way.
struct GlowDraw {
mut:
	first_instance u32
	instance_count u32
	// projection is the view-projection for a world-space glow; pixel-space glows use the pass's
	// orthographic matrix instead, which the recorder knows.
	projection  Mat4
	pixel_space bool
}

// The contract every glow entry point shares: inside a frame, with a usable style.
fn (mut r Renderer) check_glow(name string, style GlowStyle) ! {
	r.check_owner_thread()
	if !r.frame_active {
		return error('${name} called outside begin_view/end_view')
	}
	if !valid_glow(style) {
		return error('${name}: radius must be positive, color non-negative and every option finite')
	}
}

// Draws one camera-facing SDF glow at a world position. It lands in the scene pass, after the opaque
// draws, so it is depth-tested against the scene and tonemapped with it; pass the same view-projection
// the lit draws use.
pub fn (mut r Renderer) draw_glow(center [3]f32, camera Camera, view_projection Mat4,
	style GlowStyle) ! {
	r.check_glow('draw_glow', style)!
	right, up, forward := camera_basis(camera)
	r.push_glow(center, right, up, forward, view_projection, style)
}

// The axes a billboard is built from, so the glow entry points read the camera the same way.
fn camera_basis(camera Camera) ([3]f32, [3]f32, [3]f32) {
	forward := normalize3([camera.target[0] - camera.eye[0], camera.target[1] - camera.eye[1],
		camera.target[2] - camera.eye[2]]!)
	right := normalize3(cross3(forward, camera.up))
	return right, cross3(right, forward), forward
}

// Draws one SDF glow in pixel coordinates, over the finished frame (the HUD layer). This is the 2D
// path: radius is in pixels, the shape is axis-aligned, and the glow adds light on top of everything
// drawn so far. Use draw_glow_2d_scene for a 2D glow that should be tonemapped with the scene.
pub fn (mut r Renderer) draw_glow_2d(x f32, y f32, style GlowStyle) ! {
	r.check_glow('draw_glow_2d', style)!
	r.push_glow_2d(x, y, style, false)
}

// The same pixel-space glow, recorded into the HDR scene pass instead of the overlay: it is exposed
// and tonemapped with the lit frame and any post processing sees it.
pub fn (mut r Renderer) draw_glow_2d_scene(x f32, y f32, style GlowStyle) ! {
	r.check_glow('draw_glow_2d_scene', style)!
	r.push_glow_2d(x, y, style, true)
}

// Draws a visible halo for every light with `Light.glow` set, tinted with the light's `color` and
// styled by its own `glow_radius`, `glow_shape`, `glow_falloff`, `glow_softness` and `glow_core`, so
// every source keeps its own look instead of sharing one. The source becomes part of the picture
// instead of only its effect on the scene.
//
// Call it inside begin_view/end_view after the opaque geometry, with the same camera and aspect the
// lit draws use. Directional lights have no position, so they never draw one. Returns how many halos
// were recorded.
pub fn (mut r Renderer) draw_light_glows(view &View, camera Camera, aspect f32) !int {
	if !r.frame_active {
		return error('draw_light_glows called outside begin_view/end_view')
	}
	if !finite(aspect) || aspect <= 0 {
		return error('draw_light_glows needs a positive aspect')
	}
	view_projection := mat4_mul(mat4_perspective(camera.fov_y, aspect, camera.near, camera.far),
		mat4_look_at(camera.eye, camera.target, camera.up))
	_, _, forward := camera_basis(camera)
	mut drawn := 0
	for light in view.lights {
		if !light.glow || light.kind == .directional {
			continue
		}
		// Behind the eye: nothing to see.
		if dot3([light.position[0] - camera.eye[0], light.position[1] - camera.eye[1],
			light.position[2] - camera.eye[2]]!, forward) <= camera.near {
			continue
		}
		// Intensity above 1 widens the light's reach, not its color: cap the tint so a bright or
		// saturated emitter keeps the color it was given instead of clipping to white.
		strength := f32(math.min(f64(light.intensity), 1.0))
		if strength <= 0 {
			continue
		}
		r.draw_glow(light.position, camera, view_projection, GlowStyle{
			color:     light.color
			intensity: strength
			radius:    light.glow_radius
			falloff:   light.glow_falloff
			softness:  light.glow_softness
			core:      light.glow_core
			shape:     light.glow_shape
		})!
		drawn++
	}
	return drawn
}

// Checks that a glow style has a positive radius, non-negative colour and finite options. Invalid
// styles are rejected before they reach the instance buffer.
fn valid_glow(style GlowStyle) bool {
	if !finite(style.radius) || style.radius <= 0 {
		return false
	}
	for channel in style.color {
		if !finite(channel) || channel < 0 {
			return false
		}
	}
	return finite(style.intensity) && finite(style.falloff) && finite(style.softness)
		&& finite(style.core)
}

// Builds a camera-facing glow instance and appends it to the world-space draw list. The camera basis
// and view-projection come from draw_glow.
fn (mut r Renderer) push_glow(center [3]f32, right [3]f32, up [3]f32, forward [3]f32,
	view_projection Mat4, style GlowStyle) {
	radius := style.radius
	instance := glow_instance(center, style,
		[right[0] * radius, right[1] * radius, right[2] * radius]!,
		[up[0] * radius, up[1] * radius, up[2] * radius]!,
		[forward[0] * radius, forward[1] * radius, forward[2] * radius]!)
	r.add_glow_instance(instance, mut r.glow_draws, view_projection, false)
}

// Appends one instance and the batch that covers it, extending the previous batch when it can.
fn (mut r Renderer) add_glow_instance(instance SpriteInstance, mut draws []GlowDraw,
	projection Mat4, pixel_space bool) {
	first := u32(r.glow_instances.len)
	r.glow_instances << instance
	append_glow_draw(mut draws, GlowDraw{
		first_instance: first
		instance_count: 1
		projection:     projection
		pixel_space:    pixel_space
	})
	r.frame_stats.uploaded_bytes += int(sizeof(SpriteInstance))
}

// Builds an axis-aligned pixel-space glow and appends it to the scene or overlay list. The scene flag
// selects which pass will record it.
fn (mut r Renderer) push_glow_2d(x f32, y f32, style GlowStyle, scene bool) {
	radius := style.radius
	instance := glow_instance([f32(x), y, 0.0]!, style, [radius, 0, 0]!, [0, radius, 0]!,
		[f32(0), 0, 1]!)
	if scene {
		r.add_glow_instance(instance, mut r.glow_2d_scene_draws, Mat4{}, true)
	} else {
		r.add_glow_instance(instance, mut r.glow_2d_draws, Mat4{}, true)
	}
}

// Adds a glow batch, extending the previous one when it is the same projection over instances that
// start right where it ended. Each list holds one pipeline, and a projection that differs cannot share
// a push constant, so these are exactly the draws the recorder would issue back to back: merging them
// turns a frame of glows into one instanced draw.
fn append_glow_draw(mut draws []GlowDraw, draw GlowDraw) {
	if draws.len > 0 {
		last := draws.len - 1
		if draws[last].first_instance + draws[last].instance_count == draw.first_instance
			&& draws[last].projection == draw.projection {
			draws[last].instance_count += draw.instance_count
			return
		}
	}
	draws << draw
}

// A glow rides the sprite instance layout: four matrix rows, the tint carrying color + intensity,
// and the UV rectangle carrying (falloff, softness, core, shape).
//
// The transform is a column-vector matrix in the engine's convention (mat4_translate puts the
// translation in the fourth column), so the axes are its three columns and the centre its
// translation. Writing the axes as rows instead only looks right when the axes are axis-aligned.
fn glow_instance(center [3]f32, style GlowStyle, x [3]f32, y [3]f32, z [3]f32) SpriteInstance {
	return SpriteInstance{
		transform: [
			[x[0], y[0], z[0], center[0]]!,
			[x[1], y[1], z[1], center[1]]!,
			[x[2], y[2], z[2], center[2]]!,
			[f32(0), 0, 0, 1.0]!,
		]!
		tint:      [style.color[0], style.color[1], style.color[2], style.intensity]!
		uv:        [style.falloff, style.softness, style.core, f32(int(style.shape))]!
	}
}

// Records the glow batches. World-space glows push their own view-projection; pixel-space glows use
// the pass's orthographic matrix, so the same batch works in the scene and overlay passes.
fn (mut r Renderer) record_glow_draws(cmd vulkan.CommandBuffer, frame FrameSlot, draws []GlowDraw,
	pipeline Pipeline, ortho Mat4) {
	if draws.len == 0 || pipeline.handle == vulkan.Pipeline(0) {
		return
	}
	vulkan.cmd_bind_pipeline(cmd, .graphics, pipeline.handle)
	r.frame_stats.pipeline_binds++
	mut instances := frame.sprite_buffer.handle
	offset := frame.sprite_byte_offset()
	vulkan.cmd_bind_vertex_buffers(cmd, 0, 1, &instances, &offset)
	for draw in draws {
		projection := if draw.pixel_space { ortho } else { draw.projection }
		vulkan.cmd_push_constants(cmd, pipeline.layout, vulkan.shader_stage_vertex_bit, 0,
			u32(sizeof(Mat4)), unsafe { voidptr(&projection[0][0]) })
		vulkan.cmd_draw(cmd, 6, draw.instance_count, 0, draw.first_instance)
		r.frame_stats.draw_calls++
		r.frame_stats.instance_count += int(draw.instance_count)
	}
}

// Returns the dot product of two 3-component vectors. It is the small helper used by the glow
// visibility check.
fn dot3(a [3]f32, b [3]f32) f32 {
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}
