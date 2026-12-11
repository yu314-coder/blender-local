#include <metal_stdlib>
using namespace metal;

// The UV Editor's drawing: the checker, faces, edges and UV dots of a mesh in
// Edit Mode. The UVs are uploaded once per read; a pan, a zoom or a drag
// changes only the uniforms, and a drag's matrix is applied here.

struct UVCorner {
    packed_float2 uv;
    uint flags;
};

struct UVUniforms {
    float2 viewport;    // points
    float2 origin;      // the 0-1 square's top left, points
    float side;         // the square's side, points
    float width;        // a line's width or a dot's side, points
    uint mask;          // the flag that picks colorB
    uint hasPreview;
    float4 colorA;      // premultiplied
    float4 colorB;
    float4 m;           // a b c d of the drag's matrix
    float2 t;
    float2 pad;
};

struct UVOut {
    float4 position [[position]];
    float4 color;
};

static float2 uv_place(UVCorner c, constant UVUniforms &u) {
    float2 uv = c.uv;
    if (u.hasPreview != 0 && (c.flags & 1u) != 0) {
        uv = float2(u.m.x * uv.x + u.m.y * uv.y + u.t.x, u.m.z * uv.x + u.m.w * uv.y + u.t.y);
    }
    return u.origin + float2(uv.x, 1.0 - uv.y) * u.side;
}

static float4 uv_clip(float2 p, constant UVUniforms &u) {
    float2 n = p / u.viewport * 2.0 - 1.0;
    return float4(n.x, -n.y, 0.0, 1.0);
}

vertex UVOut uv_face_vertex(uint vid [[vertex_id]],
                            const device UVCorner *corners [[buffer(0)]],
                            constant UVUniforms &u [[buffer(1)]]) {
    UVCorner c = corners[vid];
    UVOut out;
    out.position = uv_clip(uv_place(c, u), u);
    out.color = (c.flags & u.mask) != 0 ? u.colorB : u.colorA;
    return out;
}

vertex UVOut uv_edge_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                            const device UVCorner *corners [[buffer(0)]],
                            constant UVUniforms &u [[buffer(1)]],
                            const device uint2 *edges [[buffer(2)]]) {
    uint2 e = edges[iid];
    float2 a = uv_place(corners[e.x], u), b = uv_place(corners[e.y], u);
    float2 d = b - a;
    float len = length(d);
    float2 along = len > 1e-6 ? d / len : float2(1.0, 0.0);
    float2 across = float2(-along.y, along.x) * (u.width * 0.5);
    // Two triangles: a-, a+, b-, b-, a+, b+.
    uint k = vid % 6;
    bool atB = (k == 2 || k == 3 || k == 5);
    bool plus = (k == 1 || k == 4 || k == 5);
    float2 p = (atB ? b : a) + (plus ? across : -across);
    UVOut out;
    out.position = uv_clip(p, u);
    out.color = u.colorA;
    return out;
}

vertex UVOut uv_dot_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                           const device UVCorner *corners [[buffer(0)]],
                           constant UVUniforms &u [[buffer(1)]],
                           const device uint *dots [[buffer(2)]]) {
    float2 centre = uv_place(corners[dots[iid]], u);
    uint k = vid % 6;
    float2 corner = float2((k == 1 || k == 4 || k == 5) ? 0.5 : -0.5, (k == 2 || k == 3 || k == 5) ? 0.5 : -0.5);
    UVOut out;
    out.position = uv_clip(centre + corner * u.width, u);
    out.color = u.colorA;
    return out;
}

fragment float4 uv_fragment(UVOut in [[stage_in]]) {
    return in.color;
}

struct UVBackOut {
    float4 position [[position]];
    float2 point;
};

vertex UVBackOut uv_back_vertex(uint vid [[vertex_id]], constant UVUniforms &u [[buffer(1)]]) {
    float2 n = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);
    UVBackOut out;
    out.position = float4(n, 0.0, 1.0);
    out.point = float2(n.x * 0.5 + 0.5, 0.5 - n.y * 0.5) * u.viewport;
    return out;
}

// The checker Blender shows with no image, and the square's outline.
fragment float4 uv_back_fragment(UVBackOut in [[stage_in]], constant UVUniforms &u [[buffer(1)]]) {
    float2 q = (in.point - u.origin) / u.side;
    float2 away = max(-q, q - 1.0) * u.side;      // points outside the square, negative inside
    float edge = max(away.x, away.y);
    float alpha = 0.0;
    if (edge < 0.0) {
        float2 cell = floor(q * 8.0);
        if (fmod(cell.x + cell.y, 2.0) < 0.5) { alpha = 0.035; }
    }
    float line = clamp(1.0 - abs(edge), 0.0, 1.0) * 0.25;
    alpha = alpha + line * (1.0 - alpha);
    return float4(alpha, alpha, alpha, alpha);
}
