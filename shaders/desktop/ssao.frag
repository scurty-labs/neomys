#version 450

layout(set = 0, binding = 0) uniform sampler2D u_depth;
layout(push_constant) uniform Push {
    // Row 0: tan(half fov), aspect, near, far
    // Row 1: width, height, radius, bias
    // Row 2: intensity, unused...
    vec4 params[4];
} pc;

layout(location = 0) out vec4 out_color;

const int SAMPLE_COUNT = 24;

// Deterministic hemisphere kernel. Rotating it per pixel with interleaved gradient noise breaks the
// banding without a noise texture, and the depth-aware 3x3 filter below removes the remaining grain.
const vec3 KERNEL[SAMPLE_COUNT] = vec3[24](
    vec3(0.538, 0.171, 0.825), vec3(-0.412, 0.611, 0.676), vec3(-0.739, -0.287, 0.610),
    vec3(0.214, -0.766, 0.606), vec3(0.807, -0.362, 0.466), vec3(-0.330, 0.845, 0.419),
    vec3(-0.925, -0.168, 0.340), vec3(0.303, -0.925, 0.229), vec3(0.968, 0.210, 0.141),
    vec3(-0.419, -0.860, 0.291), vec3(0.142, 0.384, 0.912), vec3(-0.087, -0.142, 0.985),
    vec3(0.612, 0.402, 0.682), vec3(-0.612, 0.402, 0.682), vec3(0.402, -0.612, 0.682),
    vec3(-0.402, -0.612, 0.682), vec3(0.733, 0.181, 0.655), vec3(-0.181, 0.733, 0.655),
    vec3(-0.733, -0.181, 0.655), vec3(0.181, -0.733, 0.655), vec3(0.866, 0.500, 0.0),
    vec3(-0.500, 0.866, 0.0), vec3(-0.866, -0.500, 0.0), vec3(0.500, -0.866, 0.0)
);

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

float raw_depth(ivec2 pixel, ivec2 size) {
    return texelFetch(u_depth, clamp(pixel, ivec2(0), size - 1), 0).r;
}

// One rotation per pixel from interleaved gradient noise. A fixed rotation leaves directional bands
// and a Bayer matrix leaves a visible 2x2 checkerboard; this has neither, and the depth-aware 3x3
// filter below averages the remaining fine noise across neighbours that each use a different angle.
float pixel_angle(vec2 pixel) {
    return fract(52.9829189 * fract(dot(pixel, vec2(0.06711056, 0.00583715)))) * 6.2831853;
}

