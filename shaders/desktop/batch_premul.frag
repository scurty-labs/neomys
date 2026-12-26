#version 450

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;

layout(binding = 0) uniform sampler2D u_texture;

layout(location = 0) out vec4 out_color;

void main() {
    vec4 c = v_color * texture(u_texture, v_uv);
    // Multiply and screen weight their source by alpha: a transparent texel must contribute no
    // colour, and a half-alpha texel must contribute half. The blend state expects premultiplied
    // colour for those modes.
    out_color = vec4(c.rgb * c.a, c.a);
}
