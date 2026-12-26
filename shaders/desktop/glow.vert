#version 450

// SDF glow billboard in world space. The quad is generated from gl_VertexIndex, so a glow needs no
// vertex or index buffer: only the shared sprite-instance buffer, where each instance carries the
// billboard basis (right/up scaled by the radius), the world centre, the colour with the intensity
// in .a and the SDF style. The fragment stage turns the local coordinate into a signed distance, so
// the shape stays crisp at any resolution instead of interpolating a pre-baked falloff.
layout(location = 0) in vec4 i_row0; // right * radius
layout(location = 1) in vec4 i_row1; // up * radius
layout(location = 2) in vec4 i_row2; // forward * radius (the SDF is flat, kept for one layout)
layout(location = 3) in vec4 i_row3; // world centre
layout(location = 4) in vec4 i_tint; // rgb colour, a intensity
layout(location = 5) in vec4 i_style; // x falloff, y softness, z core, w shape

layout(push_constant) uniform Push {
    // Row-major view-projection; the vector is multiplied from the left.
    mat4 view_projection;
} pc;

layout(location = 0) out vec2 v_local;
layout(location = 1) out vec4 v_tint;
layout(location = 2) out vec4 v_style;

void main() {
    // Two counter-clockwise triangles in the unit square [-1, 1]. No culling is enabled for glows, so
    // the winding does not matter, but keeping it consistent makes the intent readable.
    vec2 corners[6] = vec2[6](vec2(-1.0, -1.0), vec2(1.0, -1.0), vec2(-1.0, 1.0),
        vec2(-1.0, 1.0), vec2(1.0, -1.0), vec2(1.0, 1.0));
    vec2 corner = corners[gl_VertexIndex % 6];
    mat4 model = mat4(i_row0, i_row1, i_row2, i_row3);
    vec4 world = vec4(corner, 0.0, 1.0) * model;
    gl_Position = world * pc.view_projection;
    v_local = corner;
    v_tint = i_tint;
    v_style = i_style;
}
