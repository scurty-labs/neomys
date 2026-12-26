#version 450

// Ambient occlusion for the window path. The swapchain depth image is 4x MSAA and is made
// shader-readable when the renderer is created with SSAO, so this pass reconstructs view-space
// positions from it and writes a single AO term. The AO image is half resolution by default and full
// swapchain resolution with SsaoSettings.full_resolution; the sample count comes from SsaoSettings.
// On the HDR/PBR path the pass runs after a current-frame depth prepass and before the scene, and
// the PBR shader samples the image. The non-PBR HDR path runs it after the scene and the tonemap
// samples it. The legacy path runs after the scene, and ssao_composite.frag filters and multiplies
// the term into the resolved colour.
layout(set = 0, binding = 0) uniform sampler2DMS u_depth;
layout(push_constant) uniform Push {
    // Row 0: tan(half fov), aspect, near, far
    // Row 1: AO width, AO height, radius, bias
    // Row 2: full width, full height, unused...
    // Row 3: sample count, unused...
    vec4 params[4];
} pc;

layout(location = 0) out vec4 out_color;

// A 32-point Fibonacci hemisphere: low-discrepancy directions spread evenly over the hemisphere, so
// the per-pixel rotation below is the only noise the composite has to average out. Each sample is
// pulled in by scale = 0.15 + 0.85 * t^2, which puts most of the density near the shaded point where
// contact occlusion lives and lets the rest reach the radius.
const int MAX_SAMPLE_COUNT = 32;

const vec3 KERNEL[MAX_SAMPLE_COUNT] = vec3[32](
    vec3(1.000, 0.000, 0.016), vec3(-0.737, 0.675, 0.047),
    vec3(0.087, -0.993, 0.078), vec3(0.605, 0.789, 0.109),
    vec3(-0.975, -0.172, 0.141), vec3(0.831, -0.529, 0.172),
    vec3(-0.254, 0.946, 0.203), vec3(-0.448, -0.863, 0.234),
    vec3(0.906, 0.331, 0.266), vec3(-0.883, 0.364, 0.297),
    vec3(0.400, -0.856, 0.328), vec3(0.279, 0.890, 0.359),
    vec3(-0.796, -0.462, 0.391), vec3(0.886, -0.195, 0.422),
    vec3(-0.513, 0.729, 0.453), vec3(-0.112, -0.868, 0.484),
    vec3(0.655, 0.552, 0.516), vec3(-0.836, 0.035, 0.547),
    vec3(0.578, -0.576, 0.578), vec3(-0.037, 0.792, 0.609),
    vec3(-0.492, -0.590, 0.641), vec3(0.734, 0.099, 0.672),
    vec3(-0.584, 0.406, 0.703), vec3(0.149, -0.662, 0.734),
    vec3(0.320, 0.558, 0.766), vec3(-0.576, -0.184, 0.797),
    vec3(0.509, -0.235, 0.828), vec3(-0.197, 0.472, 0.859),
    vec3(-0.154, -0.428, 0.891), vec3(0.343, 0.180, 0.922),
    vec3(-0.293, 0.077, 0.953), vec3(0.095, -0.148, 0.984)
);

ivec2 ao_size() {
    return ivec2(pc.params[1].xy);
}

ivec2 full_size() {
    return ivec2(pc.params[2].xy);
}

int sample_count() {
    return clamp(int(pc.params[3].x + 0.5), 1, MAX_SAMPLE_COUNT);
}

float view_z(float depth) {
    float near = pc.params[0].z;
    float far = pc.params[0].w;
    return -near * far / max(far - depth * (far - near), 0.00001);
}

vec3 view_position(vec2 uv, float depth) {
    float tan_half = pc.params[0].x;
    float aspect = pc.params[0].y;
    float z = view_z(depth);
    float x = (uv.x * 2.0 - 1.0) * tan_half * aspect * -z;
    float y = (uv.y * 2.0 - 1.0) * tan_half * -z;
    return vec3(x, y, z);
}

float raw_depth(ivec2 pixel) {
    return texelFetch(u_depth, clamp(pixel, ivec2(0), full_size() - 1), 0).r;
}

