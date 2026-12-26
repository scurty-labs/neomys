module neomys

import time
import neomys.vulkan

// DeviceBackend selects the implementation behind the public Device contract.
pub enum DeviceBackend {
	vulkan
	null
}

// DeviceOptions configures a public Device. The first SurfaceProvider supplies the instance
// extensions and the surface that selects a present-capable physical device. Additional surfaces on
// the same device must use the same platform extension set.
pub struct DeviceOptions {
pub mut:
	app_name string = 'neomys device'
}

// FrameGroup is one renderer's frame-slot allocation on a Device. Device owns the slots, their
// geometry and scene buffers, their scene descriptor sets and the command pool their command
// buffers come from; a renderer borrows the slot slice.
struct FrameGroup {
mut:
	slots           []FrameSlot
	descriptor_pool vulkan.DescriptorPool
}

// Device owns one backend: a Vulkan instance, logical device and queue, or a null command recorder.
// Renderers created with create_renderer_on_device borrow a Vulkan device, so several windows can
// share one device and one set of device-owned resources. The caller destroys every renderer before
// Device.destroy.
@[heap]
pub struct Device {
pub mut:
	name string
mut:
	kind            DeviceBackend = .vulkan
	headless        bool
	presented_count int
	gpu             GpuDevice
	allocator       voidptr
	command_pool    vulkan.CommandPool
	// frame_command_pool owns every renderer frame command buffer. frame_groups holds the frame
	// slots and their payload for each renderer; a renderer borrows one group's slots.
	frame_command_pool    vulkan.CommandPool
	frame_descriptor_pool vulkan.DescriptorPool
	frame_groups          []FrameGroup
	descriptor_layout     vulkan.DescriptorSetLayout
	staging               StagingRing
	surfaces              []&Surface
	shared_textures       []&SharedTexture
	renderers             int
	instance_ms           f32
	device_ms             f32
	pass_counter          u64
	null_next_texture     u64 = 1
	null_open             int
	destroyed             bool
}

// Surface is an owned window surface on a Vulkan Device, or a named null surface. It keeps the
// provider that owns the native window alive; the window must outlive the Device.
@[heap]
pub struct Surface {
pub mut:
	width  u32
	height u32
	title  string
mut:
	kind      DeviceBackend = .vulkan
	provider  SurfaceProvider
	handle    vulkan.SurfaceKHR
	device    &Device = unsafe { nil }
	swapchain Swapchain
	// renderer is the renderer that records this surface's window frames. Device.begin_frame uses
	// it for Vulkan; a headless or null surface leaves it nil.
	renderer  &Renderer = unsafe { nil }
	destroyed bool
}

// SharedTexture is a device-owned texture. On Vulkan it owns an image, view, sampler and descriptor
// set; on the null backend it carries an id so frames can prove they bind the same texture.
@[heap]
pub struct SharedTexture {
pub mut:
	id     u64
	width  u32
	height u32
mut:
	kind      DeviceBackend = .vulkan
	owner     &Device       = unsafe { nil }
	texture   Texture
	destroyed bool
}

// Frame is a public recording scope. On Vulkan it wraps a renderer window view and borrows a
// Device-owned frame slot through that renderer; on the null backend it records commands in order.
// The renderer must outlive a Vulkan Frame. Both backends start closed and use the same begin/end
// contract.
pub struct Frame {
mut:
	kind              DeviceBackend = .vulkan
	recorded_commands []string
	clear_value       [4]f32
	did_submit        bool
	active            bool
	renderer          &Renderer = unsafe { nil }
	view              View
	device            &Device  = unsafe { nil }
	surface           &Surface = unsafe { nil }
}

// backend reports which implementation owns this device.
pub fn (d &Device) backend() DeviceBackend {
	return d.kind
}

// presented reports the number of null frames that ended successfully.
pub fn (d &Device) presented() int {
	return d.presented_count
}

// is_headless reports whether this Vulkan device was created without a surface.
pub fn (d &Device) is_headless() bool {
	return d.headless
}

// backend reports the surface backend.
pub fn (s &Surface) backend() DeviceBackend {
	return s.kind
}

// backend reports the texture backend.
pub fn (t &SharedTexture) backend() DeviceBackend {
	return t.kind
}

// owner_device reports the Device that owns this texture.
pub fn (t &SharedTexture) owner_device() ?&Device {
	return t.owner
}

