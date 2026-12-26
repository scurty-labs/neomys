module neomys

import neomys.vulkan

// Asset streaming: meshes and textures are queued as CPU payloads and uploaded by a small ring of
// transfer submissions. Each stream_tick() moves at most a byte budget, records the copies into one
// command buffer per slot, submits it without waiting, and reaps earlier slots whose fence has
// signalled. Nothing here stalls the caller: the frame loop keeps drawing while bytes trickle in, and
// finished assets arrive through pop_streamed_mesh/pop_streamed_texture.
//
// Ordering is by priority (higher first), then by enqueue order. A job larger than the budget is
// submitted on its own so the queue always makes progress.

const stream_slot_count = 3
const stream_default_budget = u64(512 * 1024)
const stream_min_staging = u64(256 * 1024)

// StreamKind names the asset type of a stream job: mesh, texture or buffer.
pub enum StreamKind {
	mesh
	texture
	buffer
}

// A mesh that finished streaming. Treat it exactly like a MeshHandle: draw with draw_mesh_handle and
// release with destroy_mesh.
pub struct StreamedMesh {
pub:
	id     u64
	handle MeshHandle
}

// A texture that finished streaming. Sample it with set_texture/draw_*_textured and release it with
// destroy_texture.
pub struct StreamedTexture {
pub:
	id      u64
	texture Texture
}

// A buffer whose streamed bytes are on the GPU. The buffer itself was yours already; this only says
// the contents are ready, so it is safe to dispatch compute or draw with them.
pub struct StreamedBuffer {
pub:
	id u64
}

// Progress of the streamer. total counts every job ever enqueued (including cancelled ones), so
// progress never runs backwards when a job is dropped.
pub struct StreamStats {
pub:
	queued         int
	in_flight      int
	completed      int
	cancelled      int
	total          int
	ticks          int
	slots_busy     int
	budget_bytes   u64
	bytes_pending  u64
	bytes_uploaded u64
}

// Returns completed jobs as a fraction of every job ever queued. A fresh streamer reports 1.0, so a
// loading bar starts full instead of showing an empty flash.
pub fn (s &StreamStats) progress() f32 {
	if s.total == 0 {
		return 1.0
	}
	return f32(s.completed) / f32(s.total)
}

// Reports whether the streamer has nothing queued and nothing in flight. Use it to close a loading
// screen or decide that a streaming phase is finished.
pub fn (s &StreamStats) idle() bool {
	return s.queued == 0 && s.in_flight == 0
}

// What one stream_tick() did. saturated means all three transfer slots were still busy, so the tick
// submitted nothing: the caller is uploading faster than the GPU drains and should keep drawing.
pub struct StreamTick {
pub mut:
	completed       int
	submitted       int
	submitted_bytes u64
	queued          int
	in_flight       int
	saturated       bool
}

struct StreamJob {
mut:
	id       u64
	kind     StreamKind
	priority int
	bytes    u64
	vertices []Vertex
	indices  []u32
	width    u32
	height   u32
	pixels   []u8
	options  TextureOptions
	layout   TextureLayout
	// Chunked texture progress: source row/block-row offset and band geometry.
	upload_row        u64
	upload_row_bytes  u64
	upload_row_step   u32
	upload_total_rows u64
	upload_started    bool
	texture           Texture
	mesh              MeshHandle
	// .buffer jobs copy payload into destination; the caller keeps ownership of the buffer.
	destination Buffer
	payload     []u8
	cancelled   bool
}

// One transfer submission in flight: its own staging buffer, command buffer and fence, so a later
// tick can overwrite a different slot while the GPU still reads this one.
struct StreamSlot {
mut:
	staging  Buffer
	capacity u64
	cmd      vulkan.CommandBuffer
	fence    vulkan.Fence
	jobs     []StreamJob
	busy     bool
}

// set_stream_budget sets the number of bytes one stream_tick() may stage. Zero selects the
// renderer's default budget.
pub fn (mut r Renderer) set_stream_budget(bytes u64) ! {
	if bytes == 0 {
		return error('stream budget must be greater than zero')
	}
	r.stream_budget = bytes
}

