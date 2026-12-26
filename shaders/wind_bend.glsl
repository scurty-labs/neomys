// Height-weighted wind bend shared by the lit wind pipeline (neomys-examples/nature-scene/shaders/
// wind_foliage.vert) and the engine's sway shadow vertex stage (shaders/shadow_sway.vert). One
// implementation means a swaying leaf and its shadow cannot drift apart: both call wind_offset with the
// same world position, base height and time.
//
// The per-vertex phase comes from the world xz position, so a card flutters instead of moving as a rigid
// quad; a slow gust term modulates the amplitude, and two harmonics give the sway an irregular rhythm.
// `height` is 0 at the instance's base row and 1 at 1.2 m above it, so the roots stay planted (and the
// base of a blade casts its shadow exactly where the blade meets the ground).

vec3 wind_offset(vec3 world, float base_y, float seconds, out float height) {
    height = clamp((world.y - base_y) / 1.2, 0.0, 1.0);
    float phase = fract(sin(dot(world.xz, vec2(12.9898, 78.233))) * 43758.5453) * 6.2831853;
    float gust = 0.65 + 0.35 * sin(seconds * 0.35 + world.x * 0.025 + world.z * 0.019);
    float sway = sin(seconds * 1.65 + phase) + 0.45 * sin(seconds * 2.8 + phase * 1.7);
    float bend = height * height * 0.22 * gust;
    return vec3(sway * bend, -abs(sway) * bend * 0.12,
        cos(seconds * 1.1 + phase * 0.8) * bend * 0.65);
}
