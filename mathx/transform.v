module mathx

// Transform3D is a position, a quaternion rotation and a scale. Matrix order is position *
// rotation * scale.
pub struct Transform3D {
pub mut:
	position Vec3
	rotation Quat
	scale    Vec3
}

// matrix builds position * rotation * scale.
pub fn (t Transform3D) matrix() Mat4 {
	return mat4_mul(mat4_translate(t.position.x, t.position.y, t.position.z), mat4_mul(t.rotation.to_mat4(),
		mat4_scale(t.scale.x, t.scale.y, t.scale.z)))
}