// backend reports the frame backend.
pub fn (f &Frame) backend() DeviceBackend {
	return f.kind
}

// commands reports the commands recorded by a null frame.
pub fn (f &Frame) commands() []string {
	return f.recorded_commands
}

// clear_color reports the clear colour stored for a null frame.
pub fn (f &Frame) clear_color() [4]f32 {
	return f.clear_value
}

// is_submitted reports whether a frame ended successfully on either backend.
pub fn (f &Frame) is_submitted() bool {
	return f.did_submit
}

// create_device creates the public Vulkan instance and device for the first window. The first window
// is stored as the primary surface. The caller must keep every window alive until Device.destroy.
pub fn create_device(provider SurfaceProvider, options DeviceOptions) !&Device {
	mut d := &Device{
		kind: .vulkan
	}
	mut ok := false
	defer {
		if !ok {
			d.destroy() or {}
		}
	}
	app_name := if options.app_name.len > 0 { options.app_name } else { provider.title() }
	instance_started := time.now()
	instance := create_instance(app_name, provider.surface_extensions())!
	d.gpu.instance = instance
	d.instance_ms = elapsed_ms(instance_started)
	surface_handle := provider.create_surface(instance)!
	width, height := provider.size()
	d.surfaces << &Surface{
		width:    width
		height:   height
		title:    provider.title()
		kind:     .vulkan
		provider: provider
		handle:   surface_handle
		device:   d
	}
	device_started := time.now()
	d.gpu = create_vulkan_device(instance, surface_handle)!
	d.device_ms = elapsed_ms(device_started)
	d.name = device_name(d.gpu)
	debug_log('device ready · ${d.name} · instance ${d.instance_ms:.2f} ms · device ${d.device_ms:.2f} ms · surface ${width}x${height} · "${provider.title()}"')
	ok = true
	return d
}

// create_headless_device creates a Vulkan Device with no surface or swapchain. Renderers created
// with create_headless_renderer_on_device borrow it.
pub fn create_headless_device(options DeviceOptions) !&Device {
	mut d := &Device{
		kind:     .vulkan
		headless: true
	}
	mut ok := false
	defer {
		if !ok {
			d.destroy() or {}
		}
	}
	app_name := if options.app_name.len > 0 { options.app_name } else { 'neomys headless' }
	instance_started := time.now()
	instance := create_instance(app_name, []string{})!
	d.gpu.instance = instance
	d.instance_ms = elapsed_ms(instance_started)
	device_started := time.now()
	d.gpu = create_vulkan_device(instance, vulkan.SurfaceKHR(0))!
	d.device_ms = elapsed_ms(device_started)
	d.name = device_name(d.gpu)
	debug_log('headless device ready · ${d.name} · instance ${d.instance_ms:.2f} ms · device ${d.device_ms:.2f} ms')
	ok = true
	return d
}

// primary_surface is the surface created with a windowed Device from the first provider. A
// headless Device has no primary surface.
pub fn (d &Device) primary_surface() &Surface {
	return d.surfaces[0]
}

// create_surface adds another window surface to a Vulkan device. The provider's platform extensions
// must already be enabled by the first provider.
pub fn (mut d Device) create_surface(provider SurfaceProvider) !&Surface {
	if d.kind != .vulkan {
		return error('create_surface needs a Vulkan Device; use create_null_surface')
	}
	if d.headless {
		return error('create_surface needs a windowed Device')
	}
	if d.destroyed {
		return error('create_surface called after Device.destroy')
	}
	handle := provider.create_surface(d.gpu.instance)!
	width, height := provider.size()
	debug_log('surface added · ${width}x${height} · "${provider.title()}"')
	surface := &Surface{
		width:    width
		height:   height
		title:    provider.title()
		kind:     .vulkan
		provider: provider
		handle:   handle
		device:   d
	}
	d.surfaces << surface
	return surface
}

// next_pass_identity gives a Device-wide pass generation token. A swapchain created by the Device
// and a renderer pipeline built later cannot collide, because both draw from this counter.
fn (mut d Device) next_pass_identity() PassIdentity {
	d.pass_counter++
	return PassIdentity(d.pass_counter)
}

