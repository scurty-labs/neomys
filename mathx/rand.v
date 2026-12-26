module mathx

// Rand is a seeded SplitMix64 generator. The same seed produces the same sequence on every
// platform, and no function reads the clock.
pub struct Rand {
pub mut:
	state u64
}

// rand_seed builds a generator from a seed. A zero seed is valid.
pub fn rand_seed(seed u64) Rand {
	return Rand{
		state: seed
	}
}

// next_u64 returns the next 64-bit value.
fn (mut r Rand) next_u64() u64 {
	r.state = r.state + u64(0x9e3779b97f4a7c15)
	mut z := r.state
	z = (z ^ (z >> 30)) * u64(0xbf58476d1ce4e5b9)
	z = (z ^ (z >> 27)) * u64(0x94d049bb133111eb)
	return z ^ (z >> 31)
}

// next_u32 returns the high 32 bits of the next value.
pub fn (mut r Rand) next_u32() u32 {
	return u32(r.next_u64() >> 32)
}

// f32 returns a value in 0..1.
pub fn (mut r Rand) f32() f32 {
	return f32(r.next_u64() >> 40) / f32(1 << 24)
}

// range_f32 returns a value in min..max.
pub fn (mut r Rand) range_f32(min f32, max f32) f32 {
	if max <= min {
		return min
	}
	return min + r.f32() * (max - min)
}

// range_int returns a value in min..max, including both ends.
fn (mut r Rand) range_int(min int, max int) int {
	if max <= min {
		return min
	}
	span := i64(max) - i64(min) + 1
	return min + int(r.next_u64() % u64(span))
}

// chance returns true with probability p, where p is 0..1.
pub fn (mut r Rand) chance(p f32) bool {
	return r.f32() < p
}

// shuffle reorders the slice in place with a Fisher-Yates pass.
pub fn (mut r Rand) shuffle[T](mut values []T) {
	for i := values.len - 1; i > 0; i-- {
		j := r.range_int(0, i)
		temporary := values[i]
		values[i] = values[j]
		values[j] = temporary
	}
}
