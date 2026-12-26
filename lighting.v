module neomys

import math

// Typed lights are stored in a per-view storage buffer, so the light list has no fixed count. A
// single-map view shadows the first directional light; a view on a shadow atlas shadows every light
// flagged casts_shadow, each from its own tile (cascades for the sun, one tile per spot, six faces
// per point).

// The renderer's arbitrary scene scale is calibrated so a 100,000 lux sun and a 1,000 cd local light
// both map to intensity 1.0. Exposure helpers use the same reference, so a physically lit scene at
// EV100 0 matches the legacy arbitrary-unit examples.
pub const lux_reference = 100000.0

// candela_reference is the luminous intensity that maps to physical intensity 1.0. It uses the same
// scale as lux_reference, so a 1,000 cd light matches a 100,000 lux sun.
pub const candela_reference = 1000.0

// LightKind selects the light type: directional, point or spot.
pub enum LightKind {
	directional = 0
	point       = 1
	spot        = 2
}

// Physical light units. Arbitrary keeps the original intensity scale used by existing examples;
// lux applies to directional lights and candela to point/spot lights.
pub enum LightUnits {
	arbitrary
	lux
	candela
}

// Light describes one typed light: kind, direction or position, colour, intensity and units, range,
// spot cone angles, and optional shadow and glow settings. Build one with directional_light,
// point_light or spot_light.
pub struct Light {
pub mut:
	kind LightKind = .directional
	// direction is the direction the light travels. Used by directional and spot lights.
	direction [3]f32
	position  [3]f32
	// color is the light's linear RGB tint, applied to every kind. It multiplies intensity, so it can
	// go above 1.0 for a brighter emitter; the diffuse and specular response are both tinted, which is
	// what makes a red lamp wash a wall red instead of only brightening it.
	color         [3]f32     = [f32(1.0), 1.0, 1.0]!
	intensity     f32        = 1.0
	units         LightUnits = .arbitrary
	range         f32        = 10.0
	inner_degrees f32        = 20.0
	outer_degrees f32        = 30.0
	casts_shadow  bool
	// glow draws a visible halo at the light's position, sized by glow_radius in world units, so the
	// light itself is part of the frame instead of only its effect. A directional light has no
	// position and never draws one. Draw them with renderer.draw_light_glows inside the frame.
	glow        bool
	glow_radius f32 = 0.5
	// The rest of the halo's look, per light: the same knobs GlowStyle exposes. Two sources can share
	// a color and still read apart, a marker square next to a soft bloom.
	glow_shape    GlowShape = .circle
	glow_falloff  f32       = 2.5
	glow_softness f32       = 0.35
	glow_core     f32       = 1.0
}

// Builds a directional light from a direction, linear RGB colour and intensity. It is the concise
// constructor for sun or moon lights.
pub fn directional_light(direction [3]f32, color [3]f32, intensity f32) Light {
	return Light{
		kind:      .directional
		direction: direction
		color:     color
		intensity: intensity
	}
}

// Builds a point light at a position with a colour, intensity and falloff range. Use it for local
// lamps, sparks and explosions.
pub fn point_light(position [3]f32, color [3]f32, intensity f32, range f32) Light {
	return Light{
		kind:      .point
		position:  position
		color:     color
		intensity: intensity
		range:     range
	}
}

// Builds a spot light with a position, direction, colour, intensity, range and cone angles. Use it
// for headlights, spotlights and focused beams.
pub fn spot_light(position [3]f32, direction [3]f32, color [3]f32, intensity f32, range f32,
	inner_degrees f32, outer_degrees f32) Light {
	return Light{
		kind:          .spot
		position:      position
		direction:     direction
		color:         color
		intensity:     intensity
		range:         range
		inner_degrees: inner_degrees
		outer_degrees: outer_degrees
	}
}

// Returns the Euclidean length of a 3D vector. Light validation uses it to reject zero directions and
// ranges.
fn vec_length(v [3]f32) f32 {
	return f32(math.sqrt(f64(v[0] * v[0] + v[1] * v[1] + v[2] * v[2])))
}

// Returns a unit-length copy of a vector, or the zero vector when it is too short. It avoids division
// by zero in light math.
fn normalize3(v [3]f32) [3]f32 {
	length := vec_length(v)
	if length <= 0.000001 {
		return [f32(0), 0, 0]!
	}
	return [v[0] / length, v[1] / length, v[2] / length]!
}

// NaN and both infinities fail this: x - x is NaN for all three, and exactly zero otherwise.
fn finite(value f32) bool {
	return value - value == 0
}