// Returns the byte budget one stream_tick may stage. A zero option means the renderer's default is
// in effect, so callers see the real value rather than the raw setting.
pub fn (r &Renderer) stream_budget() u64 {
	return r.effective_stream_budget()
}

// Resolves the configured stream budget, substituting the default when it is zero. All tick and
// stats paths use this so they agree on the active budget.
fn (r &Renderer) effective_stream_budget() u64 {
	return if r.stream_budget == 0 { stream_default_budget } else { r.stream_budget }
}

// stream_slot_staging_budget returns one transfer slot's share of max_staging_bytes. Zero means
// unlimited. A finite policy smaller than the slot count cannot give every slot a byte without
// exceeding the total ceiling, so it is rejected instead of silently overshooting.
fn (r &Renderer) stream_slot_staging_budget() !u64 {
	if r.memory_policy.max_staging_bytes == 0 {
		return 0
	}
	share := r.memory_policy.max_staging_bytes / u64(stream_slot_count)
	if share == 0 {
		return error('max_staging_bytes ${r.memory_policy.max_staging_bytes} is smaller than the ${stream_slot_count} stream staging slots')
	}
	return share
}

// stream_texture_chunk_limit caps a streamed texture band at the slot policy share and the blocking
// upload chunk size.
fn stream_texture_chunk_limit(slot_budget u64) u64 {
	if slot_budget == 0 || slot_budget > texture_staging_chunk_bytes {
		return texture_staging_chunk_bytes
	}
	return slot_budget
}

// stream_texture_needs_chunks reports whether a texture job is larger than one stream slot chunk.
fn (r &Renderer) stream_texture_needs_chunks(job StreamJob) bool {
	if job.kind != .texture {
		return false
	}
	max := r.memory_policy.max_staging_bytes
	slot_budget := if max == 0 { u64(0) } else { max / u64(stream_slot_count) }
	return job.bytes > stream_texture_chunk_limit(slot_budget)
}

// Queues a mesh for streaming at normal priority. It is the short form of
// stream_mesh_with_priority for callers that do not need to reorder assets.
pub fn (mut r Renderer) stream_mesh(mesh Mesh) !u64 {
	return r.stream_mesh_with_priority(mesh, 0)
}

// Queues CPU geometry for a later upload. The mesh is copied, so the caller keeps ownership of its
// slices. Returns the stream id used by cancel_stream.
pub fn (mut r Renderer) stream_mesh_with_priority(mesh Mesh, priority int) !u64 {
	r.check_owner_thread()
	if r.destroyed {
		return error('stream_mesh called after destroy')
	}
	if r.lost {
		return error('stream_mesh called after device loss')
	}
	validate_mesh(mesh)!
	bytes := staging_align(u64(mesh.vertices.len) * u64(sizeof(Vertex))) +
		staging_align(u64(mesh.indices.len) * u64(sizeof(u32)))
	id := r.next_stream_id()
	r.stream_queue << StreamJob{
		id:       id
		kind:     .mesh
		priority: priority
		bytes:    bytes
		vertices: mesh.vertices.clone()
		indices:  mesh.indices.clone()
	}
	r.stream_enqueued++
	debug_log('queued mesh id=${id} priority=${priority} bytes=${bytes} queue=${r.stream_queue.len}')
	return id
}

// Queues RGBA8 pixels for streaming with default texture options and normal priority. Use
// stream_texture_options when the texture needs mipmaps, another format or a priority.
pub fn (mut r Renderer) stream_texture(width u32, height u32, rgba []u8) !u64 {
	return r.stream_texture_options(width, height, rgba, TextureOptions{}, 0)
}

// Queues RGBA8 (or the selected format's) pixels for a later upload. Validation happens here, so a
// wrong byte count fails at enqueue instead of mid-frame.
pub fn (mut r Renderer) stream_texture_options(width u32, height u32, rgba []u8,
	options TextureOptions, priority int) !u64 {
	r.check_owner_thread()
	if r.destroyed {
		return error('stream_texture called after destroy')
	}
	if r.lost {
		return error('stream_texture called after device loss')
	}
	layout := texture_layout(r.device, width, height, rgba.len, options)!
	row_bytes, row_step, total_rows := texture_upload_steps(layout.format, width, height)
	bytes := staging_align(u64(rgba.len))
	id := r.next_stream_id()
	r.stream_queue << StreamJob{
		id:                id
		kind:              .texture
		priority:          priority
		bytes:             bytes
		width:             width
		height:            height
		pixels:            rgba.clone()
		options:           options
		layout:            layout
		upload_row_bytes:  row_bytes
		upload_row_step:   row_step
		upload_total_rows: total_rows
	}
	r.stream_enqueued++
	debug_log('queued texture id=${id} ${width}x${height} priority=${priority} bytes=${bytes} queue=${r.stream_queue.len}')
	return id
}

