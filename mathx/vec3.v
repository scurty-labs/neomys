module mathx

import math

// Vec3 is a 3D vector. The engine uses a right-handed world with y up.
pub struct Vec3 {
pub mut:
	x f32
	y f32
	z f32
}

// vec3 builds a vector.
pub fn vec3(x f32, y f32, z f32) Vec3 {
	return Vec3{
		x: x
		y: y
		z: z
	}
}

// vec3_zero returns (0, 0, 0).
pub fn vec3_zero() Vec3 {
	return Vec3{}
}

pub fn (a Vec3) + (b Vec3) Vec3 {
	return Vec3{
		x: a.x + b.x
		y: a.y + b.y
		z: a.z + b.z
	}
}

pub fn (a Vec3) - (b Vec3) Vec3 {
	return Vec3{
		x: a.x - b.x
		y: a.y - b.y
		z: a.z - b.z
	}
}

pub fn (a Vec3) == (b Vec3) bool {
	return a.x == b.x && a.y == b.y && a.z == b.z
}

// mul scales every part. V cannot mix types in an operator, so this stays a method.
pub fn (v Vec3) mul(scalar f32) Vec3 {
	return Vec3{
		x: v.x * scalar
		y: v.y * scalar
		z: v.z * scalar
	}
}

// div divides every part.
pub fn (v Vec3) div(scalar f32) Vec3 {
	return Vec3{
		x: v.x / scalar
		y: v.y / scalar
		z: v.z / scalar
	}
}

pub fn (v Vec3) dot(b Vec3) f32 {
	return v.x * b.x + v.y * b.y + v.z * b.z
}

pub fn (v Vec3) cross(b Vec3) Vec3 {
	return Vec3{
		x: v.y * b.z - v.z * b.y
		y: v.z * b.x - v.x * b.z
		z: v.x * b.y - v.y * b.x
	}
}

pub fn (v Vec3) length_squared() f32 {
	return v.dot(v)
}

pub fn (v Vec3) length() f32 {
	return f32(math.sqrt(f64(v.dot(v))))
}

// distance returns the length of a - b.
pub fn (v Vec3) distance(b Vec3) f32 {
	return (v - b).length()
}

// normalize returns a unit vector, or the zero vector for zero input.
pub fn (v Vec3) normalize() Vec3 {
	length := v.length()
	if length < 1.0e-9 {
		return vec3_zero()
	}
	return v.div(length)
}

// lerp mixes this vector with b.
pub fn (v Vec3) lerp(b Vec3, t f32) Vec3 {
	return Vec3{
		x: v.x + (b.x - v.x) * t
		y: v.y + (b.y - v.y) * t
		z: v.z + (b.z - v.z) * t
	}
}

pub fn (v Vec3) str() string {
	return '(${v.x:g}, ${v.y:g}, ${v.z:g})'
}
