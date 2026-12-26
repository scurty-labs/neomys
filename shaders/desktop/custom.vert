#version 450

layout(location = 0) in vec3 in_position;
layout(location = 1) in vec4 in_color;
layout(location = 2) in vec2 in_uv;

layout(location = 0) out vec4 out_color;

layout(push_constant) uniform Push {
    mat4 mvp;
} pc;

void main() {
    // neomys matrices are row-major and the built-in shaders multiply from the left.
    gl_Position = vec4(in_position, 1.0) * pc.mvp;
    out_color = vec4(in_color.rgb, 1.0);
}
