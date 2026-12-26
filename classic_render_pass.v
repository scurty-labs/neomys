module neomys

import neomys.vulkan

// Classic render-pass fallback for Vulkan 1.1 devices without dynamic rendering. The renderer keeps
// using the dynamic-rendering path when the device supports it. On older devices render passes and
// framebuffers are cached per format/sample/layout signature and reused across frames.
struct ClassicRenderPassKey {
	color_format   vulkan.Format
	resolve_format vulkan.Format
	depth_format   vulkan.Format
	samples        u32
	color_layout   vulkan.ImageLayout
	depth_layout   vulkan.ImageLayout
	load_color     bool
	load_depth     bool
}

struct ClassicRenderPassEntry {
	key    ClassicRenderPassKey
	handle vulkan.RenderPass
}

struct ClassicFramebufferKey {
	render_pass  vulkan.RenderPass
	color_view   vulkan.ImageView
	resolve_view vulkan.ImageView
	depth_view   vulkan.ImageView
	width        u32
	height       u32
}

struct ClassicFramebufferEntry {
	key    ClassicFramebufferKey
	handle vulkan.Framebuffer
}

struct ClassicRenderState {
mut:
	device        vulkan.Device
	render_passes []ClassicRenderPassEntry
	framebuffers  []ClassicFramebufferEntry
}

fn classic_render_pass_key_equal(a ClassicRenderPassKey, b ClassicRenderPassKey) bool {
	return a.color_format == b.color_format && a.resolve_format == b.resolve_format
		&& a.depth_format == b.depth_format && a.samples == b.samples
		&& a.color_layout == b.color_layout && a.depth_layout == b.depth_layout
		&& a.load_color == b.load_color && a.load_depth == b.load_depth
}

fn classic_framebuffer_key_equal(a ClassicFramebufferKey, b ClassicFramebufferKey) bool {
	return a.render_pass == b.render_pass && a.color_view == b.color_view
		&& a.resolve_view == b.resolve_view && a.depth_view == b.depth_view
		&& a.width == b.width && a.height == b.height
}

// render_pass_for returns the cached render pass for `key`, creating it on first use.
fn (mut c ClassicRenderState) render_pass_for(key ClassicRenderPassKey) !vulkan.RenderPass {
	for entry in c.render_passes {
		if classic_render_pass_key_equal(entry.key, key) {
			return entry.handle
		}
	}
	handle := c.create_render_pass(key)!
	c.render_passes << ClassicRenderPassEntry{
		key:    key
		handle: handle
	}
	return handle
}

