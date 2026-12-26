module mathx

import math

// Vec2 is a 2D vector. In screen space y points down, so a positive rotation turns clockwise.
pub struct Vec2 {
pub mut:
	x f32
	y f32
}

// vec2 builds a vector.
pub fn vec2(x f32, y f32) Vec2 {
	return Vec2{
		x: x
		y: y
	}
}

// vec2_zero returns (0, 0).
pub fn vec2_zero() Vec2 {
	return Vec2{}
}

pub fn (a Vec2) + (b Vec2) Vec2 {
	return Vec2{
		x: a.x + b.x
		y: a.y + b.y
	}
}

pub fn (a Vec2) - (b Vec2) Vec2 {
	return Vec2{
		x: a.x - b.x
		y: a.y - b.y
	}
}

pub fn (a Vec2) == (b Vec2) bool {
	return a.x == b.x && a.y == b.y
}

// mul scales both parts. V cannot mix types in an operator, so this stays a method.
pub fn (v Vec2) mul(scalar f32) Vec2 {
	return Vec2{
		x: v.x * scalar
		y: v.y * scalar
	}
}

// div divides both parts.
pub fn (v Vec2) div(scalar f32) Vec2 {
	return Vec2{
		x: v.x / scalar
		y: v.y / scalar
	}
}

pub fn (v Vec2) dot(b Vec2) f32 {
	return v.x * b.x + v.y * b.y
}

// cross returns the scalar z part of the 3D cross product.
pub fn (v Vec2) cross(b Vec2) f32 {
	return v.x * b.y - v.y * b.x
}

pub fn (v Vec2) length_squared() f32 {
	return v.dot(v)
}

pub fn (v Vec2) length() f32 {
	return f32(math.sqrt(f64(v.dot(v))))
}

// distance returns the length of a - b.
pub fn (v Vec2) distance(b Vec2) f32 {
	return (v - b).length()
}

// normalize returns a unit vector, or the zero vector for zero input.
pub fn (v Vec2) normalize() Vec2 {
	length := v.length()
	if length < 1.0e-9 {
		return vec2_zero()
	}
	return v.div(length)
}

// lerp mixes this vector with b.
pub fn (v Vec2) lerp(b Vec2, t f32) Vec2 {
	return Vec2{
		x: v.x + (b.x - v.x) * t
		y: v.y + (b.y - v.y) * t
	}
}

// rotate turns the vector by radians around the origin. Screen space turns clockwise.
pub fn (v Vec2) rotate(radians f32) Vec2 {
	c := f32(math.cos(f64(radians)))
	s := f32(math.sin(f64(radians)))
	return Vec2{
		x: v.x * c - v.y * s
		y: v.x * s + v.y * c
	}
}

// angle returns atan2(y, x) in radians.
pub fn (v Vec2) angle() f32 {
	return f32(math.atan2(f64(v.y), f64(v.x)))
}

pub fn (v Vec2) str() string {
	return '(${v.x:g}, ${v.y:g})'
}
