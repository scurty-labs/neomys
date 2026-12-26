#version 450
#extension GL_GOOGLE_include_directive : require

layout(location = 0) in vec2 v_ndc;
layout(location = 0) out vec4 out_color;

#include "sky_radiance.glsl"

void main() {
    // Vulkan clip-space y is flipped relative to the y-up camera basis, so the fullscreen
    // triangle's v_ndc.y must be negated to make the top of the screen look upward.
    vec3 direction = normalize(scene.sky_forward.xyz + v_ndc.x * scene.sky_right.xyz
        - v_ndc.y * scene.sky_up.xyz);
    out_color = vec4(sky_radiance(direction), 1.0);
}