// ensure_surface_swapchain creates the surface-owned swapchain on first use. A renderer borrows the
// returned pointer; Device.destroy releases the swapchain after every renderer is gone.
fn (mut d Device) ensure_surface_swapchain(surface &Surface, options RendererOptions,
	pass PassIdentity) !&Swapchain {
	if surface.kind != .vulkan || surface.handle == vulkan.SurfaceKHR(0) {
		return error('ensure_surface_swapchain needs a Vulkan window surface')
	}
	if surface.swapchain.handle != vulkan.SwapchainKHR(0) {
		return &surface.swapchain
	}
	next := create_swapchain(d.gpu, surface.handle, surface.width, surface.height,
		vulkan.SwapchainKHR(0), .undefined, .srgb_nonlinear_khr, options, pass)!
	unsafe {
		surface.swapchain = next
	}
	return &surface.swapchain
}

// replace_surface_swapchain installs a freshly created swapchain and releases the old one. The caller
// must already have destroyed pipelines and views that referenced the old pass.
fn (mut d Device) replace_surface_swapchain(surface &Surface, next Swapchain) {
	old := surface.swapchain
	unsafe {
		surface.swapchain = next
		surface.width = next.extent.width
		surface.height = next.extent.height
	}
	old.destroy(d.gpu)
}

// create_shared_texture uploads pixels once and returns a texture that every renderer on this device
// can sample. The null backend records the same id without allocating GPU memory.
pub fn (mut d Device) create_shared_texture(width u32, height u32, pixels []u8,
	options TextureOptions) !&SharedTexture {
	if d.destroyed {
		return error('create_shared_texture called after Device.destroy')
	}
	if width == 0 || height == 0 {
		return error('SharedTexture needs a non-zero size')
	}
	if d.kind == .null {
		shared := &SharedTexture{
			id:     d.null_next_texture
			width:  width
			height: height
			kind:   .null
			owner:  d
		}
		d.null_next_texture++
		d.shared_textures << shared
		return shared
	}
	d.ensure_shared_resources()!
	texture := create_texture_with_options(d.gpu, d.descriptor_layout, d.command_pool,
		mut d.staging, width, height, pixels.data, pixels.len, options, true)!
	shared := &SharedTexture{
		width:   width
		height:  height
		kind:    .vulkan
		owner:   d
		texture: texture
	}
	d.shared_textures << shared
	return shared
}

// ensure_shared_resources creates the command pool, descriptor layout, descriptor pool and staging
// ring that shared textures need. A Device with no shared textures never creates those shared-texture
// resources; the allocator may already exist for frame slots.
fn (mut d Device) ensure_shared_resources() ! {
	if d.allocator == unsafe { nil } {
		d.allocator = voidptr(&BufferAllocator{})
	}
	if d.command_pool == vulkan.CommandPool(0) {
		d.command_pool = create_command_pool(d.gpu)!
	}
	if d.descriptor_layout == vulkan.DescriptorSetLayout(0) {
		d.descriptor_layout = create_descriptor_layout(d.gpu)!
	}
	if d.staging.slots.len == 0 {
		d.staging = create_staging_ring(2, d.allocator)!
	}
}

// ensure_frame_resources creates the Device-owned allocator, descriptor pool and command pool that
// every frame slot uses for geometry buffers, scene descriptors and command buffers.
fn (mut d Device) ensure_frame_resources() ! {
	if d.allocator == unsafe { nil } {
		d.allocator = voidptr(&BufferAllocator{})
	}
	if d.frame_descriptor_pool == vulkan.DescriptorPool(0) {
		d.frame_descriptor_pool = create_descriptor_pool(d.gpu)!
	}
	if d.frame_command_pool == vulkan.CommandPool(0) {
		d.frame_command_pool = create_command_pool(d.gpu)!
	}
}

// create_frame_group allocates one renderer's frame slots on the Device. The returned index names
// the group; the renderer borrows group.slots and must not outlive it.
fn (mut d Device) create_frame_group(count int, scene_layout vulkan.DescriptorSetLayout) !int {
	d.ensure_frame_resources()!
	slots := create_frames(d.gpu, d.frame_command_pool, count, scene_layout,
		d.frame_descriptor_pool, d.allocator)!
	group := FrameGroup{
		slots:           slots
		descriptor_pool: d.frame_descriptor_pool
	}
	// Reuse a group released by a destroyed renderer, so a long-lived Device does not grow its
	// group list forever and does not keep a stale descriptor-pool handle.
	for i in 0 .. d.frame_groups.len {
		if d.frame_groups[i].slots.len == 0 {
			d.frame_groups[i] = group
			return i
		}
	}
	d.frame_groups << group
	return d.frame_groups.len - 1
}

