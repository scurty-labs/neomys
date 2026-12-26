#ifndef NEOMYS_ENVIRONMENT_PREFILTER_GLSL
#define NEOMYS_ENVIRONMENT_PREFILTER_GLSL

// Implemented by each prefilter shader: sky radiance or a sampled HDR source.
vec3 environment_radiance(vec3 direction);

const float PI = 3.14159265359;
const uint SAMPLE_COUNT = 128u;

float radical_inverse_vdc(uint bits) {
    bits = (bits << 16u) | (bits >> 16u);
    bits = ((bits & 0x55555555u) << 1u) | ((bits & 0xAAAAAAAAu) >> 1u);
    bits = ((bits & 0x33333333u) << 2u) | ((bits & 0xCCCCCCCCu) >> 2u);
    bits = ((bits & 0x0F0F0F0Fu) << 4u) | ((bits & 0xF0F0F0F0u) >> 4u);
    bits = ((bits & 0x00FF00FFu) << 8u) | ((bits & 0xFF00FF00u) >> 8u);
    return float(bits) * 2.3283064365386963e-10;
}

vec2 hammersley(uint i, uint count) {
    return vec2(float(i) / float(count), radical_inverse_vdc(i));
}

vec3 importance_sample_ggx(vec2 xi, vec3 normal, float roughness) {
    float a = roughness * roughness;
    float phi = 2.0 * PI * xi.x;
    float cos_theta = sqrt((1.0 - xi.y) / (1.0 + (a * a - 1.0) * xi.y));
    float sin_theta = sqrt(max(1.0 - cos_theta * cos_theta, 0.0));

    vec3 up = abs(normal.z) < 0.999 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
    vec3 tangent = normalize(cross(up, normal));
    vec3 bitangent = cross(normal, tangent);
    return normalize(tangent * (sin_theta * cos(phi))
        + bitangent * (sin_theta * sin(phi)) + normal * cos_theta);
}

vec3 prefiltered_environment(vec3 normal, float roughness) {
    if (roughness <= 0.001) {
        return environment_radiance(normal);
    }
    vec3 color = vec3(0.0);
    float weight = 0.0;
    for (uint i = 0u; i < SAMPLE_COUNT; i++) {
        vec3 h = importance_sample_ggx(hammersley(i, SAMPLE_COUNT), normal, roughness);
        vec3 l = normalize(2.0 * dot(normal, h) * h - normal);
        float n_dot_l = max(dot(normal, l), 0.0);
        if (n_dot_l <= 0.0) {
            continue;
        }
        color += environment_radiance(l) * n_dot_l;
        weight += n_dot_l;
    }
    return weight > 0.0 ? color / weight : environment_radiance(normal);
}

vec3 equirect_direction(vec2 uv) {
    float phi = (uv.x - 0.5) * 2.0 * PI;
    float theta = uv.y * PI;
    float sin_theta = sin(theta);
    return vec3(sin_theta * cos(phi), cos(theta), sin_theta * sin(phi));
}

vec2 environment_direction_uv(vec3 direction) {
    float phi = atan(direction.z, direction.x);
    return vec2(phi / (2.0 * PI) + 0.5, acos(clamp(direction.y, -1.0, 1.0)) / PI);
}

void write_environment_texel(uint base, vec3 color) {
    output_buffer.words[base] = packHalf2x16(color.rg);
    output_buffer.words[base + 1u] = packHalf2x16(vec2(color.b, 1.0));
}

#endif
