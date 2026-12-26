module main

import neomys

fn noop(mut _r neomys.Renderer, _pass &neomys.GraphPass,
	mut _graph &neomys.RenderGraph) ! {}

fn read_colour(mut _r neomys.Renderer, _pass &neomys.GraphPass,
	mut graph &neomys.RenderGraph) ! {
	graph.mark_image_usage('colour', .shader_read)!
}

fn write_colour(mut _r neomys.Renderer, _pass &neomys.GraphPass,
	mut graph &neomys.RenderGraph) ! {
	graph.mark_image_usage('colour', .shader_write)!
}

fn index_of(order []string, name string) int {
	for i, item in order {
		if item == name {
			return i
		}
	}
	return -1
}

// Images are external resources with their own layout state; the graph must order versions of them
// and transition layouts when mark_image_usage says the access changes.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	mut texture := renderer.create_texture(4, 4, []u8{len: 64, init: u8(200)})!
	defer {
		renderer.destroy_texture(mut texture) or {}
	}

	image := neomys.graph_image_from_texture(texture)!
	if image.width != 4 || image.height != 4 || image.aspect_mask == 0 {
		return error('graph image did not snapshot the texture dimensions/aspect')
	}
	mut graph := neomys.RenderGraph{}
	graph.add_image('colour', image)!
	if _ := graph.image('colour') {
		// Expected; the duplicate below must still be rejected.
	} else {
		return error('graph image was not registered')
	}
	mut duplicate_rejected := false
	graph.add_image('colour', image) or { duplicate_rejected = true }
	if !duplicate_rejected {
		return error('graph accepted a duplicate image name')
	}
	mut collision_rejected := false
	graph.add_resource('colour', 8) or { collision_rejected = true }
	if !collision_rejected {
		return error('graph accepted a buffer with an image name')
	}
	mut empty_rejected := false
	graph.add_image('empty', neomys.GraphImage{}) or { empty_rejected = true }
	if !empty_rejected {
		return error('graph accepted an empty image handle')
	}
	mut undefined_image := image
	undefined_image.layout = .undefined
	mut undefined_layout_rejected := false
	graph.add_image('undefined layout', undefined_image) or { undefined_layout_rejected = true }
	if !undefined_layout_rejected {
		return error('graph accepted an image with an undefined layout')
	}

	graph.add_pass('read initial', ['colour'], [], read_colour)
	graph.add_pass('write colour', [], ['colour'], write_colour)
	graph.add_pass('read final', ['colour'], [], read_colour)
	schedule := graph.compile()!
	if index_of(schedule.order, 'read initial') >= index_of(schedule.order, 'write colour')
		|| index_of(schedule.order, 'write colour') >= index_of(schedule.order, 'read final') {
		return error('image versions were not ordered read/write/read: ${schedule.order}')
	}

	// First execution establishes the graph's tracked layout.
	graph.execute(mut renderer)!
	// An owner hands the image back in GENERAL; record the real transition, then run the graph again.
	graph.begin_recording(mut renderer)!
	mut transition_undefined_rejected := false
	graph.transition_image('colour', .undefined, .shader_read) or {
		transition_undefined_rejected = err.msg().contains('layout must not be undefined')
	}
	if !transition_undefined_rejected {
		return error('transition_image accepted .undefined')
	}
	graph.transition_image('colour', .general, .shader_write)!
	after_transition := graph.image('colour') or { return error('graph image disappeared') }
	if after_transition.layout != .general || after_transition.usage != .shader_write
		|| graph.image_usage('colour') != .shader_write {
		return error('transition_image did not update tracked state immediately')
	}
	// A non-shader GraphUsage must map to its non-shader GraphImageLayout.
	before_transfer := graph.barriers_recorded()
	graph.mark_image_usage('colour', .transfer_write)!
	after_transfer := graph.image('colour') or { return error('graph image disappeared') }
	if after_transfer.layout != .transfer_dst_optimal || after_transfer.usage != .transfer_write
		|| graph.barriers_recorded() != before_transfer + 1 {
		return error('transfer_write did not map to transfer_dst_optimal or record a barrier')
	}
	graph.submit(mut renderer)!
	graph.execute(mut renderer)!
	if graph.barriers_recorded() < 1 {
		return error('external image transition did not produce a barrier: ${graph.barriers_recorded()}')
	}
	current := graph.image('colour') or { return error('graph image disappeared') }
	if current.layout != .shader_read_only_optimal || current.usage != .shader_read
		|| graph.image_usage('colour') != .shader_read {
		return error('graph did not retain the final image layout/usage')
	}
	// set_image_layout updates tracked state without recording a barrier. Restore the real layout
	// before any later barrier uses the image.
	before_set := graph.barriers_recorded()
	mut set_undefined_rejected := false
	graph.set_image_layout('colour', .undefined, .shader_read) or {
		set_undefined_rejected = err.msg().contains('layout must not be undefined')
	}
	if !set_undefined_rejected {
		return error('set_image_layout accepted .undefined')
	}
	graph.set_image_layout('colour', .general, .transfer_read)!
	set_state := graph.image('colour') or { return error('graph image disappeared') }
	if set_state.layout != .general || set_state.usage != .transfer_read
		|| graph.image_usage('colour') != .transfer_read
		|| graph.barriers_recorded() != before_set {
		return error('set_image_layout did not update state without a barrier')
	}
	graph.set_image_layout('colour', .shader_read_only_optimal, .shader_read)!
	restored := graph.image('colour') or { return error('graph image disappeared') }
	if restored.layout != .shader_read_only_optimal || restored.usage != .shader_read
		|| graph.barriers_recorded() != before_set {
		return error('set_image_layout did not restore state without a barrier')
	}

	// The recorder checks the owning resource's lifetime token before it records an image barrier, so a
	// destroyed owner is rejected instead of transitioning a recycled image handle.
	mut doomed := renderer.create_texture(4, 4, []u8{len: 64, init: u8(7)})!
	doomed_image := neomys.graph_image_from_texture(doomed)!
	renderer.destroy_texture(mut doomed)!
	mut stale := neomys.RenderGraph{}
	stale.add_image('colour', doomed_image)!
	stale.add_pass('write colour', [], ['colour'], write_colour)
	mut stale_error := ''
	stale.execute(mut renderer) or { stale_error = err.msg() }
	if !stale_error.contains('no longer live') {
		return error('graph accepted a barrier for a destroyed image owner: ${stale_error}')
	}
	println('ok: graph images are version-ordered, record layout barriers and check owner lifetime')
}
