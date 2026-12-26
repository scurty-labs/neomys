#ifndef NEOMYS_GI_OCTAHEDRAL_GLSL
#define NEOMYS_GI_OCTAHEDRAL_GLSL

// Shared octahedral direction mapping for GI shaders and PBR sampling. The 8x8 map stores one
// irradiance value per texel center; texel x is the column and texel y is the row.

const uint GI_MAP_SIZE = 8u;
const uint GI_MAP_TEXELS = 64u;

vec2 gi_sign_not_zero(vec2 v) {
    return vec2(v.x >= 0.0 ? 1.0 : -1.0, v.y >= 0.0 ? 1.0 : -1.0);
}

// Maps a unit direction to octahedral UV in [0,1]^2.
vec2 gi_dir_to_oct(vec3 dir) {
    vec3 n = normalize(dir);
    n /= (abs(n.x) + abs(n.y) + abs(n.z));
    if (n.z < 0.0) {
        n.xy = (1.0 - abs(n.yx)) * gi_sign_not_zero(n.xy);
    }
    return n.xy * 0.5 + 0.5;
}

// Maps octahedral UV in [0,1]^2 to a unit direction.
vec3 gi_oct_to_dir(vec2 uv) {
    vec2 e = uv * 2.0 - 1.0;
    vec3 v = vec3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));
    if (v.z < 0.0) {
        v.xy = (1.0 - abs(v.yx)) * gi_sign_not_zero(v.xy);
    }
    return normalize(v);
}

// Direction of one 8x8 map texel: x is the column, y the row.
vec3 gi_texel_dir(uint texel) {
    vec2 uv = (vec2(float(texel % GI_MAP_SIZE), float(texel / GI_MAP_SIZE)) + vec2(0.5))
        / float(GI_MAP_SIZE);
    return gi_oct_to_dir(uv);
}

#endif
