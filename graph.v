module neomys

import neomys.vulkan

// A pass callback records the pass's work; the caller owns frame/target lifetimes. The graph's
// transient slices are live from allocate_transients until release_transients.
pub struct GraphPass {
pub:
	name     string
	reads    []string
	writes   []string
	callback fn (mut r Renderer, pass &GraphPass, mut graph &RenderGraph) ! = unsafe { nil }
	// A pass callback reads its state from this pointer. The caller owns it and must keep it alive
	// until the graph is done executing.
pub mut:
	user_data voidptr
}

// GraphAlias records the arena slice planned for one transient graph resource: its name, byte
// offset and size.
pub struct GraphAlias {
pub:
	name   string
	offset u64
	bytes  u64
}

// A non-owning slice of the graph's single transient arena buffer.
pub struct GraphBuffer {
pub:
	handle vulkan.Buffer
	offset u64
	size   u64
}

// GraphImageLayout is the image layout a graph tracks for an external image. Its variants match the
// supported core Vulkan image layouts, and Neomys maps them to Vulkan only when it records a barrier.
// `.undefined` is not a valid tracked layout and is rejected by the graph's image registration and
// transition methods.
pub enum GraphImageLayout {
	undefined
	general
	color_attachment_optimal
	depth_stencil_attachment_optimal
	depth_stencil_read_only_optimal
	shader_read_only_optimal
	transfer_src_optimal
	transfer_dst_optimal
}

// A non-owning image resource tracked by the graph. Images are not allocated from the buffer arena;
// the graph owns only their usage/layout state. The caller keeps the image and view alive until the
// graph is done with them. `layout` and `usage` describe the state after the last graph operation.
pub struct GraphImage {
pub:
	image       vulkan.Image
	view        vulkan.ImageView
	format      vulkan.Format
	width       u32
	height      u32
	depth       u32
	mip_levels  u32
	layers      u32
	aspect_mask u32
pub mut:
	layout GraphImageLayout
	usage  GraphUsage
mut:
	// The lifetime token of the renderer resource that owns this image. The frame recorder checks it
	// against the renderer's registry before recording a barrier, so an image whose owner was
	// destroyed cannot be transitioned. The snapshot helpers fill it from the owner; copies keep it.
	resource_id         u64
	resource_generation u64
	resource_kind       ResourceKind
}

// Returns the resource token used to check that the image's owner is still alive.
fn (image &GraphImage) token() ResourceToken {
	return ResourceToken{
		id:         image.resource_id
		generation: image.resource_generation
	}
}

// GraphSchedule is the result of compiling a RenderGraph: pass order, transient aliases, total
// arena bytes and alignment.
pub struct GraphSchedule {
pub:
	order      []string
	aliases    []GraphAlias
	peak_bytes u64
	alignment  u64
}

// RenderGraph plans transient buffer aliasing, orders passes and records barriers with explicit
// resource usage. Add resources and passes, compile, allocate transients, then record the graph.
pub struct RenderGraph {
pub mut:
	// Aliased slices must respect the device's storage-buffer offset alignment. Allocation raises
	// this to the device minimum before compiling, so 256 is a safe portable default for planning.
	alignment u64 = 256
mut:
	passes          []GraphPass
	resources       map[string]u64
	arena           Buffer
	arena_allocated bool
	arena_bytes     u64
	buffers         map[string]GraphBuffer
	images          map[string]GraphImage
	usages          map[string]GraphUsage
	last_usage      GraphUsage
	recording       bool
	barriers        int
	// The graph records its command buffer and barriers through the same recorder the frame paths
	// use, so image and buffer barrier rules have one implementation.
	recorder FrameRecorder
	// The renderer's live-resource registry, borrowed for the duration of a recording. The recorder
	// checks a graph image's lifetime token against it before recording a barrier.
	registry &ResourceRegistry = unsafe { nil }
}

// Registers a named transient buffer of `bytes` in the graph. Passes can then declare reads and
// writes, and compile plans an arena slice for it. Zero bytes makes an ordering-only resource.
pub fn (mut g RenderGraph) add_resource(name string, bytes u64) ! {
	if name in g.images {
		return error('render graph resource ${name} is already an image')
	}
	if name in g.resources {
		return error('render graph already has resource ${name}')
	}
	g.resources[name] = bytes
}

