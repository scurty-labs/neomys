module main

import neomys
import math

// Focused, headless coverage for authored clip playback. No renderer: the clip
// layer is pure data, so it can be tested on any machine including CI without a
// GPU.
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

fn absf(x f32) f32 {
	return if x < 0 { -x } else { x }
}

fn near(a f32, b f32, eps f32) bool {
	return absf(a - b) <= eps
}

fn run() ! {
	scalar := neomys.AnimClip{
		name:     'hinge'
		duration: 2.0
		channels: [
			neomys.AnimChannel{
				node: 3
				path: .scalar
				keys: [
					neomys.AnimKey{ t: 0.0, v: [f32(0), 0, 0, 0]! },
					neomys.AnimKey{ t: 1.0, v: [f32(10), 0, 0, 0]! },
					neomys.AnimKey{ t: 2.0, v: [f32(20), 0, 0, 0]! },
				]
			},
		]
	}
	// Clamp at both ends, linear in between.
	expect(near(scalar.sample(0, -5.0)[0], 0.0, 0.0001), 'scalar clamps before first key')!
	expect(near(scalar.sample(0, 0.5)[0], 5.0, 0.0001), 'scalar interpolates')!
	expect(near(scalar.sample(0, 1.5)[0], 15.0, 0.0001), 'scalar interpolates second span')!
	expect(near(scalar.sample(0, 9.0)[0], 20.0, 0.0001), 'scalar clamps after last key')!
	expect(near(scalar.sample_scalar(3, 0.25), 2.5, 0.0001), 'sample_scalar finds node channel')!
	expect(near(scalar.sample_scalar(99, 0.25), 0.0, 0.0001), 'sample_scalar misses neutral')!
	// An out-of-range channel index is neutral, not a crash.
	expect(near(scalar.sample(7, 0.5)[0], 0.0, 0.0001), 'missing channel is neutral')!

	step := neomys.AnimClip{
		name:     'step'
		duration: 1.0
		channels: [
			neomys.AnimChannel{
				node:   0
				path:   .translation
				linear: false
				keys:   [
					neomys.AnimKey{ t: 0.0, v: [f32(0), 0, 0, 0]! },
					neomys.AnimKey{ t: 1.0, v: [f32(5), 0, 0, 0]! },
				]
			},
		]
	}
	expect(near(step.sample(0, 0.99)[0], 0.0, 0.0001), 'STEP holds the previous key')!
	expect(near(step.sample(0, 1.0)[0], 5.0, 0.0001), 'STEP switches on the key')!

	// Shortest-path slerp: a quarter turn about +Z and the same rotation with a
	// negated quaternion must produce the same midpoint (z,w = 0.7071).
	rot := neomys.AnimClip{
		name:     'turn'
		duration: 1.0
		channels: [
			neomys.AnimChannel{
				node: 1
				path: .rotation
				keys: [
					neomys.AnimKey{ t: 0.0, v: [f32(0), 0, 0, 1]! },
					neomys.AnimKey{ t: 1.0, v: [f32(0), 0, 1, 0]! },
				]
			},
		]
	}
	mid := rot.sample(0, 0.5)
	expect(near(mid[2], 0.7071, 0.001) && near(mid[3], 0.7071, 0.001),
		'quaternion slerp midpoint')!
	flipped := neomys.AnimClip{
		name:     'turn-flipped'
		duration: 1.0
		channels: [
			neomys.AnimChannel{
				node: 1
				path: .rotation
				keys: [
					neomys.AnimKey{ t: 0.0, v: [f32(0), 0, 0, 1]! },
					neomys.AnimKey{ t: 1.0, v: [f32(0), 0, -1, 0]! },
				]
			},
		]
	}
	fmid := flipped.sample(0, 0.5)
	expect(near(fmid[3], 0.7071, 0.001) && near(absf(fmid[2]), 0.7071, 0.001),
		'quaternion slerp takes the short path across a sign flip')!

	// Playback: one-shot clamps and stops, loop wraps, negative speed retracts.
	one_shot := neomys.AnimClip{ name: 'once', duration: 2.0, channels: [] }
	mut player := neomys.new_anim_player(&one_shot)
	expect(near(player.advance(1.0), 0.5, 0.0001), 'player progress halfway')!
	expect(near(player.advance(5.0), 1.0, 0.0001), 'one-shot clamps at the end')!
	expect(!player.playing, 'one-shot stops at the end')!
	mut looping := neomys.new_anim_player(&one_shot)
	looping.loop = true
	expect(near(looping.advance(2.5), 0.25, 0.0001), 'looping player wraps')!
	mut reverse := neomys.new_anim_player(&one_shot)
	reverse.time = 1.0
	reverse.speed = -1.0
	expect(near(reverse.advance(0.5), 0.25, 0.0001), 'negative speed retracts')!

	// glTF channel data maps onto the same clip: STEP stays STEP, and values
	// beyond xyz are preserved for rotation.
	animation := neomys.GltfAnimation{
		name:     'Hover'
		duration: 2.0
		channels: [
			neomys.GltfAnimationChannel{
				node:   -1
				path:   'translation'
				times:  [f32(0), 2]
				values: [[f32(0), 0, 0]!, [f32(2), 4, 6]!]
			},
			neomys.GltfAnimationChannel{
				node:          0
				path:          'rotation'
				times:         [f32(0), 1]
				values:        [[f32(0), 0, 0, 1]!, [f32(0), 0, 1, 0]!]
				interpolation: 'STEP'
			},
		]
	}
	clip := animation.to_clip()
	expect(clip.duration == 2.0, 'glTF clip duration')!
	expect(clip.channels.len == 2, 'glTF clip channel count')!
	expect(near(clip.sample(0, 1.0)[1], 2.0, 0.0001), 'glTF translation interpolates')!
	expect(!clip.channels[1].linear, 'glTF STEP maps to a held channel')!

	// CUBICSPLINE keeps its Hermite tangents. With an out tangent of 1/s and a zero in tangent
	// the midpoint is h10 + h01*2 = 0.125 + 1.0 = 1.125, not the linear 1.0.
	cubic_animation := neomys.GltfAnimation{
		name:     'Cubic'
		duration: 1.0
		channels: [
			neomys.GltfAnimationChannel{
				node:          -1
				path:          'translation'
				times:         [f32(0), 1]
				values:        [
					[f32(0), 0, 0]!,
					[f32(0), 0, 0]!,
					[f32(1), 0, 0]!,
					[f32(0), 0, 0]!,
					[f32(2), 0, 0]!,
					[f32(0), 0, 0]!,
				]
				interpolation: 'CUBICSPLINE'
			},
		]
	}
	cubic_clip := cubic_animation.to_clip()
	expect(cubic_clip.channels[0].cubic, 'CUBICSPLINE maps to a cubic channel')!
	expect(near(cubic_clip.channels[0].keys[0].tangent_out[0], 1.0, 0.0001),
		'CUBICSPLINE keeps the out tangent')!
	expect(near(cubic_clip.sample(0, 0.5)[0], 1.125, 0.0001),
		'cubic Hermite uses the segment tangents')!
	expect(near(cubic_clip.sample(0, 1.0)[0], 2.0, 0.0001), 'cubic reaches the next key')!
	// A cubic rotation is normalized after interpolation instead of slerped.
	cubic_rotation := neomys.GltfAnimation{
		name:     'CubicTurn'
		duration: 1.0
		channels: [
			neomys.GltfAnimationChannel{
				node:          -1
				path:          'rotation'
				times:         [f32(0), 1]
				values:        [
					[f32(0), 0, 0, 0]!,
					[f32(0), 0, 0, 1]!,
					[f32(0), 0, 0, 0]!,
					[f32(0), 0, 0, 0]!,
					[f32(0), 0, 1, 0]!,
					[f32(0), 0, 0, 0]!,
				]
				interpolation: 'CUBICSPLINE'
			},
		]
	}
	q := cubic_rotation.to_clip().sample(0, 0.5)
	qlen := f32(math.sqrt(f64(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3])))
	expect(near(qlen, 1.0, 0.0001), 'cubic rotation stays unit length')!

	println('ok: animation clips and glTF animation mapping')
}
