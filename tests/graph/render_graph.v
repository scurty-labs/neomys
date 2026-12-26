module main

import neomys

fn noop(mut _r neomys.Renderer, _pass &neomys.GraphPass,
	mut _graph &neomys.RenderGraph) ! {}

fn check_aliases(mut _r neomys.Renderer, _pass &neomys.GraphPass,
	mut graph &neomys.RenderGraph) ! {
	a := graph.buffer('a') or { return error('missing transient a') }
	b := graph.buffer('b') or { return error('missing transient b') }
	if a.handle != b.handle {
		return error('aliased resources were allocated in different buffers')
	}
	if a.offset != b.offset || a.size != 128 || b.size != 128 {
		return error('aliased resources did not share the planned slice')
	}
}

fn index_of(order []string, name string) int {
	for i, item in order {
		if item == name {
			return i
		}
	}
	return -1
}

// Versioned graph ordering, live alias planning, and a real transient arena.
fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

fn run() ! {
	// A reader before any writer consumes the initial contents and must stay before the writer.
	mut read_first := neomys.RenderGraph{}
	read_first.add_pass('read initial', ['x'], [], noop)
	read_first.add_pass('write x', [], ['x'], noop)
	read_first.add_pass('rewrite x', [], ['x'], noop)
	read_first.add_pass('read latest', ['x'], [], noop)
	read_schedule := read_first.compile()!
	if index_of(read_schedule.order, 'read initial') >= index_of(read_schedule.order, 'write x') {
		return error('read-before-write pass was ordered after the first writer')
	}
	if index_of(read_schedule.order, 'rewrite x') >= index_of(read_schedule.order, 'read latest') {
		return error('reader of the latest version was ordered before its writer')
	}

	// Ping-pong: each pass reads the other resource and writes this one.
	mut ping_pong := neomys.RenderGraph{}
	ping_pong.add_resource('a', 64)!
	ping_pong.add_resource('b', 64)!
	ping_pong.add_pass('seed a', [], ['a'], noop)
	ping_pong.add_pass('a to b', ['a'], ['b'], noop)
	ping_pong.add_pass('b to a', ['b'], ['a'], noop)
	ping_pong.add_pass('a to b again', ['a'], ['b'], noop)
	ping_schedule := ping_pong.compile()!
	if ping_schedule.order != ['seed a', 'a to b', 'b to a', 'a to b again'] {
		return error('ping-pong passes did not keep their declared order: ${ping_schedule.order}')
	}
	mut ping_a := neomys.GraphAlias{}
	mut ping_b := neomys.GraphAlias{}
	for alias in ping_schedule.aliases {
		if alias.name == 'a' {
			ping_a = alias
		}
		if alias.name == 'b' {
			ping_b = alias
		}
	}
	if ping_a.offset == ping_b.offset {
		return error('overlapping ping-pong resources were aliased together')
	}

	// A feedback-shaped declaration is not a cycle: the first pass consumes the initial b, then
	// writes a, so the second pass must follow it.
	mut feedback := neomys.RenderGraph{}
	feedback.add_pass('a', ['b'], ['a'], noop)
	feedback.add_pass('b', ['a'], ['b'], noop)
	feedback_schedule := feedback.compile()!
	if feedback_schedule.order != ['a', 'b'] {
		return error('feedback declaration did not linearize by version: ${feedback_schedule.order}')
	}
	mut duplicate := neomys.RenderGraph{}
	duplicate.add_pass('same name', [], [], noop)
	duplicate.add_pass('same name', [], [], noop)
	mut duplicate_rejected := false
	duplicate.compile() or { duplicate_rejected = true }
	if !duplicate_rejected {
		return error('render graph accepted duplicate pass names')
	}

	// Non-overlapping resources share one planned offset.
	mut alias_graph := neomys.RenderGraph{}
	alias_graph.add_resource('first', 100)!
	alias_graph.add_resource('gate', 16)!
	alias_graph.add_resource('second', 100)!
	alias_graph.add_pass('write first', [], ['first'], noop)
	alias_graph.add_pass('first to fence one', ['first'], ['fence one'], noop)
	alias_graph.add_pass('fence one to gate', ['fence one'], ['gate'], noop)
	alias_graph.add_pass('gate to fence two', ['gate'], ['fence two'], noop)
	alias_graph.add_pass('fence two to second', ['fence two'], ['second'], noop)
	alias_graph.add_pass('read second', ['second'], [], noop)
	alias_schedule := alias_graph.compile()!
	if alias_schedule.peak_bytes != 100 {
		return error('non-overlapping transients did not alias: peak ${alias_schedule.peak_bytes}')
	}

	mut renderer := neomys.create_headless_renderer()!
	defer { renderer.destroy() }
	mut allocation := neomys.RenderGraph{}
	allocation.add_resource('a', 128)!
	allocation.add_resource('gate', 16)!
	allocation.add_resource('b', 128)!
	allocation.add_pass('write a', [], ['a'], noop)
	allocation.add_pass('a to fence one', ['a'], ['fence one'], noop)
	allocation.add_pass('fence one to gate', ['fence one'], ['gate'], noop)
	allocation.add_pass('gate to fence two', ['gate'], ['fence two'], noop)
	allocation.add_pass('fence two to b', ['fence two'], ['b'], noop)
	allocation.add_pass('read b', ['b'], [], noop)
	before := renderer.buffer_allocator_stats().live
	_ = allocation.allocate_transients(mut renderer)!
	during := renderer.buffer_allocator_stats().live
	if during != before + 1 {
		return error('graph arena was not one real allocator allocation')
	}
	defer {
		allocation.release_transients(mut renderer)
	}
	if allocation.transient_bytes() != 128 {
		return error('graph did not allocate its planned arena: ${allocation.transient_bytes()} bytes')
	}
	a := allocation.buffer('a') or { return error('missing allocated transient a') }
	b := allocation.buffer('b') or { return error('missing allocated transient b') }
	if a.handle != b.handle || a.offset != b.offset || a.size != 128 || b.size != 128 {
		return error('alias plan did not drive the allocated slices')
	}
	allocation.release_transients(mut renderer)
	after_release := allocation.buffer('a') or { neomys.GraphBuffer{} }
	if allocation.transient_bytes() != 0 || after_release.size != 0
		|| renderer.buffer_allocator_stats().live != before {
		return error('graph transient allocation was not released')
	}

	// A recorded GPU fill/copy/readback uses the arena and the barrier tracker. a and b overlap in
	// time, so they get separate slices; the copy and readback each insert usage barriers.
	mut ops := neomys.RenderGraph{}
	ops.add_resource('a', 128)!
	ops.add_resource('b', 128)!
	ops.add_pass('fill a', [], ['a'], noop)
	ops.add_pass('copy a to b', ['a'], ['b'], noop)
	ops.add_pass('read b', ['b'], [], noop)
	defer {
		ops.release_transients(mut renderer)
	}
	_ = ops.allocate_transients(mut renderer)!
	if ops.transient_bytes() != 384 {
		return error('recorded graph arena has the wrong size: ${ops.transient_bytes()}')
	}
	ops.begin_recording(mut renderer)!
	ops.fill_buffer('a', 0x11223344)!
	ops.copy_buffer('a', 'b')!
	ops.submit(mut renderer)!
	readback := ops.read_buffer(mut renderer, 'b')!
	if readback[0] != 0x44 || readback[1] != 0x33 || readback[2] != 0x22
		|| readback[3] != 0x11 {
		return error('graph fill/copy/readback produced the wrong bytes')
	}
	if ops.barriers_recorded() < 3 || ops.usage('a') != .transfer_read
		|| ops.usage('b') != .transfer_read {
		return error('graph did not track usage barriers for recorded operations')
	}

	// execute materializes the same arena while callbacks run.
	mut execution := neomys.RenderGraph{}
	execution.add_resource('a', 128)!
	execution.add_resource('gate', 16)!
	execution.add_resource('b', 128)!
	execution.add_pass('write a', [], ['a'], check_aliases)
	execution.add_pass('a to fence one', ['a'], ['fence one'], check_aliases)
	execution.add_pass('fence one to gate', ['fence one'], ['gate'], check_aliases)
	execution.add_pass('gate to fence two', ['gate'], ['fence two'], check_aliases)
	execution.add_pass('fence two to b', ['fence two'], ['b'], check_aliases)
	execution.add_pass('read b', ['b'], [], check_aliases)
	execution.execute(mut renderer)!
	defer {
		execution.release_transients(mut renderer)
	}
	if execution.transient_bytes() != 128 {
		return error('execute did not keep its transient arena live for the caller')
	}
	execution.release_transients(mut renderer)
	if execution.transient_bytes() != 0 {
		return error('execute left its transient arena allocated')
	}
	println('ok: render graph ordered versions and drove a real aliased transient arena')
}
