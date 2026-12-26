#version 450

// Schwarzschild black hole, integrated per pixel in the orbital plane of the camera ray.
//
// Units: event horizon radius Rs = 1 (M = 1/2, c = G = 1). A null geodesic stays in the plane
// spanned by the camera position and the ray direction, so the Binet equation for u = 1/r,
//
//     u'' + u = 3 M u^2 = 1.5 u^2
//
// is enough: RK4 in the orbital angle phi is both more accurate and much cheaper than marching a
// 3D ray. The accretion disk is a thin, opaque zero-torque Shakura-Sunyaev ring between the ISCO
// (3 Rs for Schwarzschild) and 14 Rs by default, using the Newtonian F = (1 - sqrt(r_in/r)) / r^3
// profile (not the full
// relativistic Novikov-Thorne flux). Disk colour is a blackbody at the observed temperature, with
// the Keplerian Doppler factor and gravitational redshift at both the emitter and the camera;
// the observed bolometric intensity scales as the fourth power of that factor. Background stars
// and a faint Milky Way are sampled with the escaped ray direction, so they are lensed by the same
// geodesics (Einstein rings included).
//
// The PBR window path renders this into an RGBA16F scene and resolves it with ACES + bloom, so the
// values written here are scene-referred radiance, not display colours.

layout(location = 0) in vec2 v_uv;
layout(location = 0) out vec4 out_color;

layout(push_constant) uniform Push {
    // row 0: camera position, time
    // row 1: camera right, tan(fov_y / 2)
    // row 2: geodesic step budget, viewport width, height, aspect
    // row 3: disk inner radius, outer radius, peak temperature, gain
    // The camera looks at the hole, so forward = -normalize(position) and up = cross(right, forward).
    mat4 data;
} pc;

const int MAX_STEPS = 600;

float hash13(vec3 p3) {
    p3 = fract(p3 * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

float vnoise(vec3 p) {
    vec3 i = floor(p);
    vec3 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n000 = hash13(i + vec3(0.0, 0.0, 0.0));
    float n100 = hash13(i + vec3(1.0, 0.0, 0.0));
    float n010 = hash13(i + vec3(0.0, 1.0, 0.0));
    float n110 = hash13(i + vec3(1.0, 1.0, 0.0));
    float n001 = hash13(i + vec3(0.0, 0.0, 1.0));
    float n101 = hash13(i + vec3(1.0, 0.0, 1.0));
    float n011 = hash13(i + vec3(0.0, 1.0, 1.0));
    float n111 = hash13(i + vec3(1.0, 1.0, 1.0));
    float nx00 = mix(n000, n100, f.x);
    float nx10 = mix(n010, n110, f.x);
    float nx01 = mix(n001, n101, f.x);
    float nx11 = mix(n011, n111, f.x);
    float nxy0 = mix(nx00, nx10, f.y);
    float nxy1 = mix(nx01, nx11, f.y);
    return mix(nxy0, nxy1, f.z);
}

float fbm(vec3 p) {
    float sum = 0.0;
    float amplitude = 0.5;
    for (int i = 0; i < 4; ++i) {
        sum += amplitude * vnoise(p);
        p = p * 2.03 + vec3(11.7, 7.3, 5.1);
        amplitude *= 0.5;
    }
    return sum;
}

// Planckian locus approximation (Tanner Helland), clamped to the range it is accurate over.
vec3 blackbody(float kelvin) {
    float t = clamp(kelvin, 1000.0, 40000.0) / 100.0;
    float r;
    float g;
    float b;
    if (t <= 66.0) {
        r = 255.0;
        g = 99.4708025861 * log(t) - 161.1195681661;
        b = t <= 19.0 ? 0.0 : 138.5177312231 * log(t - 10.0) - 305.0447927307;
    } else {
        r = 329.698727446 * pow(t - 60.0, -0.1332047592);
        g = 288.1221695283 * pow(t - 60.0, -0.0755148492);
        b = 255.0;
    }
    return clamp(vec3(r, g, b) / 255.0, 0.0, 1.0);
}

// Cheap stellar colour ramp: cool orange through white to hot blue-white.
vec3 star_color(float t) {
    return mix(vec3(1.0, 0.58, 0.32), vec3(0.66, 0.79, 1.0), smoothstep(0.15, 0.9, t));
}

// Stars on a six-face cube grid. One candidate per cell, 3x3 cells per fragment so a star never
// disappears at a cell boundary; the magnitude distribution is steep, so a few stars carry the
// field and the rest stay faint.
vec3 stars(vec3 dir) {
    vec3 a = abs(dir);
    vec2 uv;
    float face;
    if (a.x >= a.y && a.x >= a.z) {
        uv = vec2(dir.z, dir.y) / a.x;
        face = dir.x > 0.0 ? 0.0 : 1.0;
    } else if (a.y >= a.z) {
        uv = vec2(dir.x, dir.z) / a.y;
        face = dir.y > 0.0 ? 2.0 : 3.0;
    } else {
        uv = vec2(dir.x, dir.y) / a.z;
        face = dir.z > 0.0 ? 4.0 : 5.0;
    }
    uv = uv * 0.5 + 0.5;
    const float grid = 84.0;
    vec2 g = uv * grid;
    vec2 cell = floor(g);
    vec2 f = fract(g);
    vec3 col = vec3(0.0);
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            vec2 c = cell + vec2(float(x), float(y));
            if (hash13(vec3(c, face * 19.0 + 1.0)) > 0.16) {
                continue;
            }
            float h2 = hash13(vec3(c + 13.1, face * 7.0 + 3.0));
            float h3 = hash13(vec3(c + 41.7, face * 11.0 + 8.0));
            vec2 d = vec2(float(x), float(y)) + vec2(h2, h3) - f;
            float mag = 0.02 + 5.0 * pow(hash13(vec3(c + 71.3, face * 5.0 + 2.0)), 12.0);
            const float sigma = 0.075;
            float psf = exp(-dot(d, d) / (2.0 * sigma * sigma));
            float temperature = 0.1 + 0.9 * hash13(vec3(c + 5.9, face * 3.0 + 6.0));
            col += star_color(temperature) * mag * psf;
        }
    }
    return col;
}

