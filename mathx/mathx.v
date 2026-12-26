module mathx

import math

// mathx holds the small value types the engine shares: vectors, matrices, quaternions, rects,
// transforms, curves and a seeded random generator.
//
// Everything is 32-bit, copies like a number, and allocates nothing. Angles are radians. 3D uses a
// right-handed world with y up. 2D uses y down, so positive rotation turns clockwise on screen.
// `Rect` stores min/max corners; use `rect_from_size` when you think in top-left corner and size.

// Row-major 4x4 matrices with column vectors: `mat4_mul(a, b)` applies b first, then a, so
// `mat4_mul(projection, mat4_mul(view, model))` is the usual model-view-projection order.
//
// The vertex shader multiplies from the left (`v * mvp`): GLSL reads a mat4 column by column, so
// row-major data arrives transposed and the row-vector product gives `mvp * v` back.
pub type Mat4 = [4][4]f32

// mat4_identity returns the 4x4 identity matrix.
pub fn mat4_identity() Mat4 {
	return [
		[f32(1), 0, 0, 0]!,
		[0, 1, 0, 0]!,
		[0, 0, 1, 0]!,
		[0, 0, 0, 1]!,
	]!
}

// mat4_mul returns the matrix product a * b: it applies b first, then a.
pub fn mat4_mul(a Mat4, b Mat4) Mat4 {
	b00 := b[0][0]
	b01 := b[0][1]
	b02 := b[0][2]
	b03 := b[0][3]
	b10 := b[1][0]
	b11 := b[1][1]
	b12 := b[1][2]
	b13 := b[1][3]
	b20 := b[2][0]
	b21 := b[2][1]
	b22 := b[2][2]
	b23 := b[2][3]
	b30 := b[3][0]
	b31 := b[3][1]
	b32 := b[3][2]
	b33 := b[3][3]
	return [
		[
			a[0][0] * b00 + a[0][1] * b10 + a[0][2] * b20 + a[0][3] * b30,
			a[0][0] * b01 + a[0][1] * b11 + a[0][2] * b21 + a[0][3] * b31,
			a[0][0] * b02 + a[0][1] * b12 + a[0][2] * b22 + a[0][3] * b32,
			a[0][0] * b03 + a[0][1] * b13 + a[0][2] * b23 + a[0][3] * b33,
		]!,
		[
			a[1][0] * b00 + a[1][1] * b10 + a[1][2] * b20 + a[1][3] * b30,
			a[1][0] * b01 + a[1][1] * b11 + a[1][2] * b21 + a[1][3] * b31,
			a[1][0] * b02 + a[1][1] * b12 + a[1][2] * b22 + a[1][3] * b32,
			a[1][0] * b03 + a[1][1] * b13 + a[1][2] * b23 + a[1][3] * b33,
		]!,
		[
			a[2][0] * b00 + a[2][1] * b10 + a[2][2] * b20 + a[2][3] * b30,
			a[2][0] * b01 + a[2][1] * b11 + a[2][2] * b21 + a[2][3] * b31,
			a[2][0] * b02 + a[2][1] * b12 + a[2][2] * b22 + a[2][3] * b32,
			a[2][0] * b03 + a[2][1] * b13 + a[2][2] * b23 + a[2][3] * b33,
		]!,
		[
			a[3][0] * b00 + a[3][1] * b10 + a[3][2] * b20 + a[3][3] * b30,
			a[3][0] * b01 + a[3][1] * b11 + a[3][2] * b21 + a[3][3] * b31,
			a[3][0] * b02 + a[3][1] * b12 + a[3][2] * b22 + a[3][3] * b32,
			a[3][0] * b03 + a[3][1] * b13 + a[3][2] * b23 + a[3][3] * b33,
		]!,
	]!
}

