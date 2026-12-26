module neomys

import math

// The visible sky keeps its camera aim but must widen the horizontal ray when a window grows. A
// stale aspect was easy to miss because the old vectors still looked like a valid sky.
fn test_sky_camera_refreshes_after_resize() ! {
	mut view := View{}
	view.set_sky_camera([f32(0), 0, -1]!, [f32(0), 1, 0]!, 0.5, 2.0)
	if view.scene.sky_right[0] != 1.0 {
		return error('wide window sky right is ${view.scene.sky_right[0]}, want 1.0')
	}
	view.width = 100
	view.height = 100
	view.refresh_sky_aspect()
	if view.scene.sky_right[0] != 0.5 {
		return error('square window sky right is ${view.scene.sky_right[0]}, want 0.5')
	}
	if view.scene.sky_up[1] != 0.5 {
		return error('vertical sky ray changed after resize: ${view.scene.sky_up[1]}')
	}
}

// Direct View light calls are public API too. NaN positions, directions and cone angles must be
// rejected before they reach the scene uniform.
fn test_light_validation_rejects_non_finite() ! {
	mut view := View{}
	bad_position := point_light([f32(math.nan()), 1, 0]!, [f32(1), 1, 1]!, 1, 5)
	view.set_lights([bad_position]) or { return }
	return error('NaN point position was accepted')
}

fn test_spot_light_validation_rejects_non_finite() ! {
	mut view := View{}
	bad_direction := spot_light([f32(0), 1, 0]!, [f32(0), f32(math.nan()), 0]!, [
		f32(1),
		1,
		1,
	]!,
		1, 5, 20, 30)
	view.set_lights([bad_direction]) or {
		if !err.msg().contains('finite') {
			return error('unexpected error: ${err}')
		}
		return
	}
	return error('NaN spot direction was accepted')
}

// A malformed camera must not replace a working sky basis with NaN or zero rays.
fn test_sky_camera_rejects_malformed_basis() ! {
	mut view := View{}
	view.set_sky_camera([f32(0), 0, -1]!, [f32(0), 1, 0]!, 0.5, 1.0)
	before := view.scene.sky_forward
	view.set_sky_camera([f32(0), 0, -1]!, [f32(0), 0, -1]!, 0.5, 1.0)
	if view.scene.sky_forward != before {
		return error('parallel up changed the sky basis')
	}
	view.set_sky_camera([f32(0), 0, -1]!, [f32(0), 1, 0]!, f32(math.nan()), 1.0)
	if view.scene.sky_forward != before {
		return error('NaN FOV changed the sky basis')
	}
}
