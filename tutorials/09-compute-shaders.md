# 09 — Compute shaders

Prev: [08 — Custom pipelines and shaders](08-custom-pipelines.md) · Index: [Neomys tutorials](README.md) · Next: [10 — Instancing and GPU culling](10-instancing-and-gpu-culling.md)

![Tutorial 09 preview: compute shader terminal output](files/09-compute/preview.png)

## What you will build

You will write a compute shader, compile it to SPIR-V, bind storage buffers to it, and
dispatch it with push constants. The shader reads 16 unsigned integers, multiplies each
one by 3, adds a bias and its index, and writes the results to an output buffer. The
program is headless: it needs a Vulkan device, but no window and no display.

The program reads the output buffer back to the CPU. It checks every value and prints the
result. It then dispatches the same compute job again with a different bias to show that a
job can be reused.

You need the Neomys installation from [00 — Installation](00-installation.md) and
`glslangValidator` on your `PATH`. A working Vulkan device is required, just like in the
previous tutorials.

## How compute differs from drawing

A graphics pipeline writes pixels into a render pass. A compute pipeline runs shader
invocations over buffers without a render pass. It does not use a swapchain, a view, or
draw calls.

The generic compute API has four parts:

1. **A pipeline**: `create_compute_pipeline_from_spv(words, options)`. The options list
   the binding kinds and the push-constant size.
2. **Buffers**: `create_storage_buffer(size)` allocates device-local memory for shader
   input and output. `update_storage_buffer` fills a buffer from the CPU. `read_buffer`
   copies bytes back to the CPU.
3. **A job**: `create_compute_job(pipeline, bindings)` binds buffers once. The job holds
   one descriptor set. Change buffer contents between dispatches, not bindings.
4. **A dispatch**: `dispatch_compute(job, push_bytes, groups)`. It records and submits
   the dispatch, then records a barrier so later draws and dispatches on the same queue
   see the writes.

The shader binds descriptor set 0 in order. Binding 0 is the first entry in the
`bindings` list, binding 1 is the second entry, and so on. The kind in the shader and the
kind in the pipeline options must agree:

| Kind | Shader declaration | Use |
| --- | --- | --- |
| `.readonly` | `readonly buffer` | read-only storage buffer |
| `.storage` | `buffer` | read-write storage buffer |
| `.uniform` | `uniform` | small uniform buffer |

The files for this tutorial are:

```text
shrew/neomys/tutorials/files/09-compute/
  main.v
  shaders/transform.comp
  shaders/transform.comp.spv
```

`shaders/transform.comp.spv` is the compiled shader. The program embeds it at build time.

## Step 1 — Write the compute shader

Create `shrew/neomys/tutorials/files/09-compute/shaders/transform.comp`:

```glsl
#version 450

// Each workgroup runs 8 invocations. The CPU dispatches ceil(count / 8) groups.
layout(local_size_x = 8) in;

// Binding 0: the input array. `readonly` promises that this shader never writes it.
layout(set = 0, binding = 0) readonly buffer Input {
    uint values[];
} input_data;

// Binding 1: the output array. A read-write storage buffer can be written here.
layout(set = 0, binding = 1) buffer Output {
    uint values[];
} output_data;

// Push constants: a small block passed with every dispatch.
// count = number of elements, bias = constant added to every result.
layout(push_constant) uniform Push {
    uint count;
    uint bias;
} pc;

void main() {
    uint i = gl_GlobalInvocationID.x;
    // The last group can contain more invocations than elements. Stop at the count.
    if (i >= pc.count) {
        return;
    }
    output_data.values[i] = input_data.values[i] * 3u + pc.bias + i;
}
```

`local_size_x = 8` means one workgroup has 8 invocations. The CPU must ask for enough
workgroups to cover every element. A dispatch is always three-dimensional. Use 1 for the
axes you do not need.

The `if (i >= pc.count)` guard is important. When `count` is not a multiple of 8, the
last workgroup has extra invocations. They must do nothing.

