#version 450
#extension GL_GOOGLE_include_directive : require
#if defined(PBR_MOBILE) && defined(PBR_MOBILE_OPAQUE)
// Opaque mobile draws carry no alpha discard, so the GPU can run the depth test before the
// fragment shader and skip hidden deck, ring and ship pixels.
layout(early_fragment_tests) in;
#endif

#include "gi_octahedral.glsl"

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;
layout(location = 2) in vec3 v_normal;
layout(location = 3) in vec3 v_world;
layout(location = 6) in vec2 v_uv1;

layout(set = 0, binding = 0) uniform Material {
    vec4 base_color;
    vec4 emissive;
    vec4 factors; // metallic, roughness, normal scale, occlusion strength
    vec4 alpha;   // cutoff, alpha mode, double-sided, transmission
    vec4 uv_transform[5]; // per map: offset.xy, scale.xy
    vec4 uv_rotation[5];  // per map: cos, sin, uv set, unused
    vec4 dielectric; // x = IOR, y..w reserved (appended to preserve the old ABI)
    vec4 clearcoat; // x = factor, y = roughness, z = normal scale, w reserved
    vec4 clearcoat_uv_transform[3]; // clearcoat, clearcoat roughness, clearcoat normal
    vec4 clearcoat_uv_rotation[3];
} material;

layout(set = 0, binding = 1) uniform sampler2D u_base_color;
layout(set = 0, binding = 2) uniform sampler2D u_metal_rough;
layout(set = 0, binding = 3) uniform sampler2D u_normal;
layout(set = 0, binding = 4) uniform sampler2D u_occlusion;
layout(set = 0, binding = 5) uniform sampler2D u_emissive;
layout(set = 0, binding = 6) uniform sampler2D u_clearcoat;
layout(set = 0, binding = 7) uniform sampler2D u_clearcoat_roughness;
layout(set = 0, binding = 8) uniform sampler2D u_clearcoat_normal;

layout(set = 1, binding = 0) uniform Scene {
    vec4 legacy_light_dir;
    vec4 legacy_light_color;
    vec4 ambient;
    mat4 light_view_projection;
    vec4 camera_position;
    vec4 fog_color;
    // x = alpha cutoff, y = fog density, z = fog start distance.
    vec4 scene_params;
    // x = depth bias, y = world-space normal offset, z = shadow darkness.
    vec4 shadow_params;
    vec4 light_count;
    vec4 sky_right;
    vec4 sky_up;
    vec4 sky_forward;
    vec4 sky_zenith;
    vec4 sky_horizon;
    vec4 sky_ground;
    vec4 sky_params;
    vec4 environment_params; // x = intensity, y = rotation, z = max LOD, w = enabled
    vec4 irradiance_sh[9];
    // Cascaded shadows: shadow_params.w = cascade count, cascade_splits[i] = far distance.
    // shadow_tiles store atlas offset.xy and scale.xy; SceneLights stores each light's tile data.
    vec4 cascade_splits;
    mat4 shadow_matrices[16];
    vec4 shadow_tiles[16];
    vec4 camera_forward; // xyz = unit view forward, w unused
    // x = edge softness, y = colored shadow strength, z/w unused.
    vec4 shadow_style;
    // x = EV100 exposure, y = direct-LDR output flag. Appended after the shared scene fields.
    vec4 output_params;
    // x = indirect-only GI debug flag, y = GI strength, z/w unused.
    vec4 gi_params;
} scene;

// Per-view tiled light list. data[0] = (tile px, columns, rows, on); data[1 + tile] = (first packed
// word, count, 0, 0); packed light indices follow, four per vec4.
layout(std430, set = 1, binding = 1) readonly buffer LightTiles {
    vec4 data[];
} tiles;

// Per-light storage: five vec4 slots per light (position, direction, colour, parameters, shadow
// tile).
layout(std430, set = 1, binding = 3) readonly buffer SceneLights {
    vec4 data[];
} scene_lights;

// Screen-space AO for the IBL term; white when the pass is off.
layout(set = 1, binding = 2) uniform sampler2D u_ao;

layout(set = 2, binding = 0) uniform sampler2D u_shadow;
layout(set = 3, binding = 0) uniform sampler2D u_prefiltered;
layout(set = 3, binding = 1) uniform sampler2D u_brdf;

// GI set 4: probe-grid parameters, the per-probe octahedral irradiance maps and distance metadata.
// PBR_NO_GI omits the set on devices limited to four bound descriptor sets; GI then contributes zero.
#ifndef PBR_NO_GI
layout(std140, set = 4, binding = 0) uniform GiParams {
    vec4 grid_min;     // xyz = volume min corner, w = max trace distance
    vec4 grid_spacing; // xyz = cell size
    uvec4 grid_dims;   // xyz = probe grid size, w = enabled flag
} gi_params;

// Per probe, 64 vec4 texels: xyz = directional irradiance, w = 1 when the probe is valid.
layout(std430, set = 4, binding = 1) readonly buffer GiProbeMaps {
    vec4 data[];
} gi_probe_maps;

// Per probe: x = mean hit distance, y = distance variance, z/w reserved.
layout(std430, set = 4, binding = 2) readonly buffer GiProbeMeta {
    vec4 data[];
} gi_probe_meta;
#endif

