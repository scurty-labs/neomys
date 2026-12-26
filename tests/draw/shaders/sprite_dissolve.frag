#version 450

// Test material for the sprite push params. A horizontal dissolve uses params.x as the cut point
// and params.y as the width of the red edge. The push block starts with the projection matrix, so
// params sits at byte offset 64, matching SpriteMaterialPush.

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;

layout(binding = 0) uniform sampler2D u_texture;

layout(push_constant) uniform Push {
    mat4 projection;
    vec4 params;
} pc;

layout(location = 0) out vec4 out_color;

void main() {
    float reveal = v_uv.x;
    float threshold = pc.params.x;
    float edge = pc.params.y;
    if (reveal < threshold) {
        discard;
    }
    vec4 texel = texture(u_texture, v_uv);
    if (reveal < threshold + edge) {
        out_color = vec4(1.0, 0.0, 0.0, v_color.a);
    } else {
        out_color = v_color * texel;
    }
}
