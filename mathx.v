module neomys

import neomys.mathx

// The math value types live in the `neomys.mathx` submodule. Neomys imports them and re-exports
// the names it uses, so `neomys.Mat4` and `mathx.Mat4` are the same type: either spelling can be
// passed to either API. Use `import neomys.mathx` when you only need the math.
pub type Mat4 = mathx.Mat4

// Camera is defined in `mathx`; its `view()` and `projection()` methods come with the type.
pub type Camera = mathx.Camera

// Returns the identity matrix. It is a neomys re-export of mathx.mat4_identity.
@[inline]
pub fn mat4_identity() Mat4 {
	return mathx.mat4_identity()
}

// Multiplies two matrices. Neomys uses row-major matrices, so this matches the rest of the API.
@[inline]
pub fn mat4_mul(a Mat4, b Mat4) Mat4 {
	return mathx.mat4_mul(a, b)
}

// Returns a translation matrix for the given x, y and z offsets.
@[inline]
pub fn mat4_translate(x f32, y f32, z f32) Mat4 {
	return mathx.mat4_translate(x, y, z)
}

// Returns a scale matrix for the given x, y and z factors.
@[inline]
pub fn mat4_scale(x f32, y f32, z f32) Mat4 {
	return mathx.mat4_scale(x, y, z)
}

// Returns a rotation around the X axis in radians.
@[inline]
pub fn mat4_rotate_x(radians f32) Mat4 {
	return mathx.mat4_rotate_x(radians)
}

// Returns a rotation around the Y axis in radians.
@[inline]
pub fn mat4_rotate_y(radians f32) Mat4 {
	return mathx.mat4_rotate_y(radians)
}

// Returns a perspective projection from a vertical field of view, aspect ratio and near/far planes.
@[inline]
pub fn mat4_perspective(fov_y_radians f32, aspect f32, near f32, far f32) Mat4 {
	return mathx.mat4_perspective(fov_y_radians, aspect, near, far)
}

// Returns a view matrix that looks from eye toward target with the given up vector.
@[inline]
pub fn mat4_look_at(eye [3]f32, target [3]f32, up [3]f32) Mat4 {
	return mathx.mat4_look_at(eye, target, up)
}

// Returns an orthographic projection for the given left/right, bottom/top and near/far bounds.
@[inline]
pub fn mat4_ortho(left f32, right f32, bottom f32, top f32, near f32, far f32) Mat4 {
	return mathx.mat4_ortho(left, right, bottom, top, near, far)
}
