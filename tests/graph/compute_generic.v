module main

import math
import neomys

// Generic compute checks: user SPIR-V, user buffers and user push constants through the public API.
// The culling shader is a convenient subject because its output is readable: a visible count plus
// compacted indirect commands.

// Matches the cull shader's push constant block exactly.
struct CullPush {
	view_projection neomys.Mat4
	count           u32
	index_count     u32
	radius          f32
	pad             f32
}

fn u32_at(bytes []u8, offset int) u32 {
	return u32(bytes[offset]) | (u32(bytes[offset + 1]) << 8) | (u32(bytes[offset + 2]) << 16) |
		(u32(bytes[offset + 3]) << 24)
}

fn instance_bytes(instances []neomys.Instance) []u8 {
	mut bytes := []u8{len: instances.len * int(sizeof(neomys.Instance))}
	unsafe {
		vmemcpy(bytes.data, instances.data, bytes.len)
	}
	return bytes
}

fn expect_error(failed bool, what string) ! {
	if !failed {
		return error('expected an error: ${what}')
	}
}

fn white() [4]f32 {
	return [f32(1.0), 1.0, 1.0, 1.0]!
}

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
	file := $embed_file('../../shaders/desktop/cull.comp.spv')
	mut words := []u32{len: file.len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(file.data()), file.len)
	}
	mut pipeline := renderer.create_compute_pipeline_from_spv(words, neomys.ComputePipelineOptions{
		push_constant_size: u32(sizeof(CullPush))
		bindings:           [neomys.ComputeBindingKind.storage, .storage, .storage]
	})!
	defer {
		renderer.destroy_compute_pipeline(mut pipeline) or {}
	}
	if pipeline.push_constant_size != u32(sizeof(CullPush)) {
		return error('pipeline forgot its push-constant size')
	}

	count := 3
	mut instances := [
		neomys.Instance{
			transform: neomys.mat4_translate(0, 0, 0)
			tint:      white()
		},
		neomys.Instance{
			transform: neomys.mat4_translate(5000, 0, 0)
			tint:      white()
		},
		neomys.Instance{
			transform: neomys.mat4_translate(1, 0, 0)
			tint:      white()
		},
	]
	mut instance_buf := renderer.create_storage_buffer(u64(count) * u64(sizeof(neomys.Instance)))!
	defer {
		renderer.destroy_buffer(mut instance_buf) or {}
	}
	mut command_buf := renderer.create_storage_buffer(u64(count) * u64(sizeof(neomys.IndirectCommand)))!
	defer {
		renderer.destroy_buffer(mut command_buf) or {}
	}
	mut count_buf := renderer.create_storage_buffer(4)!
	defer {
		renderer.destroy_buffer(mut count_buf) or {}
	}
	mut job := renderer.create_compute_job(pipeline, [
		neomys.ComputeBinding{
			kind:   .storage
			buffer: &instance_buf
		},
		neomys.ComputeBinding{
			kind:   .storage
			buffer: &command_buf
		},
		neomys.ComputeBinding{
			kind:   .storage
			buffer: &count_buf
		},
	])!
	defer {
		renderer.destroy_compute_job(mut job) or {}
	}
	projection := neomys.mat4_perspective(f32(math.radians(55)), 1.5, 0.1, 100.0)
	view := neomys.mat4_look_at([f32(0.0), 1.5, 5.0]!, [f32(0.0), 0.0, 0.0]!,
		[f32(0.0), 1.0, 0.0]!)
	push := CullPush{
		view_projection: neomys.mat4_mul(projection, view)
		count:           u32(count)
		index_count:     6
		radius:          f32(1.4142)
	}
	push_bytes := []u8{len: int(sizeof(CullPush))}
	unsafe {
		vmemcpy(push_bytes.data, &push, push_bytes.len)
	}
	renderer.update_storage_buffer(instance_buf, instance_bytes(instances))!
	renderer.clear_buffer(count_buf, 0)!
	renderer.dispatch_compute(job, push_bytes, [1, 1, 1])!
	visible := renderer.read_buffer(count_buf, 4)!
	if u32_at(visible, 0) != 2 {
		return error('generic compute kept ${u32_at(visible, 0)} of 3 instances visible, want 2')
	}
	commands := renderer.read_buffer(command_buf,
		u64(count) * u64(sizeof(neomys.IndirectCommand)))!
	if u32_at(commands, 0) != 6 || u32_at(commands, 4) != 1 {
		return error('first command is not a six-index single instance')
	}
	if u32_at(commands, 16) != 0 {
		return error('first command drew instance ${u32_at(commands, 16)}, want 0')
	}
	if u32_at(commands, 20) != 6 || u32_at(commands, 36) != 2 {
		return error('second command should draw six indices of instance 2')
	}

	// The same job works after the contents change; nothing about the pipeline or descriptor set is
	// rebuilt, which is the point of separating a job from a dispatch.
	instances[0] = neomys.Instance{
		transform: neomys.mat4_translate(5000, 0, 0)
		tint:      white()
	}
	renderer.update_storage_buffer(instance_buf, instance_bytes(instances))!
	renderer.clear_buffer(count_buf, 0)!
	renderer.dispatch_compute(job, push_bytes, [1, 1, 1])!
	visible_after := renderer.read_buffer(count_buf, 4)!
	if u32_at(visible_after, 0) != 1 {
		return error('updated buffer kept ${u32_at(visible_after, 0)} visible, want 1')
	}
	after := renderer.read_buffer(command_buf, 20)!
	if u32_at(after, 16) != 2 {
		return error('compacted command points at instance ${u32_at(after, 16)}, want 2')
	}

	// Uniform buffers share the upload path; only the descriptor type differs.
	mut uniform := renderer.create_uniform_buffer(16)!
	renderer.update_storage_buffer(uniform, [u8(1), 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14,
		15, 16])!
	renderer.destroy_buffer(mut uniform)!

	mut failed := false
	renderer.create_compute_job(pipeline, [
		neomys.ComputeBinding{
			buffer: &instance_buf
		},
	]) or {
		failed = true
	}
	expect_error(failed, 'a job with the wrong binding count')!
	failed = false
	renderer.dispatch_compute(job, []u8{}, [1, 1, 1]) or {
		failed = true
	}
	expect_error(failed, 'a dispatch with missing push constants')!
	failed = false
	renderer.create_compute_job(pipeline, [
		neomys.ComputeBinding{
			kind:   .uniform
			buffer: &instance_buf
		},
		neomys.ComputeBinding{
			buffer: &command_buf
		},
		neomys.ComputeBinding{
			buffer: &count_buf
		},
	]) or {
		failed = true
	}
	expect_error(failed, 'a job whose binding kind disagrees with the pipeline')!
	failed = false
	renderer.update_storage_buffer(instance_buf, []u8{}) or {
		failed = true
	}
	expect_error(failed, 'an empty storage upload')!

	renderer.destroy_compute_job(mut job)!
	failed = false
	renderer.dispatch_compute(job, push_bytes, [1, 1, 1]) or {
		failed = true
	}
	expect_error(failed, 'a dispatch from a destroyed job')!
	failed = false
	renderer.destroy_compute_job(mut job) or {
		failed = true
	}
	expect_error(failed, 'destroying a destroyed job')!

	println('ok: generic compute pipeline, job, storage/uniform buffers and dispatch round trip')
}
