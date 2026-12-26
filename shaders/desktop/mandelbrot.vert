#version 450

layout(location = 0) in vec3 in_position;
layout(location = 1) in vec4 in_color;
layout(location = 2) in vec2 in_uv;

layout(location = 0) out vec2 v_uv;

layout(push_constant) uniform Push {
    // [0] = centre.xy, half height, aspect; [1] = iteration cap, palette time.
    mat4 data;
} pc;

void main() {
    // The mesh is a fullscreen triangle already in normalised device coordinates. The UVs run past
    // 0..1 so one triangle covers the viewport without a second vertex.
    gl_Position = vec4(in_position.xy, 0.0, 1.0);
    v_uv = in_uv;
}