// Queues bytes for an asynchronous copy into a buffer you already own. The buffer needs
// buffer_usage_transfer_dst_bit and must outlive the job. pop_streamed_buffer returns the id once the
// GPU has the bytes, so a compute dispatch never reads a half-written buffer.
pub fn (mut r Renderer) stream_buffer(destination &Buffer, bytes []u8) !u64 {
	return r.stream_buffer_with_priority(destination, bytes, 0)
}

// Queues an asynchronous copy into an existing buffer at a chosen priority. Use it for compute or
// vertex data that should arrive without blocking the frame; the buffer must outlive the job.
pub fn (mut r Renderer) stream_buffer_with_priority(destination &Buffer, bytes []u8,
	priority int) !u64 {
	r.check_owner_thread()
	if r.destroyed {
		return error('stream_buffer called after destroy')
	}
	if r.lost {
		return error('stream_buffer called after device loss')
	}
	if destination.handle == vulkan.Buffer(0) {
		return error('stream_buffer: destination buffer is not initialized')
	}
	if bytes.len == 0 {
		return error('stream_buffer needs at least one byte')
	}
	if u64(bytes.len) > destination.size {
		return error('stream_buffer got ${bytes.len} bytes for a ${destination.size}-byte buffer')
	}
	id := r.next_stream_id()
	r.stream_queue << StreamJob{
		id:          id
		kind:        .buffer
		priority:    priority
		bytes:       staging_align(u64(bytes.len))
		destination: *destination
		payload:     bytes.clone()
	}
	r.stream_enqueued++
	debug_log('queued buffer id=${id} priority=${priority} bytes=${bytes.len} queue=${r.stream_queue.len}')
	return id
}

// One budgeted step. Call it outside begin_view, once per frame.
pub fn (mut r Renderer) stream_tick() !StreamTick {
	return r.stream_tick_budget(r.effective_stream_budget())
}

// stream_tick with an explicit byte budget for this step. Never blocks on the GPU.
pub fn (mut r Renderer) stream_tick_budget(budget u64) !StreamTick {
	r.check_owner_thread()
	if r.destroyed {
		return error('stream_tick called after destroy')
	}
	if r.lost {
		return error('stream_tick called after device loss')
	}
	if r.frame_active || r.target_active {
		return error('stream_tick called while a frame is open')
	}
	if budget == 0 {
		return error('stream_tick budget must be greater than zero')
	}
	r.ensure_stream_slots()
	r.stream_ticks++
	mut tick := StreamTick{}
	tick.completed = r.reap_streams()!
	if r.stream_queue.len == 0 {
		tick.in_flight = r.stream_in_flight()
		return tick
	}
	selected := r.select_stream_jobs(budget)
	slot_index := r.free_stream_slot() or {
		tick.saturated = true
		tick.queued = r.stream_queue.len
		tick.in_flight = r.stream_in_flight()
		return tick
	}
	mut keep := []bool{len: r.stream_queue.len, init: true}
	for index in selected {
		keep[index] = false
	}
	mut picked := []StreamJob{cap: selected.len}
	mut remaining := []StreamJob{cap: r.stream_queue.len - selected.len}
	for i, job in r.stream_queue {
		if keep[i] {
			remaining << job
		}
	}
	for index in selected {
		picked << r.stream_queue[index]
	}
	r.stream_queue = remaining
	mut slot := &r.stream_slots[slot_index]
	slot.jobs = picked
	bytes := r.submit_stream_batch(mut slot)!
	r.stream_bytes += bytes
	tick.submitted = picked.len
	tick.submitted_bytes = bytes
	tick.queued = r.stream_queue.len
	tick.in_flight = r.stream_in_flight()
	return tick
}