// add_image registers an external image (usually a texture or render target) so passes can declare
// reads and writes on it and mark_image_usage can transition its layout. Passing an image several
// times is rejected: one name is one live resource version. An image with an undefined layout is
// rejected too.
pub fn (mut g RenderGraph) add_image(name string, image GraphImage) ! {
	if name in g.images || name in g.resources {
		return error('render graph already has resource ${name}')
	}
	if image.image == vulkan.Image(0) || image.view == vulkan.ImageView(0)
		|| image.format == .undefined || image.width == 0 || image.height == 0 || image.depth == 0
		|| image.mip_levels == 0 || image.layers == 0 || image.aspect_mask == 0
		|| image.layout == .undefined || image.resource_id == 0 {
		return error('add_image: ${name} needs image/view handles, format, dimensions, mip levels, layers, an aspect, a defined layout and an owning resource token')
	}
	g.images[name] = image
	g.resources[name] = 0
}

// graph_image_from_texture snapshots the handles and current layout a graph needs from a texture.
// The texture remains the owner; do not destroy it while the graph still references it.
pub fn graph_image_from_texture(texture &Texture) !GraphImage {
	if texture.destroyed || texture.image == vulkan.Image(0) {
		return error('graph_image_from_texture: texture is destroyed')
	}
	return GraphImage{
		image:               texture.image
		view:                texture.view
		format:              texture.format
		width:               texture.width
		height:              texture.height
		depth:               1
		mip_levels:          texture.mip_levels
		layers:              1
		aspect_mask:         vulkan.image_aspect_color_bit
		layout:              .shader_read_only_optimal
		usage:               .shader_read
		resource_id:         texture.resource_id
		resource_generation: texture.resource_generation
		resource_kind:       .texture
	}
}

// graph_image_from_render_target snapshots a target's resolved colour image and its current sampled
// layout. The target remains the owner; depth is not exposed as a graph image.
pub fn graph_image_from_render_target(target &RenderTarget) !GraphImage {
	if target.destroyed || target.image == vulkan.Image(0) {
		return error('graph_image_from_render_target: target is destroyed')
	}
	return GraphImage{
		image:               target.image
		view:                target.view
		format:              texture_format(TextureOptions{
			format: target.color_format
		})
		width:               target.width
		height:              target.height
		depth:               1
		mip_levels:          1
		layers:              1
		aspect_mask:         vulkan.image_aspect_color_bit
		layout:              .shader_read_only_optimal
		usage:               .shader_read
		resource_id:         target.resource_id
		resource_generation: target.resource_generation
		resource_kind:       .render_target
	}
}

// Passes are added in recording order. A read consumes the latest preceding write (or the initial
// contents); a write starts a new version, so read-before-write and ping-pong resource use keep
// their declared order.
pub fn (mut g RenderGraph) add_pass(name string, reads []string, writes []string,
	callback fn (mut r Renderer, pass &GraphPass, mut graph &RenderGraph) !) {
	for resource in reads {
		if resource !in g.resources {
			g.resources[resource] = 0
		}
	}
	for resource in writes {
		if resource !in g.resources {
			g.resources[resource] = 0
		}
	}
	g.passes << GraphPass{
		name:     name
		reads:    reads
		writes:   writes
		callback: callback
	}
}

// Attaches callback state to a pass after add_pass. The graph never frees user_data.
pub fn (mut g RenderGraph) set_pass_user_data(name string, user_data voidptr) ! {
	for i in 0 .. g.passes.len {
		if g.passes[i].name == name {
			g.passes[i].user_data = user_data
			return
		}
	}
	return error('set_pass_user_data: unknown pass ${name}')
}

// Plans pass order and arena aliases with the graph's alignment. It rejects duplicate pass names and
// cycles before anything is allocated.
pub fn (mut g RenderGraph) compile() !GraphSchedule {
	return g.compile_with_alignment(g.alignment)
}

