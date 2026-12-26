#version 450

layout(location = 0) in vec2 v_uv;
layout(location = 0) out vec4 out_color;

layout(binding = 0) uniform sampler2D u_texture;

void main() {
    // Move red into green: a later pass can prove it sampled this result, not the scene directly.
    out_color = vec4(0.0, texture(u_texture, v_uv).r, 0.0, 1.0);
}
