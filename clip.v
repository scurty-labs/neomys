module neomys

import math

// ===========================================================================
// Node animation clips
//
// A clip is a list of channels over node indices. The renderer does not own a
// skeleton: the caller samples a clip and applies the resulting local TRS (or a
// scalar hinge value) to its own node table. That keeps the data path explicit
// and lets the game drive procedural hinges with the same keyframes it would
// load from a glTF animation.
//
// `rotation` values are quaternions in xyzw order; translation and scale use
// xyz. `scalar` reads v[0] and is the escape hatch for a single hinged amount
// (a fin angle, a deploy amount) where a full TRS would be noise.
// ===========================================================================

// AnimPath selects which node value an animation channel drives: translation or scale in xyz,
// rotation as an xyzw quaternion, a scalar hinge value in v[0], or a morph weight list.
pub enum AnimPath {
	translation
	rotation
	scale
	scalar
	weights
}

// AnimKey is one keyframe: time t, xyzw value v, and optional Hermite tangents for CUBICSPLINE
// channels.
pub struct AnimKey {
pub:
	t f32
	v [4]f32
	// Hermite tangents leaving and arriving at this key, in value units per second (the units glTF
	// CUBICSPLINE stores them in). LINEAR and STEP channels leave them zero.
	tangent_in  [4]f32
	tangent_out [4]f32
	// Morph weight values and tangents for AnimPath.weights channels.
	weights             []f32
	weights_tangent_in  []f32
	weights_tangent_out []f32
}

// AnimChannel drives one node property with its keys and interpolation mode. Linear interpolation
// is the default; cubic selects Hermite tangents and wins over linear.
pub struct AnimChannel {
pub:
	node int
	path AnimPath
	keys []AnimKey
	// LINEAR interpolates; STEP holds the previous key until the next one. A
	// glTF sampler maps its `interpolation` string onto this flag.
	linear bool = true
	// cubic selects Hermite interpolation from each key's tangents (glTF CUBICSPLINE). It wins over
	// `linear` when both are set; a zero tangent degrades to the LINEAR span.
	cubic bool
}

// AnimClip is a named animation clip: a duration in seconds and a list of channels. Use sample or a
// AnimPlayer to evaluate it.
pub struct AnimClip {
pub:
	name     string
	duration f32
	channels []AnimChannel
}

// Samples one channel at an absolute clip time. Times outside the key range
// clamp to the first/last key, so a caller can play a clip backwards without a
// separate reverse path. An out-of-range channel is neutral rather than a
// panic: scene code is allowed to probe a clip it did not build.
pub fn (c &AnimClip) sample(channel int, time f32) [4]f32 {
	if channel < 0 || channel >= c.channels.len {
		return [f32(0), 0, 0, 0]!
	}
	return sample_anim_channel(c.channels[channel], time)
}

// The first scalar channel for `node`, or 0 when the clip has none. A node
// with more than one scalar channel is ambiguous; the first one wins.
pub fn (c &AnimClip) sample_scalar(node int, time f32) f32 {
	for channel in c.channels {
		if channel.node == node && channel.path == .scalar {
			return sample_anim_channel(channel, time)[0]
		}
	}
	return 0
}

