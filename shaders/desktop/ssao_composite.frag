#version 450

// Depth-aware upsample and denoise for the AO image (half resolution by default, full resolution with
// SsaoSettings.full_resolution). Every tap is a bilinear fetch of
// the AO texture, so a single sample already averages 2x2 AO pixels; the 5x5 Gaussian footprint is
// then weighted by view-space depth so occlusion does not bleed across silhouettes. The result is
// multiplied into the loaded colour by the pipeline's blend state.
layout(set = 0, binding = 0) uniform sampler2D u_ao;
layout(set = 0, binding = 1) uniform sampler2DMS u_depth;
layout(push_constant) uniform Push {
    // Row 0: full width, full height, AO width, AO height
    // Row 1: intensity, radius, near, far
    vec4 params[4];
} pc;

layout(location = 0) out vec4 out_color;

ivec2 full_size() {
    return ivec2(pc.params[0].xy);
}

float view_z(float depth) {
    float near = pc.params[1].z;
    float far = pc.params[1].w;
    return -near * far / max(far - depth * (far - near), 0.00001);
}

float raw_depth(ivec2 pixel, ivec2 size) {
    return texelFetch(u_depth, clamp(pixel, ivec2(0), size - 1), 0).r;
}

void main() {
    ivec2 size = full_size();
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    float center_depth = raw_depth(pixel, size);
    if (center_depth >= 0.999999) {
        out_color = vec4(1.0);
        return;
    }
    vec2 uv = (vec2(pixel) + 0.5) / vec2(size);
    float center_ao = texture(u_ao, uv).r;
    // A fully lit pixel stays untouched: the filter smooths existing occlusion instead of growing a
    // soft halo around it.
    if (center_ao >= 0.999) {
        out_color = vec4(1.0);
        return;
    }

    float center_z = view_z(center_depth);
    float radius = pc.params[1].y;
    float sigma_z = max(radius * 0.35, 0.002);
    float inv_depth = 1.0 / (2.0 * sigma_z * sigma_z);
    float inv_space = 1.0 / (2.0 * 1.5 * 1.5);
    vec2 step_uv = 1.25 / vec2(size);

    float sum = center_ao;
    float weight_sum = 1.0;
    for (int y = -2; y <= 2; y++) {
        for (int x = -2; x <= 2; x++) {
            if (x == 0 && y == 0) {
                continue;
            }
            vec2 offset = vec2(float(x), float(y));
            float tap_ao = texture(u_ao, uv + offset * step_uv).r;
            // Never pull a lit neighbour into the average: that would wash the contact area out.
            if (tap_ao >= 0.999) {
                continue;
            }
            float tap_z = view_z(raw_depth(pixel + ivec2(offset * 1.25), size));
            float dz = tap_z - center_z;
            float weight = exp(-dz * dz * inv_depth - dot(offset, offset) * inv_space);
            sum += tap_ao * weight;
            weight_sum += weight;
        }
    }
    float ao = sum / max(weight_sum, 0.0001);
    ao = clamp(1.0 - (1.0 - ao) * pc.params[1].x, 0.0, 1.0);
    out_color = vec4(ao, ao, ao, 1.0);
}
