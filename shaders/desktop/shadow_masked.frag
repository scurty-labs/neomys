#version 450

// Depth-only alpha test for shadow casters whose texture carves their silhouette (leaf cards, grass,
// flowers). Fragments below the cutoff are dropped, so the caster writes the shape of its opaque
// texels instead of its full quads.
layout(location = 0) in vec2 v_uv;

layout(set = 0, binding = 0) uniform sampler2D u_texture;

layout(push_constant) uniform Push {
    mat4 view_projection;
    float cutoff;
} pc;

void main() {
    if (texture(u_texture, v_uv).a < pc.cutoff) {
        discard;
    }
}
