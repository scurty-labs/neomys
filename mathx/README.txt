mathx — the math used by Neomys and Shrew
=========================================

Small value types that behave like numbers. Everything is 32-bit, copies like a number, and
allocates nothing. Angles are radians. 3D is right-handed with y up; 2D is y down.

mathx is a submodule of Neomys:

    import math
    import neomys.mathx

    view := mathx.mat4_look_at(eye, target, up)
    vp   := mathx.mat4_mul(mathx.mat4_perspective(fov, aspect, near, far), view)

    p := mathx.vec2(3, 4)
    println(p.length())                 // 5
    println(mathx.quat_from_axis_angle(mathx.vec3(0, 1, 0), f32(math.pi) / 2))

What is in the module:

    mathx.v      Mat4, Camera, mat4_* helpers, mat4_mul_vec4, vec3_sub, vec3_cross, vec3_dot
                 and vec3_normalize
    vec2.v       Vec2, arithmetic, dot/cross, length, normalize, rotate, lerp
    vec3.v       Vec3, arithmetic, dot/cross, length, normalize, lerp
    vec4.v       Vec4, arithmetic, dot, length, normalize, lerp
    quat.v       Quat: axis-angle, multiply, rotate, normalize, to_mat4
    rect.v       Rect: size and centre constructors, width, height, centre, is_empty
    transform.v  Transform3D: position/rotation/scale with matrix
    curve.v      fixed-size scalar and color keyframe curves
    rand.v       seeded SplitMix64: float range, next_u32, chance and shuffle

Scalar helpers come from the V standard library `math` module: use `math.clip`, `math.mix`,
`math.exp_decay` and `math.angle_diff`.

Neomys imports `neomys.mathx` and re-exports `Mat4`, `Camera` and the `mat4_*` constructors, so
`neomys.Mat4` and `mathx.Mat4` are the same type and either spelling works in either API.

Conventions: `mat4_mul(a, b)` applies b first, then a; translation lives in the last column of the
first three rows; `mat4_perspective` produces Vulkan clip space (y down, depth 0..1). `Rect` stores
min/max corners internally, so `rect_from_size(x, y, width, height)` is the top-left constructor.