// mat4_mul_vec4 multiplies a row-major matrix by a column vector.
pub fn mat4_mul_vec4(m Mat4, v [4]f32) [4]f32 {
	return [
		m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2] + m[0][3] * v[3],
		m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2] + m[1][3] * v[3],
		m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2] + m[2][3] * v[3],
		m[3][0] * v[0] + m[3][1] * v[1] + m[3][2] * v[2] + m[3][3] * v[3],
	]!
}

// mat4_translate returns a matrix that translates by x, y and z.
pub fn mat4_translate(x f32, y f32, z f32) Mat4 {
	return [
		[f32(1), 0, 0, x]!,
		[0, 1, 0, y]!,
		[0, 0, 1, z]!,
		[0, 0, 0, 1]!,
	]!
}

// mat4_scale returns a matrix that scales by x, y and z.
pub fn mat4_scale(x f32, y f32, z f32) Mat4 {
	return [
		[x, 0, 0, 0]!,
		[0, y, 0, 0]!,
		[0, 0, z, 0]!,
		[0, 0, 0, 1]!,
	]!
}

// mat4_rotate_x returns a rotation around the X axis by radians.
pub fn mat4_rotate_x(radians f32) Mat4 {
	c := f32(math.cos(f64(radians)))
	s := f32(math.sin(f64(radians)))
	return [
		[f32(1), 0, 0, 0]!,
		[0, c, -s, 0]!,
		[0, s, c, 0]!,
		[0, 0, 0, 1]!,
	]!
}

// mat4_rotate_y returns a rotation around the Y axis by radians.
pub fn mat4_rotate_y(radians f32) Mat4 {
	c := f32(math.cos(f64(radians)))
	s := f32(math.sin(f64(radians)))
	return [
		[c, 0, s, 0]!,
		[0, 1, 0, 0]!,
		[-s, 0, c, 0]!,
		[0, 0, 0, 1]!,
	]!
}

pub fn mat4_rotate_z(radians f32) Mat4 {
	c := f32(math.cos(f64(radians)))
	s := f32(math.sin(f64(radians)))
	return [
		[c, -s, 0, 0]!,
		[s, c, 0, 0]!,
		[0, 0, 1, 0]!,
		[0, 0, 0, 1]!,
	]!
}

// Vulkan clip space: y down, depth 0 at the near plane and 1 at the far plane. The camera looks down
// -Z in view space, so this maps z = -near to 0 and z = -far to 1.
pub fn mat4_perspective(fov_y_radians f32, aspect f32, near f32, far f32) Mat4 {
	f := f32(1) / f32(math.tan(f64(fov_y_radians) * 0.5))
	return [
		[f / aspect, 0, 0, 0]!,
		[0, -f, 0, 0]!,
		[0, 0, far / (near - far), near * far / (near - far)]!,
		[0, 0, -1, 0]!,
	]!
}

// mat4_look_at returns a view matrix from eye toward target, with up as the up direction.
pub fn mat4_look_at(eye [3]f32, target [3]f32, up [3]f32) Mat4 {
	forward := vec3_normalize(vec3_sub(target, eye))
	side := vec3_normalize(vec3_cross(forward, up))
	upward := vec3_cross(side, forward)
	return [
		[side[0], side[1], side[2], -vec3_dot(side, eye)]!,
		[upward[0], upward[1], upward[2], -vec3_dot(upward, eye)]!,
		[-forward[0], -forward[1], -forward[2], vec3_dot(forward, eye)]!,
		[f32(0), 0, 0, 1]!,
	]!
}

// Vulkan orthographic projection: x/y span the given bounds and depth maps near to 0, far to 1.
// The light view looks down -Z, so callers pass positive near/far distances.
pub fn mat4_ortho(left f32, right f32, bottom f32, top f32, near f32, far f32) Mat4 {
	return [
		[f32(2) / (right - left), 0, 0, -(right + left) / (right - left)]!,
		[0, 2 / (top - bottom), 0, -(top + bottom) / (top - bottom)]!,
		[0, 0, 1 / (near - far), near / (near - far)]!,
		[f32(0), 0, 0, 1]!,
	]!
}