// Samples one morph weight channel at an absolute clip time and returns every target weight.
// Times clamp outside the key range like sample; STEP, LINEAR and CUBICSPLINE all work per target.
pub fn (c &AnimClip) sample_weights(channel int, time f32) []f32 {
	if channel < 0 || channel >= c.channels.len {
		return []f32{}
	}
	ch := c.channels[channel]
	if ch.keys.len == 0 || ch.keys[0].weights.len == 0 {
		return []f32{}
	}
	if ch.keys.len == 1 {
		return ch.keys[0].weights.clone()
	}
	if time <= ch.keys[0].t {
		return ch.keys[0].weights.clone()
	}
	last := ch.keys[ch.keys.len - 1]
	if time >= last.t {
		return last.weights.clone()
	}
	mut i := 1
	for i < ch.keys.len && ch.keys[i].t < time {
		i++
	}
	a := ch.keys[i - 1]
	b := ch.keys[i]
	span := b.t - a.t
	if span <= 0.0000001 || !ch.linear {
		return a.weights.clone()
	}
	t := clamp_anim01((time - a.t) / span)
	mut out := []f32{len: a.weights.len}
	for w in 0 .. out.len {
		mut va := a.weights[w]
		mut vb := b.weights[w]
		if w < b.weights.len {
			vb = b.weights[w]
		}
		if ch.cubic {
			in_a := if w < a.weights_tangent_out.len { a.weights_tangent_out[w] } else { f32(0) }
			in_b := if w < b.weights_tangent_in.len { b.weights_tangent_in[w] } else { f32(0) }
			t2 := t * t
			t3 := t2 * t
			h00 := 2.0 * t3 - 3.0 * t2 + 1.0
			h10 := t3 - 2.0 * t2 + t
			h01 := -2.0 * t3 + 3.0 * t2
			h11 := t3 - t2
			out[w] = h00 * va + h10 * span * in_a + h01 * vb + h11 * span * in_b
		} else {
			out[w] = anim_lerp(va, vb, t)
		}
	}
	return out
}

// Samples one channel at an absolute clip time. It clamps outside the key range, chooses STEP,
// LINEAR or CUBICSPLINE interpolation, and uses shortest-path slerp for rotations.
fn sample_anim_channel(channel AnimChannel, time f32) [4]f32 {
	if channel.keys.len == 0 {
		return [f32(0), 0, 0, 0]!
	}
	if channel.keys.len == 1 {
		return channel.keys[0].v
	}
	if time <= channel.keys[0].t {
		return channel.keys[0].v
	}
	last := channel.keys[channel.keys.len - 1]
	if time >= last.t {
		return last.v
	}
	mut i := 1
	for i < channel.keys.len && channel.keys[i].t < time {
		i++
	}
	a := channel.keys[i - 1]
	b := channel.keys[i]
	span := b.t - a.t
	if span <= 0.0000001 {
		return b.v
	}
	if !channel.linear {
		// STEP: the previous key holds until the next key's time.
		return a.v
	}
	t := clamp_anim01((time - a.t) / span)
	if channel.cubic {
		return anim_cubic(a, b, span, t, channel.path == .rotation)
	}
	if channel.path == .rotation {
		return anim_quat_slerp(a.v, b.v, t)
	}
	return [
		anim_lerp(a.v[0], b.v[0], t),
		anim_lerp(a.v[1], b.v[1], t),
		anim_lerp(a.v[2], b.v[2], t),
		anim_lerp(a.v[3], b.v[3], t),
	]!
}

// Cubic Hermite between two keys. glTF stores tangents per second, so the normalized span scales them
// into the segment; a rotation result is normalized because interpolated quaternions are not unit
// length in between keys.
fn anim_cubic(a AnimKey, b AnimKey, span f32, t f32, rotation bool) [4]f32 {
	t2 := t * t
	t3 := t2 * t
	h00 := 2.0 * t3 - 3.0 * t2 + 1.0
	h10 := t3 - 2.0 * t2 + t
	h01 := -2.0 * t3 + 3.0 * t2
	h11 := t3 - t2
	mut out := [f32(0), 0, 0, 0]!
	for c in 0 .. 4 {
		out[c] = h00 * a.v[c] + h10 * span * a.tangent_out[c] + h01 * b.v[c] +
			h11 * span * b.tangent_in[c]
	}
	if rotation {
		return anim_quat_normalize(out)
	}
	return out
}