// destroy_frame_group releases one renderer's frame slots, their geometry buffers, their scene
// descriptor sets and their command buffers. The Device frame command pool stays alive for other
// renderers.
fn (mut d Device) destroy_frame_group(index int) {
	if index < 0 || index >= d.frame_groups.len {
		return
	}
	mut group := d.frame_groups[index]
	destroy_frames(d.gpu, group.slots, group.descriptor_pool, d.frame_command_pool)
	group.slots.clear()
	d.frame_groups[index].slots.clear()
	d.frame_groups[index].descriptor_pool = vulkan.DescriptorPool(0)
}

// begin opens a frame. Both backends start closed: begin records the first pass for Vulkan or opens
// command recording for null. A window frame can return false when the swapchain needs recreation.
pub fn (mut f Frame) begin() !bool {
	if f.kind == .null {
		if f.active || f.did_submit {
			return error('Frame.begin called twice or after submit')
		}
		if f.device == unsafe { nil } {
			return error('Frame has no device')
		}
		if f.device.destroyed {
			return error('Frame.begin: device was destroyed')
		}
		if f.surface == unsafe { nil } || f.surface.destroyed {
			return error('Frame.begin: surface was destroyed')
		}
		f.active = true
		f.device.null_open++
		return true
	}
	if f.renderer == unsafe { nil } {
		return error('Vulkan Frame has no renderer')
	}
	if f.renderer.destroyed {
		return error('Vulkan Frame renderer was destroyed')
	}
	if f.active || f.did_submit {
		return error('Frame.begin called twice or after submit')
	}
	opened := f.renderer.begin_view(mut f.view)!
	if opened {
		f.active = true
	}
	return opened
}

// end finishes the frame and presents it.
pub fn (mut f Frame) end() ! {
	if f.kind == .null {
		if f.did_submit {
			return error('Frame.end called twice')
		}
		if !f.active {
			return error('Frame.end called before begin')
		}
		if f.device == unsafe { nil } || f.surface == unsafe { nil } {
			return error('Null Frame has no device or surface')
		}
		if f.device.destroyed || f.surface.destroyed {
			return error('Frame.end: device or surface was destroyed')
		}
		f.recorded_commands << 'present:${f.surface.title}'
		f.did_submit = true
		f.active = false
		f.device.presented_count++
		f.device.null_open--
		return
	}
	if f.renderer == unsafe { nil } {
		return error('Vulkan Frame has no renderer')
	}
	if f.renderer.destroyed {
		return error('Vulkan Frame renderer was destroyed')
	}
	if !f.active || f.did_submit {
		return error('Frame.end called before begin or after submit')
	}
	f.renderer.end_view(mut f.view)!
	f.active = false
	f.did_submit = true
}

// draw_texture records a shared-texture draw. The null backend records bind and draw commands; Vulkan
// delegates to the renderer's 2D overlay.
pub fn (mut f Frame) draw_texture(texture &SharedTexture, x f32, y f32, width f32, height f32,
	color [4]f32) ! {
	if !f.active {
		return error('Frame.draw_texture called before begin')
	}
	if f.did_submit {
		return error('Frame.draw_texture called after submit')
	}
	if f.kind == .null {
		if !f.active {
			return error('Frame.draw_texture called before begin')
		}
		if f.did_submit {
			return error('Frame.draw_texture called after submit')
		}
		if f.device == unsafe { nil } || f.surface == unsafe { nil } {
			return error('Null Frame has no device or surface')
		}
		if texture.kind != .null {
			return error('null Frame cannot draw a Vulkan texture')
		}
		if texture.owner != f.device {
			return error('Frame.draw_texture: texture belongs to another device')
		}
		if texture.destroyed {
			return error('Frame.draw_texture: texture was destroyed')
		}
		f.recorded_commands << 'bind_texture:${texture.id}'
		f.recorded_commands << 'draw_texture:${texture.id}'
		return
	}
	if f.renderer == unsafe { nil } {
		return error('Vulkan Frame has no renderer')
	}
	if f.renderer.destroyed {
		return error('Vulkan Frame renderer was destroyed')
	}
	f.renderer.draw_shared_texture(texture, x, y, width, height, color)!
}

