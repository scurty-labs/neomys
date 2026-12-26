#version 450

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;
layout(location = 2) in vec3 v_normal;
layout(location = 3) in vec3 v_world;

layout(set = 0, binding = 0) uniform sampler2D u_texture;

layout(set = 1, binding = 0) uniform Scene {
    vec4 legacy_light_dir;
    vec4 legacy_light_color;
    vec4 ambient;
    // World -> light clip space for the single-map shadow lookup (row-major on the CPU).
    mat4 light_view_projection;
    vec4 camera_position;
    vec4 fog_color;
    // x = alpha cutoff, y = fog density, z = fog start distance.
    vec4 scene_params;
    // x = depth bias, y = world-space normal offset, z = shadow darkness, w = active atlas cascades.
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
} scene;

// Per-view tiled light list. data[0] = (tile px, columns, rows, on); data[1 + tile] = (first packed
// word, count, 0, 0); packed light indices follow, four per vec4.
layout(std430, set = 1, binding = 1) readonly buffer LightTiles {
    vec4 data[];
} tiles;

// Per-light storage: five vec4 slots per light (position, direction, colour, parameters, shadow
// tile). pos.w = range, direction.w = light kind, colour.w = intensity, params.xy = spot cone cosine
// range, params.z = uses a shadow map, params.w = physical units.
layout(std430, set = 1, binding = 3) readonly buffer SceneLights {
    vec4 data[];
} scene_lights;

layout(set = 2, binding = 0) uniform sampler2D u_shadow;

layout(location = 0) out vec4 out_color;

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

const float CASCADE_BLEND = 0.1;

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

// Spot and point shadows: one tile for a spot, the matching one of six cube faces for a point.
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
    vec4 texel = texture(u_texture, v_uv);
    // Leaves, flowers and other atlas cards rely on the alpha channel; opaque texels always pass.
    if (texel.a < scene.scene_params.x) {
        discard;
    }
    vec3 normal = normalize(v_normal);
    vec3 to_camera = normalize(scene.camera_position.xyz - v_world);
    vec3 lighting = scene.ambient.rgb;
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
        vec4 color = scene_lights.data[i * 5 + 2];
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
            // params.w marks a physical (candela) light: inverse-square with a smooth range window.
            // Arbitrary-unit lights keep the legacy polynomial so existing scenes do not change.
            if (params.w > 0.5) {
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
        float ndotl = max(dot(normal, toward_light), 0.0);
        if (ndotl <= 0.0 || attenuation <= 0.0) {
            continue;
        }
        // Each casting light reads its own map: light 0's directional shadows come from the cascades
        // (or the single map when no atlas is bound), and every other light looks its own slot up in
        // the atlas when it has one.
        float shadow = 1.0;
        if (params.z > 0.5) {
            if (kind == 0) {
                shadow = cascade_shadow(v_world, normal);
            } else if (scene_lights.data[i * 5 + 4].z > 0.5) {
                int start = int(scene_lights.data[i * 5 + 4].x + 0.5);
                shadow = local_shadow(i, start, kind, v_world, normal);
            }
        }
        vec3 half_vector = normalize(toward_light + to_camera);
        float specular = pow(max(dot(normal, half_vector), 0.0), 32.0) * 0.08;
        // The darkest part of a shadow keeps a little of the casting light's hue. Color strength
        // zero gives the old neutral result, and darkness still controls how dark the shadow gets.
        vec3 shadow_floor = vec3(1.0 - scene.shadow_params.z)
            + normalize(max(color.rgb, vec3(0.0001))) * scene.shadow_style.y
                * scene.shadow_params.z;
        vec3 shadow_visibility = mix(shadow_floor, vec3(1.0), shadow);
        lighting += color.rgb * color.w * attenuation * shadow_visibility * (ndotl + specular);
    }
    vec3 color = v_color.rgb * texel.rgb * lighting;
    float distance_to_camera = length(scene.camera_position.xyz - v_world);
    float fog = 1.0 - exp(-scene.scene_params.y * max(distance_to_camera - scene.scene_params.z, 0.0));
    color = mix(color, scene.fog_color.rgb, clamp(fog, 0.0, 1.0));
    out_color = vec4(color, v_color.a * texel.a);
}
