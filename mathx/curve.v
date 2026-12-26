module mathx

// curve_max_keys is the fixed number of keys a Curve or ColorCurve can hold. The limit keeps the
// type allocation-free.
pub const curve_max_keys = 64

// CurveKey is one scalar keyframe.
pub struct CurveKey {
pub mut:
	time  f32
	value f32
}

// ColorCurveKey is one RGBA keyframe.
pub struct ColorCurveKey {
pub mut:
	time f32
	r    f32
	g    f32
	b    f32
	a    f32
}

// Curve is a sorted list of scalar keyframes. Sampling between two keys uses linear interpolation.
// Keys may be added in any order; the list stays sorted and the sample is linear between keys.
pub struct Curve {
pub mut:
	keys [curve_max_keys]CurveKey
	len  int
}

// curve returns an empty curve.
pub fn curve() Curve {
	return Curve{}
}

// add inserts a key in time order. It returns false when the curve is full.
pub fn (mut c Curve) add(time f32, value f32) bool {
	if c.len >= curve_max_keys {
		return false
	}
	mut index := c.len
	for index > 0 && c.keys[index - 1].time > time {
		c.keys[index] = c.keys[index - 1]
		index--
	}
	c.keys[index] = CurveKey{
		time:  time
		value: value
	}
	c.len++
	return true
}

// sample returns the value at time. Before the first key and after the last key the end value is
// held. An empty curve returns 0.
pub fn (c &Curve) sample(time f32) f32 {
	if c.len == 0 {
		return 0
	}
	if time <= c.keys[0].time {
		return c.keys[0].value
	}
	if time >= c.keys[c.len - 1].time {
		return c.keys[c.len - 1].value
	}
	for i in 0 .. c.len - 1 {
		next := c.keys[i + 1]
		if time <= next.time {
			span := next.time - c.keys[i].time
			if span <= 0 {
				return next.value
			}
			t := (time - c.keys[i].time) / span
			return c.keys[i].value + (next.value - c.keys[i].value) * t
		}
	}
	return c.keys[c.len - 1].value
}

// clear removes every key.
pub fn (mut c Curve) clear() {
	c.len = 0
}

// ColorCurve is a sorted list of RGBA keyframes.
pub struct ColorCurve {
pub mut:
	keys [curve_max_keys]ColorCurveKey
	len  int
}

// color_curve returns an empty color curve.
pub fn color_curve() ColorCurve {
	return ColorCurve{}
}

// add inserts a color key in time order. It returns false when the curve is full.
pub fn (mut c ColorCurve) add(time f32, color Vec4) bool {
	if c.len >= curve_max_keys {
		return false
	}
	mut index := c.len
	for index > 0 && c.keys[index - 1].time > time {
		c.keys[index] = c.keys[index - 1]
		index--
	}
	c.keys[index] = ColorCurveKey{
		time: time
		r:    color.x
		g:    color.y
		b:    color.z
		a:    color.w
	}
	c.len++
	return true
}

// sample returns the RGBA value at time.
pub fn (c &ColorCurve) sample(time f32) Vec4 {
	if c.len == 0 {
		return vec4_zero()
	}
	if time <= c.keys[0].time {
		return c.keys[0].to_vec4()
	}
	if time >= c.keys[c.len - 1].time {
		return c.keys[c.len - 1].to_vec4()
	}
	for i in 0 .. c.len - 1 {
		next := c.keys[i + 1]
		if time <= next.time {
			span := next.time - c.keys[i].time
			if span <= 0 {
				return next.to_vec4()
			}
			t := (time - c.keys[i].time) / span
			return c.keys[i].to_vec4().lerp(next.to_vec4(), t)
		}
	}
	return c.keys[c.len - 1].to_vec4()
}

pub fn (mut c ColorCurve) clear() {
	c.len = 0
}

fn (k ColorCurveKey) to_vec4() Vec4 {
	return Vec4{
		x: k.r
		y: k.g
		z: k.b
		w: k.a
	}
}