// Rejects invalid light values before they reach the shader: negative or non-finite intensity and
// colour, wrong units, bad cones and bad glow settings.
fn validate_light(light Light) ! {
	if !finite(light.intensity) || light.intensity < 0 {
		return error('light intensity must be finite and non-negative')
	}
	if !finite(light.range) || light.range < 0 {
		return error('light range must be finite and non-negative')
	}
	// color is linear RGB and multiplies the intensity, so values above 1 are a bright/deeply
	// saturated emitter; negative or NaN channels would subtract light or poison the frame.
	for channel in light.color {
		if !finite(channel) || channel < 0 {
			return error('light color channels must be finite and non-negative')
		}
	}
	if light.units == .lux && light.kind != .directional {
		return error('lux is only valid for directional lights')
	}
	if light.units == .candela && light.kind == .directional {
		return error('candela is only valid for point and spot lights')
	}
	// Positions and directions are copied into the scene uniform unchanged. A NaN there would
	// poison every shaded fragment, and a zero-length check alone does not catch NaN because all
	// comparisons with NaN are false.
	for value in light.position {
		if !finite(value) {
			return error('light position must be finite')
		}
	}
	for value in light.direction {
		if !finite(value) {
			return error('light direction must be finite')
		}
	}
	if !finite(light.inner_degrees) || !finite(light.outer_degrees) {
		return error('spot light cone angles must be finite')
	}
	if light.kind == .directional && vec_length(light.direction) <= 0.000001 {
		return error('directional light needs a non-zero direction')
	}
	if light.kind == .spot {
		if vec_length(light.direction) <= 0.000001 {
			return error('spot light needs a non-zero direction')
		}
		if light.inner_degrees < 0 || light.outer_degrees <= light.inner_degrees
			|| light.outer_degrees > 90 {
			return error('spot light needs 0 <= inner < outer <= 90 degrees')
		}
	}
	if light.kind != .directional && light.range <= 0 {
		return error('point and spot lights need a positive range')
	}
	if light.glow && light.kind != .directional {
		if !finite(light.glow_radius) || light.glow_radius <= 0 {
			return error('a glowing light needs a positive glow_radius')
		}
		if !finite(light.glow_falloff) || light.glow_falloff <= 0 {
			return error('a glowing light needs a positive glow_falloff')
		}
		if !finite(light.glow_softness) || light.glow_softness < 0 || light.glow_softness > 1 {
			return error('glow_softness must be within 0..1')
		}
		if !finite(light.glow_core) || light.glow_core < 0 || light.glow_core > 1 {
			return error('glow_core must be within 0..1')
		}
	}
}

// Converts a spot light's inner and outer angles to cosines for the shader's cone test.
fn light_spot_cosines(light Light) (f32, f32) {
	inner := f32(math.cos(f64(light.inner_degrees) * 0.017453292519943295))
	outer := f32(math.cos(f64(light.outer_degrees) * 0.017453292519943295))
	return inner, outer
}

// Converts a light's intensity from lux or candela to the renderer's arbitrary scale. Arbitrary lights
// pass through unchanged.
fn light_intensity(light Light) f32 {
	return match light.units {
		.arbitrary { light.intensity }
		.lux { light.intensity / lux_reference }
		.candela { light.intensity / candela_reference }
	}
}

// pbr_fast_directional_light reports whether a view's light list can use the lean PBR direct-light
// path: exactly one directional light that does not sample a shadow map. The second result is the
// light's effective intensity for the shader.
fn pbr_fast_directional_light(view &View) (bool, f32) {
	if view.lights.len != 1 {
		return false, f32(0.0)
	}
	light := view.lights[0]
	if light.kind != .directional || light.casts_shadow {
		return false, f32(0.0)
	}
	return true, light_intensity(light)
}

// EV100 that keeps a lux-measured directional light at the same tonemapped brightness as the
// arbitrary-unit reference. 100,000 lux is EV100 0; halving the illuminance lowers EV100 by one.
pub fn ev100_for_lux(lux f32) f32 {
	if lux <= 0 {
		return 0
	}
	return f32(math.log2(f64(lux / lux_reference)))
}

// EV100 that keeps a candela-measured point/spot light at the same tonemapped brightness as the
// arbitrary-unit reference. 1,000 cd is EV100 0; halving the intensity lowers EV100 by one.
pub fn ev100_for_candela(candela f32) f32 {
	if candela <= 0 {
		return 0
	}
	return f32(math.log2(f64(candela / candela_reference)))
}