// Plans pass order and aliases with an explicit alignment. `compile` uses the graph's own alignment;
// `allocate_transients` raises it to the device's buffer-offset limits before calling this.
fn (mut g RenderGraph) compile_with_alignment(alignment u64) !GraphSchedule {
	align := if alignment == 0 { u64(1) } else { alignment }
	mut names_seen := map[string]bool{}
	for pass in g.passes {
		if pass.name in names_seen {
			return error('render graph has duplicate pass name: ${pass.name}')
		}
		names_seen[pass.name] = true
	}
	mut indegree := []int{len: g.passes.len}
	mut edges := [][]int{len: g.passes.len}
	// Versioned dependencies: readers wait for the last writer of the version they consume, and a
	// writer waits for the previous writer and all readers of the version it replaces. Readers with no
	// preceding writer ("initial contents") therefore run before the first writer.
	mut last_writer := map[string]int{}
	mut current_readers := map[string][]int{}
	for i, pass in g.passes {
		for resource in pass.reads {
			if previous := last_writer[resource] {
				if previous != i && i !in edges[previous] {
					edges[previous] << i
					indegree[i]++
				}
			}
			mut readers := current_readers[resource] or { []int{} }
			if i !in readers {
				readers << i
				current_readers[resource] = readers
			}
		}
		for resource in pass.writes {
			if previous := last_writer[resource] {
				if previous != i && i !in edges[previous] {
					edges[previous] << i
					indegree[i]++
				}
			}
			for reader in current_readers[resource] or { []int{} } {
				if reader != i && i !in edges[reader] {
					edges[reader] << i
					indegree[i]++
				}
			}
			last_writer[resource] = i
			current_readers[resource] = []int{}
		}
	}
	mut ready := []int{}
	for i in 0 .. g.passes.len {
		if indegree[i] == 0 {
			ready << i
		}
	}
	mut order := []string{}
	mut emitted := []bool{len: g.passes.len}
	for ready.len > 0 {
		index := ready[0]
		ready.delete(0)
		if emitted[index] {
			continue
		}
		emitted[index] = true
		order << g.passes[index].name
		for next in edges[index] {
			indegree[next]--
			if indegree[next] == 0 && !emitted[next] {
				ready << next
			}
		}
	}
	if order.len != g.passes.len {
		return error('render graph has a pass cycle')
	}

	// Liveness follows execution order, not insertion order, so reordering cannot make two slices
	// overlap in the arena while still being reported as disjoint.
	mut position := map[string]int{}
	for i, name in order {
		position[name] = i
	}
	mut first := map[string]int{}
	mut last := map[string]int{}
	for i, pass in g.passes {
		at := position[pass.name] or { i }
		for resource in pass.writes {
			if resource !in first {
				first[resource] = at
			}
			last[resource] = at
		}
		for resource in pass.reads {
			if resource !in first {
				first[resource] = at
			}
			last[resource] = at
		}
	}
	mut names := first.keys()
	names.sort()
	mut placed := []GraphAlias{}
	mut peak := u64(0)
	for name in names {
		bytes := g.resources[name] or { u64(0) }
		if bytes == 0 {
			// Zero-byte resources are ordering fences, not allocation slices.
			placed << GraphAlias{
				name:   name
				offset: 0
				bytes:  0
			}
			continue
		}
		mut offset := u64(0)
		for {
			mut moved := false
			for alias in placed {
				if alias.bytes == 0 {
					continue
				}
				alias_first := first[alias.name] or { -1 }
				alias_last := last[alias.name] or { -1 }
				if alias_last >= first[name] && alias_first <= last[name]
					&& offset < alias.offset + alias.bytes {
					offset = align_up(alias.offset + alias.bytes, align)
					moved = true
				}
			}
			if !moved {
				break
			}
		}
		placed << GraphAlias{
			name:   name
			offset: offset
			bytes:  bytes
		}
		if offset + bytes > peak {
			peak = offset + bytes
		}
	}
	debug_log('compiled passes=${order.len} order=${order} aliases=${placed.len} peak=${peak} alignment=${align}')
	return GraphSchedule{
		order:      order
		aliases:    placed
		peak_bytes: peak
		alignment:  align
	}
}

