#version 450

// Scene resolve: post effects, exposure, ACES and sRGB encoding in one pass.
//
// The PBR window path already samples the HDR scene texture here, so the post
// chain runs as extra taps on that same sampler and writes the swapchain. No
// intermediate image and no second full-resolution pass: the effect is still a
// real operation on the rendered frame, gated by strength so an idle frame
// costs a single fetch.
layout(set = 0, binding = 0) uniform sampler2D u_scene;
// Kept for layout compatibility; the PBR shader applies screen-space AO to the IBL term.
// White on the PBR path (the PBR shader applies screen AO to IBL); the HDR non-PBR path
// multiplies it here.
layout(set = 0, binding = 1) uniform sampler2D u_ao;
layout(push_constant) uniform Push {
    float ev100;
    float bloom;       // bloom strength, 0 disables
    float radial;      // radial blur strength toward the centre, 0 disables
    float distort;     // shockwave displacement, 0 disables
    vec2  center;      // blast centre in uv
    float ring_radius; // uv, x measured in aspect-corrected units
    float ring_width;  // uv
    float threshold;    // bloom bright-pass threshold
    float screen_width; // output width in pixels (two scalars keep the block 44 bytes)
    float screen_height;
} pc;

layout(location = 0) out vec4 out_color;

vec3 aces(vec3 value) {
    vec3 x = max(value, vec3(0.0));
    return clamp(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
}

vec3 srgb_encode(vec3 value) {
    vec3 low = value * 12.92;
    vec3 high = 1.055 * pow(max(value, vec3(0.0)), vec3(1.0 / 2.4)) - 0.055;
    return mix(low, high, greaterThan(value, vec3(0.0031308)));
}

vec2 clamp_uv(vec2 uv) {
    return clamp(uv, vec2(0.0), vec2(1.0));
}

void main() {
    vec2 size = vec2(pc.screen_width, pc.screen_height);
    if (size.x <= 0.0 || size.y <= 0.0) {
        size = vec2(textureSize(u_scene, 0));
    }
    vec2 texel = 1.0 / size;
    float aspect = size.x / size.y;
    vec2 uv = gl_FragCoord.xy * texel;

    // Bloom and radial taps start from the displaced frame so the halo follows
    // the wave the distortion is bending instead of lagging behind it.
    vec2 base_uv = uv;
    vec3 hdr;
    if (pc.distort > 0.0) {
        // A band of displacement centred on the wave front. Everything inside
        // and outside the band is untouched, so the frame does not swim.
        vec2 d = uv - pc.center;
        d.x *= aspect;
        float dist = length(d);
        // smoothstep with two equal edges is undefined in GLSL, so a zero-width
        // band (a legal caller value) must collapse to a hard edge, not a NaN.
        float half_width = max(pc.ring_width, 1e-4);
        float band = smoothstep(pc.ring_radius - half_width, pc.ring_radius, dist)
            - smoothstep(pc.ring_radius, pc.ring_radius + half_width, dist);
        vec2 dir = dist > 1e-5 ? d / dist : vec2(0.0);
        dir.x /= aspect;
        // A shock is a thin, strongly bent shell, not a wide lens: a broad band
        // at this displacement turns the whole frame into a glass bubble.
        // One fetch, not a per-channel split: the split read as a colour
        // fringe on the planet's limb rather than as a shockwave.
        vec2 warped = uv - dir * band * pc.distort * 0.032;
        hdr = texture(u_scene, clamp_uv(warped)).rgb;
        base_uv = warped;
    } else {
        hdr = texture(u_scene, clamp_uv(uv)).rgb;
    }

    // The PBR path binds a white AO image because its fragment shader applies screen AO to the IBL
    // term. The HDR path without PBR multiplies the AO image here, as before the IBL split.
    hdr *= texture(u_ao, uv).r;

    if (pc.radial > 0.0) {
        // Smear along the line back to the blast: the frame drags toward it.
        vec2 to_center = pc.center - uv;
        vec3 blur = vec3(0.0);
        float wsum = 0.0;
        for (int i = 0; i < 6; ++i) {
            float t = float(i) / 5.0;
            float w = 1.0 - t * 0.65;
            blur += texture(u_scene, clamp_uv(base_uv + to_center * t * pc.radial * 0.12)).rgb * w;
            wsum += w;
        }
        blur /= wsum;
        hdr = mix(hdr, blur, clamp(pc.radial, 0.0, 1.0) * 0.8);
    }

    if (pc.bloom > 0.0) {
        // Three rings of six taps: a wide halo at 1/4 resolution would be
        // cheaper, but this keeps one pass and still reads as light bleed.
        vec3 bloom = vec3(0.0);
        float wsum = 0.0;
        for (int ring = 1; ring <= 3; ++ring) {
            float radius = float(ring) * 7.0;
            float w = 1.0 / float(ring);
            for (int i = 0; i < 6; ++i) {
                float a = float(i) * 1.0472 + float(ring) * 0.7;
                vec2 o = vec2(cos(a), sin(a)) * radius * texel;
                vec3 s = texture(u_scene, clamp_uv(base_uv + o)).rgb;
                // Measured in stops above the threshold, so the strength means
                // the same thing whether the scene holds 1.0 units or 40.
                bloom += max(s - vec3(pc.threshold), vec3(0.0)) / max(pc.threshold, 1e-3) * w;
            }
            wsum += w * 6.0;
        }
        bloom /= wsum;
        hdr += bloom * pc.bloom;
    }

    // Keep the 1.2 factor in sync with scene_tint() in draw.v: the game authors
    // light in display units, so the resolve has to divide out exactly this.
    float exposure = 1.0 / (1.2 * exp2(pc.ev100));
    out_color = vec4(srgb_encode(aces(hdr * exposure)), 1.0);
}
