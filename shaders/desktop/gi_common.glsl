#ifndef NEOMYS_GI_COMMON_GLSL
#define NEOMYS_GI_COMMON_GLSL

// Shared push constants and integration helpers for gi_trace.comp and gi_integrate.comp.
// The 8x8 probe map stores irradiance for the normal direction at each texel center.

#include "gi_octahedral.glsl"

const float GI_PI = 3.14159265359;

layout(push_constant) uniform GiPush {
    vec4 grid_min;                 // xyz = volume min corner, w = max trace distance
    vec4 grid_spacing;             // xyz = cell size
    uvec4 grid_dims;               // xyz = probe grid size
    uvec4 params;                  // x = first probe, y = probe count, z = light count, w = physical flags
    vec4 light_pos_range[2];       // xyz = position (or direction when w <= 0), w = range
    vec4 light_color_intensity[2]; // rgb = color, w = effective intensity
} gi;

// Solid angle of each texel of the 8x8 octahedral map, in texel_y * 8 + texel_x order.
// Octahedral texels are not equal-area (they range from about 0.105 to 0.287 sr), so irradiance
// needs these weights instead of a constant 4*pi/64. The 64 values sum to 4*pi.
const float GI_TEXEL_SOLID_ANGLE[64] = float[64](
    0.140692901, 0.231596932, 0.187608997, 0.105311817, 0.105311817, 0.187608997, 0.231596932, 0.140692901,
    0.231596932, 0.287235743, 0.199144008, 0.187608997, 0.187608997, 0.199144008, 0.287235743, 0.231596932,
    0.187608997, 0.199144008, 0.287235743, 0.231596932, 0.231596932, 0.287235743, 0.199144008, 0.187608997,
    0.105311817, 0.187608997, 0.231596932, 0.140692901, 0.140692901, 0.231596932, 0.187608997, 0.105311817,
    0.105311817, 0.187608997, 0.231596932, 0.140692901, 0.140692901, 0.231596932, 0.187608997, 0.105311817,
    0.187608997, 0.199144008, 0.287235743, 0.231596932, 0.231596932, 0.287235743, 0.199144008, 0.187608997,
    0.231596932, 0.287235743, 0.199144008, 0.187608997, 0.187608997, 0.199144008, 0.287235743, 0.231596932,
    0.140692901, 0.231596932, 0.187608997, 0.105311817, 0.105311817, 0.187608997, 0.231596932, 0.140692901);

// Center of one probe cell in world space.
vec3 gi_probe_position(uint probe) {
    uint gx = max(gi.grid_dims.x, 1u);
    uint gy = max(gi.grid_dims.y, 1u);
    uint x = probe % gx;
    uint y = (probe / gx) % gy;
    uint z = probe / (gx * gy);
    return gi.grid_min.xyz + (vec3(float(x), float(y), float(z)) + vec3(0.5))
        * gi.grid_spacing.xyz;
}

#endif