// Allocates one real device-local arena and exposes each resource as a slice at its planned offset.
// Call release_transients after the GPU work using those slices has completed.
pub fn (mut g RenderGraph) allocate_transients(mut r Renderer) !GraphSchedule {
	if r.destroyed {
		return error('allocate_transients called after destroy')
	}
	mut alignment := if g.alignment == 0 { u64(1) } else { g.alignment }
	mut properties := vulkan.PhysicalDeviceProperties{}
	vulkan.get_physical_device_properties(r.device.physical, &properties)
	if properties.limits.min_storage_buffer_offset_alignment > alignment {
		alignment = properties.limits.min_storage_buffer_offset_alignment
	}
	if properties.limits.min_uniform_buffer_offset_alignment > alignment {
		alignment = properties.limits.min_uniform_buffer_offset_alignment
	}
	if properties.limits.min_texel_buffer_offset_alignment > alignment {
		alignment = properties.limits.min_texel_buffer_offset_alignment
	}
	g.alignment = alignment
	schedule := g.compile_with_alignment(alignment)!
	if r.memory_policy.max_graph_bytes > 0 && schedule.peak_bytes > r.memory_policy.max_graph_bytes {
		return error('render graph arena ${schedule.peak_bytes} bytes exceeds memory policy max_graph_bytes ${r.memory_policy.max_graph_bytes}')
	}
	// Allocate the replacement before releasing the live arena. A policy or driver failure then leaves
	// the previous arena and graph bindings intact rather than destroying live storage.
	mut replacement := Buffer{}
	if schedule.peak_bytes > 0 {
		usage := vulkan.buffer_usage_storage_buffer_bit |
			vulkan.buffer_usage_transfer_src_bit | vulkan.buffer_usage_transfer_dst_bit |
			vulkan.buffer_usage_uniform_buffer_bit | vulkan.buffer_usage_vertex_buffer_bit |
			vulkan.buffer_usage_index_buffer_bit | vulkan.buffer_usage_indirect_buffer_bit
		replacement = r.create_device_buffer(schedule.peak_bytes, usage)!
	}
	g.release_transients(mut r)
	if schedule.peak_bytes > 0 {
		g.arena = replacement
		g.arena_allocated = true
		g.arena_bytes = schedule.peak_bytes
	}
	for alias in schedule.aliases {
		g.buffers[alias.name] = GraphBuffer{
			handle: g.arena.handle
			offset: alias.offset
			size:   alias.bytes
		}
	}
	debug_log('allocated arena=${schedule.peak_bytes} bytes alignment=${alignment} resources=${schedule.aliases.len} handle=${g.arena.handle}')
	return schedule
}

// Waits for GPU work, frees the transient arena and command buffer, and clears usage state. Call it
// after all recorded draws that reference the slices have finished.
pub fn (mut g RenderGraph) release_transients(mut r Renderer) {
	debug_log('release arena=${g.arena_bytes} bytes barriers=${g.barriers} cmd=${g.recorder.cmd}')
	if !r.destroyed {
		r.wait_idle() or {}
	}
	g.abort_recording()
	if g.recorder.cmd != vulkan.CommandBuffer(0) {
		if !r.destroyed {
			vulkan.free_command_buffers(r.device.handle, r.command_pool, 1, &g.recorder.cmd)
		}
		g.recorder.cmd = vulkan.CommandBuffer(0)
	}
	if g.arena_allocated {
		if !r.destroyed {
			g.arena.destroy(r.device)
		}
		g.arena_allocated = false
	}
	g.arena = Buffer{}
	g.arena_bytes = 0
	g.buffers.clear()
	g.usages.clear()
	g.last_usage = .unused
	g.barriers = 0
}

// The slice planned for a graph resource. It is available between allocate_transients and
// release_transients, and during execute callbacks.
pub fn (g &RenderGraph) buffer(name string) ?GraphBuffer {
	return g.buffers[name] or { none }
}

// The image state planned for a graph image. It is available after add_image and during recording;
// the returned value is a snapshot, not a handle by which the graph can be mutated.
pub fn (g &RenderGraph) image(name string) ?GraphImage {
	return g.images[name] or { none }
}