// A faint galactic band with dust lanes. Deliberately dark: the disk and lensed stars are the
// subject, the sky only has to read as a real night sky rather than a flat black.
vec3 milky_way(vec3 dir) {
    vec3 normal = normalize(vec3(0.32, 0.86, 0.4));
    float band = exp(-pow(dot(dir, normal) / 0.17, 2.0));
    float cloud = fbm(dir * 2.6 + 4.0);
    float dust = fbm(dir * 7.0 + 11.0);
    float lane = smoothstep(0.35, 0.65, dust);
    vec3 tint = mix(vec3(0.38, 0.46, 0.7), vec3(0.85, 0.72, 0.55),
                    smoothstep(0.3, 0.8, cloud));
    return tint * band * (0.012 + 0.045 * cloud) * (1.0 - 0.75 * lane);
}

vec3 sky(vec3 dir) {
    return milky_way(dir) + stars(dir) + vec3(0.0015, 0.002, 0.004);
}

// Emission from one crossing of the equatorial plane. p is the intersection point, ray_dir points
// along the photon's propagation (away from the camera), r = |p|, r_obs is the static camera radius.
vec3 disk(vec3 p, vec3 ray_dir, float r, float time, float gain, float inner, float outer,
          float t_peak, float r_obs) {
    // Zero-torque Shakura-Sunyaev flux, Newtonian: F(r) = (1 - sqrt(r_in/r)) / r^3. Its maximum is
    // at r = (49/36) r_in, where the bracket is exactly 1/7.
    float flux = max(1.0 - sqrt(inner / r), 0.0) / (r * r * r);
    float r_peak = (49.0 / 36.0) * inner;
    float flux_peak = (1.0 / 7.0) / (r_peak * r_peak * r_peak);
    float emit_temperature = t_peak * pow(flux / flux_peak, 0.25);

    // Differential rotation: the noise pattern shears with the Keplerian angular velocity, so the
    // inner disk visibly overtakes the outer disk.
    float phi = atan(p.z, p.x);
    float omega = sqrt(0.5 / (r * r * r));
    float angle = phi - omega * time * 6.0;
    vec3 q = vec3(cos(angle), sin(angle), log(r) * 1.2) * 9.0;
    float turbulence = fbm(q);
    float fine = fbm(q * 6.0 + 11.0);
    float density = 0.15 + 1.5 * turbulence + 0.35 * fine;
    float edge = smoothstep(inner, inner + 0.35, r) * (1.0 - smoothstep(outer - 2.0, outer, r));
    density *= edge;

    // Keplerian orbital speed measured by a static observer, and the photon's angle to it.
    float beta = sqrt(0.5 / max(r - 1.0, 0.51));
    float gamma = inversesqrt(max(1.0 - beta * beta, 0.05));
    vec3 velocity_dir = normalize(cross(vec3(0.0, 1.0, 0.0), p));
    float mu = dot(velocity_dir, -ray_dir);
    // Static-observer redshift at the emitter divided by the same factor at the camera. Omitting the
    // camera term is a 1.5% error at 33 Rs but a ~9.5% colour error at the 6 Rs zoom limit.
    float gravitational = sqrt(max(1.0 - 1.0 / r, 0.02)) /
                          sqrt(max(1.0 - 1.0 / r_obs, 0.02));
    float shift = clamp(gravitational / (gamma * max(1.0 - beta * mu, 0.05)), 0.08, 2.5);

    // The observed blackbody temperature and the beamed bolometric intensity (I ~ g^4 for a
    // optically thick surface). g < 1 on the receding side, > 1 on the approaching side.
    vec3 colour = blackbody(emit_temperature * shift);
    float intensity = (flux / flux_peak) * pow(shift, 4.0) * density * gain;
    return colour * intensity;
}

