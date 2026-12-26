#version 450

layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec4 a_color;
layout(location = 2) in vec2 a_uv;
layout(location = 3) in vec3 a_normal;

layout(push_constant) uniform Push {
    // Row-major view-projection and model; the vector is multiplied from the left.
    mat4 view_projection;
    mat4 model;
} pc;

layout(location = 0) out vec4 v_color;
layout(location = 1) out vec2 v_uv;
layout(location = 2) out vec3 v_normal;
layout(location = 3) out vec3 v_world;

void main() {
    vec4 world = vec4(a_pos, 1.0) * pc.model;
    gl_Position = world * pc.view_projection;
    // For row vectors the normal uses the model rotation (uniform scale examples); normalize in the
    // fragment stage so interpolation does not leave it denormalized.
    v_normal = a_normal * mat3(pc.model);
    v_world = world.xyz;
    v_color = a_color;
    v_uv = a_uv;
}