// Current usage of an image, or .unused when the name is not an image.
pub fn (g &RenderGraph) image_usage(name string) GraphUsage {
	image := g.images[name] or { return GraphUsage.unused }
	return image.usage
}

// set_image_layout is a state-only correction for an image transitioned by another command buffer.
// It does not record a barrier. The caller must have already transitioned the image to exactly this
// layout; prefer transition_image when the graph's command buffer can perform the transition. Rejects
// `.undefined`.
pub fn (mut g RenderGraph) set_image_layout(name string, layout GraphImageLayout,
	usage GraphUsage) ! {
	mut image := g.images[name] or { return error('set_image_layout: unknown image ${name}') }
	if layout == .undefined {
		return error('set_image_layout: layout must not be undefined')
	}
	image.layout = layout
	image.usage = usage
	g.images[name] = image
}

// transition_image records an explicit image layout barrier into the graph's command buffer and
// updates its tracked state. Use it when a pass needs a layout the GraphUsage mapping does not cover,
// or when the owner hands an image to the graph in a new layout. Rejects `.undefined`. The graph
// must be recording.
pub fn (mut g RenderGraph) transition_image(name string, layout GraphImageLayout,
	usage GraphUsage) ! {
	if !g.recording {
		return error('transition_image needs begin_recording')
	}
	mut image := g.images[name] or { return error('transition_image: unknown image ${name}') }
	if layout == .undefined {
		return error('transition_image: layout must not be undefined')
	}
	recorded := g.recorder.image_usage_barrier(g.registry, name, image, layout, usage)!
	if recorded {
		g.barriers++
	}
	image.layout = layout
	image.usage = usage
	g.images[name] = image
}

// Size of the allocated arena, or zero when transients are not live.
pub fn (g &RenderGraph) transient_bytes() u64 {
	return g.arena_bytes
}

// Returns the last access declared for a buffer, or .unused when the graph has not seen it. Use it to
// inspect barrier state in tests or diagnostics.
pub fn (g &RenderGraph) usage(name string) GraphUsage {
	return g.usages[name] or { GraphUsage.unused }
}

// Returns how many barriers the graph recorded in the current execution. Useful for checking that
// aliasing and usage changes produce only the needed transitions.
pub fn (g &RenderGraph) barriers_recorded() int {
	return g.barriers
}

// Declares the access a pass is about to perform on a graph image. Unlike a buffer, an image needs a
// layout transition as well as an access barrier; this records one when either changes. The caller
// must not transition the same image outside the graph while the graph still tracks it.
pub fn (mut g RenderGraph) mark_image_usage(name string, usage GraphUsage) ! {
	if !g.recording {
		return error('mark_image_usage needs begin_recording')
	}
	mut image := g.images[name] or { return error('mark_image_usage: unknown image ${name}') }
	if usage == .unused {
		return
	}
	new_layout := usage_layout(usage)
	recorded := g.recorder.image_usage_barrier(g.registry, name, image, new_layout, usage)!
	if recorded {
		g.barriers++
		debug_log('image barrier ${name} ${image.layout}->${new_layout} usage=${image.usage}->${usage} count=${g.barriers}')
	}
	image.layout = new_layout
	image.usage = usage
	g.images[name] = image
}

// Declares the access a pass is about to perform on a resource. Use this before binding an arena
// slice to a descriptor or vertex/indirect slot so the next graph operation gets the right barrier.
pub fn (mut g RenderGraph) mark_usage(name string, usage GraphUsage) ! {
	if !g.recording {
		return error('mark_usage needs begin_recording')
	}
	if _ := g.buffer(name) {
		g.record_usage(usage)
		g.usages[name] = usage
		return
	}
	return error('mark_usage: unknown resource ${name}')
}

// Opens the graph's command buffer, borrows the renderer's resource registry and marks the graph as
// recording. The command buffer is reused across executions.
fn (mut g RenderGraph) begin_command(mut r Renderer) ! {
	if g.recorder.cmd == vulkan.CommandBuffer(0) {
		allocate := vulkan.CommandBufferAllocateInfo{
			s_type:               .command_buffer_allocate_info
			command_pool:         r.command_pool
			level:                .primary
			command_buffer_count: 1
		}
		if vulkan.allocate_command_buffers(r.device.handle, &allocate, &g.recorder.cmd) != .success {
			return error('vkAllocateCommandBuffers (render graph) failed')
		}
	}
	g.registry = &r.resources
	g.recorder.begin_commands(g.recorder.cmd, 'render graph')!
	g.recording = true
}

