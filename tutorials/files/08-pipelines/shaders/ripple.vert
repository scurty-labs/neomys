#version 450

// Neomys binds a fixed vertex layout for custom pipelines:
// location 0 = position (vec3), location 1 = colour (vec4), location 2 = uv (vec2).
// This tutorial draws one fullscreen triangle already in normalised device coordinates,
// so it reads the position and UV only. Location 1 (colour) stays unused.
layout(location = 0) in vec3 a_position;
layout(location = 1) in vec4 a_color;
layout(location = 2) in vec2 a_uv;

// Pass the UV to the fragment shader. Across the fullscreen triangle this covers 0..1
// over the visible viewport.
layout(location = 0) out vec2 v_uv;

// A custom pipeline gets exactly one 64-byte mat4 push constant, visible to both stages.
// The material only needs time and aspect, so it packs them into row 0:
// data[0][0] = time in seconds, data[0][1] = aspect ratio.
layout(push_constant) uniform Push {
    mat4 data;
} pc;

void main() {
    // Positions are already in normalised device coordinates (-1..1).
    gl_Position = vec4(a_position.xy, 0.0, 1.0);
    v_uv = a_uv;
}