## Step 2 — Compile GLSL to SPIR-V

Run these commands from the repository root:

```sh
cd shrew/neomys/tutorials/files/09-compute
glslangValidator -V --target-env vulkan1.2 -o shaders/transform.comp.spv shaders/transform.comp
cd -
```

The tutorial folder already contains the compiled `.spv` file. Run this command again
every time you edit `transform.comp`. The program embeds the SPIR-V at build time.

## Step 3 — Match the push constant in V

The V struct must have the same byte layout as the GLSL `push_constant` block. Two `u32`
fields take 8 bytes, so the pipeline's `push_constant_size` is
`u32(sizeof(TransformPush))`.

```v
// Must match the push_constant block in shaders/transform.comp exactly.
// Two u32 values take 8 bytes.
struct TransformPush {
	count u32
	bias  u32
}
```

The renderer takes push constants as bytes. These helpers pack a `TransformPush` into
bytes and convert `[]u32` values to little-endian bytes for upload:

```v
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
```

If the push-constant byte length is wrong, `dispatch_compute` returns an error. It tells
you the exact size it expected.

## Step 4 — Create the headless renderer and the compute pipeline

`create_headless_renderer()` creates a Vulkan device without a surface or swapchain. It
works without a display.

```v
	// Headless: no window, no swapchain, no display. The GPU still runs the compute shader.
	mut renderer := neomys.create_headless_renderer()!
	defer {
		renderer.destroy()
	}
	println('device: ${renderer.caps().device_name}')
```

Load the embedded SPIR-V and create the pipeline. The `bindings` list must match the
shader: binding 0 is `.readonly`, binding 1 is `.storage`. The `push_constant_size` must
match the shader block.

```v
	// Load SPIR-V from the embedded file. The renderer wants 32-bit words, not raw bytes.
	shader_file := $embed_file('shaders/transform.comp.spv')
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
```

The same helper from chapter 08 copies the embedded bytes into `[]u32`:

```v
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
```

## Step 5 — Create buffers, fill the input, and bind a job

Create two storage buffers of 16 × 4 = 64 bytes. Fill the input with 1 through 16 and
clear the output. `update_storage_buffer` and `clear_buffer` copy from the CPU and wait
for the GPU. They are setup and diagnostic calls.

```v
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
```

Create one job. Binding order and kinds must match the pipeline options. The job keeps
references to the buffers and owns one descriptor set. The buffers stay yours and must
live at least as long as the job.

```v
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
```

`kind` is optional when the binding is `.storage`, because `.storage` is the default.
Set `.readonly` or `.uniform` explicitly when the pipeline expects those kinds.

## Step 6 — Dispatch, read back, and reuse the job

The workgroup count is `ceil(count / 8)` on x, with 1 on y and z. For 16 elements, that
is 2 groups on x. `dispatch_compute` submits the work and returns without waiting. The
next call that reads the buffer waits for the queue.

```v
	// Workgroup count: one worth of invocations per element means ceil(count / local_size).
	// local_size_x is 8 in the shader, so 16 elements need 2 groups on x and 1 on y and z.
	groups := [u32((count + 7) / 8), 1, 1]!
	renderer.dispatch_compute(job, push_bytes(TransformPush{
		count: u32(count)
		bias:  10
	}), groups)!
```

`read_buffer` waits for the queue and copies the output bytes to the CPU. Convert each
little-endian `u32` with `u32_at`, then compare it with the expected formula:

```v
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
```

Change only the push constant, then dispatch the same job again. The descriptor set and
buffers are unchanged. Only the contents change.

```v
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
```

The full program is `shrew/neomys/tutorials/files/09-compute/main.v`. It also includes
`u32_at`:

```v
// Reads one little-endian u32 from a byte slice returned by read_buffer.
fn u32_at(bytes []u8, offset int) u32 {
	return u32(bytes[offset]) | (u32(bytes[offset + 1]) << 8) |
		(u32(bytes[offset + 2]) << 16) | (u32(bytes[offset + 3]) << 24)
}
```