// Starts recording graph operations (fill/copy) into the graph's own command buffer.
pub fn (mut g RenderGraph) begin_recording(mut r Renderer) ! {
	if r.destroyed {
		return error('begin_recording called after destroy')
	}
	if g.recording {
		return error('begin_recording called while already recording')
	}
	g.begin_command(mut r)!
	debug_log('recording started cmd=${g.recorder.cmd}')
}

// Records the transition from the previous arena usage to `usage` and updates the tracked state. The
// graph uses one arena, so this is the single buffer barrier point.
fn (mut g RenderGraph) record_usage(usage GraphUsage) {
	if usage == .unused || usage == g.last_usage {
		g.last_usage = usage
		return
	}
	if g.last_usage != .unused {
		g.recorder.buffer_usage_barrier(g.arena.handle, g.last_usage, usage, 0, g.arena_bytes)
		debug_log('barrier ${g.last_usage}->${usage} arena=${g.arena_bytes} bytes count=${g.barriers + 1}')
		g.barriers++
	}
	g.last_usage = usage
}

// Fills a named graph buffer with a 32-bit value. Use it to clear or initialize transient storage
// without a separate command buffer.
pub fn (mut g RenderGraph) fill_buffer(name string, value u32) ! {
	if !g.recording {
		return error('fill_buffer needs begin_recording')
	}
	buffer := g.buffer(name) or { return error('fill_buffer: unknown resource ${name}') }
	if buffer.size == 0 {
		return
	}
	g.record_usage(.transfer_write)
	g.usages[name] = .transfer_write
	debug_log('fill ${name} offset=${buffer.offset} bytes=${buffer.size} value=0x${value:08x} barrier_count=${g.barriers}')
	vulkan.cmd_fill_buffer(g.recorder.cmd, buffer.handle, buffer.offset, buffer.size, value)
}

// Copies the smaller of two graph buffers from source to destination. Use it for moves between
// transient slices while the graph is recording.
pub fn (mut g RenderGraph) copy_buffer(source string, destination string) ! {
	if !g.recording {
		return error('copy_buffer needs begin_recording')
	}
	src := g.buffer(source) or { return error('copy_buffer: unknown source ${source}') }
	dst := g.buffer(destination) or {
		return error('copy_buffer: unknown destination ${destination}')
	}
	size := if src.size < dst.size { src.size } else { dst.size }
	if size == 0 {
		return
	}
	g.record_usage(.transfer_read)
	g.usages[source] = .transfer_read
	g.record_usage(.transfer_write)
	g.usages[destination] = .transfer_write
	debug_log('copy ${source}@${src.offset} -> ${destination}@${dst.offset} bytes=${size} barriers=${g.barriers}')
	region := vulkan.BufferCopy{
		src_offset: src.offset
		dst_offset: dst.offset
		size:       size
	}
	vulkan.cmd_copy_buffer(g.recorder.cmd, src.handle, dst.handle, 1, &region)
}

// Ends and submits the current graph recording, then waits for it to finish. The arena stays live.
pub fn (mut g RenderGraph) submit(mut r Renderer) ! {
	if !g.recording {
		return
	}
	g.recorder.finish('render graph')!
	g.recording = false
	r.device.submit_and_wait(g.recorder.cmd, 'render graph')!
	debug_log('submitted and waited; barriers=${g.barriers}')
}

// Discards an unfinished recording without submitting it. Used when a pass callback fails.
fn (mut g RenderGraph) abort_recording() {
	if g.recording {
		g.recorder.finish('render graph') or {}
		g.recording = false
	}
}

