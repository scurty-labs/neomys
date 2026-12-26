#version 450

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;

layout(set = 0, binding = 0) uniform sampler2D u_texture;
// The opaque scene depth from the scene pass, in shader-read layout. The soft particle pass has no
// depth attachment of its own; it compares against this image instead.
layout(set = 1, binding = 0) uniform sampler2D u_depth;

layout(push_constant) uniform Push {
    // The same row-major mvp the vertex stage reads. The fragment stage only uses params.
    mat4 mvp;
    // x: near plane, y: far plane, z: soft distance in world units, w: unused.
    vec4 params;
} pc;

layout(location = 0) out vec4 out_color;

// linear_depth turns a Vulkan [0, 1] perspective depth into a negative view-space z. The scene and
// particle depths use the same projection, so their difference is a world distance.
float linear_depth(float d) {
    float n = pc.params.x;
    float f = pc.params.y;
    return -(n * f) / max(f - d * (f - n), 0.000001);
}

void main() {
    vec4 c = v_color * texture(u_texture, v_uv);
    if (c.a <= 0.0) {
        discard;
    }
    float scene_d = texelFetch(u_depth, ivec2(gl_FragCoord.xy), 0).r;
    // Positive when the particle is in front of the opaque geometry. A particle that is behind it
    // fades out; one within the soft distance fades in over that distance.
    float gap = linear_depth(gl_FragCoord.z) - linear_depth(scene_d);
    	float fade = clamp(gap / max(pc.params.z, 0.000001), 0.0, 1.0);
	// The blend state multiplies the source colour by alpha, so scale alpha only. Scaling both
	// would apply the fade twice and darken the card as well as soften it.
	out_color = vec4(c.rgb, c.a * fade);
}