## Step 7 — Build and run

Run these commands from the repository root:

```sh
v -o /tmp/tutorial09 shrew/neomys/tutorials/files/09-compute/main.v
/tmp/tutorial09
```

No display is needed. The program sends the work to a Vulkan
device and exits by itself.

Expected result: the program prints the device name, the 16 output values, the reused
job check, and a final `ok` line. On the machine used to write this tutorial the output
was:

```text
device: NVIDIA GeForce RTX 5070
result: 13 17 21 25 29 33 37 41 45 49 53 57 61 65 69 73
reused job with bias 100: first value is 103
ok: compute shader wrote 16 values and read them back
```

The device name depends on your machine. The numbers are deterministic:

* Input values are 1 through 16.
* With bias 10, element `i` is `(i + 1) * 3 + 10 + i = 4i + 13`.
* Element 0 is 13, element 1 is 17, and element 15 is 73.
* With bias 100, element 0 is `1 * 3 + 100 + 0 = 103`.

## Try it yourself

1. Change `count` to 20 in `main.v`. The last group is not full, so the guard in the
   shader becomes active. The workgroup count becomes 3. Update the expected formula in
   the loop and confirm the new values.
2. Change the shader formula to `(input_data.values[i] + pc.bias) * pc.bias`. Recompile
   `transform.comp.spv`, rebuild `main.v`, and update the check formula.
3. Change binding 0 to `.storage` in both the shader declaration and the pipeline options.
   A read-write binding also works, but the read-only hint lets drivers optimize reads.
4. Try the built-in GPU particle path from [07 — Compute](../doc/07-compute.md). It needs
   no custom shader file:

```v
// Example only: built-in particle seed into a GPU instance buffer.
mut particle_pipeline := renderer.create_compute_pipeline()!
mut particles := renderer.create_compute_buffer(1024)!
renderer.dispatch_particles(particle_pipeline, particles, elapsed_seconds)!
renderer.draw_mesh_instanced_gpu(cube, view_projection, particles, 1024)!
```

That snippet is for a windowed program. Call `dispatch_particles` before `begin_view`,
then draw from the buffer inside the view. See
[shrew/neomys/examples/compute/compute_particles.v](../examples/compute/compute_particles.v)
for a complete windowed example.

## Rules to remember

* **Push-constant bytes must match exactly.** `dispatch_compute` rejects a different
  byte length. Use `sizeof(YourPushStruct)` and pack the same field order as GLSL.
* **Bindings are descriptor set 0, in list order.** The shader's `binding = N` must match
  entry `N` in `bindings`. The kind in the shader and the pipeline must also agree.
* **Workgroup counts are groups, not invocations.** Use `ceil(count / local_size)` groups
  and guard the extra invocations in the shader.
* **No zero group count.** Every axis must be at least 1. Use 1 for unused axes.
* **The job's buffer set is fixed.** Reuse the job with new buffer contents. Destroy and
  recreate the job only if the bindings themselves change.
* **`read_buffer` and `update_storage_buffer` wait for the GPU.** Use them for setup and
  diagnostics. For per-frame data, keep the work on the GPU and let a draw consume it.
* **The dispatch barrier covers later draws.** Neomys records a barrier after the
  dispatch. A later draw on the same queue sees the writes without a manual barrier.
* **Destroy compute jobs, buffers, and pipelines before the renderer.** The renderer does
  not reclaim live compute handles for you.

For more details, read [07 — Compute](../doc/07-compute.md) and
[shrew/neomys/examples/compute/compute_particles.v](../examples/compute/compute_particles.v).

Prev: [08 — Custom pipelines and shaders](08-custom-pipelines.md) · Index: [Neomys tutorials](README.md) · Next: [10 — Instancing and GPU culling](10-instancing-and-gpu-culling.md)
