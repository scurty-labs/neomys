#version 450

layout(location = 0) in vec2 v_uv;
layout(location = 0) out vec4 out_color;

layout(push_constant) uniform Push {
    // [0] = centre.xy, half height of the view in complex units, aspect;
    // [1] = iteration cap, palette time, unused, unused.
    mat4 data;
} pc;

void main() {
    vec2 center = pc.data[0].xy;
    float half_h = pc.data[0].z;
    float aspect = pc.data[0].w;
    float max_iter = pc.data[1].x;
    float time = pc.data[1].y;

    vec2 c = center + vec2((v_uv.x * 2.0 - 1.0) * half_h * aspect,
                           (v_uv.y * 2.0 - 1.0) * half_h);

    vec2 z = vec2(0.0);
    float escaped_at = -1.0;
    for (int i = 0; i < 1024; ++i) {
        if (float(i) >= max_iter) {
            break;
        }
        float zx = z.x;
        float zy = z.y;
        z = vec2(zx * zx - zy * zy, 2.0 * zx * zy) + c;
        if (dot(z, z) > 1.0e4) {
            escaped_at = float(i);
            break;
        }
    }

    if (escaped_at < 0.0) {
        // Inside the set: nearly black with a cold tint, so deep zooms still read as a shape.
        out_color = vec4(0.012, 0.016, 0.032, 1.0);
        return;
    }

    // Normalised iteration count: removes the visible bands the raw integer count would leave.
    float mag = max(dot(z, z), 1.0001);
    float smooth_n = escaped_at + 1.0 - log2(max(log2(mag), 1.0e-4));

    // A cosine palette keeps the filaments colourful without a lookup texture, and the slow time
    // term drifts the bands so a still frame does not look frozen.
    float band = smooth_n * 0.030 + time * 0.12;
    vec3 palette = 0.5 + 0.5 * cos(6.28318 * (vec3(0.0, 0.18, 0.36) + band));
    // Full brightness in the quickly-escaping far field, a little dimmer in the dense bands pressed
    // against the set, so the filaments stay readable instead of turning into a flat glow.
    vec3 color = palette * (0.55 + 0.45 * exp(-smooth_n * 0.015));
    out_color = vec4(color, 1.0);
}
