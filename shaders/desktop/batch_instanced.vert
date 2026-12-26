#version 450

layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec4 a_color;
layout(location = 2) in vec2 a_uv;

// Binding 1, input rate `instance`: four rows of the row-major model matrix plus a colour tint.
layout(location = 3) in vec4 i_row0;
layout(location = 4) in vec4 i_row1;
layout(location = 5) in vec4 i_row2;
layout(location = 6) in vec4 i_row3;
layout(location = 7) in vec4 i_tint;

layout(push_constant) uniform Push {
    // Row-major view-projection, same convention as batch.vert.
    mat4 view_projection;
} pc;

layout(location = 0) out vec4 v_color;
layout(location = 1) out vec2 v_uv;

void main() {
    // The four rows arrive as mat4 columns; multiplying from the left applies the row-major model.
    mat4 model = mat4(i_row0, i_row1, i_row2, i_row3);
    vec4 world = vec4(a_pos, 1.0) * model;
    gl_Position = world * pc.view_projection;
    v_color = a_color * i_tint;
    v_uv = a_uv;
}
