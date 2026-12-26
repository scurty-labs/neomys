#version 450

// Shared fragment stage of the SDF glow: world-space glows (glow.vert) and 2D glows (glow2d.vert)
// both land here, so the style options behave the same in the scene and on the HUD.
layout(location = 0) in vec2 v_local;
layout(location = 1) in vec4 v_tint;  // rgb colour, a intensity
layout(location = 2) in vec4 v_style; // x falloff, y softness, z core, w shape

layout(location = 0) out vec4 out_color;

// The solid silhouette occupies this fraction of the glow's radius; the rest is halo.
const float CORE_FRACTION = 0.45;

const int SHAPE_CIRCLE = 0;
const int SHAPE_SQUARE = 1;
const int SHAPE_DIAMOND = 2;

// Signed distance in quad-local units: the quad spans [-1, 1], so 0 is the silhouette, negative
// values are inside it and the rim of the quad is 1.
float glow_sdf(vec2 p, int shape) {
    if (shape == SHAPE_SQUARE) {
        return max(abs(p.x), abs(p.y)) - 1.0;
    }
    if (shape == SHAPE_DIAMOND) {
        return abs(p.x) + abs(p.y) - 1.0;
    }
    return length(p) - 1.0;
}

void main() {
    // The silhouette sits at CORE_FRACTION of the visible radius, so the halo always has room between
    // it and the quad's rim. Without that the shape would touch the quad edge and there would be no
    // halo band at all.
    float d = glow_sdf(v_local / CORE_FRACTION, int(v_style.w + 0.5)) * CORE_FRACTION;
    float rim = 1.0 - CORE_FRACTION;
    float falloff = max(v_style.x, 0.05);
    float softness = clamp(v_style.y, 0.0, 1.0);
    float core = clamp(v_style.z, 0.0, 1.0);
    // Outside the silhouette a halo decays towards the quad rim; the exponent is the falloff knob, so
    // a high value gives a tight bloom and a low value a wide haze. It is one at the silhouette, so
    // the core and the halo meet with no dark groove.
    float outward = clamp(d / rim, 0.0, 1.0);
    float x = 1.0 - outward;
#ifdef GLOW_MOBILE
    // Mobile falloff: squared decay blended toward cubic, so the usual 2..3 exponents need only two
    // multiplies instead of pow(). The profile stays continuous at the silhouette and the rim.
    float halo = x * x * mix(1.0, x, clamp(falloff - 2.0, 0.0, 1.0));
#else
    float halo = pow(x, falloff);
#endif
    // The core blends into the halo across `softness`. The blend is continuous at the silhouette,
    // so the profile never drops to zero inside the glow.
    float band = max(softness, 0.001) * CORE_FRACTION;
    float edge = smoothstep(-band, band, d);
    float alpha = clamp(mix(core, halo, edge), 0.0, 1.0);
    if (alpha <= 0.002) {
        discard;
    }
    // Additive: the pipeline adds this colour to the frame, so overlapping glows accumulate light.
    out_color = vec4(v_tint.rgb * v_tint.a * alpha, 1.0);
}
