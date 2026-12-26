module neomys

import math

// Turntable controls for Camera: A/D or Left/Right orbit, W/S or Up/Down change height, +/- zoom.
// Call update after Window.poll so it sees this frame's key state.
pub struct CameraController {
pub mut:
	angle  f32
	height f32
	radius f32
	target [3]f32
	fov_y  f32
	near   f32
	far    f32
}

// Applies keyboard orbit, height and zoom input to the controller. Call it after Window.poll and
// pass the frame's delta time.
pub fn (mut c CameraController) update(window &Window, dt f32) {
	c.update_axes(window.key_down(key_a) || window.key_down(key_left),
		window.key_down(key_d) || window.key_down(key_right), window.key_down(key_w) || window.key_down(key_up),
		window.key_down(key_s) || window.key_down(key_down), window.key_down(key_plus),
		window.key_down(key_minus), dt)
}

// update_sdl applies the same keyboard controls from an SDL window. Call it after SdlWindow.poll
// and pass the frame's delta time.
pub fn (mut c CameraController) update_sdl(window &SdlWindow, dt f32) {
	c.update_axes(window.key_pressed(.a) || window.key_pressed(.left),
		window.key_pressed(.d) || window.key_pressed(.right), window.key_pressed(.w) || window.key_pressed(.up),
		window.key_pressed(.s) || window.key_pressed(.down),
		window.key_pressed(.equals) || window.key_pressed(.numpad_add),
		window.key_pressed(.minus) || window.key_pressed(.numpad_subtract), dt)
}

fn (mut c CameraController) update_axes(left bool, right bool, up bool, down bool, zoom_in bool, zoom_out bool, dt f32) {
	angle_speed := f32(1.4) * dt
	if left {
		c.angle -= angle_speed
	}
	if right {
		c.angle += angle_speed
	}
	if up {
		c.height += f32(1.8) * dt
	}
	if down {
		c.height -= f32(1.8) * dt
	}
	if zoom_in {
		c.radius = math.max(f32(0.6), c.radius - f32(2.0) * dt)
	}
	if zoom_out {
		c.radius = math.min(f32(40.0), c.radius + f32(2.0) * dt)
	}
}

// Builds a Camera from the controller's orbit angle, height and radius. The camera looks at the
// controller's target with a world-up vector.
pub fn (c &CameraController) camera() Camera {
	eye := [f32(math.cos(f64(c.angle))) * c.radius, c.height, f32(math.sin(f64(c.angle))) * c.radius]!
	return Camera{
		eye:    eye
		target: c.target
		up:     [f32(0.0), 1.0, 0.0]!
		fov_y:  c.fov_y
		near:   c.near
		far:    c.far
	}
}