vec3 trace(vec3 ro, vec3 rd, float time, float gain, float step_budget, float inner, float outer,
           float t_peak) {
    float r0 = length(ro);
    vec3 e1 = ro / r0;

    // Radial rays are the degenerate case of the orbital-plane reduction: an inward ray ends on the
    // horizon and an outward one is a straight line. Everything else, including outward rays that
    // are still deflected by the hole, goes through the same Binet integration.
    vec3 e2_raw = rd - e1 * dot(rd, e1);
    float sin_alpha = length(e2_raw);
    if (sin_alpha < 1.0e-4) {
        return dot(rd, e1) < 0.0 ? vec3(0.0) : sky(rd);
    }
    vec3 e2 = e2_raw / sin_alpha;

    float u = 1.0 / r0;
    // The camera rays are directions in the static observer's local frame; the radial component is
    // stretched by sqrt(1 - 1/r_obs) when expressed in the coordinate direction used by Binet.
    float observer_radial = sqrt(max(1.0 - 1.0 / r0, 0.02));
    float du = -dot(rd, e1) * observer_radial / (r0 * sin_alpha);
    float phi = 0.0;
    vec3 prev_p = ro;
    float prev_y = ro.y;
    vec3 last_dir = rd;

    int budget = int(clamp(step_budget, 120.0, float(MAX_STEPS)));
    for (int step = 0; step < MAX_STEPS; ++step) {
        if (step >= budget) {
            break;
        }
        float r = 1.0 / max(u, 1.0e-6);
        float dphi = clamp(0.02 + 0.035 * (r - 1.0), 0.012, 0.09);

        // RK4 for u'' = -u + 1.5 u^2.
        float k1u = du;
        float k1d = -u + 1.5 * u * u;
        float u2 = u + 0.5 * dphi * k1u;
        float d2 = du + 0.5 * dphi * k1d;
        float k2u = d2;
        float k2d = -u2 + 1.5 * u2 * u2;
        float u3 = u + 0.5 * dphi * k2u;
        float d3 = du + 0.5 * dphi * k2d;
        float k3u = d3;
        float k3d = -u3 + 1.5 * u3 * u3;
        float u4 = u + dphi * k3u;
        float d4 = du + dphi * k3d;
        float k4u = d4;
        float k4d = -u4 + 1.5 * u4 * u4;
        float un = u + dphi / 6.0 * (k1u + 2.0 * k2u + 2.0 * k3u + k4u);
        float dun = du + dphi / 6.0 * (k1d + 2.0 * k2d + 2.0 * k3d + k4d);
        float phin = phi + dphi;

        float rn = 1.0 / max(un, 1.0e-5);
        vec3 p = rn * (cos(phin) * e1 + sin(phin) * e2);

        // First intersection with the opaque disk wins; crossings inside the ISCO pass through.
        // The comparisons are zero-safe; the camera also keeps a hair off the plane, so a fully
        // coplanar row cannot occur.
        bool crossed = (prev_y <= 0.0 && p.y > 0.0) || (prev_y >= 0.0 && p.y < 0.0);
        if (crossed && abs(prev_y - p.y) > 1.0e-6) {
            float s = clamp(prev_y / (prev_y - p.y), 0.0, 1.0);
            float uh = mix(u, un, s);
            if (uh > 0.0) {
                float rh = 1.0 / uh;
                if (rh > inner && rh < outer) {
                    float ph = mix(phi, phin, s);
                    vec3 hit = rh * (cos(ph) * e1 + sin(ph) * e2);
                    vec3 hit_dir = normalize(p - prev_p);
                    return disk(hit, hit_dir, rh, time, gain, inner, outer, t_peak, r0);
                }
            }
        }

        // The horizon is u >= 1 (r <= Rs), checked after the crossing so a disk element in front of
        // the horizon is not lost on the step that captures the ray.
        if (un >= 1.0) {
            return vec3(0.0);
        }
        vec3 dir = normalize(p - prev_p);
        if (rn > 90.0 && dun < 0.0) {
            return sky(dir);
        }
        last_dir = dir;
        prev_p = p;
        prev_y = p.y;
        u = un;
        du = dun;
        phi = phin;
    }

    // Near-critical rays can orbit many times; after the budget they are visually part of the
    // shadow. A ray that has already escaped but is still inside the sample radius uses its last
    // direction instead.
    float r_end = 1.0 / max(u, 1.0e-6);
    return r_end < 6.0 ? vec3(0.0) : sky(last_dir);
}

