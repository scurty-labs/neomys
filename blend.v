module neomys

import neomys.vulkan

// BlendMode selects how a draw mixes with the pixels already in the frame. Every mode is a
// fixed-function state on its own pipeline, so a batch can switch modes between draw runs without a
// shader build. Multiply and screen also use a premultiplied fragment variant, because a transparent
// texel must contribute no colour.
//
// - alpha: normal translucency. A texel with alpha 0 leaves the frame untouched.
// - additive: adds light. Overlapping particles accumulate and nothing behind them is replaced.
// - multiply: darkens the frame like a soft shadow or a decal. A transparent texel changes nothing.
// - screen: lightens the frame like projected light. It reaches white only where both the source and
//   the frame are bright, so a soft mask keeps its shape instead of clipping.
pub enum BlendMode {
	alpha
	additive
	multiply
	screen
}

// blend_is_premultiplied reports whether a mode needs the fragment shader to scale colour by alpha.
// Multiply and screen do their own compositing, so an alpha-0 texel must contribute no colour.
fn blend_is_premultiplied(mode BlendMode) bool {
	return mode == .multiply || mode == .screen
}

// blend_state returns the fixed-function blend state for a mode. The alpha channel always keeps
// ordinary source-over behaviour, so a later resolve of the frame still has a sensible alpha.
fn blend_state(mode BlendMode) vulkan.PipelineColorBlendAttachmentState {
	mut attachment := vulkan.PipelineColorBlendAttachmentState{
		blend_enable:           vulkan.vk_true
		src_color_blend_factor: .src_alpha
		dst_color_blend_factor: .one_minus_src_alpha
		color_blend_op:         .add
		src_alpha_blend_factor: .one
		dst_alpha_blend_factor: .one_minus_src_alpha
		alpha_blend_op:         .add
		color_write_mask:       vulkan.color_component_r_bit | vulkan.color_component_g_bit |
			vulkan.color_component_b_bit | vulkan.color_component_a_bit
	}
	match mode {
		.alpha {}
		.additive {
			attachment.src_color_blend_factor = .src_alpha
			attachment.dst_color_blend_factor = .one
		}
		.multiply {
			// dst * (src * alpha) + dst * (1 - alpha) = dst * (colour * alpha + 1 - alpha).
			attachment.src_color_blend_factor = .dst_color
			attachment.dst_color_blend_factor = .one_minus_src_alpha
		}
		.screen {
			// premultiplied src + dst * (1 - premultiplied src), the alpha-correct screen curve.
			attachment.src_color_blend_factor = .one
			attachment.dst_color_blend_factor = .one_minus_src_color
		}
	}
	return attachment
}