// Records a particle dispatch into the graph's command buffer. The caller declares the resource
// usage with mark_usage before and after the dispatch so the arena's barriers match the shader
// stages. The graph is submitted when execute returns.
pub fn (mut g RenderGraph) dispatch_particles(pipeline &ComputePipeline, buffer &ComputeBuffer,
	time f32) ! {
	if !g.recording {
		return error('dispatch_particles needs begin_recording/execute')
	}
	if buffer.destroyed {
		return error('dispatch_particles: buffer was destroyed')
	}
	if pipeline.handle == vulkan.Pipeline(0) {
		return error('dispatch_particles: pipeline was destroyed')
	}
	vulkan.cmd_bind_pipeline(g.recorder.cmd, .compute, pipeline.handle)
	set := buffer.descriptor
	vulkan.cmd_bind_descriptor_sets(g.recorder.cmd, .compute, pipeline.layout, 0, 1, &set,
		0, unsafe { nil })
	params := ParticlePush{
		time:  time
		count: buffer.count
	}
	vulkan.cmd_push_constants(g.recorder.cmd, pipeline.layout, vulkan.shader_stage_compute_bit,
		0, u32(sizeof(ParticlePush)), unsafe { voidptr(&params) })
	groups := (buffer.count + 63) / 64
	vulkan.cmd_dispatch(g.recorder.cmd, groups, 1, 1)
	debug_log('particles dispatch cmd=${g.recorder.cmd} count=${buffer.count} groups=${groups} offset=${buffer.offset} time=${time}')
}

// Copies a graph resource to host memory. This submits any open recording first, then records and
// submits a separate readback pass with its own transfer/read barriers.
pub fn (mut g RenderGraph) read_buffer(mut r Renderer, name string) ![]u8 {
	if g.recording {
		g.submit(mut r)!
	}
	buffer := g.buffer(name) or { return error('read_buffer: unknown resource ${name}') }
	if buffer.size == 0 {
		return []u8{}
	}
	mut staging := r.create_readback_buffer(buffer.size, vulkan.buffer_usage_transfer_dst_bit)!
	defer {
		staging.destroy(r.device)
	}
	g.begin_command(mut r)!
	g.record_usage(.transfer_read)
	g.usages[name] = .transfer_read
	region := vulkan.BufferCopy{
		src_offset: buffer.offset
		size:       buffer.size
	}
	vulkan.cmd_copy_buffer(g.recorder.cmd, buffer.handle, staging.handle, 1, &region)
	g.recorder.host_read_barrier(staging.handle, 0, buffer.size)
	g.recorder.finish('render graph read')!
	g.recording = false
	r.device.submit_and_wait(g.recorder.cmd, 'render graph read')!
	mut pixels := []u8{len: int(buffer.size)}
	unsafe {
		vmemcpy(pixels.data, staging.mapped, int(buffer.size))
	}
	debug_log('readback ${name} bytes=${buffer.size} barriers=${g.barriers}')
	return pixels
}

// Runs each pass callback in dependency order in one recorded command buffer. Callbacks must call
// mark_usage before the work that touches a resource; execute records those barriers, submits the
// graph and waits. The arena stays live after callbacks return: callers must call release_transients
// only after all GPU work that references the slices has completed.
pub fn (mut g RenderGraph) execute(mut r Renderer) !GraphSchedule {
	r.check_owner_thread()
	if r.destroyed {
		return error('execute called after destroy')
	}
	if g.recording {
		return error('execute called while already recording')
	}
	// Reuse an arena the caller already allocated, so graph buffer slices stay valid for draw calls
	// after execute returns. Otherwise materialize the plan now.
	schedule := if g.arena_allocated {
		g.compile_with_alignment(g.alignment)!
	} else {
		g.allocate_transients(mut r)!
	}
	g.begin_command(mut r)!
	g.recording = true
	// Each execution starts a fresh recording, so barriers and usage describe this frame.
	g.barriers = 0
	g.usages.clear()
	g.last_usage = .unused
	defer {
		g.abort_recording()
	}
	mut graph_ref := &g
	for name in schedule.order {
		for pass in g.passes {
			if pass.name == name && pass.callback != unsafe { nil } {
				debug_log('execute pass ${pass.name}')
				pass.callback(mut r, pass, mut graph_ref)!
			}
		}
	}
	g.submit(mut r)!
	return schedule
}
