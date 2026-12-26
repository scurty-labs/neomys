module mathx

import math

fn near(a f32, b f32) bool {
	return math.abs(a - b) <= 1.0e-4
}

fn near_vec3(a Vec3, b Vec3) bool {
	return near(a.x, b.x) && near(a.y, b.y) && near(a.z, b.z)
}

fn near_identity(m Mat4) bool {
	identity := mat4_identity()
	for row in 0 .. 4 {
		for col in 0 .. 4 {
			if !near(m[row][col], identity[row][col]) {
				return false
			}
		}
	}
	return true
}

fn test_vec2() {
	a := vec2(3, 4)
	assert near(a.length(), 5)
	assert near(a.dot(a), 25)
	unit := a.normalize()
	assert near(unit.length(), 1)
	assert near(vec2(1, 0).rotate(math.pi / 2).y, 1)
	assert near(vec2(1, 0).lerp(vec2(3, 0), 0.5).x, 2)
	assert near(vec2(1, 1).distance(vec2(4, 5)), 5)
	assert vec2_zero() == vec2(0, 0)
	assert vec2(2, 3).mul(2) == vec2(4, 6)
	assert vec2(4, 6).div(2) == vec2(2, 3)
}

fn test_vec3() {
	x := vec3(1, 0, 0)
	y := vec3(0, 1, 0)
	assert near_vec3(x.cross(y), vec3(0, 0, 1))
	assert near(x.dot(y), 0)
	assert near(vec3(1, 2, 2).length(), 3)
	assert near(vec3(0, 3, 4).normalize().length(), 1)
	assert near_vec3(vec3(1, 0, 0).lerp(vec3(3, 0, 0), 0.5), vec3(2, 0, 0))
	assert vec3_zero() == vec3(0, 0, 0)
	assert vec3(2, 3, 4).mul(2) == vec3(4, 6, 8)
}

fn test_vec4() {
	a := vec4(1, 2, 3, 4)
	assert near(a.length(), f32(math.sqrt(30)))
	assert near(a.dot(a), 30)
	assert near(a.normalize().length(), 1)
	assert vec4_zero() == vec4(0, 0, 0, 0)
	assert near(vec4(0, 0, 0, 0).lerp(a, 0.5).w, 2)
}

fn test_mat4() {
	model := mat4_mul(mat4_translate(1, 2, 3), mat4_mul(mat4_rotate_y(0.5), mat4_scale(2, 2, 2)))
	point := mat4_transform_point(model, [1, 0, 0]!)
	assert near(point[0], 1 + 2 * f32(math.cos(0.5)))
	assert near(point[2], 3 - 2 * f32(math.sin(0.5)))
	inverse, ok := mat4_inverse(model)
	assert ok
	assert near_identity(mat4_mul(model, inverse))
	degenerate, singular := mat4_inverse(mat4_scale(0, 1, 1))
	assert !singular
	assert near_identity(degenerate)
}

fn test_quat() {
	q := quat_from_axis_angle(vec3(0, 1, 0), math.pi / 2)
	v := q.rotate(vec3(1, 0, 0))
	assert near(v.x, 0)
	assert near(v.z, -1)
	matrix_point := mat4_transform_point(q.to_mat4(), [1, 0, 0]!)
	assert near(matrix_point[2], -1)
	assert quat_identity().rotate(vec3(1, 0, 0)) == vec3(1, 0, 0)
}

fn test_rect() {
	r := rect_from_size(10, 20, 100, 50)
	assert near(r.width(), 100)
	assert near(r.height(), 50)
	assert near(r.center().x, 60)
	assert near(r.center().y, 45)
	assert !r.is_empty()
	assert rect(20, 30, 10, 20) == Rect{
		min_x: 10
		min_y: 20
		max_x: 20
		max_y: 30
	}
	assert rect_from_center(vec2(50, 50), vec2(20, 10)) == rect_from_size(40, 45, 20, 10)
}

fn test_transform3d() {
	t := Transform3D{
		position: vec3(0, 5, 0)
		rotation: quat_from_axis_angle(vec3(0, 1, 0), math.pi / 2)
		scale:    vec3(1, 1, 1)
	}
	p := mat4_transform_point(t.matrix(), [1, 0, 0]!)
	assert near_vec3(vec3(p[0], p[1], p[2]), vec3(0, 5, -1))
}

fn test_curve() {
	mut c := curve()
	assert c.add(0, 0)
	assert c.add(1, 10)
	assert c.add(0.5, 5)
	assert near(c.sample(0.25), 2.5)
	assert near(c.sample(-1), 0)
	assert near(c.sample(2), 10)
	c.clear()
	assert near(c.sample(0.5), 0)
	mut colors := color_curve()
	assert colors.add(0, vec4(0, 0, 0, 1))
	assert colors.add(1, vec4(1, 1, 1, 1))
	assert near(colors.sample(0.5).x, 0.5)
	assert near(colors.sample(0.5).w, 1)
	colors.clear()
	assert colors.sample(0.5) == vec4_zero()
}

fn test_rand() {
	mut first := rand_seed(42)
	mut second := rand_seed(42)
	assert first.next_u32() == second.next_u32()
	for _ in 0 .. 20 {
		value := first.range_f32(3, 7)
		assert value >= 3 && value <= 7
	}
	assert first.chance(1.0)
	assert !first.chance(0.0)
	mut values := [1, 2, 3, 4, 5]
	first.shuffle(mut values)
	assert values.len == 5
	sum := values[0] + values[1] + values[2] + values[3] + values[4]
	assert sum == 15
}

fn test_mat4_helpers() {
	m := mat4_mul(mat4_translate(2, 3, 4), mat4_rotate_y(f32(math.pi) / 2))
	v := mat4_mul_vec4(m, [1, 0, 0, 1]!)
	assert near(v[0], 2)
	assert near(v[1], 3)
	assert near(v[2], 3)
	assert v[3] == 1.0
}