// pixels is the last target readback. Window and null frames have no CPU readback.
pub fn (f &Frame) pixels() []u8 {
	if f.kind == .null {
		return []u8{}
	}
	return f.view.pixels()
}

// size reports the recording extent.
pub fn (f &Frame) size() (u32, u32) {
	if f.kind == .null {
		return f.surface.width, f.surface.height
	}
	return f.view.width, f.view.height
}

// create_frame builds a public Vulkan Frame over a window view.
pub fn (mut r Renderer) create_frame(desc ViewDesc) !Frame {
	view := r.create_window_view(desc)!
	return Frame{
		kind:        .vulkan
		renderer:    r
		view:        view
		device:      r.device_ref or { unsafe { nil } }
		surface:     r.surface_ref or { unsafe { nil } }
		clear_value: desc.clear
	}
}

// begin_frame starts a frame on either backend with the same contract: the returned Frame is closed
// until Frame.begin, then draws are recorded, then Frame.end submits and presents. A null frame
// records commands. A Vulkan frame is the renderer frame for this surface, so its draws use the
// renderer pipelines and its end presents the swapchain image.
pub fn (mut d Device) begin_frame(surface &Surface, clear [4]f32) !Frame {
	if d.destroyed {
		return error('Device.begin_frame called after destroy')
	}
	if surface.destroyed {
		return error('Device.begin_frame: surface was destroyed')
	}
	if surface.device != d {
		return error('Device.begin_frame: surface belongs to another device')
	}
	if d.kind == .null {
		return Frame{
			kind:        .null
			device:      d
			surface:     surface
			clear_value: clear
		}
	}
	if surface.renderer == unsafe { nil } {
		return error('Device.begin_frame needs a renderer on this surface; create_renderer_on_device first')
	}
	return surface.renderer.create_frame(ViewDesc{
		clear: clear
	})
}

// destroy releases the device, its surfaces and its shared textures. Every renderer on the device
// must already be destroyed.
pub fn (mut d Device) destroy() ! {
	if d.destroyed {
		return
	}
	if d.renderers > 0 {
		return error('Device.destroy: ${d.renderers} renderer(s) still use this device')
	}
	if d.kind == .null {
		if d.null_open > 0 {
			return error('Device.destroy: ${d.null_open} null frame(s) still open')
		}
		d.destroyed = true
		for mut surface in d.surfaces {
			surface.destroyed = true
		}
		for mut shared in d.shared_textures {
			shared.destroyed = true
		}
		d.surfaces.clear()
		d.shared_textures.clear()
		return
	}
	debug_log('destroy device · ${d.name} · ${d.surfaces.len} surface(s)')
	d.destroyed = true
	if d.gpu.handle != vulkan.null_device() {
		d.gpu.wait_idle() or {}
	}
	for i in 0 .. d.frame_groups.len {
		d.destroy_frame_group(i)
	}
	d.frame_groups.clear()
	if d.frame_command_pool != vulkan.CommandPool(0) {
		vulkan.destroy_command_pool(d.gpu.handle, d.frame_command_pool, unsafe { nil })
	}
	if d.frame_descriptor_pool != vulkan.DescriptorPool(0) {
		vulkan.destroy_descriptor_pool(d.gpu.handle, d.frame_descriptor_pool, unsafe { nil })
	}
	for mut shared in d.shared_textures {
		shared.texture.destroy(d.gpu)
		shared.destroyed = true
	}
	d.shared_textures.clear()
	for mut surface in d.surfaces {
		if surface.swapchain.handle != vulkan.SwapchainKHR(0) {
			surface.swapchain.destroy(d.gpu)
		}
		if !surface.destroyed && surface.handle != vulkan.SurfaceKHR(0) {
			surface.provider.destroy_surface(d.gpu.instance, surface.handle)
			surface.destroyed = true
		}
	}
	d.surfaces.clear()
	if d.descriptor_layout != vulkan.DescriptorSetLayout(0) {
		vulkan.destroy_descriptor_set_layout(d.gpu.handle, d.descriptor_layout, unsafe { nil })
	}
	d.staging.destroy(d.gpu)
	if d.command_pool != vulkan.CommandPool(0) {
		vulkan.destroy_command_pool(d.gpu.handle, d.command_pool, unsafe { nil })
	}
	if d.allocator != unsafe { nil } {
		mut allocator := unsafe { &BufferAllocator(d.allocator) }
		allocator.destroy(d.gpu)
	}
	d.gpu.destroy()
}