fn (mut c ClassicRenderState) create_render_pass(key ClassicRenderPassKey) !vulkan.RenderPass {
	has_color := key.color_format != .undefined
	has_resolve := has_color && key.resolve_format != .undefined
	has_depth := key.depth_format != .undefined
	samples := if key.samples == 0 { vulkan.sample_count_1_bit } else { key.samples }
	mut attachments := []vulkan.AttachmentDescription{cap: 3}
	mut color_ref := vulkan.AttachmentReference{}
	mut resolve_ref := vulkan.AttachmentReference{}
	mut depth_ref := vulkan.AttachmentReference{}
	mut attachment_index := u32(0)
	if has_color {
		color_ref = vulkan.AttachmentReference{
			attachment: attachment_index
			layout:     key.color_layout
		}
		attachments << vulkan.AttachmentDescription{
			format:           key.color_format
			samples:          samples
			load_op:          if key.load_color {
				vulkan.AttachmentLoadOp.load
			} else {
				vulkan.AttachmentLoadOp.clear
			}
			store_op:         .store
			stencil_load_op:  .dont_care
			stencil_store_op: .dont_care
			initial_layout:   key.color_layout
			final_layout:     key.color_layout
		}
		attachment_index++
		if has_resolve {
			resolve_ref = vulkan.AttachmentReference{
				attachment: attachment_index
				layout:     .color_attachment_optimal
			}
			attachments << vulkan.AttachmentDescription{
				format:           key.resolve_format
				samples:          vulkan.sample_count_1_bit
				load_op:          .dont_care
				store_op:         .store
				stencil_load_op:  .dont_care
				stencil_store_op: .dont_care
				initial_layout:   .color_attachment_optimal
				final_layout:     .color_attachment_optimal
			}
			attachment_index++
		}
	}
	if has_depth {
		depth_ref = vulkan.AttachmentReference{
			attachment: attachment_index
			layout:     key.depth_layout
		}
		attachments << vulkan.AttachmentDescription{
			format:           key.depth_format
			samples:          samples
			load_op:          if key.load_depth {
				vulkan.AttachmentLoadOp.load
			} else {
				vulkan.AttachmentLoadOp.clear
			}
			store_op:         .store
			stencil_load_op:  .dont_care
			stencil_store_op: .dont_care
			initial_layout:   key.depth_layout
			final_layout:     key.depth_layout
		}
		attachment_index++
	}
	mut subpass := vulkan.SubpassDescription{
		pipeline_bind_point: .graphics
	}
	if has_color {
		subpass.color_attachment_count = 1
		subpass.p_color_attachments = &color_ref
		if has_resolve {
			subpass.p_resolve_attachments = &resolve_ref
		}
	}
	if has_depth {
		subpass.p_depth_stencil_attachment = &depth_ref
	}
	ci := vulkan.RenderPassCreateInfo{
		s_type:           .render_pass_create_info
		attachment_count: u32(attachments.len)
		p_attachments:    if attachments.len > 0 {
			unsafe { &attachments[0] }
		} else {
			unsafe { nil }
		}
		subpass_count:    1
		p_subpasses:      &subpass
	}
	mut rp := vulkan.RenderPass(0)
	if vulkan.create_render_pass(c.device, &ci, unsafe { nil }, &rp) != .success {
		return error('vkCreateRenderPass failed')
	}
	return rp
}

fn (mut c ClassicRenderState) framebuffer_for(render_pass vulkan.RenderPass,
	attachments DynamicAttachments, extent vulkan.Extent2D) !vulkan.Framebuffer {
	color_view := if attachments.color_view != vulkan.ImageView(0) {
		attachments.color_view
	} else {
		vulkan.ImageView(0)
	}
	resolve_view := if attachments.has_resolve && attachments.resolve_view != vulkan.ImageView(0) {
		attachments.resolve_view
	} else {
		vulkan.ImageView(0)
	}
	depth_view := if attachments.has_depth && attachments.depth_view != vulkan.ImageView(0) {
		attachments.depth_view
	} else {
		vulkan.ImageView(0)
	}
	key := ClassicFramebufferKey{
		render_pass:  render_pass
		color_view:   color_view
		resolve_view: resolve_view
		depth_view:   depth_view
		width:        extent.width
		height:       extent.height
	}
	for entry in c.framebuffers {
		if classic_framebuffer_key_equal(entry.key, key) {
			return entry.handle
		}
	}
	mut views := []vulkan.ImageView{cap: 3}
	if color_view != vulkan.ImageView(0) {
		views << color_view
	}
	if resolve_view != vulkan.ImageView(0) {
		views << resolve_view
	}
	if depth_view != vulkan.ImageView(0) {
		views << depth_view
	}
	ci := vulkan.FramebufferCreateInfo{
		s_type:           .framebuffer_create_info
		render_pass:      render_pass
		attachment_count: u32(views.len)
		p_attachments:    if views.len > 0 { unsafe { &views[0] } } else { unsafe { nil } }
		width:            extent.width
		height:           extent.height
		layers:           1
	}
	mut fb := vulkan.Framebuffer(0)
	if vulkan.create_framebuffer(c.device, &ci, unsafe { nil }, &fb) != .success {
		return error('vkCreateFramebuffer failed')
	}
	c.framebuffers << ClassicFramebufferEntry{
		key:    key
		handle: fb
	}
	return fb
}