// Drops a queued job, or flags an in-flight one so its GPU objects are freed when its fence signals.
// Returns false when the id is unknown or already delivered.
pub fn (mut r Renderer) cancel_stream(id u64) bool {
	r.check_owner_thread()
	for i, job in r.stream_queue {
		if job.id == id {
			r.stream_queue.delete(i)
			r.stream_cancelled++
			debug_log('cancelled queued job id=${id}')
			return true
		}
	}
	for mut slot in r.stream_slots {
		for mut job in slot.jobs {
			if job.id == id && !job.cancelled {
				job.cancelled = true
				debug_log('cancelled in-flight job id=${id}')
				return true
			}
		}
	}
	return false
}

// Returns the oldest mesh whose upload finished, or none while none is ready. Pop in a loop to hand
// completed assets to the scene without a callback.
pub fn (mut r Renderer) pop_streamed_mesh() ?StreamedMesh {
	if r.streamed_meshes.len == 0 {
		return none
	}
	item := r.streamed_meshes[0]
	r.streamed_meshes.delete(0)
	return item
}

// Returns the oldest texture whose upload finished, or none while none is ready. The caller owns the
// returned texture and must destroy it when done.
pub fn (mut r Renderer) pop_streamed_texture() ?StreamedTexture {
	if r.streamed_textures.len == 0 {
		return none
	}
	item := r.streamed_textures[0]
	r.streamed_textures.delete(0)
	return item
}

// Returns the next buffer whose upload finished, or none while it is still in flight.
pub fn (mut r Renderer) pop_streamed_buffer() ?StreamedBuffer {
	if r.streamed_buffers.len == 0 {
		return none
	}
	item := r.streamed_buffers[0]
	r.streamed_buffers.delete(0)
	return item
}

// Takes a snapshot of queue depth, in-flight work, completed and cancelled counts, and byte totals.
// Use it for loading UI, diagnostics or a budget check without touching streamer internals.
pub fn (r &Renderer) stream_stats() StreamStats {
	mut pending := u64(0)
	for job in r.stream_queue {
		pending += job.bytes
	}
	mut busy := 0
	for slot in r.stream_slots {
		if slot.busy {
			busy++
		}
	}
	return StreamStats{
		queued:         r.stream_queue.len
		in_flight:      r.stream_in_flight()
		completed:      r.stream_completed
		cancelled:      r.stream_cancelled
		total:          r.stream_enqueued
		ticks:          r.stream_ticks
		slots_busy:     busy
		budget_bytes:   r.effective_stream_budget()
		bytes_pending:  pending
		bytes_uploaded: r.stream_bytes
	}
}

// Reports whether no jobs are queued and no transfer slot is busy. It is the quick check for a
// streamer that has fully drained.
pub fn (r &Renderer) stream_idle() bool {
	return r.stream_queue.len == 0 && r.stream_in_flight() == 0
}

// Allocates the next stream job id. Ids are monotonic, so callers can use them as stable keys for
// cancellation and delivery.
fn (mut r Renderer) next_stream_id() u64 {
	r.stream_next_id++
	return r.stream_next_id
}

// Counts jobs in busy transfer slots. Reaping and stats use it to report how much work the GPU still
// owns.
fn (r &Renderer) stream_in_flight() int {
	mut count := 0
	for slot in r.stream_slots {
		if slot.busy {
			count += slot.jobs.len
		}
	}
	return count
}

// Lazily creates the fixed ring of transfer slots. Slots hold their command buffer, fence and
// staging buffer across ticks so steady-state streaming allocates nothing.
fn (mut r Renderer) ensure_stream_slots() {
	for r.stream_slots.len < stream_slot_count {
		r.stream_slots << StreamSlot{}
	}
}

// Returns the first transfer slot that is not busy, or none when all slots are in flight. A none
// result is the natural back-pressure signal for stream_tick.
fn (r &Renderer) free_stream_slot() ?int {
	for i, slot in r.stream_slots {
		if !slot.busy {
			return i
		}
	}
	return none
}

