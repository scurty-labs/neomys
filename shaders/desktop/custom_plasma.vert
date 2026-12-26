#version 450

layout(location = 0) in vec3 in_position;
layout(location = 1) in vec4 in_color;
layout(location = 2) in vec2 in_uv;

layout(location = 0) out vec2 v_uv;

layout(push_constant) uniform Push {
    // x = time, y = aspect ratio. The rest is unused by this shader.
    mat4 data;
} pc;

void main() {
    // The mesh is a fullscreen triangle already in normalised device coordinates. Keeping the UVs
    // outside 0..1 lets one triangle cover the whole viewport without a second quad vertex.
    gl_Position = vec4(in_position.xy, 0.0, 1.0);
    v_uv = in_uv;
}
