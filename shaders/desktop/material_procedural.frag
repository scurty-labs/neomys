#version 450

// Custom material fragment shader using the fixed PBR vertex interface and set 0 material ABI.
// It is deliberately unlit: the test proves that a material can replace PBR shading while still
// receiving the same base colour, emissive and vertex data.
layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;
layout(location = 2) in vec3 v_normal;
layout(location = 3) in vec3 v_world;
layout(location = 4) in vec3 v_tangent;

layout(set = 0, binding = 0) uniform Material {
    vec4 base_color;
    vec4 emissive;
    vec4 factors;
    vec4 alpha;
} material;

layout(location = 0) out vec4 out_color;

void main() {
    float bands = 0.25 + 0.75 * step(0.5, fract(v_uv.x * 4.0));
    vec3 tint = vec3(0.15, 1.0, 0.15);
    out_color = vec4(material.base_color.rgb * tint * bands + material.emissive.rgb, 1.0);
}
