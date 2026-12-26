module neomys

import math
import neomys.vulkan

const max_vertices = 65536
const max_indices = max_vertices * 3

// One optional pixel-space scissor rectangle for a 2D draw run. Disabled means the view's full render
// area. The rectangle is already clipped to that area by Renderer.set_clip_rect.
struct BatchClip {
	enabled bool
	x       int
	y       int
	width   int
	height  int
}

// BatchStyle selects the fragment pipeline for a run. Standard runs sample ordinary colour
// textures; sdf_text runs read a signed-distance field and rebuild antialiased glyph coverage in
// the shader at any runtime scale.
enum BatchStyle {
	standard
	sdf_text
}

// A run of 2D indices that share one descriptor set, one blend mode, one style and one clip state.
// The batch starts a new run whenever the active texture, blend, style or clip changes, so a frame
// can mix e.g. two offscreen targets, the font atlas, SDF text, an additive particle field and a
// clipped HUD panel.
struct BatchDraw {
	first_index u32
	index_count u32
	descriptor  vulkan.DescriptorSet
	blend       BlendMode
	style       BatchStyle
	clip        BatchClip
}

// A CPU-side 2D batch. Shapes are recorded in pixels (origin top-left), then uploaded as one
// dynamic vertex buffer + index buffer by Renderer.end_view().
struct Batch {
mut:
	vertices          []Vertex
	indices           []u32
	draws             []BatchDraw
	draw_start        int
	active_descriptor vulkan.DescriptorSet
	active_blend      BlendMode
	active_style      BatchStyle
	clip              BatchClip
	// quads and flushes are the real geometry counters for this view's batch. A flush is one
	// emitted BatchDraw; quads counts the rect and quad builders, including text glyphs.
	quads   int
	flushes int
}

// Starts a new 2D batch with the given default descriptor set. It clears the previous vertices,
// indices and draw runs so the arrays can be reused every frame.
fn (mut b Batch) begin(descriptor vulkan.DescriptorSet) {
	b.vertices.clear()
	b.indices.clear()
	b.draws.clear()
	b.draw_start = 0
	b.active_descriptor = descriptor
	b.active_blend = .alpha
	b.active_style = .standard
	b.clip = BatchClip{}
	b.quads = 0
	b.flushes = 0
}

// Switches the descriptor set for following 2D shapes. A change closes the current draw run, so one
// batch can mix several textures.
fn (mut b Batch) use_descriptor(descriptor vulkan.DescriptorSet) {
	if descriptor == b.active_descriptor {
		return
	}
	b.finish_draw()
	b.active_descriptor = descriptor
}

// set_blend switches the blend mode for following shapes. A change closes the current draw run,
// because one run is recorded with one pipeline.
fn (mut b Batch) set_blend(blend BlendMode) {
	if blend == b.active_blend {
		return
	}
	b.finish_draw()
	b.active_blend = blend
}

// set_style switches between the standard texture shader and the SDF text shader. A change closes
// the current draw run, because one run is recorded with one pipeline.
fn (mut b Batch) set_style(style BatchStyle) {
	if style == b.active_style {
		return
	}
	b.finish_draw()
	b.active_style = style
}

// set_clip changes the scissor rectangle for following shapes. A change closes the current draw run,
// because one run is recorded with one scissor state.
fn (mut b Batch) set_clip(clip BatchClip) {
	if b.clip.enabled == clip.enabled && b.clip.x == clip.x && b.clip.y == clip.y
		&& b.clip.width == clip.width && b.clip.height == clip.height {
		return
	}
	b.finish_draw()
	b.clip = clip
}

// Closes the current run of indices into a BatchDraw. Runs with no new indices are ignored.
fn (mut b Batch) finish_draw() {
	if b.indices.len <= b.draw_start {
		return
	}
	b.draws << BatchDraw{
		first_index: u32(b.draw_start)
		index_count: u32(b.indices.len - b.draw_start)
		descriptor:  b.active_descriptor
		blend:       b.active_blend
		style:       b.active_style
		clip:        b.clip
	}
	b.flushes++
	b.draw_start = b.indices.len
}

// Finishes the last draw run. Call it after all 2D shapes are recorded.
fn (mut b Batch) finish() {
	b.finish_draw()
}

// Appends one 2D vertex in pixel coordinates. The shared upload path turns these vertices into the
// frame's dynamic vertex buffer.
fn (mut b Batch) vertex(x f32, y f32, u f32, v f32, color [4]f32) {
	b.vertices << Vertex{
		pos:   [x, y, f32(0)]!
		color: color
		uv:    [u, v]!
	}
}

