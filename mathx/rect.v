module mathx

// Rect stores a 2D rectangle as min and max corners. min is the top-left corner in screen space,
// because y points down. Use `rect_from_size` when the top-left corner and size are easier to read.
pub struct Rect {
pub mut:
	min_x f32
	min_y f32
	max_x f32
	max_y f32
}

// rect builds a rectangle from two corners. The corners are sorted, so the caller may pass them in
// any order.
pub fn rect(x1 f32, y1 f32, x2 f32, y2 f32) Rect {
	return Rect{
		min_x: if x1 < x2 { x1 } else { x2 }
		min_y: if y1 < y2 { y1 } else { y2 }
		max_x: if x1 > x2 { x1 } else { x2 }
		max_y: if y1 > y2 { y1 } else { y2 }
	}
}

// rect_from_size builds a rectangle from its top-left corner and its size.
pub fn rect_from_size(x f32, y f32, width f32, height f32) Rect {
	return Rect{
		min_x: x
		min_y: y
		max_x: x + width
		max_y: y + height
	}
}

// rect_from_center builds a rectangle from its center and size.
pub fn rect_from_center(center Vec2, size Vec2) Rect {
	return Rect{
		min_x: center.x - size.x * 0.5
		min_y: center.y - size.y * 0.5
		max_x: center.x + size.x * 0.5
		max_y: center.y + size.y * 0.5
	}
}

pub fn (r Rect) width() f32 {
	return r.max_x - r.min_x
}

pub fn (r Rect) height() f32 {
	return r.max_y - r.min_y
}

pub fn (r Rect) center() Vec2 {
	return Vec2{
		x: (r.min_x + r.max_x) * 0.5
		y: (r.min_y + r.max_y) * 0.5
	}
}

// is_empty is true when the rectangle has no area.
pub fn (r Rect) is_empty() bool {
	return r.max_x <= r.min_x || r.max_y <= r.min_y
}

pub fn (r Rect) str() string {
	return 'Rect(${r.min_x:g}, ${r.min_y:g}, ${r.max_x:g}, ${r.max_y:g})'
}
