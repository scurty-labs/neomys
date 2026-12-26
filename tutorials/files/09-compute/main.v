module main

import neomys

// Tutorial 09: compute shaders with storage buffers, push constants and readback.
// A headless renderer (no window, no display) runs a custom compute shader on 16 u32
// values, reads the result back to the CPU, and checks the answer.
//
// Build (from the repository root):
//   v -o /tmp/tutorial09 shrew/neomys/tutorials/files/09-compute/main.v
// Run (no display needed):
//   /tmp/tutorial09
//
// The compute shader source is shaders/transform.comp. Its compiled SPIR-V,
// shaders/desktop/transform.comp.spv, is embedded into this program.

// Must match the push_constant block in shaders/transform.comp exactly.
// Two u32 values take 8 bytes.
struct TransformPush {
	count u32
	bias  u32
}

fn main() {
	run() or {
		eprintln(err)
		exit(1)
	}
}

// Copies an embedded SPIR-V file into the u32 word array the renderer expects.
fn embedded_words(data &u8, byte_len int) []u32 {
	if byte_len == 0 || byte_len % 4 != 0 {
		panic('SPIR-V file is empty or not a multiple of four bytes')
	}
	mut words := []u32{len: byte_len / 4}
	unsafe {
		vmemcpy(words.data, voidptr(data), byte_len)
	}
	return words
}

// Reads one little-endian u32 from a byte slice returned by read_buffer.
fn u32_at(bytes []u8, offset int) u32 {
	return u32(bytes[offset]) | (u32(bytes[offset + 1]) << 8) |
		(u32(bytes[offset + 2]) << 16) | (u32(bytes[offset + 3]) << 24)
}

// Packs the struct into the exact byte layout that dispatch_compute accepts.
fn push_bytes(push TransformPush) []u8 {
	mut bytes := []u8{len: int(sizeof(TransformPush))}
	unsafe {
		vmemcpy(bytes.data, &push, bytes.len)
	}
	return bytes
}

fn u32_le_bytes(values []u32) []u8 {
	mut bytes := []u8{len: values.len * 4}
	for i, value in values {
		bytes[i * 4] = u8(value & 0xff)
		bytes[i * 4 + 1] = u8((value >> 8) & 0xff)
		bytes[i * 4 + 2] = u8((value >> 16) & 0xff)
		bytes[i * 4 + 3] = u8((value >> 24) & 0xff)
	}
	return bytes
}

fn run() ! {
	// Headless: no window, no swapchain, no display. The GPU still runs the compute shader.
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	println('device: ${renderer.caps().device_name}')

	// Load SPIR-V from the embedded file. The renderer wants 32-bit words, not raw bytes.
	shader_file := $embed_file('shaders/desktop/transform.comp.spv')
	shader_words := embedded_words(shader_file.data(), shader_file.len)
	// Binding order must match the shader: binding 0 = readonly input, binding 1 = output.
	// push_constant_size is the exact size of TransformPush in bytes.
	mut pipeline := renderer.create_compute_pipeline_from_spv(shader_words, neomys.ComputePipelineOptions{
		push_constant_size: u32(sizeof(TransformPush))
		bindings:           [neomys.ComputeBindingKind.readonly, .storage]
	})!
	defer {
		renderer.destroy_compute_pipeline(mut pipeline) or {}
	}

	// Our input and output arrays: 16 u32 values, 4 bytes each.
	count := 16
	byte_size := u64(count * 4)
	mut input := renderer.create_storage_buffer(byte_size)!
	defer {
		renderer.destroy_buffer(mut input) or {}
	}
	mut output := renderer.create_storage_buffer(byte_size)!
	defer {
		renderer.destroy_buffer(mut output) or {}
	}

	// Initialize the input buffer with 1, 2, ..., 16. update_storage_buffer copies bytes
	// from the CPU to the device-local buffer. clear_buffer fills the output with zeros.
	input_values := []u32{len: count, init: u32(index + 1)}
	renderer.update_storage_buffer(input, u32_le_bytes(input_values))!
	renderer.clear_buffer(output, 0)!

	// A job binds buffers to the pipeline once. Its descriptor set stays valid as long
	// as the buffers live, so the same job can be dispatched again later.
	mut job := renderer.create_compute_job(pipeline, [
		neomys.ComputeBinding{
			kind:   .readonly
			buffer: &input
		},
		neomys.ComputeBinding{
			kind:   .storage
			buffer: &output
		},
	])!
	defer {
		renderer.destroy_compute_job(mut job) or {}
	}

	// Workgroup count: one worth of invocations per element means ceil(count / local_size).
	// local_size_x is 8 in the shader, so 16 elements need 2 groups on x and 1 on y and z.
	groups := [u32((count + 7) / 8), 1, 1]!
	renderer.dispatch_compute(job, push_bytes(TransformPush{
		count: u32(count)
		bias:  10
	}), groups)!

	// read_buffer waits for the queue and copies the bytes back to the CPU. This is fine
	// for setup and diagnostics; do not call it every frame in a performance-sensitive loop.
	result := renderer.read_buffer(output, byte_size)!
	mut printed := []string{cap: count}
	for i in 0 .. count {
		value := u32_at(result, i * 4)
		expected := input_values[i] * 3 + 10 + u32(i)
		if value != expected {
			return error('element ${i}: got ${value}, expected ${expected}')
		}
		printed << '${value}'
	}
	println('result: ${printed.join(' ')}')

	// Change only the push constant and dispatch the SAME job again. The buffers and
	// descriptor set are reused; only the contents change.
	renderer.dispatch_compute(job, push_bytes(TransformPush{
		count: u32(count)
		bias:  100
	}), groups)!
	second := renderer.read_buffer(output, byte_size)!
	first_value := u32_at(second, 0)
	if first_value != 103 {
		return error('reused job: got ${first_value}, expected 103')
	}
	println('reused job with bias 100: first value is ${first_value}')
	println('ok: compute shader wrote ${count} values and read them back')
}
