#version 450

layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec4 a_color;
layout(location = 2) in vec2 a_uv;
layout(location = 3) in vec3 a_normal;
layout(location = 4) in vec2 a_uv1;

// Instance model rows and tint, matching neomys.Instance (four mat4 rows + tint).
layout(location = 5) in vec4 i_row0;
layout(location = 6) in vec4 i_row1;
layout(location = 7) in vec4 i_row2;
layout(location = 8) in vec4 i_row3;
layout(location = 9) in vec4 i_tint;

layout(push_constant) uniform Push {
    mat4 view_projection;
} pc;

layout(location = 0) out vec4 v_color;
layout(location = 1) out vec2 v_uv;
layout(location = 2) out vec3 v_normal;
layout(location = 3) out vec3 v_world;
layout(location = 4) out vec3 v_tangent;
layout(location = 5) out float v_bitangent_sign;
layout(location = 6) out vec2 v_uv1;

void main() {
    mat4 model = mat4(i_row0, i_row1, i_row2, i_row3);
    vec4 world = vec4(a_pos, 1.0) * model;
    gl_Position = world * pc.view_projection;
    v_normal = a_normal * transpose(inverse(mat3(model)));
    // The standard PBR shader derives its tangent basis from derivatives. Keep the output slots
    // populated with a stable normal-perpendicular basis for existing custom material shaders.
    float normal_len = length(a_normal);
    vec3 n = normal_len > 0.000001 ? a_normal / normal_len : vec3(0.0, 0.0, 1.0);
    vec3 helper = abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    v_tangent = normalize(cross(helper, n)) * mat3(model);
    v_bitangent_sign = 1.0;
    v_world = world.xyz;
    v_color = a_color * i_tint;
    v_uv = a_uv;
    v_uv1 = a_uv1;
}