// The 2D batch only grows CPU-side arrays; prepare_frame_draws sizes the upload buffers to whatever
// the frame recorded, so a batch is not capped at a fixed constant.
fn (mut b Batch) triangle(x1 f32, y1 f32, x2 f32, y2 f32, x3 f32, y3 f32,
	color [4]f32) ! {
	// Shapes that do not ask for a mode use ordinary transparency, so text and HUD draws after a
	// blended run keep their normal look.
	b.triangle_blend(x1, y1, x2, y2, x3, y3, color, .alpha)!
}

// Records a solid triangle with an explicit blend mode. Multiply is useful for shadow and decal
// geometry because it always darkens, even over a black background.
fn (mut b Batch) triangle_blend(x1 f32, y1 f32, x2 f32, y2 f32, x3 f32, y3 f32,
	color [4]f32, blend BlendMode) ! {
	b.set_style(.standard)
	b.set_blend(blend)
	base := u32(b.vertices.len)
	b.vertex(x1, y1, 0, 0, color)
	b.vertex(x2, y2, 0, 0, color)
	b.vertex(x3, y3, 0, 0, color)
	b.indices << base
	b.indices << base + 1
	b.indices << base + 2
}

// Records a solid rectangle by using the full texture rectangle. This is the fast path for HUD
// panels and colour blocks.
fn (mut b Batch) rect(x f32, y f32, width f32, height f32, color [4]f32) ! {
	return b.rect_uv(x, y, width, height, 0, 0, 1, 1, color)
}

// Records a textured rectangle with the given UV corners. It emits two triangles and one draw run
// for the active descriptor.
fn (mut b Batch) rect_uv(x f32, y f32, width f32, height f32, u0 f32, v0 f32, u1 f32, v1 f32,
	color [4]f32) ! {
	b.set_style(.standard)
	b.set_blend(.alpha)
	base := u32(b.vertices.len)
	b.vertex(x, y, u0, v0, color)
	b.vertex(x + width, y, u1, v0, color)
	b.vertex(x + width, y + height, u1, v1, color)
	b.vertex(x, y + height, u0, v1, color)
	b.indices << base
	b.indices << base + 1
	b.indices << base + 2
	b.indices << base
	b.indices << base + 2
	b.indices << base + 3
	b.quads++
}

// Records a rotated, textured quad around a centre. hw and hh are the half extents in pixels;
// rotation is radians and turns clockwise, because screen y points down. The four corners share the
// UV rectangle and tint, so one quad is one texture sample. It takes an explicit blend mode and is
// the path behind draw_textured_quad.
fn (mut b Batch) quad_geometry(cx f32, cy f32, hw f32, hh f32, rotation f32, u0 f32, v0 f32,
	u1 f32, v1 f32, color [4]f32) {
	cos_r := f32(math.cos(f64(rotation)))
	sin_r := f32(math.sin(f64(rotation)))
	base := u32(b.vertices.len)
	b.vertex(cx - hw * cos_r + hh * sin_r, cy - hw * sin_r - hh * cos_r, u0, v0, color)
	b.vertex(cx + hw * cos_r + hh * sin_r, cy + hw * sin_r - hh * cos_r, u1, v0, color)
	b.vertex(cx + hw * cos_r - hh * sin_r, cy + hw * sin_r + hh * cos_r, u1, v1, color)
	b.vertex(cx - hw * cos_r - hh * sin_r, cy - hw * sin_r + hh * cos_r, u0, v1, color)
	b.indices << base
	b.indices << base + 1
	b.indices << base + 2
	b.indices << base
	b.indices << base + 2
	b.indices << base + 3
	b.quads++
}

fn (mut b Batch) quad_uv(cx f32, cy f32, hw f32, hh f32, rotation f32, u0 f32, v0 f32, u1 f32,
	v1 f32, color [4]f32, blend BlendMode) {
	b.set_style(.standard)
	b.set_blend(blend)
	b.quad_geometry(cx, cy, hw, hh, rotation, u0, v0, u1, v1, color)
}

// sdf_quad_uv records a textured quad that samples a signed-distance field atlas. The SDF fragment
// shader turns the stored distance into coverage with screen-space derivatives, so the glyph edge
// stays sharp at any runtime scale and still joins the same 2D batch as ordinary quads.
fn (mut b Batch) sdf_quad_uv(cx f32, cy f32, hw f32, hh f32, rotation f32, u0 f32, v0 f32,
	u1 f32, v1 f32, color [4]f32) {
	b.set_style(.sdf_text)
	b.set_blend(.alpha)
	b.quad_geometry(cx, cy, hw, hh, rotation, u0, v0, u1, v1, color)
}