void main() {
    vec3 ro = pc.data[0].xyz;
    float time = pc.data[0].w;
    vec3 right = pc.data[1].xyz;
    float tan_half_fov = pc.data[1].w;
    float step_budget = pc.data[2].x;
    vec2 resolution = pc.data[2].yz;
    float aspect = pc.data[2].w;
    float inner = pc.data[3].x;
    float outer = pc.data[3].y;
    float t_peak = pc.data[3].z;
    float gain = pc.data[3].w;
    vec3 forward = normalize(-ro);
    vec3 up = cross(right, forward);

    vec2 ndc = v_uv * 2.0 - 1.0;
    vec3 rd = normalize(forward + right * (ndc.x * tan_half_fov * aspect) +
                        up * (ndc.y * tan_half_fov));

    // The photon ring and the shadow edge are sub-pixel features. Supersample only the thin annulus
    // where they live: four taps, a fraction of a percent of the frame, instead of a full 2x pass.
    vec3 colour;
    float impact = length(cross(ro, rd));
    if (resolution.x > 0.0 && impact > 2.0 && impact < 3.6) {
        vec2 offset = 2.0 / resolution * 0.25;
        vec2 taps[4] = vec2[](vec2(-offset.x, -offset.y), vec2(offset.x, -offset.y),
                              vec2(-offset.x, offset.y), vec2(offset.x, offset.y));
        colour = vec3(0.0);
        for (int i = 0; i < 4; ++i) {
            vec2 uv = ndc + taps[i];
            vec3 sample_rd = normalize(forward + right * (uv.x * tan_half_fov * aspect) +
                                       up * (uv.y * tan_half_fov));
            colour += trace(ro, sample_rd, time, gain, step_budget, inner, outer, t_peak);
        }
        colour *= 0.25;
    } else {
        colour = trace(ro, rd, time, gain, step_budget, inner, outer, t_peak);
    }
    // One least-significant-bit of noise keeps the very dark sky from banding after the 8-bit
    // swapchain encode; it is far below the bloom threshold.
    float dither = (hash13(vec3(gl_FragCoord.xy, time * 60.0)) - 0.5) / 255.0;
    out_color = vec4(max(colour + dither, 0.0), 1.0);
}
