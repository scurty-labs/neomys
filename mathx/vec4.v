module mathx

import math

// Vec4 is a 4D vector. Use it for homogeneous points and for RGBA colors.
pub struct Vec4 {
pub mut:
	x f32
	y f32
	z f32
	w f32
}

// vec4 builds a vector.
pub fn vec4(x f32, y f32, z f32, w f32) Vec4 {
	return Vec4{
		x: x
		y: y
		z: z
		w: w
	}
}

pub fn vec4_zero() Vec4 {
	return Vec4{}
}

pub fn (a Vec4) + (b Vec4) Vec4 {
	return Vec4{
		x: a.x + b.x
		y: a.y + b.y
		z: a.z + b.z
		w: a.w + b.w
	}
}

pub fn (a Vec4) - (b Vec4) Vec4 {
	return Vec4{
		x: a.x - b.x
		y: a.y - b.y
		z: a.z - b.z
		w: a.w - b.w
	}
}

pub fn (a Vec4) == (b Vec4) bool {
	return a.x == b.x && a.y == b.y && a.z == b.z && a.w == b.w
}

// mul scales every part. V cannot mix types in an operator, so this stays a method.
pub fn (v Vec4) mul(scalar f32) Vec4 {
	return Vec4{
		x: v.x * scalar
		y: v.y * scalar
		z: v.z * scalar
		w: v.w * scalar
	}
}

pub fn (v Vec4) div(scalar f32) Vec4 {
	if scalar == 0 {
		return vec4_zero()
	}
	return Vec4{
		x: v.x / scalar
		y: v.y / scalar
		z: v.z / scalar
		w: v.w / scalar
	}
}

pub fn (v Vec4) dot(b Vec4) f32 {
	return v.x * b.x + v.y * b.y + v.z * b.z + v.w * b.w
}

pub fn (v Vec4) length() f32 {
	return f32(math.sqrt(f64(v.dot(v))))
}

pub fn (v Vec4) normalize() Vec4 {
	length := v.length()
	if length < 1.0e-9 {
		return vec4_zero()
	}
	return v.div(length)
}

pub fn (v Vec4) lerp(b Vec4, t f32) Vec4 {
	return Vec4{
		x: v.x + (b.x - v.x) * t
		y: v.y + (b.y - v.y) * t
		z: v.z + (b.z - v.z) * t
		w: v.w + (b.w - v.w) * t
	}
}

pub fn (v Vec4) str() string {
	return '(${v.x:g}, ${v.y:g}, ${v.z:g}, ${v.w:g})'
}
