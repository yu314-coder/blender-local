#include <metal_stdlib>
using namespace metal;

// Viewport Shading ▸ Rendered: Blender's picture of the view, drawn over the
// whole 3D View before the app's overlays (RenderedPass.swift).

struct RenderedOut {
    float4 position [[position]];
    float2 uv;
};

// One triangle that covers the view. Blender's picture has its bottom row
// first, and a texture's first row is v = 0, so the bottom of the view
// (clip y = -1) reads v = 0.
vertex RenderedOut rendered_vertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    RenderedOut out;
    out.position = float4(p * 2.0 - 1.0, 0.5, 1.0);
    out.uv = p;
    return out;
}

fragment float4 rendered_fragment(RenderedOut in [[stage_in]],
                                  texture2d<float> picture [[texture(0)]],
                                  sampler s [[sampler(0)]]) {
    return float4(picture.sample(s, in.uv).rgb, 1.0);
}
