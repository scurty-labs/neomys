#version 450

layout(location = 0) in vec3 a_pos;
layout(location = 1) in vec4 a_color;
layout(location = 2) in vec2 a_uv;
layout(location = 3) in vec4 i_row0;
layout(location = 4) in vec4 i_row1;
layout(location = 5) in vec4 i_row2;
layout(location = 6) in vec4 i_row3;
layout(location = 7) in vec4 i_tint;
layout(location = 8) in vec4 i_uv_rect;

layout(push_constant) uniform Push {
    // Pixels -> NDC for the current target/window size.
    mat4 projection;
} pc;

layout(location = 0) out vec4 v_color;
layout(location = 1) out vec2 v_uv;

void main() {
    mat4 model = mat4(i_row0, i_row1, i_row2, i_row3);
    gl_Position = vec4(a_pos, 1.0) * model * pc.projection;
    v_color = a_color * i_tint;
    v_uv = mix(i_uv_rect.xy, i_uv_rect.zw, a_uv);
}
