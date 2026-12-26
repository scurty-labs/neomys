#version 450

layout(location = 0) in vec2 v_uv;
layout(location = 0) out vec4 out_color;

layout(push_constant) uniform Push {
    // x = time, y = aspect ratio.
    mat4 data;
} pc;

void main() {
    vec2 uv = v_uv * 2.0 - 1.0;
    uv.x *= pc.data[0][1];
    float t = pc.data[0][0];
    float radius = length(uv);
    float angle = atan(uv.y, uv.x);

    // Several counter-rotating waves make a turbulent vortex instead of a simple concentric pattern.
    float wave = sin(angle * 5.0 + radius * 10.0 - t * 1.7)
        + 0.7 * sin(angle * 3.0 - radius * 16.0 + t * 1.1)
        + 0.45 * cos(uv.x * 7.0 + t * 0.8)
        + 0.35 * sin(uv.y * 9.0 - t * 0.6);
    float bands = 0.5 + 0.5 * sin(wave * 2.6 + t * 0.4);

    vec3 palette = 0.5 + 0.5 * cos(vec3(0.0, 2.1, 4.2) + bands * 5.4 + t * 0.25);
    palette *= 0.55 + 0.45 * smoothstep(0.08, 0.95, bands);

    // A warm core and a cool rim give the otherwise flat fullscreen pass some depth.
    float core = exp(-radius * 3.2);
    vec3 color = mix(vec3(0.012, 0.008, 0.035), palette, smoothstep(0.05, 1.4, radius));
    color += vec3(1.0, 0.48, 0.14) * pow(core, 3.0) * 0.9;
    color += vec3(0.08, 0.22, 0.5) * smoothstep(0.7, 1.8, radius) * 0.35;

    // Faint scanlines and a vignette keep the procedural surface from looking like a flat texture.
    color *= 0.96 + 0.04 * sin(gl_FragCoord.y * 3.14159);
    color *= smoothstep(1.75, 0.35, radius);
    out_color = vec4(color, 1.0);
}
