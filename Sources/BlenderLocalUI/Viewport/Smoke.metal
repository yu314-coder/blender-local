#include <metal_stdlib>
using namespace metal;

// A gas Fluid domain's smoke: the domain's box, marched through its density.

struct SmokeUniforms {
    float4x4 viewProjection;
    float4x4 model;        // unit cube [0,1]^3 -> world
    float4x4 inverseModel; // world -> unit cube
    float4 eye;            // xyz: the camera; w: 1 orthographic
    float4 forward;        // xyz: the view direction (orthographic)
    float4 settings;       // x: thickness
};

struct SmokeOut {
    float4 position [[position]];
    float3 world;
};

vertex SmokeOut smoke_vertex(uint vid [[vertex_id]], const device packed_float3 *corners [[buffer(0)]],
                             constant SmokeUniforms &u [[buffer(1)]]) {
    SmokeOut out;
    float4 world = u.model * float4(float3(corners[vid]), 1.0);
    out.world = world.xyz;
    out.position = u.viewProjection * world;
    return out;
}

fragment float4 smoke_fragment(SmokeOut in [[stage_in]], constant SmokeUniforms &u [[buffer(1)]],
                               texture3d<float> density [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float3 direction = u.eye.w > 0.5 ? normalize(u.forward.xyz) : normalize(in.world - u.eye.xyz);
    // The ray in the box's own space, where the box is the unit cube.
    float3 start = (u.inverseModel * float4(in.world, 1.0)).xyz;
    float3 along = (u.inverseModel * float4(direction, 0.0)).xyz;
    float3 safe = float3(abs(along.x) > 1e-6 ? along.x : 1e-6, abs(along.y) > 1e-6 ? along.y : 1e-6,
                         abs(along.z) > 1e-6 ? along.z : 1e-6);
    float3 a = (float3(0.0) - start) / safe;
    float3 b = (float3(1.0) - start) / safe;
    float3 far3 = max(a, b);
    float reach = min(min(far3.x, far3.y), far3.z);   // world units to the far side
    if (reach <= 0.0) { discard_fragment(); }
    const int steps = 56;
    float stride = reach / float(steps);
    float clear = 1.0;
    for (int i = 0; i < steps; i++) {
        float3 p = start + along * (stride * (float(i) + 0.5));
        float d = density.sample(smooth, clamp(p, 0.0, 1.0)).r;
        clear *= exp(-d * u.settings.x * 9.0 * stride);
        if (clear < 0.01) { break; }
    }
    float alpha = 1.0 - clear;
    if (alpha < 0.004) { discard_fragment(); }
    float3 colour = float3(0.72);
    return float4(colour * alpha, alpha);
}

// The domain's box, as Blender's overlay outlines it.
fragment float4 smoke_box_fragment(SmokeOut in [[stage_in]], constant SmokeUniforms &u [[buffer(1)]]) {
    return float4(u.forward.xyz, 1.0);
}