// Returns (ambient occlusion, view-space center depth). The AO is computed at one pixel; main()
// filters several of these values with depth-aware weights.
vec2 ao_at(ivec2 pixel, ivec2 size) {
    float depth = raw_depth(pixel, size);
    if (depth >= 0.999999) {
        return vec2(1.0, -pc.params[0].w);
    }

    float tan_half = pc.params[0].x;
    float aspect = pc.params[0].y;
    float radius = pc.params[1].z;
    float bias = pc.params[1].w;
    float intensity = pc.params[2].x;
    vec2 uv = (vec2(pixel) + 0.5) / vec2(size);
    vec3 position = view_position(uv, depth);

    // Reconstruct the view-space normal from neighbouring depths; this keeps SSAO independent of
    // the scene's G-buffer and works with the standard depth render target.
    vec3 left = view_position(uv - vec2(1.0 / float(size.x), 0.0),
        raw_depth(pixel + ivec2(-1, 0), size));
    vec3 right = view_position(uv + vec2(1.0 / float(size.x), 0.0),
        raw_depth(pixel + ivec2(1, 0), size));
    vec3 up = view_position(uv - vec2(0.0, 1.0 / float(size.y)),
        raw_depth(pixel + ivec2(0, -1), size));
    vec3 down = view_position(uv + vec2(0.0, 1.0 / float(size.y)),
        raw_depth(pixel + ivec2(0, 1), size));
    vec3 normal = normalize(cross(right - left, down - up));
    if (dot(normal, -normalize(position)) < 0.0) {
        normal = -normal;
    }

    vec3 helper = abs(normal.z) < 0.95 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
    vec3 tangent = normalize(cross(helper, normal));
    vec3 bitangent = cross(normal, tangent);

    float center_z = view_z(depth);
    float occlusion = 0.0;
    // One kernel, rotated per pixel: the 3x3 filter in main() sees a different rotation at every
    // neighbour, so it denoises instead of repeating the same four banding patterns. This is the
    // same sampling scheme as the window path (ssao_window.frag) and drops the tap count by 4x.
    float angle = pixel_angle(vec2(pixel));
    float ca = cos(angle);
    float sa = sin(angle);
    vec3 rotated_tangent = tangent * ca + bitangent * sa;
    vec3 rotated_bitangent = -tangent * sa + bitangent * ca;
    for (int i = 0; i < SAMPLE_COUNT; i++) {
        vec3 direction = rotated_tangent * KERNEL[i].x + rotated_bitangent * KERNEL[i].y
            + normal * KERNEL[i].z;
        vec3 sample_position = position + normal * bias + direction * radius;
        float sample_x = sample_position.x / (-sample_position.z * tan_half * aspect);
        float sample_y = sample_position.y / (-sample_position.z * tan_half);
        vec2 sample_uv = vec2(sample_x * 0.5 + 0.5, sample_y * 0.5 + 0.5);
        if (sample_uv.x < 0.0 || sample_uv.x > 1.0 || sample_uv.y < 0.0 || sample_uv.y > 1.0) {
            continue;
        }
        float sample_depth = raw_depth(ivec2(sample_uv * vec2(size)), size);
        float sample_z = view_z(sample_depth);
        float range = smoothstep(0.0, 1.0, radius / max(abs(center_z - sample_z), 0.0001));
        // Compare the scene depth at the projected tap with the tap's own position. Comparing
        // against the centre depth makes a sloped floor occlude itself, which is what produced
        // the broad dark banding at grazing angles.
        if (sample_z > sample_position.z + bias) {
            occlusion += range;
        }
    }
    return vec2(clamp(1.0 - occlusion / float(SAMPLE_COUNT) * intensity, 0.0, 1.0), center_z);
}

void main() {
    ivec2 size = textureSize(u_depth, 0);
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec2 center = ao_at(pixel, size);
    if (center.y <= -pc.params[0].w * 0.999) {
        out_color = vec4(1.0);
        return;
    }

    // Depth-aware 3x3 filter. Distant background values get almost no weight, so silhouettes keep
    // their contact AO instead of being blurred into a halo.
    const ivec2 OFFSETS[8] = ivec2[8](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1),
        ivec2(-1, -1), ivec2(1, -1), ivec2(-1, 1), ivec2(1, 1));
    float sum = center.x;
    float weight_sum = 1.0;
    // A fully lit centre stays untouched: the filter smooths existing occlusion, it does not grow
    // its footprint.
    for (int i = 0; i < 8 && center.x < 0.999; i++) {
        ivec2 q = pixel + OFFSETS[i];
        if (q.x < 0 || q.y < 0 || q.x >= size.x || q.y >= size.y) {
            continue;
        }
        vec2 sample_value = ao_at(q, size);
        // Do not spill occlusion into a neighbour that the AO pass left fully lit; that keeps the
        // filter inside the contact region instead of painting a soft halo around it.
        if (sample_value.x >= 0.999) {
            continue;
        }
        float dz = abs(center.y - sample_value.y);
        float weight = exp(-dz * dz * 10.0);
        if (dz > pc.params[1].z * 4.0) {
            weight = 0.0;
        }
        sum += sample_value.x * weight;
        weight_sum += weight;
    }
    float ao = sum / max(weight_sum, 0.0001);
    out_color = vec4(ao, ao, ao, 1.0);
}