fn classic_key_from_attachments(a DynamicAttachments) ClassicRenderPassKey {
	has_color := a.color_view != vulkan.ImageView(0)
	has_resolve := has_color && a.has_resolve && a.resolve_view != vulkan.ImageView(0)
	has_depth := a.has_depth && a.depth_view != vulkan.ImageView(0)
	color_samples := if a.color_samples == 0 {
		vulkan.sample_count_1_bit
	} else {
		a.color_samples
	}
	depth_samples := if a.depth_samples == 0 { color_samples } else { a.depth_samples }
	resolve_format := if has_resolve {
		if a.resolve_format != .undefined { a.resolve_format } else { a.color_format }
	} else {
		vulkan.Format.undefined
	}
	return ClassicRenderPassKey{
		color_format:   if has_color { a.color_format } else { vulkan.Format.undefined }
		resolve_format: resolve_format
		depth_format:   if has_depth { a.depth_format } else { vulkan.Format.undefined }
		samples:        if has_color { color_samples } else { depth_samples }
		color_layout:   if has_color { a.color_layout } else { vulkan.ImageLayout.undefined }
		depth_layout:   if has_depth { a.depth_layout } else { vulkan.ImageLayout.undefined }
		load_color:     a.load_color
		load_depth:     a.load_depth
	}
}

// begin_classic_pass opens a classic render pass with the framebuffer cached for the attachment
// views and extent. Callers set viewport/scissor afterwards.
fn (mut c ClassicRenderState) begin_classic_pass(cmd vulkan.CommandBuffer,
	attachments DynamicAttachments) ! {
	extent := attachments.area.extent
	key := classic_key_from_attachments(attachments)
	rp := c.render_pass_for(key)!
	fb := c.framebuffer_for(rp, attachments, extent)!
	mut clears := []vulkan.ClearValue{cap: 3}
	if attachments.color_view != vulkan.ImageView(0) {
		clears << vulkan.ClearValue{
			color: vulkan.ClearColorValue{
				float32: attachments.clear_color
			}
		}
		if attachments.has_resolve && attachments.resolve_view != vulkan.ImageView(0) {
			clears << vulkan.ClearValue{}
		}
	}
	if attachments.has_depth && attachments.depth_view != vulkan.ImageView(0) {
		clears << vulkan.ClearValue{
			depth_stencil: vulkan.ClearDepthStencilValue{
				depth:   attachments.clear_depth
				stencil: 0
			}
		}
	}
	begin := vulkan.RenderPassBeginInfo{
		s_type:            .render_pass_begin_info
		render_pass:       rp
		framebuffer:       fb
		render_area:       attachments.area
		clear_value_count: u32(clears.len)
		p_clear_values:    if clears.len > 0 { unsafe { &clears[0] } } else { unsafe { nil } }
	}
	vulkan.cmd_begin_render_pass(cmd, &begin, .inline)
}

// begin_classic_depth_pass opens a depth-only classic render pass, used by shadow submissions and
// the PBR depth prepass.
fn (mut c ClassicRenderState) begin_classic_depth_pass(cmd vulkan.CommandBuffer,
	view vulkan.ImageView, format vulkan.Format, samples u32, extent vulkan.Extent2D,
	clear_depth f32) ! {
	attachments := DynamicAttachments{
		depth_view:    view
		depth_layout:  .depth_stencil_attachment_optimal
		area:          vulkan.Rect2D{
			extent: extent
		}
		clear_depth:   clear_depth
		has_depth:     true
		depth_format:  format
		depth_samples: samples
	}
	c.begin_classic_pass(cmd, attachments)!
}

// clear_framebuffers destroys the cached framebuffers while keeping render passes. Call it after a
// device idle wait whenever an attachment view is about to be destroyed.
fn (mut c ClassicRenderState) clear_framebuffers() {
	for entry in c.framebuffers {
		if entry.handle != vulkan.Framebuffer(0) {
			vulkan.destroy_framebuffer(c.device, entry.handle, unsafe { nil })
		}
	}
	c.framebuffers.clear()
}

// destroy releases every classic object. It runs during GpuDevice teardown after all renderers are
// destroyed and the device is idle.
fn (mut c ClassicRenderState) destroy() {
	c.clear_framebuffers()
	for entry in c.render_passes {
		if entry.handle != vulkan.RenderPass(0) {
			vulkan.destroy_render_pass(c.device, entry.handle, unsafe { nil })
		}
	}
	c.render_passes.clear()
}