// Map slots: 0 base colour, 1 ORM, 2 normal, 3 occlusion, 4 emissive. uv' = rotate(uv * scale) + offset.
vec2 transform_uv(vec4 transform, vec4 rotation) {
    vec2 uv = rotation.z > 0.5 ? v_uv1 : v_uv;
#if defined(PBR_LEAN) || defined(PBR_MOBILE)
    // The lean and mobile variants are selected only for materials whose map transforms are identity.
    return uv;
#else
    vec2 scaled = uv * transform.zw;
    return vec2(scaled.x * rotation.x - scaled.y * rotation.y,
        scaled.x * rotation.y + scaled.y * rotation.x) + transform.xy;
#endif
}

vec2 map_uv(int slot) {
    return transform_uv(material.uv_transform[slot], material.uv_rotation[slot]);
}

vec2 clearcoat_uv(int slot) {
    return transform_uv(material.clearcoat_uv_transform[slot],
        material.clearcoat_uv_rotation[slot]);
}

layout(location = 0) out vec4 out_color;

const float PI = 3.14159265359;
const float CASCADE_BLEND = 0.1;

// Match the window tonemap pass so direct-LDR output has the same colours as the HDR path.
vec3 aces(vec3 value) {
    vec3 x = max(value, vec3(0.0));
    return clamp(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
}

vec3 srgb_encode(vec3 value) {
    vec3 low = value * 12.92;
    vec3 high = 1.055 * pow(max(value, vec3(0.0)), vec3(1.0 / 2.4)) - 0.055;
    return mix(low, high, greaterThan(value, vec3(0.0031308)));
}

#ifndef PBR_NO_GI
// Center of one probe cell in world space, matching gi_common.glsl.
vec3 gi_probe_center(uint probe) {
    uint gx = max(gi_params.grid_dims.x, 1u);
    uint gy = max(gi_params.grid_dims.y, 1u);
    uint x = probe % gx;
    uint y = (probe / gx) % gy;
    uint z = probe / (gx * gy);
    return gi_params.grid_min.xyz
        + (vec3(float(x), float(y), float(z)) + vec3(0.5)) * gi_params.grid_spacing.xyz;
}

// Samples one probe's 8x8 octahedral map at the texel-center grid with clamped bilinear filtering.
vec4 gi_probe_map_sample(uint probe, vec3 normal) {
    vec2 uv = gi_dir_to_oct(normal);
    vec2 coord = uv * float(GI_MAP_SIZE) - vec2(0.5);
    ivec2 base = ivec2(floor(coord));
    vec2 f = coord - vec2(base);
    int last = int(GI_MAP_SIZE) - 1;
    uint map_base = probe * GI_MAP_TEXELS;
    vec4 result = vec4(0.0);
    for (int dy = 0; dy < 2; dy++) {
        for (int dx = 0; dx < 2; dx++) {
            ivec2 c = clamp(base + ivec2(dx, dy), ivec2(0), ivec2(last));
            vec4 texel_value = gi_probe_maps.data[map_base + uint(c.y * 8 + c.x)];
            float weight = (dx == 1 ? f.x : 1.0 - f.x) * (dy == 1 ? f.y : 1.0 - f.y);
            result += texel_value * weight;
        }
    }
    return result;
}

// Samples the interpolated GI irradiance at a world position for a world normal. The eight probes
// around the position use trilinear weights. Probe metadata adds a distance weight and rejects a
// probe when the surface point is farther away than the probe's mean hit distance, which catches
// probes behind a wall. Invalid probes (alpha 0) are skipped and the remaining weights normalize.
vec3 gi_irradiance_sample(vec3 world, vec3 normal) {
    if (gi_params.grid_dims.w == 0u) {
        return vec3(0.0);
    }
    vec3 size = gi_params.grid_spacing.xyz * vec3(gi_params.grid_dims.xyz);
    vec3 rel = world - gi_params.grid_min.xyz;
    if (any(lessThan(rel, vec3(0.0))) || any(greaterThan(rel, size))) {
        return vec3(0.0);
    }
    vec3 p = rel / max(gi_params.grid_spacing.xyz, vec3(0.000001)) - vec3(0.5);
    vec3 base = floor(p);
    vec3 f = p - base;
    ivec3 dims = ivec3(gi_params.grid_dims.xyz);
    ivec3 last = max(dims - ivec3(1), ivec3(0));
    vec3 sum = vec3(0.0);
    float weight_sum = 0.0;
    for (int dz = 0; dz < 2; dz++) {
        for (int dy = 0; dy < 2; dy++) {
            for (int dx = 0; dx < 2; dx++) {
                float trilinear = (dx == 1 ? f.x : 1.0 - f.x) * (dy == 1 ? f.y : 1.0 - f.y)
                    * (dz == 1 ? f.z : 1.0 - f.z);
                ivec3 c = clamp(ivec3(base) + ivec3(dx, dy, dz), ivec3(0), last);
                uint probe = uint(c.x) + uint(c.y) * uint(dims.x)
                    + uint(c.z) * uint(dims.x * dims.y);
                vec4 meta = gi_probe_meta.data[probe];
                vec4 map_sample = gi_probe_map_sample(probe, normal);
                float mean_distance = max(meta.x, 0.0);
                float deviation = sqrt(max(meta.y, 0.0));
                float probe_distance = distance(world, gi_probe_center(probe));
                float distance_weight = clamp(
                    (mean_distance - probe_distance) / max(deviation, 0.01), 0.0, 1.0);
                float weight = trilinear * clamp(map_sample.w, 0.0, 1.0) * distance_weight;
                sum += map_sample.rgb * weight;
                weight_sum += weight;
            }
        }
    }
    if (weight_sum <= 0.000001) {
        return vec3(0.0);
    }
    return sum / weight_sum;
}
#endif

vec3 sh_irradiance(vec3 n) {
    float rotation = scene.environment_params.y;
    n = vec3(n.x * cos(rotation) - n.z * sin(rotation), n.y,
        n.x * sin(rotation) + n.z * cos(rotation));
    vec3 color = scene.irradiance_sh[0].rgb * 0.282095;
    color += scene.irradiance_sh[1].rgb * (0.488603 * n.y);
    color += scene.irradiance_sh[2].rgb * (0.488603 * n.z);
    color += scene.irradiance_sh[3].rgb * (0.488603 * n.x);
    color += scene.irradiance_sh[4].rgb * (1.092548 * n.x * n.y);
    color += scene.irradiance_sh[5].rgb * (1.092548 * n.y * n.z);
    color += scene.irradiance_sh[6].rgb * (0.315392 * (3.0 * n.z * n.z - 1.0));
    color += scene.irradiance_sh[7].rgb * (1.092548 * n.x * n.z);
    color += scene.irradiance_sh[8].rgb * (0.546274 * (n.x * n.x - n.y * n.y));
    return max(color, vec3(0.0));
}

vec2 environment_uv(vec3 direction) {
    float phi = atan(direction.z, direction.x) + scene.environment_params.y;
    return vec2(phi / (2.0 * PI) + 0.5, acos(clamp(direction.y, -1.0, 1.0)) / PI);
}

// PCF lookup shared by the single map and every atlas tile. Zero softness keeps the original 3x3
// footprint; a higher value spreads a Gaussian-weighted 5x5 kernel over more texels, which softens
// the penumbra without a separate blur pass. min_uv/max_uv clamp samples inside one atlas tile.
float pcf_shadow(vec2 uv, float depth, vec2 texel, vec2 min_uv, vec2 max_uv) {
    float softness = clamp(scene.shadow_style.x, 0.0, 1.0);
    float visible = 0.0;
    float total = 0.0;
    if (softness <= 0.001) {
        for (int x = -1; x <= 1; x++) {
            for (int y = -1; y <= 1; y++) {
                vec2 sample_uv = clamp(uv + vec2(float(x), float(y)) * texel, min_uv, max_uv);
                float stored = texture(u_shadow, sample_uv).r;
                visible += depth <= stored + scene.shadow_params.x ? 1.0 : 0.0;
                total += 1.0;
            }
        }
        return visible / total;
    }
    float radius = 1.0 + softness * 7.0;
    for (int x = -2; x <= 2; x++) {
        for (int y = -2; y <= 2; y++) {
            vec2 offset = vec2(float(x), float(y)) * radius * 0.75;
            float weight = exp(-0.5 * dot(offset, offset) / (radius * radius));
            vec2 sample_uv = clamp(uv + offset * texel, min_uv, max_uv);
            float stored = texture(u_shadow, sample_uv).r;
            visible += (depth <= stored + scene.shadow_params.x ? 1.0 : 0.0) * weight;
            total += weight;
        }
    }
    return visible / total;
}

float sun_shadow(vec3 world, vec3 normal) {
    vec3 shadow_world = world + normal * scene.shadow_params.y;
    vec4 light_clip = vec4(shadow_world, 1.0) * scene.light_view_projection;
    vec3 projected = light_clip.xyz / light_clip.w;
    vec2 shadow_uv = projected.xy * 0.5 + 0.5;
    if (shadow_uv.x < 0.0 || shadow_uv.x > 1.0 || shadow_uv.y < 0.0 || shadow_uv.y > 1.0
        || projected.z < 0.0 || projected.z > 1.0) {
        return 1.0;
    }
    vec2 texel = 1.0 / vec2(textureSize(u_shadow, 0));
    return pcf_shadow(shadow_uv, projected.z, texel, vec2(0.0), vec2(1.0));
}

// Samples one tile in the shadow atlas. The light matrix and tile rect are per shadow slot; the
// tile clamp keeps PCF from bleeding into neighbouring cascades or lights. Point-light cube faces
// meet at local 0 and 1, so the normal offset and rounding can push a boundary point just outside
// the tile; clamp_edges keeps that point on the face edge instead of reporting an unshadowed gap
// along the seam.
float atlas_shadow(mat4 light_vp, vec4 tile, vec3 world, vec3 normal, bool clamp_edges) {
    vec3 shadow_world = world + normal * scene.shadow_params.y;
    vec4 light_clip = vec4(shadow_world, 1.0) * light_vp;
    if (light_clip.w <= 0.0) {
        return 1.0;
    }
    vec3 projected = light_clip.xyz / light_clip.w;
    vec2 local = projected.xy * 0.5 + 0.5;
    if (clamp_edges) {
        local = clamp(local, vec2(0.0), vec2(1.0));
    } else if (local.x < 0.0 || local.x > 1.0 || local.y < 0.0 || local.y > 1.0) {
        return 1.0;
    }
    if (projected.z < 0.0 || projected.z > 1.0) {
        return 1.0;
    }
    vec2 texel = 1.0 / vec2(textureSize(u_shadow, 0));
    vec2 uv = tile.xy + local * tile.zw;
    vec2 min_uv = tile.xy + texel * 0.5;
    vec2 max_uv = tile.xy + tile.zw - texel * 0.5;
    return pcf_shadow(uv, projected.z, texel, min_uv, max_uv);
}

// Cascaded directional shadows when an atlas is active, otherwise the single shadow map.
float cascade_shadow(vec3 world, vec3 normal) {
    int count = int(scene.shadow_params.w + 0.5);
    if (count <= 0) {
        return sun_shadow(world, normal);
    }
    // Cascades are fitted by view depth, so select by the same measure instead of Euclidean
    // distance. Each split has a 10% overlap band; both neighbouring cascades cover it and are
    // blended with smoothstep so a moving camera cannot pop at the boundary.
    float depth = dot(world - scene.camera_position.xyz, scene.camera_forward.xyz);
    int cascade = 0;
    for (int i = 0; i < 4; i++) {
        float split = scene.cascade_splits[i];
        if (i < count && depth > split - split * CASCADE_BLEND) {
            cascade = i + 1;
        }
    }
    cascade = clamp(cascade, 0, count - 1);
    float visibility = atlas_shadow(scene.shadow_matrices[cascade],
        scene.shadow_tiles[cascade], world, normal, false);
    if (cascade > 0) {
        float split = scene.cascade_splits[cascade - 1];
        float band = split * CASCADE_BLEND;
        if (depth < split + band) {
            float blend = smoothstep(split - band, split + band, depth);
            float previous = atlas_shadow(scene.shadow_matrices[cascade - 1],
                scene.shadow_tiles[cascade - 1], world, normal, false);
            visibility = mix(previous, visibility, blend);
        }
    }
    return visibility;
}

float local_shadow(int light_index, int start, int kind, vec3 world, vec3 normal) {
    int slot = start;
    if (kind == 1) {
        vec3 from_light = world - scene_lights.data[light_index * 5].xyz;
        vec3 absolute = abs(from_light);
        if (absolute.x >= absolute.y && absolute.x >= absolute.z) {
            slot += from_light.x >= 0.0 ? 0 : 1;
        } else if (absolute.y >= absolute.z) {
            slot += from_light.y >= 0.0 ? 2 : 3;
        } else {
            slot += from_light.z >= 0.0 ? 4 : 5;
        }
    }
    return atlas_shadow(scene.shadow_matrices[slot], scene.shadow_tiles[slot], world, normal,
        kind == 1);
}

void main() {
#ifdef PBR_MOBILE
    // Mobile shading: vertex normals, Lambert diffuse plus a multiply-only highlight, tiled lights
    // without shadow or clearcoat paths, and diffuse-only IBL. The compile-time variant keeps the
    // shader small and register-light while staying close to the desktop response on phone panels.
    int map_bits = int(material.dielectric.y + 0.5);
    vec4 base_tex = vec4(1.0);
    if ((map_bits & 1) != 0) {
        base_tex = texture(u_base_color, v_uv);
    }
    vec4 texel = base_tex * material.base_color * v_color;
#ifndef PBR_MOBILE_OPAQUE
    int alpha_mode = int(material.alpha.y);
    if (alpha_mode == 1 && texel.a < material.alpha.x) {
        discard;
    }
#endif
    // Mobile pipelines cull back faces, so every visible fragment faces the camera.
    vec3 N = normalize(v_normal);
    vec4 orm = vec4(1.0);
    if ((map_bits & 2) != 0) {
        orm = texture(u_metal_rough, v_uv);
    }
    float metallic = clamp(material.factors.x * orm.b, 0.0, 1.0);
    float roughness = clamp(material.factors.y * orm.g, 0.04, 1.0);
    float ior = material.dielectric.x;
    float dielectric_f0 = ior == 0.0 ? 1.0 : (ior - 1.0) / (ior + 1.0);
    dielectric_f0 *= dielectric_f0;
    vec3 F0 = mix(vec3(dielectric_f0), texel.rgb, metallic);
    vec3 V = normalize(scene.camera_position.xyz - v_world);
    vec3 diffuse_albedo = texel.rgb * (1.0 - metallic) / PI;
    float gloss = (1.0 - roughness) * (1.0 - roughness);
    float spec_scale = (0.35 + 0.65 * metallic) * (0.3 + 0.7 * gloss) * 0.45;
    vec3 direct = vec3(0.0);
    int count = int(scene.light_count.x);
    int tile = -1;
    vec4 grid = tiles.data[0];
    if (grid.w > 0.5) {
        int tile_size = max(int(grid.x), 1);
        int cols = max(int(grid.y), 1);
        int rows = max(int(grid.z), 1);
        // Multiply by the reciprocal instead of an integer division per pixel.
        float inv_tile = 1.0 / float(tile_size);
        int tx = min(int(gl_FragCoord.x * inv_tile), cols - 1);
        int ty = min(int(gl_FragCoord.y * inv_tile), rows - 1);
        if (tx >= 0 && ty >= 0) {
            tile = ty * cols + tx;
        }
    }
    int iterations = count;
    int first_word = 0;
    if (tile >= 0) {
        vec4 meta = tiles.data[1 + tile];
        iterations = int(meta.y);
        first_word = int(meta.x);
    }
    for (int k = 0; k < iterations; k++) {
        int i = k;
        if (tile >= 0) {
            int word = first_word + k / 4;
            int lane = k - (k / 4) * 4;
            vec4 packed = tiles.data[word];
            i = lane == 0 ? int(packed.x) : (lane == 1 ? int(packed.y)
                : (lane == 2 ? int(packed.z) : int(packed.w)));
        }
        vec4 position = scene_lights.data[i * 5];
        vec4 direction = scene_lights.data[i * 5 + 1];
        vec4 light_color = scene_lights.data[i * 5 + 2];
        int kind = int(direction.w);
        vec3 toward_light;
        float attenuation = 1.0;
        if (kind == 0) {
            // The scene light buffer stores unit directions; the desktop path keeps its extra
            // normalize for custom shaders, while mobile uses the stored vector directly.
            toward_light = -direction.xyz;
        } else {
            vec3 delta = position.xyz - v_world;
            float d2 = dot(delta, delta);
            float inv_d = inversesqrt(max(d2, 0.00000001));
            float distance = d2 * inv_d;
            toward_light = delta * inv_d;
            float r = clamp(1.0 - distance / max(position.w, 0.0001), 0.0, 1.0);
            attenuation = r * r;
            if (kind == 2) {
                vec4 params = scene_lights.data[i * 5 + 3];
                float cone = dot(direction.xyz, -toward_light);
                attenuation *= smoothstep(params.y, params.x, cone);
            }
        }
        float NdotL = max(dot(N, toward_light), 0.0);
        if (NdotL <= 0.0 || attenuation <= 0.0) {
            continue;
        }
        // Half-vector highlight without normalize(): scaling by 0.5 matches the peak of the
        // normalized Blinn term and removes one inverse square root per light.
        vec3 H = toward_light + V;
        float s = max(dot(N, H), 0.0) * 0.5;
        s *= s;
        s *= s;
        s *= s;
        s *= s;
        vec3 specular = F0 * (s * spec_scale);
        direct += (diffuse_albedo + specular) * (light_color.rgb * (light_color.w * attenuation))
            * NdotL;
    }
    vec3 ibl = vec3(0.0);
    if (scene.environment_params.w > 0.5) {
        // Linear ambient terms only: the sky/ground gradient stays, the quadratic lobes and the
        // per-pixel environment rotation are dropped on mobile.
        vec3 sh = scene.irradiance_sh[0].rgb * 0.282095
            + scene.irradiance_sh[1].rgb * (0.488603 * N.y)
            + scene.irradiance_sh[2].rgb * (0.488603 * N.z)
            + scene.irradiance_sh[3].rgb * (0.488603 * N.x);
        ibl = max(sh, vec3(0.0)) * diffuse_albedo * scene.environment_params.x;
    }
    vec3 emissive = vec3(0.0);
    if (material.emissive.w > 0.0) {
        vec3 emissive_tex = vec3(1.0);
        if ((map_bits & 4) != 0) {
            emissive_tex = texture(u_emissive, v_uv).rgb;
        }
        emissive = material.emissive.rgb * material.emissive.w * emissive_tex;
    }
    vec3 color = direct + ibl + emissive;
    if (scene.scene_params.y > 0.0) {
        float distance_to_camera = length(scene.camera_position.xyz - v_world);
        float fog = 1.0 - exp(-scene.scene_params.y
            * max(distance_to_camera - scene.scene_params.z, 0.0));
        color = mix(color, scene.fog_color.rgb, clamp(fog, 0.0, 1.0));
    }
    if (scene.output_params.y > 0.5) {
        float exposure = 1.0 / (1.2 * exp2(scene.output_params.x));
        color = srgb_encode(aces(color * exposure));
    }
    out_color = vec4(color, texel.a * (1.0 - clamp(material.alpha.w, 0.0, 1.0)));
#else
    // LOW quality shading uses vertex normals, a cheap Lambert + multiply-only highlight, no
    // clearcoat, no GI and diffuse-only IBL. scene.output_params.z comes from Renderer.low_shading.
    bool low_shading = scene.output_params.z > 0.5;
    // Derivative ops must run before the non-uniform alpha discard and in uniform control flow.
    // LOW skips the normal map, so it also skips the derivative work and the tangent basis.
    vec2 normal_uv = map_uv(2);
    vec3 dp_dx = vec3(0.0);
    vec3 dp_dy = vec3(0.0);
    vec2 duv_dx = vec2(0.0);
    vec2 duv_dy = vec2(0.0);
    if (!low_shading) {
        dp_dx = dFdx(v_world);
        dp_dy = dFdy(v_world);
        duv_dx = dFdx(normal_uv);
        duv_dy = dFdy(normal_uv);
    }
    	vec4 texel = texture(u_base_color, map_uv(0)) * material.base_color * v_color;
    int alpha_mode = int(material.alpha.y);
    if (alpha_mode == 1 && texel.a < material.alpha.x) {
        discard;
    }

    vec3 N_base = normalize(v_normal);
    if (!gl_FrontFacing) {
        N_base = -N_base;
    }
    vec3 N = N_base;
    vec3 T = vec3(0.0);
    vec3 B = vec3(0.0);
    if (!low_shading) {
        vec3 raw_t = dp_dx * duv_dy.y - dp_dy * duv_dx.y;
        vec3 raw_b = dp_dy * duv_dx.x - dp_dx * duv_dy.x;
        T = raw_t - N * dot(N, raw_t);
        if (dot(T, T) < 0.000001) {
            vec3 helper = abs(N.z) < 0.999 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
            T = cross(helper, N);
        }
        T = normalize(T);
        B = raw_b - N * dot(N, raw_b) - T * dot(T, raw_b);
        if (dot(B, B) < 0.000001) {
            B = cross(N, T);
        }
        B = normalize(B);
        vec3 normal_sample = texture(u_normal, normal_uv).xyz * 2.0 - 1.0;
        normal_sample.xy *= material.factors.z;
        N = normalize(mat3(T, B, N) * normal_sample);
    }
#ifndef PBR_LEAN
    // Most materials have no clearcoat: skip its three texture fetches unless it is enabled.
    float clearcoat_factor = 0.0;
    float clearcoat_roughness = 0.04;
    vec3 N_cc = N_base;
    float cc_alpha2 = 0.0000256;
    if (!low_shading && material.clearcoat.x > 0.0) {
        clearcoat_factor = clamp(material.clearcoat.x, 0.0, 1.0)
            * texture(u_clearcoat, clearcoat_uv(0)).r;
        clearcoat_roughness = clamp(material.clearcoat.y
            * texture(u_clearcoat_roughness, clearcoat_uv(1)).g, 0.04, 1.0);
        vec3 cc_sample = texture(u_clearcoat_normal, clearcoat_uv(2)).xyz * 2.0 - 1.0;
        cc_sample.xy *= material.clearcoat.z;
        N_cc = normalize(mat3(T, B, N_base) * cc_sample);
        if (!gl_FrontFacing) {
            N_cc = -N_cc;
        }
        cc_alpha2 = pow(clearcoat_roughness, 4.0);
    }
#endif
    vec3 V = normalize(scene.camera_position.xyz - v_world);
    vec4 orm = texture(u_metal_rough, map_uv(1));
    float metallic = clamp(material.factors.x * orm.b, 0.0, 1.0);
    float roughness = clamp(material.factors.y * orm.g, 0.04, 1.0);
#ifdef PBR_LEAN
    // A material without an occlusion map samples the white fallback, so ao is always 1.
    float ao = 1.0;
#else
    // Skip the occlusion texture fetch when the material has no occlusion strength.
    float ao = 1.0;
    if (material.factors.w > 0.0) {
        ao = mix(1.0, texture(u_occlusion, map_uv(3)).r, material.factors.w);
    }
#endif
    // ior == 0 is the KHR_materials_ior special case: full Fresnel reflection (F0 = 1).
    float ior = material.dielectric.x;
    float dielectric_f0 = ior == 0.0 ? 1.0 : (ior - 1.0) / (ior + 1.0);
    dielectric_f0 *= dielectric_f0;
    vec3 F0 = mix(vec3(dielectric_f0), texel.rgb, metallic);
    float alpha = roughness * roughness;
    float alpha2 = alpha * alpha;

    vec3 direct = vec3(0.0);
#ifdef PBR_LEAN
    // The lean variant is selected only when the view has one shadowless directional light.
    // scene.light_count.z carries the light's effective intensity.
    vec3 toward_light = normalize(-scene.legacy_light_dir.xyz);
    float NdotL = max(dot(N, toward_light), 0.0);
    if (NdotL > 0.0) {
        vec3 light_rgb = scene.legacy_light_color.rgb * scene.light_count.z;
        if (low_shading) {
            // Same cheap response as the standard light loop: Lambert diffuse plus a multiply-only
            // highlight (s^16), with vertex normals already selected above.
            vec3 H = normalize(toward_light + V);
            float s = max(dot(N, H), 0.0);
            s *= s;
            s *= s;
            s *= s;
            s *= s;
            float gloss = (1.0 - roughness) * (1.0 - roughness);
            vec3 specular = F0 * (s * (0.35 + 0.65 * metallic) * (0.3 + 0.7 * gloss) * 0.45);
            vec3 diffuse = texel.rgb * (1.0 - metallic) * ao / PI;
            direct = (diffuse + specular) * light_rgb * NdotL;
        } else {
            vec3 H = normalize(toward_light + V);
            float NdotV = max(dot(N, V), 0.0001);
            float NdotH = max(dot(N, H), 0.0);
            float VdotH = max(dot(V, H), 0.0);
            float denominator = NdotH * NdotH * (alpha2 - 1.0) + 1.0;
            float D = alpha2 / (PI * denominator * denominator);
            float Gvis = 0.5 / (NdotL * sqrt(NdotV * NdotV * (1.0 - alpha2) + alpha2)
                + NdotV * sqrt(NdotL * NdotL * (1.0 - alpha2) + alpha2));
            vec3 F = F0 + (1.0 - F0) * pow(1.0 - VdotH, 5.0);
            vec3 diffuse = (1.0 - F) * (1.0 - metallic) * texel.rgb / PI;
            vec3 specular = D * Gvis * F;
            direct = (diffuse + specular) * light_rgb * NdotL;
        }
    }
#else
    int count = int(scene.light_count.x);
    int tile = -1;
    vec4 grid = tiles.data[0];
    if (grid.w > 0.5) {
        int tile_size = max(int(grid.x), 1);
        int cols = max(int(grid.y), 1);
        int rows = max(int(grid.z), 1);
        int tx = min(int(gl_FragCoord.x) / tile_size, cols - 1);
        int ty = min(int(gl_FragCoord.y) / tile_size, rows - 1);
        if (tx >= 0 && ty >= 0) {
            tile = ty * cols + tx;
        }
    }
    int iterations = count;
    int first_word = 0;
    if (tile >= 0) {
        vec4 meta = tiles.data[1 + tile];
        iterations = int(meta.y);
        first_word = int(meta.x);
    }
    for (int k = 0; k < iterations; k++) {
        int i = k;
        if (tile >= 0) {
            int word = first_word + k / 4;
            int lane = k - (k / 4) * 4;
            vec4 packed = tiles.data[word];
            i = lane == 0 ? int(packed.x) : (lane == 1 ? int(packed.y)
                : (lane == 2 ? int(packed.z) : int(packed.w)));
        }
        vec4 position = scene_lights.data[i * 5];
        vec4 direction = scene_lights.data[i * 5 + 1];
        vec4 light_color = scene_lights.data[i * 5 + 2];
        vec4 params = scene_lights.data[i * 5 + 3];
        int kind = int(direction.w);
        vec3 toward_light;
        float attenuation = 1.0;
        if (kind == 0) {
            toward_light = normalize(-direction.xyz);
        } else {
            vec3 delta = position.xyz - v_world;
            float distance = length(delta);
            toward_light = delta / max(distance, 0.0001);
            float range_attenuation = clamp(1.0 - distance / max(position.w, 0.0001), 0.0, 1.0);
            if (low_shading) {
                // Cheap range falloff: two multiplies, no pow/divide.
                attenuation = range_attenuation * range_attenuation;
            } else if (params.w > 0.5) {
                // params.w marks a physical (candela) light: inverse-square with a smooth range window.
                // Arbitrary-unit lights keep the legacy polynomial so existing scenes do not change.
                float window = clamp(1.0 - pow(distance / max(position.w, 0.0001), 4.0), 0.0, 1.0);
                attenuation = window * window / (distance * distance + 0.0001);
            } else {
                attenuation = range_attenuation * range_attenuation
                    / (1.0 + 0.09 * distance + 0.032 * distance * distance);
            }
            if (kind == 2) {
                float cone = dot(normalize(direction.xyz), -toward_light);
                attenuation *= smoothstep(params.y, params.x, cone);
            }
        }
        float NdotL = max(dot(N, toward_light), 0.0);
        if (NdotL <= 0.0 || attenuation <= 0.0) {
            continue;
        }
        vec3 light_radiance = light_color.rgb * light_color.w * attenuation;
        // Skip every shadow sample and the shadow color math on shadowless lights.
        vec3 light_visibility = vec3(1.0);
        if (params.z > 0.5) {
            float visibility = kind == 0 ? cascade_shadow(v_world, N) : 1.0;
            if (kind != 0 && scene_lights.data[i * 5 + 4].z > 0.5) {
                int start = int(scene_lights.data[i * 5 + 4].x + 0.5);
                visibility = local_shadow(i, start, kind, v_world, N);
            }
            // The darkest part of a shadow keeps a little of the casting light's hue. Color strength
            // zero gives the old neutral result, and darkness still controls how dark the shadow gets.
            vec3 shadow_floor = vec3(1.0 - scene.shadow_params.z)
                + normalize(max(light_color.rgb, vec3(0.0001))) * scene.shadow_style.y
                    * scene.shadow_params.z;
            light_visibility = mix(shadow_floor, vec3(1.0), visibility);
        }
        if (low_shading) {
            // Cheap lit response: Lambert diffuse plus a multiply-only highlight (s^16), no pow/sqrt.
            vec3 H = normalize(toward_light + V);
            float s = max(dot(N, H), 0.0);
            s *= s;
            s *= s;
            s *= s;
            s *= s;
            float gloss = (1.0 - roughness) * (1.0 - roughness);
            vec3 specular = F0 * (s * (0.35 + 0.65 * metallic) * (0.3 + 0.7 * gloss) * 0.45);
            vec3 diffuse = texel.rgb * (1.0 - metallic) * ao / PI;
            direct += (diffuse + specular) * light_radiance * NdotL * light_visibility;
            continue;
        }
        vec3 H = normalize(toward_light + V);
        float NdotV = max(dot(N, V), 0.0001);
        float NdotH = max(dot(N, H), 0.0);
        float VdotH = max(dot(V, H), 0.0);
        float denominator = NdotH * NdotH * (alpha2 - 1.0) + 1.0;
        float D = alpha2 / (PI * denominator * denominator);
        float Gvis = 0.5 / (NdotL * sqrt(NdotV * NdotV * (1.0 - alpha2) + alpha2)
            + NdotV * sqrt(NdotL * NdotL * (1.0 - alpha2) + alpha2));
        vec3 F = F0 + (1.0 - F0) * pow(1.0 - VdotH, 5.0);
        vec3 diffuse = (1.0 - F) * (1.0 - metallic) * texel.rgb * ao / PI;
        vec3 specular = D * Gvis * F;
        vec3 cc_specular = vec3(0.0);
        float NdotL_cc = max(dot(N_cc, toward_light), 0.0);
        if (clearcoat_factor > 0.0 && NdotL_cc > 0.0) {
            vec3 H_cc = normalize(toward_light + V);
            float NdotV_cc = max(dot(N_cc, V), 0.0001);
            float NdotH_cc = max(dot(N_cc, H_cc), 0.0);
            float VdotH_cc = max(dot(V, H_cc), 0.0);
            float cc_denominator = NdotH_cc * NdotH_cc * (cc_alpha2 - 1.0) + 1.0;
            float D_cc = cc_alpha2 / (PI * cc_denominator * cc_denominator);
            float G_cc = 0.5 / (NdotL_cc * sqrt(NdotV_cc * NdotV_cc * (1.0 - cc_alpha2)
                + cc_alpha2) + NdotV_cc * sqrt(NdotL_cc * NdotL_cc * (1.0 - cc_alpha2)
                + cc_alpha2));
            float F_cc = 0.04 + 0.96 * pow(1.0 - VdotH_cc, 5.0);
            cc_specular = vec3(D_cc * G_cc * F_cc * NdotL_cc * clearcoat_factor);
        }
        direct += (diffuse + specular) * light_radiance * NdotL * light_visibility;
        // cc_specular already carries the clearcoat layer's NdotL_cc.
        direct += cc_specular * light_radiance * light_visibility;
    }
#endif

    vec3 gi = vec3(0.0);
#ifndef PBR_NO_GI
    if (!low_shading && gi_params.grid_dims.w != 0u && scene.gi_params.y > 0.0) {
        vec3 gi_irradiance = gi_irradiance_sample(v_world, N);
        gi = gi_irradiance * texel.rgb * (1.0 - metallic) * ao / PI * scene.gi_params.y;
    }
#endif

    vec3 ibl = vec3(0.0);
    if (scene.environment_params.w > 0.5) {
        float screen_ao = 1.0;
        if (scene.scene_params.w > 0.5) {
            screen_ao = clamp(texture(u_ao, gl_FragCoord.xy / vec2(textureSize(u_ao, 0))).r, 0.0, 1.0);
        }
        float intensity = scene.environment_params.x;
        vec3 diffuse_ibl = sh_irradiance(N) * texel.rgb * (1.0 - metallic) * ao / PI;
        if (low_shading) {
            // Cheap ambient: diffuse irradiance only, no BRDF/prefiltered texture fetches.
            ibl = diffuse_ibl * intensity * screen_ao;
        } else {
            vec3 R = reflect(-V, N);
            float NdotV = max(dot(N, V), 0.001);
            vec2 brdf = texture(u_brdf, vec2(NdotV, roughness)).rg;
            float max_lod = max(scene.environment_params.z, 0.0);
            vec3 prefiltered = textureLod(u_prefiltered, environment_uv(R), roughness * max_lod).rgb;
            vec3 specular_ibl = prefiltered * (F0 * brdf.x + brdf.y);
#ifndef PBR_LEAN
            vec3 cc_ibl = vec3(0.0);
            if (clearcoat_factor > 0.0) {
                float NdotV_cc = max(dot(N_cc, V), 0.001);
                vec2 cc_brdf = texture(u_brdf, vec2(NdotV_cc, clearcoat_roughness)).rg;
                vec3 cc_prefiltered = textureLod(u_prefiltered,
                    environment_uv(reflect(-V, N_cc)), clearcoat_roughness * max_lod).rgb;
                cc_ibl = cc_prefiltered * (0.04 * cc_brdf.x + cc_brdf.y) * clearcoat_factor;
            }
            ibl = (diffuse_ibl + specular_ibl + cc_ibl) * intensity * screen_ao;
#else
            ibl = (diffuse_ibl + specular_ibl) * intensity * screen_ao;
#endif
        }
    }

    // Skip the emissive fetch when the material does not glow.
    vec3 emissive = vec3(0.0);
    if (material.emissive.w > 0.0) {
        emissive = material.emissive.rgb * material.emissive.w * texture(u_emissive, map_uv(4)).rgb;
    }
    vec3 color = direct + ibl + gi + emissive;
    float distance_to_camera = length(scene.camera_position.xyz - v_world);
    float fog = 1.0 - exp(-scene.scene_params.y * max(distance_to_camera - scene.scene_params.z, 0.0));
    	color = mix(color, scene.fog_color.rgb, clamp(fog, 0.0, 1.0));
    if (scene.gi_params.x > 0.5) {
        // Indirect-only debug view: hide direct light, IBL, emission and fog.
        color = gi;
    }
    if (scene.output_params.y > 0.5) {
        // Direct-LDR window output: apply the same exposure, ACES curve and sRGB encoding as the
        // HDR tonemap pass, because there is no separate scene target and resolve pass.
        float exposure = 1.0 / (1.2 * exp2(scene.output_params.x));
        color = srgb_encode(aces(color * exposure));
    }
	out_color = vec4(color, texel.a * (1.0 - clamp(material.alpha.w, 0.0, 1.0)));
#endif
}