// Highest priority first, enqueue order within a priority. The first job is always taken so a job
// bigger than the budget cannot wedge the queue; the rest must fit in what is left.
fn (r &Renderer) select_stream_jobs(budget u64) []int {
	mut taken := []bool{len: r.stream_queue.len}
	mut selected := []int{cap: r.stream_queue.len}
	mut used := u64(0)
	for _ in 0 .. r.stream_queue.len {
		mut best := -1
		for i, job in r.stream_queue {
			if taken[i] {
				continue
			}
			if best < 0 || job.priority > r.stream_queue[best].priority {
				best = i
			}
		}
		if best < 0 {
			break
		}
		taken[best] = true
		job := r.stream_queue[best]
		if r.stream_texture_needs_chunks(job) {
			// A chunked texture occupies its slot across ticks, so it travels alone.
			if selected.len == 0 {
				selected << best
				used += job.bytes
			}
			continue
		}
		if selected.len > 0 && used + job.bytes > budget {
			continue
		}
		selected << best
		used += job.bytes
	}
	return selected
}

// Checks finished transfer fences, publishes completed meshes, textures and buffers, and releases
// cancelled jobs. It is called once per tick before new work is selected.
fn (mut r Renderer) reap_streams() !int {
	mut completed := 0
	for mut slot in r.stream_slots {
		if !slot.busy {
			continue
		}
		status := r.device.fence_status(slot.fence)
		if status == .not_ready {
			continue
		}
		if status != .success {
			r.lost = true
			return error('stream fence reported ${status}')
		}
		if slot.jobs.len == 1 && slot.jobs[0].kind == .texture && !slot.jobs[0].cancelled
			&& slot.jobs[0].upload_started && slot.jobs[0].upload_row < slot.jobs[0].upload_total_rows {
			slot_budget := r.stream_slot_staging_budget()!
			r.submit_stream_chunked_texture(mut slot, slot_budget)!
			continue
		}
		for mut job in slot.jobs {
			if job.cancelled {
				job.destroy_gpu(r.device)
				r.stream_cancelled++
				continue
			}
			match job.kind {
				.mesh {
					token := r.resources.register(.mesh)
					mut handle := job.mesh
					handle.resource_id = token.id
					handle.resource_generation = token.generation
					r.streamed_meshes << StreamedMesh{
						id:     job.id
						handle: handle
					}
					job.mesh = MeshHandle{}
				}
				.buffer {
					r.streamed_buffers << StreamedBuffer{
						id: job.id
					}
				}
				.texture {
					mut texture := job.texture
					r.track_texture(mut texture)
					r.streamed_textures << StreamedTexture{
						id:      job.id
						texture: texture
					}
					job.texture = Texture{}
				}
			}
			completed++
			r.stream_completed++
			debug_log('delivered ${job.kind} id=${job.id}')
		}
		slot.jobs.clear()
		slot.busy = false
	}
	return completed
}

