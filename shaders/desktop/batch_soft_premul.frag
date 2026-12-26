#version 450

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;

layout(set = 0, binding = 0) uniform sampler2D u_texture;
layout(set = 1, binding = 0) uniform sampler2D u_depth;

layout(push_constant) uniform Push {
    mat4 mvp;
    // x: near plane, y: far plane, z: soft distance in world units, w: unused.
    vec4 params;
} pc;

layout(location = 0) out vec4 out_color;

float linear_depth(float d) {
    float n = pc.params.x;
    float f = pc.params.y;
    return -(n * f) / max(f - d * (f - n), 0.000001);
}

void main() {
    vec4 c = v_color * texture(u_texture, v_uv);
    if (c.a <= 0.0) {
        discard;
    }
    float scene_d = texelFetch(u_depth, ivec2(gl_FragCoord.xy), 0).r;
    float gap = linear_depth(gl_FragCoord.z) - linear_depth(scene_d);
    float fade = clamp(gap / max(pc.params.z, 0.000001), 0.0, 1.0);
    // Multiply and screen blend the source by alpha, so the soft fade scales both channels once.
    float a = c.a * fade;
    out_color = vec4(c.rgb * a, a);
}
