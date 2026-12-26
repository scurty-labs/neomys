#version 450

// Test material for the custom sprite fragment path. Opaque texels keep the normal tinted look;
// transparent texels next to an opaque one become a one-texel outline in the tint colour.

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;

layout(binding = 0) uniform sampler2D u_texture;

layout(location = 0) out vec4 out_color;

void main() {
    vec4 texel = texture(u_texture, v_uv);
    if (texel.a > 0.01) {
        out_color = v_color * texel;
        return;
    }
    vec2 texel_size = 1.0 / vec2(textureSize(u_texture, 0));
    float neighbour_alpha = 0.0;
    neighbour_alpha = max(neighbour_alpha, texture(u_texture, v_uv + vec2(texel_size.x, 0.0)).a);
    neighbour_alpha = max(neighbour_alpha, texture(u_texture, v_uv - vec2(texel_size.x, 0.0)).a);
    neighbour_alpha = max(neighbour_alpha, texture(u_texture, v_uv + vec2(0.0, texel_size.y)).a);
    neighbour_alpha = max(neighbour_alpha, texture(u_texture, v_uv - vec2(0.0, texel_size.y)).a);
    if (neighbour_alpha > 0.01) {
        out_color = vec4(v_color.rgb, v_color.a);
    } else {
        discard;
    }
}
