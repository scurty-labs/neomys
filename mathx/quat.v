module mathx

import math

// Quat is a rotation stored as x, y, z, w. It is right-handed: a positive angle turns
// counter-clockwise when you look down the axis toward the origin.
pub struct Quat {
pub mut:
	x f32
	y f32
	z f32
	w f32
}

// quat builds a quaternion from its four parts.
pub fn quat(x f32, y f32, z f32, w f32) Quat {
	return Quat{
		x: x
		y: y
		z: z
		w: w
	}
}

// quat_identity returns the rotation with no turn.
pub fn quat_identity() Quat {
	return Quat{
		w: 1
	}
}

// quat_from_axis_angle builds a rotation of radians around axis. A zero axis gives no rotation.
pub fn quat_from_axis_angle(axis Vec3, radians f32) Quat {
	unit := axis.normalize()
	if unit.length_squared() == 0 {
		return quat_identity()
	}
	half := radians * 0.5
	sine := f32(math.sin(f64(half)))
	return Quat{
		x: unit.x * sine
		y: unit.y * sine
		z: unit.z * sine
		w: f32(math.cos(f64(half)))
	}
}

// mul composes two rotations: the result applies other first, then q.
pub fn (q Quat) mul(other Quat) Quat {
	return Quat{
		x: q.w * other.x + q.x * other.w + q.y * other.z - q.z * other.y
		y: q.w * other.y - q.x * other.z + q.y * other.w + q.z * other.x
		z: q.w * other.z + q.x * other.y - q.y * other.x + q.z * other.w
		w: q.w * other.w - q.x * other.x - q.y * other.y - q.z * other.z
	}
}

// normalize returns a unit quaternion. A zero quaternion becomes the identity.
pub fn (q Quat) normalize() Quat {
	length := f32(math.sqrt(f64(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)))
	if length < 1.0e-9 {
		return quat_identity()
	}
	return Quat{
		x: q.x / length
		y: q.y / length
		z: q.z / length
		w: q.w / length
	}
}

// rotate turns a vector by this quaternion.
pub fn (q Quat) rotate(v Vec3) Vec3 {
	u := Vec3{
		x: q.x
		y: q.y
		z: q.z
	}
	twice := u.cross(v).mul(2)
	return v + twice.mul(q.w) + u.cross(twice)
}

// to_mat4 returns the rotation as a row-major matrix.
pub fn (q Quat) to_mat4() Mat4 {
	xx := q.x * q.x
	yy := q.y * q.y
	zz := q.z * q.z
	xy := q.x * q.y
	xz := q.x * q.z
	yz := q.y * q.z
	wx := q.w * q.x
	wy := q.w * q.y
	wz := q.w * q.z
	return [
		[1 - 2 * (yy + zz), 2 * (xy - wz), 2 * (xz + wy), 0]!,
		[2 * (xy + wz), 1 - 2 * (xx + zz), 2 * (yz - wx), 0]!,
		[2 * (xz - wy), 2 * (yz + wx), 1 - 2 * (xx + yy), 0]!,
		[f32(0), 0, 0, 1]!,
	]!
}

// quat_from_euler builds a rotation from Euler angles in radians. It applies X first, then Y,
// then Z, which is the order Node3D uses for local transforms.
pub fn quat_from_euler(euler Vec3) Quat {
	qx := quat_from_axis_angle(vec3(1.0, 0.0, 0.0), euler.x)
	qy := quat_from_axis_angle(vec3(0.0, 1.0, 0.0), euler.y)
	qz := quat_from_axis_angle(vec3(0.0, 0.0, 1.0), euler.z)
	return qz.mul(qy.mul(qx))
}

// quat_to_euler converts a quaternion back to Euler angles in radians with the same X, Y, Z
// order as quat_from_euler. At the gimbal limit it keeps Z at zero.
pub fn quat_to_euler(q Quat) Vec3 {
	unit := q.normalize()
	m := unit.to_mat4()
	mut sy := -m[2][0]
	if sy > 1.0 {
		sy = 1.0
	}
	if sy < -1.0 {
		sy = -1.0
	}
	y := f32(math.asin(f64(sy)))
	cy := f32(math.cos(f64(y)))
	if cy > 0.000001 || cy < -0.000001 {
		return vec3(f32(math.atan2(f64(m[2][1]), f64(m[2][2]))), y,
			f32(math.atan2(f64(m[1][0]), f64(m[0][0]))))
	}
	return vec3(f32(math.atan2(f64(-m[1][2]), f64(m[1][1]))), y, 0.0)
}

pub fn (q Quat) str() string {
	return 'Quat(${q.x:g}, ${q.y:g}, ${q.z:g}, ${q.w:g})'
}