// One rotation per AO pixel from interleaved gradient noise. Unlike a Bayer matrix it has no visible
// 2x2 structure, and unlike a fixed rotation it has no directional bands; what is left is fine noise
// that the composite filter averages out.
float pixel_angle(vec2 pixel) {
    return fract(52.9829189 * fract(dot(pixel, vec2(0.06711056, 0.00583715)))) * 6.2831853;
}

void main() {
    ivec2 size = ao_size();
    ivec2 full = full_size();
    ivec2 pixel = clamp(ivec2(gl_FragCoord.xy), ivec2(0), size - 1);
    vec2 uv = (vec2(pixel) + 0.5) / vec2(size);
    ivec2 full_pixel = clamp(ivec2(uv * vec2(full)), ivec2(0), full - 1);
    float depth = raw_depth(full_pixel);
    if (depth >= 0.999999) {
        out_color = vec4(1.0);
        return;
    }

    float tan_half = pc.params[0].x;
    float aspect = pc.params[0].y;
    float radius = pc.params[1].z;
    float bias = pc.params[1].w;
    vec3 position = view_position(uv, depth);

    // Reconstruct the normal from full-resolution depth one texel away, so it stays stable even
    // though this pass runs at half resolution.
    vec2 texel = 1.0 / vec2(full);
    vec3 left = view_position(uv - vec2(texel.x, 0.0), raw_depth(full_pixel + ivec2(-1, 0)));
    vec3 right = view_position(uv + vec2(texel.x, 0.0), raw_depth(full_pixel + ivec2(1, 0)));
    vec3 up = view_position(uv - vec2(0.0, texel.y), raw_depth(full_pixel + ivec2(0, -1)));
    vec3 down = view_position(uv + vec2(0.0, texel.y), raw_depth(full_pixel + ivec2(0, 1)));
    vec3 normal = normalize(cross(right - left, down - up));
    if (dot(normal, -normalize(position)) < 0.0) {
        normal = -normal;
    }

    vec3 helper = abs(normal.z) < 0.95 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
    vec3 tangent = normalize(cross(helper, normal));
    vec3 bitangent = cross(normal, tangent);
    float angle = pixel_angle(gl_FragCoord.xy);
    float ca = cos(angle);
    float sa = sin(angle);
    vec3 rotated_tangent = tangent * ca + bitangent * sa;
    vec3 rotated_bitangent = -tangent * sa + bitangent * ca;

    float center_z = view_z(depth);
    int count = sample_count();
    float occlusion = 0.0;
    for (int i = 0; i < count; i++) {
        float t = (float(i) + 0.5) / float(count);
        float scale = 0.15 + 0.85 * t * t;
        vec3 direction = rotated_tangent * KERNEL[i].x + rotated_bitangent * KERNEL[i].y
            + normal * KERNEL[i].z;
        vec3 sample_position = position + normal * bias + direction * (radius * scale);
        float sample_x = sample_position.x / (-sample_position.z * tan_half * aspect);
        float sample_y = sample_position.y / (-sample_position.z * tan_half);
        vec2 sample_uv = vec2(sample_x * 0.5 + 0.5, sample_y * 0.5 + 0.5);
        if (sample_uv.x < 0.0 || sample_uv.x > 1.0 || sample_uv.y < 0.0 || sample_uv.y > 1.0) {
            continue;
        }
        float sample_z = view_z(raw_depth(ivec2(sample_uv * vec2(full))));
        float range = smoothstep(0.0, 1.0, radius / max(abs(center_z - sample_z), 0.0001));
        // Compare the scene depth at the projected tap with the tap's own position. Comparing
        // against the centre depth makes a sloped floor occlude itself.
        if (sample_z > sample_position.z + bias) {
            occlusion += range;
        }
    }
    float ao = clamp(1.0 - occlusion / float(count), 0.0, 1.0);
    // HDR mode bakes SsaoSettings.intensity into the image, because its consumer
    // samples the image directly. Legacy mode (flag 0) keeps the raw AO for the
    // composite pass, so existing frames do not change.
    if (pc.params[3].y > 0.5) {
        ao = mix(1.0, ao, clamp(pc.params[2].z, 0.0, 1.0));
    }
    out_color = vec4(ao);
}
