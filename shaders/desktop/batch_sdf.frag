#version 450

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;

layout(binding = 0) uniform sampler2D u_texture;

layout(location = 0) out vec4 out_color;

// Must match sdf_spread in font.v. The stored field spans 2 * spread source pixels from 0 to 1, so
// its maximum slope is 1 / (2 * spread) per source texel.
const float sdf_spread = 4.0;

void main() {
    // Dynamic font atlases store a signed distance field in the red channel. 0.5 is the glyph
    // outline, above 0.5 is ink and below is outside. fwidth measures how many distance units one
    // screen pixel covers, so the coverage ramp stays one pixel wide at any runtime scale.
    float d = texture(u_texture, v_uv).r;
    // A stroke near one screen pixel wide can fall between pixel centers. Both samples then sit
    // on the same side of 0.5 and fwidth(d) collapses, which would drop the stroke or alias it.
    // The UV gradient is linear in the quad, so it gives the exact source texels per screen pixel
    // and the field's maximum slope gives a one-pixel ramp to keep those strokes antialiased.
    float texels_per_pixel = length(vec2(dFdx(v_uv.x), dFdy(v_uv.x))) *
        float(textureSize(u_texture, 0).x);
    float min_aa = texels_per_pixel / (2.0 * sdf_spread);
    // Deep inside or outside a glyph the derivative can vanish. Keep a positive ramp width, use
    // the UV-based floor so thin strokes keep a one-pixel ramp, and clamp to the whole field range
    // so extreme minification never gives background texels nonzero coverage. The linear ramp
    // gives exact one-pixel coverage across the edge without the extra blur of an S curve.
    float aa = clamp(max(max(fwidth(d), min_aa), 0.0001), 0.0001, 1.0);
    float coverage = clamp((d - 0.5) / aa + 0.5, 0.0, 1.0);
    if (coverage <= 0.0) {
        discard;
    }
    out_color = vec4(v_color.rgb, v_color.a * coverage);
}
