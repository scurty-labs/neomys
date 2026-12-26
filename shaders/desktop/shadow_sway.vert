#version 450
#extension GL_GOOGLE_include_directive : require

// Vertex stage for swaying-foliage shadow casters. It replays the height-weighted bend of the lit wind
// pipeline (see neomys-examples/nature-scene/shaders/wind_foliage.vert) so a swaying leaf casts the shadow of
// where it actually is, not of its rest pose. The wind globals ride in the instance's last row, which the
// lit wind path already fills with [seconds, day, 0, 1]; the model matrix is rows 0..2 with an affine
// last row, exactly like the lit shader. The fragment stage is the masked alpha test, so the vertex
// input keeps the UV.
layout(location = 0) in vec3 a_pos;
layout(location = 2) in vec2 a_uv;
layout(location = 4) in vec4 i_row0;
layout(location = 5) in vec4 i_row1;
layout(location = 6) in vec4 i_row2;
layout(location = 7) in vec4 i_row3;

layout(push_constant) uniform Push {
    mat4 view_projection;
    float cutoff;
} pc;

// The bend itself is shared with the lit wind shader; see shaders/wind_bend.glsl.
#include "wind_bend.glsl"

layout(location = 0) out vec2 v_uv;

void main() {
    mat4 model = mat4(i_row0, i_row1, i_row2, vec4(0.0, 0.0, 0.0, 1.0));
    vec4 world = vec4(a_pos, 1.0) * model;

    float height;
    world.xyz += wind_offset(world.xyz, i_row1.w, i_row3.x, height);

    gl_Position = world * pc.view_projection;
    v_uv = a_uv;
}