// Records one batch of mesh, texture and buffer copies into a transfer command buffer, then submits
// it without waiting. It returns the number of staged bytes.
fn (mut r Renderer) submit_stream_batch(mut slot StreamSlot) !u64 {
	// max_staging_bytes is a whole-renderer ceiling; divide it across transfer slots so their
	// combined staging memory cannot exceed the configured budget.
	slot_budget := r.stream_slot_staging_budget()!
	if slot.jobs.len == 1 && r.stream_texture_needs_chunks(slot.jobs[0]) {
		return r.submit_stream_chunked_texture(mut slot, slot_budget)
	}
	mut total := u64(0)
	for job in slot.jobs {
		total += job.bytes
	}
	slot.prepare(r.device, r.command_pool, total, slot_budget)!
	mut ok := false
	defer {
		if !ok {
			for mut job in slot.jobs {
				job.destroy_gpu(r.device)
			}
			slot.jobs.clear()
			slot.busy = false
		}
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(slot.cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (stream) failed')
	}
	mut barriers := []vulkan.BufferMemoryBarrier{cap: slot.jobs.len * 2}
	mut offset := u64(0)
	for mut job in slot.jobs {
		mapped := voidptr(u64(slot.staging.mapped) + offset)
		match job.kind {
			.mesh {
				vertex_size := u64(job.vertices.len) * u64(sizeof(Vertex))
				index_size := u64(job.indices.len) * u64(sizeof(u32))
				vertex_buffer := r.create_device_buffer(vertex_size,
					vulkan.buffer_usage_vertex_buffer_bit | vulkan.buffer_usage_transfer_dst_bit)!
				index_buffer := r.create_device_buffer(index_size,
					vulkan.buffer_usage_index_buffer_bit | vulkan.buffer_usage_transfer_dst_bit) or {
					vertex_buffer.destroy(r.device)
					return err
				}
				job.mesh = MeshHandle{
					index_count:   u32(job.indices.len)
					vertex_count:  u32(job.vertices.len)
					bounds_radius: mesh_bounds_radius(job.vertices)
					vertex_buffer: vertex_buffer
					index_buffer:  index_buffer
				}
				unsafe {
					vmemcpy(mapped, job.vertices.data, int(vertex_size))
					vmemcpy(voidptr(u64(mapped) + staging_align(vertex_size)), job.indices.data,
						int(index_size))
				}
				vertex_copy := vulkan.BufferCopy{
					src_offset: offset
					size:       vertex_size
				}
				vulkan.cmd_copy_buffer(slot.cmd, slot.staging.handle,
					job.mesh.vertex_buffer.handle, 1, &vertex_copy)
				index_copy := vulkan.BufferCopy{
					src_offset: offset + staging_align(vertex_size)
					size:       index_size
				}
				vulkan.cmd_copy_buffer(slot.cmd, slot.staging.handle,
					job.mesh.index_buffer.handle, 1, &index_copy)
				barriers << vulkan.BufferMemoryBarrier{
					s_type:                 .buffer_memory_barrier
					src_access_mask:        vulkan.access_transfer_write_bit
					dst_access_mask:        vulkan.access_vertex_attribute_read_bit
					src_queue_family_index: vulkan.queue_family_ignored
					dst_queue_family_index: vulkan.queue_family_ignored
					buffer:                 job.mesh.vertex_buffer.handle
					size:                   vertex_size
				}
				barriers << vulkan.BufferMemoryBarrier{
					s_type:                 .buffer_memory_barrier
					src_access_mask:        vulkan.access_transfer_write_bit
					dst_access_mask:        vulkan.access_index_read_bit
					src_queue_family_index: vulkan.queue_family_ignored
					dst_queue_family_index: vulkan.queue_family_ignored
					buffer:                 job.mesh.index_buffer.handle
					size:                   index_size
				}
				// The staging copy is on the GPU now; the CPU copy is dead weight.
				job.vertices = []
				job.indices = []
			}
			.buffer {
				unsafe {
					vmemcpy(mapped, job.payload.data, int(job.payload.len))
				}
				region := vulkan.BufferCopy{
					src_offset: offset
					size:       u64(job.payload.len)
				}
				vulkan.cmd_copy_buffer(slot.cmd, slot.staging.handle, job.destination.handle,
					1, &region)
				barriers << vulkan.BufferMemoryBarrier{
					s_type:                 .buffer_memory_barrier
					src_access_mask:        vulkan.access_transfer_write_bit
					dst_access_mask:        vulkan.access_shader_read_bit |
						vulkan.access_shader_write_bit | vulkan.access_vertex_attribute_read_bit |
						vulkan.access_indirect_command_read_bit | vulkan.access_transfer_read_bit
					src_queue_family_index: vulkan.queue_family_ignored
					dst_queue_family_index: vulkan.queue_family_ignored
					buffer:                 job.destination.handle
					size:                   u64(job.payload.len)
				}
				job.payload = []
			}
			.texture {
				job.texture = create_texture_resources(r.device, r.descriptor_layout, job.width,
					job.height, job.layout, job.options, true)!
				unsafe {
					vmemcpy(mapped, job.pixels.data, int(job.pixels.len))
				}
				record_texture_upload(slot.cmd, slot.staging.handle, offset, job.texture.image,
					job.width, job.height, job.layout.mip_levels, .undefined)!
				job.pixels = []
			}
		}
		offset += job.bytes
	}
	if barriers.len > 0 {
		vulkan.cmd_pipeline_barrier(slot.cmd, vulkan.pipeline_stage_transfer_bit,
			vulkan.pipeline_stage_vertex_input_bit | vulkan.pipeline_stage_vertex_shader_bit |
				vulkan.pipeline_stage_compute_shader_bit | vulkan.pipeline_stage_draw_indirect_bit |
				vulkan.pipeline_stage_transfer_bit, vulkan.DependencyFlags(0), 0, unsafe { nil },
			u32(barriers.len), unsafe { &barriers[0] }, 0, unsafe { nil })
	}
	if vulkan.end_command_buffer(slot.cmd) != .success {
		return error('vkEndCommandBuffer (stream) failed')
	}
	r.device.reset_fence(slot.fence)
	r.device.submit(slot.cmd, slot.fence, 'stream')!
	slot.busy = true
	ok = true
	debug_log('submitted ${slot.jobs.len} job(s), ${total} bytes, fence=${slot.fence}')
	return total
}

// Stages and submits one row band of a large streamed texture in the slot. The job stays in the slot
// across ticks until its last band adds mip generation and the shader-read transition. The returned
// byte count is the logical job size on the first band and zero for continuation bands.
fn (mut r Renderer) submit_stream_chunked_texture(mut slot StreamSlot, slot_budget u64) !u64 {
	if slot.jobs.len != 1 || slot.jobs[0].kind != .texture {
		return error('chunked stream upload expects one texture job')
	}
	mut job := &slot.jobs[0]
	chunk_limit := stream_texture_chunk_limit(slot_budget)
	row_bytes := job.upload_row_bytes
	if row_bytes == 0 || job.upload_total_rows == 0 {
		return error('stream texture has no copy rows')
	}
	if row_bytes > chunk_limit {
		return error('stream texture row of ${row_bytes} bytes exceeds the ${chunk_limit}-byte staging slot limit; raise max_staging_bytes')
	}
	rows_per_chunk := chunk_limit / row_bytes
	remaining := job.upload_total_rows - job.upload_row
	mut take := remaining
	if take > rows_per_chunk {
		take = rows_per_chunk
	}
	band_bytes := take * row_bytes
	source_offset := job.upload_row * row_bytes
	band_y := u32(job.upload_row * u64(job.upload_row_step))
	band_height := u32(take * u64(job.upload_row_step))
	first := !job.upload_started
	logical_bytes := job.bytes
	slot.prepare(r.device, r.command_pool, band_bytes, slot_budget)!
	if job.texture.image == vulkan.Image(0) {
		job.texture = create_texture_resources(r.device, r.descriptor_layout, job.width,
			job.height, job.layout, job.options, true)!
	}
	begin := vulkan.CommandBufferBeginInfo{
		s_type: .command_buffer_begin_info
		flags:  vulkan.command_buffer_usage_one_time_submit_bit
	}
	if vulkan.begin_command_buffer(slot.cmd, &begin) != .success {
		return error('vkBeginCommandBuffer (stream) failed')
	}
	unsafe {
		vmemcpy(slot.staging.mapped, voidptr(u64(job.pixels.data) + source_offset),
			int(band_bytes))
	}
	record_texture_band(slot.cmd, slot.staging.handle, 0, job.texture.image, job.width, band_y,
		band_height, job.layout.mip_levels, .undefined, first)
	job.upload_started = true
	job.upload_row += take
	if job.upload_row >= job.upload_total_rows {
		record_texture_mip_chain(slot.cmd, job.texture.image, job.width, job.height,
			job.layout.mip_levels)
		job.pixels = []
	}
	if vulkan.end_command_buffer(slot.cmd) != .success {
		return error('vkEndCommandBuffer (stream) failed')
	}
	r.device.reset_fence(slot.fence)
	r.device.submit(slot.cmd, slot.fence, 'stream')!
	slot.busy = true
	debug_log('submitted stream texture id=${job.id} band y=${band_y} height=${band_height} bytes=${band_bytes} fence=${slot.fence}')
	return if first { logical_bytes } else { u64(0) }
}

// Prepares a transfer slot for a batch: creates its command buffer and fence on first use, grows its
// staging buffer geometrically, and enforces the memory policy ceiling.
fn (mut slot StreamSlot) prepare(device &GpuDevice, command_pool vulkan.CommandPool, bytes u64,
	max_staging_bytes u64) ! {
	if max_staging_bytes > 0 && bytes > max_staging_bytes {
		return error('stream staging request ${bytes} bytes exceeds memory policy max_staging_bytes ${max_staging_bytes}')
	}
	if slot.cmd == vulkan.CommandBuffer(0) {
		allocate := vulkan.CommandBufferAllocateInfo{
			s_type:               .command_buffer_allocate_info
			command_pool:         command_pool
			level:                .primary
			command_buffer_count: 1
		}
		if vulkan.allocate_command_buffers(device.handle, &allocate, &slot.cmd) != .success {
			return error('vkAllocateCommandBuffers (stream) failed')
		}
	}
	if slot.fence == vulkan.Fence(0) {
		slot.fence = device.create_fence(false, 'stream')!
	}
	if max_staging_bytes > 0 && slot.capacity > max_staging_bytes {
		// A larger previous policy left an oversized slot; discard it before reuse.
		old_oversized := slot.staging
		slot.staging = Buffer{
			mapped: unsafe { nil }
		}
		slot.capacity = 0
		old_oversized.destroy(device)
	}
	if slot.capacity >= bytes {
		return
	}
	old := slot.staging
	slot.staging = Buffer{
		mapped: unsafe { nil }
	}
	slot.capacity = 0
	old.destroy(device)
	mut capacity := stream_min_staging
	if max_staging_bytes > 0 && capacity > max_staging_bytes {
		capacity = max_staging_bytes
	}
	for capacity < bytes {
		capacity *= 2
	}
	if max_staging_bytes > 0 && capacity > max_staging_bytes {
		capacity = max_staging_bytes
	}
	slot.staging = device.create_host_buffer(capacity, vulkan.buffer_usage_transfer_src_bit)!
	slot.capacity = capacity
	debug_log('slot staging grew to ${capacity} bytes')
}

// Releases a slot's staging buffer, fence and command buffer. Renderer destruction calls it after
// the queue is idle, so no in-flight transfer can still reference them.
fn (mut slot StreamSlot) destroy(device &GpuDevice, command_pool vulkan.CommandPool) {
	slot.staging.destroy(device)
	slot.capacity = 0
	if slot.fence != vulkan.Fence(0) {
		device.destroy_fence(slot.fence)
		slot.fence = vulkan.Fence(0)
	}
	if slot.cmd != vulkan.CommandBuffer(0) && command_pool != vulkan.CommandPool(0) {
		vulkan.free_command_buffers(device.handle, command_pool, 1, &slot.cmd)
		slot.cmd = vulkan.CommandBuffer(0)
	}
	slot.jobs.clear()
	slot.busy = false
}

// Releases the GPU objects owned by a job. Meshes and textures are freed; a buffer job only drops
// its CPU payload because the destination buffer belongs to the caller.
fn (mut job StreamJob) destroy_gpu(device &GpuDevice) {
	match job.kind {
		.buffer {
			// The destination buffer belongs to the caller; there is nothing here to release.
			job.payload = []
		}
		.mesh {
			job.mesh.vertex_buffer.destroy(device)
			job.mesh.index_buffer.destroy(device)
			job.mesh = MeshHandle{}
		}
		.texture {
			job.texture.destroy(device)
			job.texture = Texture{}
		}
	}
}

// Called by Renderer.destroy after the queue is idle. Anything the caller never popped, plus jobs that
// were still in flight or queued, is released here so a dropped stream cannot leak GPU memory.
fn (mut r Renderer) close_stream() {
	debug_log('renderer destroy reclaiming ${r.stream_queue.len} queued and ${r.stream_in_flight()} in-flight job(s)')
	for mut slot in r.stream_slots {
		for mut job in slot.jobs {
			job.destroy_gpu(r.device)
		}
		slot.destroy(r.device, r.command_pool)
	}
	r.stream_slots.clear()
	r.stream_queue.clear()
	for item in r.streamed_meshes {
		mut handle := item.handle
		handle.vertex_buffer.destroy(r.device)
		handle.index_buffer.destroy(r.device)
	}
	r.streamed_meshes.clear()
	for item in r.streamed_textures {
		mut texture := item.texture
		texture.destroy(r.device)
	}
	r.streamed_textures.clear()
	r.streamed_buffers.clear()
}
