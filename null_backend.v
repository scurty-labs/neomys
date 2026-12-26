module neomys

// create_null_device returns the public Device backed by the command recorder. The same Device,
// Surface and Frame types are used as on Vulkan; only the implementation behind them differs.
pub fn create_null_device() !&Device {
	return &Device{
		name: 'null'
		kind: .null
	}
}

// create_null_surface adds a named offscreen surface to a null device.
pub fn (mut d Device) create_null_surface(name string, width u32, height u32) !&Surface {
	if d.kind != .null {
		return error('create_null_surface needs a null Device')
	}
	if d.destroyed {
		return error('create_null_surface called after Device.destroy')
	}
	if width == 0 || height == 0 {
		return error('create_null_surface needs a non-zero size')
	}
	surface := &Surface{
		title:    name
		width:    width
		height:   height
		kind:     .null
		provider: unsafe { nil }
		device:   d
	}
	d.surfaces << surface
	return surface
}
