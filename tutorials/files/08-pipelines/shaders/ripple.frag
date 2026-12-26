#version 450

// The vertex shader passes viewport UVs: (0, 0) at the top-left, (1, 1) at the bottom-right.
layout(location = 0) in vec2 v_uv;

// One colour attachment, the window's swapchain image.
layout(location = 0) out vec4 out_color;

// Same push constant as the vertex shader. Row 0 holds x = time, y = aspect ratio.
layout(push_constant) uniform Push {
    mat4 data;
} pc;

void main() {
    float t = pc.data[0][0];
    float aspect = pc.data[0][1];

    // Move the origin to the centre. Multiply x by aspect so the rings stay round on
    // wide windows instead of stretching with the window.
    vec2 p = (v_uv - 0.5) * 2.0;
    p.x *= aspect;

    float radius = length(p);
    float angle = atan(p.y, p.x);

    // Three waves add together: circular rings, a slow twist, and a moving cross wave.
    float wave = sin(radius * 18.0 - t * 2.2)
        + 0.45 * sin(angle * 3.0 + radius * 9.0 + t * 0.8)
        + 0.25 * sin(p.x * 5.0 + p.y * 7.0 - t * 1.1);
    float bands = 0.5 + 0.5 * sin(wave * 2.4);

    // Map the wave value to a deep-blue to cyan palette.
    vec3 deep = vec3(0.015, 0.04, 0.11);
    vec3 cyan = vec3(0.10, 0.72, 0.88);
    vec3 color = mix(deep, cyan, bands * bands);

    // Add a warm centre glow and darken the outer rim with a vignette.
    float core = exp(-radius * 3.0);
    color += vec3(1.0, 0.42, 0.12) * pow(core, 2.0) * 0.7;
    color *= 1.0 - 0.45 * smoothstep(0.75, 1.75, radius);

    out_color = vec4(color, 1.0);
}
