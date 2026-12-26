#version 450

layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec4 a_color;
layout(location = 2) in vec2 a_uv;

layout(push_constant) uniform Push {
    // Row-major matrix from neomys.mathx. A mat4 here is column-major, so the CPU data arrives
    // transposed; multiplying the vector from the left compensates and evaluates mvp * vec4(pos, 1).
    mat4 mvp;
} pc;

layout(location = 0) out vec4 v_color;
layout(location = 1) out vec2 v_uv;

void main() {
    gl_Position = vec4(a_pos, 1.0) * pc.mvp;
    v_color = a_color;
    v_uv = a_uv;
}
