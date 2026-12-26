#ifndef NEOMYS_SKY_RADIANCE_GLSL
#define NEOMYS_SKY_RADIANCE_GLSL

layout(set = 0, binding = 0) uniform Scene {
    vec4 legacy_light_dir;
    vec4 legacy_light_color;
    vec4 ambient;
    mat4 light_view_projection;
    vec4 camera_position;
    vec4 fog_color;
    vec4 scene_params;
    vec4 shadow_params;
    vec4 light_count;
    vec4 sky_right;
    vec4 sky_up;
    vec4 sky_forward;
    vec4 sky_zenith;
    vec4 sky_horizon;
    vec4 sky_ground;
    vec4 sky_params;
} scene;

float sky_hash12(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

float sky_value_noise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = sky_hash12(i);
    float b = sky_hash12(i + vec2(1.0, 0.0));
    float c = sky_hash12(i + vec2(0.0, 1.0));
    float d = sky_hash12(i + vec2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float sky_fbm(vec2 p) {
    float value = 0.0;
    float amplitude = 0.55;
    for (int i = 0; i < 4; i++) {
        value += amplitude * sky_value_noise(p);
        p = p * 2.03 + vec2(17.1, 9.2);
        amplitude *= 0.5;
    }
    return value;
}

// The single radiance definition used by the visible sky and by environment/IBL generation.
vec3 sky_radiance(vec3 direction) {
    float up = clamp(direction.y, -1.0, 1.0);
    float horizon_fade = pow(clamp(up, 0.0, 1.0), 0.52);
    vec3 color = mix(scene.sky_horizon.rgb, scene.sky_zenith.rgb, horizon_fade);
    if (up < 0.0) {
        color = mix(scene.sky_horizon.rgb, scene.sky_ground.rgb,
            smoothstep(0.0, 0.16, -up));
    }

    vec3 sun_direction = normalize(-scene.legacy_light_dir.xyz);
    float sun_dot = dot(direction, sun_direction);
    float sun_disc = smoothstep(0.99982, 0.99995, sun_dot);
    float sun_glow = pow(max(sun_dot, 0.0), 64.0) * scene.sky_params.x;
    color += scene.legacy_light_color.rgb * (sun_glow * 0.30 + sun_disc * 1.5);

    // Clouds: project the hemisphere onto a plane, then fade near the horizon.
    if (up > 0.015) {
        vec2 cloud_uv = direction.xz / (up + 0.18) * 1.7 + vec2(3.2, 1.4);
        float density = sky_fbm(cloud_uv);
        float cloud = smoothstep(0.52, 0.78, density) * smoothstep(0.02, 0.28, up)
            * scene.sky_params.w;
        vec3 cloud_lit = mix(vec3(0.72, 0.76, 0.8), vec3(1.0, 0.94, 0.84),
            clamp(sun_glow * 1.8 + 0.35, 0.0, 1.0));
        color = mix(color, cloud_lit, cloud * 0.72);
    }

    // Stars are a sparse hash field, suppressed by daylight and by the horizon haze.
    float star_hash = sky_hash12(floor(direction.xz * 420.0 / max(up + 0.25, 0.18)));
    float stars = step(0.995, star_hash) * smoothstep(0.0, 0.35, up)
        * scene.sky_params.y;
    color += vec3(0.86, 0.9, 1.0) * stars;

    // The moon is opposite the sun and only visible once the sun is below the horizon.
    float moon_dot = dot(direction, -sun_direction);
    float moon = smoothstep(0.9994, 0.9998, moon_dot) * scene.sky_params.z;
    color += vec3(0.72, 0.8, 1.0) * moon * 1.35;

    return color;
}

#endif