// Shortest-path quaternion slerp. glTF exporters may flip a quaternion's sign
// between keys without changing the rotation; interpolating the raw pair would
// take the long way around (or through zero), so the dot product decides.
fn anim_quat_slerp(a [4]f32, b [4]f32, t f32) [4]f32 {
	qa := anim_quat_normalize(a)
	mut qb := anim_quat_normalize(b)
	mut dot := qa[0] * qb[0] + qa[1] * qb[1] + qa[2] * qb[2] + qa[3] * qb[3]
	if dot < 0 {
		qb = [-qb[0], -qb[1], -qb[2], -qb[3]]!
		dot = -dot
	}
	if dot > 0.9995 {
		// Nearly identical: a normalized lerp is stable and cheaper than a
		// division by a vanishing sin(theta).
		return anim_quat_normalize([
			anim_lerp(qa[0], qb[0], t),
			anim_lerp(qa[1], qb[1], t),
			anim_lerp(qa[2], qb[2], t),
			anim_lerp(qa[3], qb[3], t),
		]!)
	}
	theta := math.acos(math.min(math.max(dot, -1.0), 1.0))
	sin_theta := math.sin(theta)
	w0 := math.sin((1.0 - t) * theta) / sin_theta
	w1 := math.sin(t * theta) / sin_theta
	return anim_quat_normalize([
		qa[0] * w0 + qb[0] * w1,
		qa[1] * w0 + qb[1] * w1,
		qa[2] * w0 + qb[2] * w1,
		qa[3] * w0 + qb[3] * w1,
	]!)
}

// Normalises a quaternion and returns identity for a zero-length input. Keeping every sampled
// rotation unit length avoids scale drift when the caller composes node transforms.
fn anim_quat_normalize(q [4]f32) [4]f32 {
	len := math.sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3])
	if len <= 0.0000001 {
		return [f32(0), 0, 0, 1]!
	}
	return [q[0] / len, q[1] / len, q[2] / len, q[3] / len]!
}

// Linear interpolation between two scalar values. Used by animation channels and quaternion blends.
fn anim_lerp(a f32, b f32, t f32) f32 {
	return a + (b - a) * t
}

// Clamps a value to the 0..1 range. Animation progress and interpolation weights use it so a small
// rounding error cannot sample outside a key span.
fn clamp_anim01(x f32) f32 {
	if x < 0 {
		return 0
	}
	if x > 1 {
		return 1
	}
	return x
}

// ===========================================================================
// Playback
// ===========================================================================

// AnimPlayer holds playback state for a borrowed AnimClip: current time, speed, looping and playing
// flags. The caller must keep the clip alive for the player's lifetime.
pub struct AnimPlayer {
pub mut:
	clip    &AnimClip
	time    f32
	speed   f32 = 1.0
	loop    bool
	playing bool = true
}

// Creates a player for a clip. The player starts at time zero with normal speed, no looping and
// playback enabled; the caller keeps the clip alive for the player's lifetime.
pub fn new_anim_player(clip &AnimClip) AnimPlayer {
	return AnimPlayer{
		clip: unsafe { clip }
	}
}

// Rebinds a player to another clip. The assignment needs the same unsafe block
// as the constructor because V cannot prove the clip outlives the player; the
// caller owns that lifetime.
pub fn (mut p AnimPlayer) set_clip(clip &AnimClip) {
	p.clip = unsafe { clip }
}

// Advances the clock and returns normalized progress. A looping clip wraps;
// a one-shot clip clamps at its duration and stops, so `advance` cannot push a
// finished animation past its last key. Negative speed is supported for
// retraction; a looping clip wraps backwards too.
pub fn (mut p AnimPlayer) advance(dt f32) f32 {
	if !p.playing {
		return p.progress()
	}
	duration := p.clip.duration
	if duration <= 0.0000001 {
		return 0
	}
	p.time += dt * p.speed
	if p.loop {
		p.time = p.time - duration * math.floor(p.time / duration)
		if p.time < 0 {
			p.time += duration
		}
	} else {
		if p.time >= duration {
			p.time = duration
			p.playing = false
		} else if p.time <= 0 {
			p.time = 0
			p.playing = false
		}
	}
	return p.progress()
}

// Returns normalized progress through the clip in 0..1. A zero-duration clip reports 0, which keeps
// HUD and state code free of division-by-zero checks.
pub fn (p &AnimPlayer) progress() f32 {
	if p.clip.duration <= 0.0000001 {
		return 0
	}
	return clamp_anim01(p.time / p.clip.duration)
}
