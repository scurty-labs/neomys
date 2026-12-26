#version 450

// The same SDF glow as glow.vert, but the instance transform is in pixels and the projection is the
// overlay's pixel-to-clip matrix. This is the 2D path: HUD glows, sprite highlights, anything drawn
// on top of the frame. The fragment stage is shared with the world-space path, so every style option
// behaves identically in both.
layout(location = 0) in vec4 i_row0; // x axis * radius, in pixels
layout(location = 1) in vec4 i_row1; // y axis * radius, in pixels
layout(location = 2) in vec4 i_row2;
layout(location = 3) in vec4 i_row3; // pixel centre
layout(location = 4) in vec4 i_tint; // rgb colour, a intensity
layout(location = 5) in vec4 i_style; // x falloff, y softness, z core, w shape

layout(push_constant) uniform Push {
    mat4 pixels_to_clip;
} pc;

layout(location = 0) out vec2 v_local;
layout(location = 1) out vec4 v_tint;
layout(location = 2) out vec4 v_style;

void main() {
    vec2 corners[6] = vec2[6](vec2(-1.0, -1.0), vec2(1.0, -1.0), vec2(-1.0, 1.0),
        vec2(-1.0, 1.0), vec2(1.0, -1.0), vec2(1.0, 1.0));
    vec2 corner = corners[gl_VertexIndex % 6];
    mat4 model = mat4(i_row0, i_row1, i_row2, i_row3);
    gl_Position = vec4(corner, 0.0, 1.0) * model * pc.pixels_to_clip;
    v_local = corner;
    v_tint = i_tint;
    v_style = i_style;
}