// mat4_inverse returns the inverse with Gauss-Jordan elimination. The bool is false when the
// matrix is singular; the returned matrix is then the identity.
pub fn mat4_inverse(m Mat4) (Mat4, bool) {
	mut a := [4][8]f32{}
	for row in 0 .. 4 {
		for col in 0 .. 4 {
			a[row][col] = m[row][col]
		}
		a[row][4 + row] = 1
	}
	for col in 0 .. 4 {
		mut pivot := col
		mut best := math.abs(a[col][col])
		for row in col + 1 .. 4 {
			candidate := math.abs(a[row][col])
			if candidate > best {
				best = candidate
				pivot = row
			}
		}
		if best < f32(1.0e-6) {
			return mat4_identity(), false
		}
		if pivot != col {
			for j in 0 .. 8 {
				tmp := a[col][j]
				a[col][j] = a[pivot][j]
				a[pivot][j] = tmp
			}
		}
		divisor := a[col][col]
		for j in 0 .. 8 {
			a[col][j] /= divisor
		}
		for row in 0 .. 4 {
			if row != col {
				factor := a[row][col]
				if factor != 0 {
					for j in 0 .. 8 {
						a[row][j] -= factor * a[col][j]
					}
				}
			}
		}
	}
	mut out := [4][4]f32{}
	for row in 0 .. 4 {
		for col in 0 .. 4 {
			out[row][col] = a[row][4 + col]
		}
	}
	return out, true
}

// mat4_transform_point applies the matrix to a point and divides by w when the matrix is not
// affine. Translation in the last column takes part.
pub fn mat4_transform_point(m Mat4, p [3]f32) [3]f32 {
	x := m[0][0] * p[0] + m[0][1] * p[1] + m[0][2] * p[2] + m[0][3]
	y := m[1][0] * p[0] + m[1][1] * p[1] + m[1][2] * p[2] + m[1][3]
	z := m[2][0] * p[0] + m[2][1] * p[1] + m[2][2] * p[2] + m[2][3]
	w := m[3][0] * p[0] + m[3][1] * p[1] + m[3][2] * p[2] + m[3][3]
	if w != 0 && w != 1 {
		return [x / w, y / w, z / w]!
	}
	return [x, y, z]!
}

// mat4_transform_direction applies the rotation and scale of the matrix but ignores translation.
pub fn mat4_transform_direction(m Mat4, v [3]f32) [3]f32 {
	return [
		m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
		m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
		m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
	]!
}

// A reusable perspective camera. view() and projection(aspect) are ready for mathx.mat4_mul.
pub struct Camera {
pub mut:
	eye    [3]f32
	target [3]f32
	up     [3]f32
	fov_y  f32
	near   f32
	far    f32
}

// view returns the camera's view matrix from eye, target and up.
pub fn (c &Camera) view() Mat4 {
	return mat4_look_at(c.eye, c.target, c.up)
}

// projection returns the camera's perspective projection matrix for the given aspect ratio.
pub fn (c &Camera) projection(aspect f32) Mat4 {
	return mat4_perspective(c.fov_y, aspect, c.near, c.far)
}

pub fn vec3_sub(a [3]f32, b [3]f32) [3]f32 {
	return [a[0] - b[0], a[1] - b[1], a[2] - b[2]]!
}

pub fn vec3_cross(a [3]f32, b [3]f32) [3]f32 {
	return [
		a[1] * b[2] - a[2] * b[1],
		a[2] * b[0] - a[0] * b[2],
		a[0] * b[1] - a[1] * b[0],
	]!
}

pub fn vec3_dot(a [3]f32, b [3]f32) f32 {
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

pub fn vec3_normalize(a [3]f32) [3]f32 {
	length := f32(math.sqrt(f64(vec3_dot(a, a))))
	if length == 0 {
		return a
	}
	return [a[0] / length, a[1] / length, a[2] / length]!
}
