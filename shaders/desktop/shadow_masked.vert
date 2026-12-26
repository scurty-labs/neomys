#version 450

layout(location = 0) in vec3 a_pos;
layout(location = 2) in vec2 a_uv;
layout(location = 4) in vec4 i_row0;
layout(location = 5) in vec4 i_row1;
layout(location = 6) in vec4 i_row2;
layout(location = 7) in vec4 i_row3;

layout(push_constant) uniform Push {
    mat4 view_projection;
    float cutoff;
} pc;

layout(location = 0) out vec2 v_uv;

void main() {
    mat4 model = mat4(i_row0, i_row1, i_row2, i_row3);
    gl_Position = vec4(a_pos, 1.0) * model * pc.view_projection;
    v_uv = a_uv;
}
