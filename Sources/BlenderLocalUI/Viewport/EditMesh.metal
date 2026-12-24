#include <metal_stdlib>
using namespace metal;

// Edit Mode's overlay on a mesh (EditMeshPass.swift): the colour on the
// selected faces, the edges and the vertices, as Blender's overlay engine
// draws them (overlay_edit_mesh_*.glsl), and the wireframe of any object
// (overlay_wireframe_*.glsl). None of it is lit. It is mixed with what is
// behind it in linear light, as all of Blender's overlays are, and held a
// little nearer than the surface it lies on.

// `struct MeshIn` of Shaders.metal, the renderer's vertex buffer.
struct EditMeshIn {
    float3 position;
    float3 normal;
    float2 uv;
};

struct EditMeshUniforms {
    float4x4 viewProjection, model, normal;
    // Linear colour and alpha: of what is selected, of what is not, and of
    // the active element.
    float4 selected, plain, active;
    float4 eye;           // Where the view is from; in an orthographic one, w 0, which way.
    float4 screen;        // xy: the drawable, in pixels. z: half a line's width or a dot's
                          // diameter, in pixels. w: how much nearer, in clip depth.
    uint4  flags;         // x: what colours an edge. 0: `selected`, 1: its own byte,
                          // 2: the bytes of the vertices at its ends.
                          // A wireframe's (`wireEnd`, `wireColour`): x: 1 when an end is an
                          // entry of the index buffer. y: 1 when it is coloured by how its
                          // surface faces the view. z: MeshData.shadingDomain. w: 1 for its
                          // sides alone.
};

struct EditMeshOut {
    float4 position [[position]];
    float4 color;
    float  side [[center_no_perspective]];   // Pixels from the line's middle.
};

struct EditDotOut {
    float4 position [[position]];
    float  size [[point_size]];
    float4 color [[flat]];
};

// As `mesh_vertex` places it, so that the two agree to the last bit or so.
static float4 placed(uint v, const device EditMeshIn *verts, constant EditMeshUniforms &u)
{
    return u.viewProjection * (u.model * float4(verts[v].position, 1.0));
}

// Never less than a few steps of the depth buffer, far away or zoomed close in.
static float4 nearer(float4 p, constant EditMeshUniforms &u)
{
    p.z -= u.screen.w > 0.0 ? max(u.screen.w, 4e-7 * p.w) : 0.0;
    return p;
}

static EditMeshOut nothing()
{
    return { float4(0.0, 0.0, -1.0, 1.0), float4(0.0), 0.0 };
}

// Blender lays its overlays over the view by a plain power of 2.2, not by
// sRGB's own curve (OCIO_ProcessColor, gpu_shader_display_transform_frag.glsl):
// its background, 0x3D3D3D, comes out as 63.
static float3 toLinear(float3 c) { return pow(c, 2.2); }
static float3 toDisplay(float3 c) { return pow(c, 1.0 / 2.2); }

// `edges`: a byte an edge, 0 for one Blender does not have (a quad's
// diagonal), 1 plain, 2 selected, 3 active. `dots`: a byte a vertex, 0 plain,
// 1 selected, 2 active.
static float4 edgeColour(uint edge, uint v, const device uchar *edges, const device uchar *dots,
                         constant EditMeshUniforms &u)
{
    if (u.flags.x == 0) { return u.selected; }
    if (u.flags.x == 2) { return dots[v] != 0 ? u.selected : u.plain; }
    return edges[edge] == 1 ? u.plain : edges[edge] == 2 ? u.selected : u.active;
}

vertex EditMeshOut edit_face_vertex(uint vid [[vertex_id]],
                                    const device EditMeshIn *verts [[buffer(0)]],
                                    constant EditMeshUniforms &u [[buffer(1)]])
{
    return { nearer(placed(vid, verts, u), u), u.selected, 0.0 };
}

// Both ends of an edge, cut at the clip start: what is behind the eye has no
// place on screen. False when all of it is.
static bool placedEdge(uint first, uint second, const device EditMeshIn *verts, constant EditMeshUniforms &u,
                       thread float4 &a, thread float4 &b)
{
    a = placed(first, verts, u);
    b = placed(second, verts, u);
    if (a.z < 0.0 && b.z < 0.0) { return false; }
    if (a.z < 0.0) { a = mix(a, b, a.z / (a.z - b.z)); } else if (b.z < 0.0) { b = mix(b, a, b.z / (b.z - a.z)); }
    return true;
}

// An edge as two triangles, spread straight across or straight down, whichever
// is nearer to square to it, and half a pixel more for soft sides. Corners 0
// and 1 are at its first end, 2 and 3 at its second. No index buffer: a
// vertex's number says which edge it belongs to.
static uint cornerOf(uint vid)
{
    const uint corners[6] = { 0, 1, 2, 2, 1, 3 };
    return corners[vid % 6];
}

static float sideOf(uint corner, constant EditMeshUniforms &u)
{
    return (corner % 2 == 0 ? 1.0 : -1.0) * (u.screen.z + 0.5);
}

static float4 spread(float4 a, float4 b, uint corner, constant EditMeshUniforms &u)
{
    const float2 along = abs(a.xy / a.w - b.xy / b.w) * u.screen.xy;
    const float side = sideOf(corner, u);
    float4 p = corner < 2 ? a : b;
    p.xy += (along.x > along.y ? float2(0.0, side) : float2(side, 0.0)) * 2.0 / u.screen.xy * p.w;
    return nearer(p, u);
}

vertex EditMeshOut edit_edge_vertex(uint vid [[vertex_id]],
                                    const device EditMeshIn *verts [[buffer(0)]],
                                    constant EditMeshUniforms &u [[buffer(1)]],
                                    const device uint *ends [[buffer(2)]],
                                    const device uchar *edges [[buffer(3)]],
                                    const device uchar *dots [[buffer(4)]])
{
    const uint corner = cornerOf(vid), edge = vid / 6;
    float4 a, b;
    if (u.flags.x != 0 && edges[edge] == 0) { return nothing(); }
    if (!placedEdge(ends[2 * edge], ends[2 * edge + 1], verts, u, a, b)) { return nothing(); }
    return { spread(a, b, corner, u), edgeColour(edge, ends[2 * edge + corner / 2], edges, dots, u), sideOf(corner, u) };
}

// The GPU's own line, a pixel wide, for a mesh with so many edges that they
// lie side by side.
vertex EditMeshOut edit_line_vertex(uint vid [[vertex_id]],
                                    const device EditMeshIn *verts [[buffer(0)]],
                                    constant EditMeshUniforms &u [[buffer(1)]],
                                    const device uint *ends [[buffer(2)]],
                                    const device uchar *edges [[buffer(3)]],
                                    const device uchar *dots [[buffer(4)]])
{
    if (u.flags.x != 0 && edges[vid / 2] == 0) { return nothing(); }
    return { nearer(placed(ends[vid], verts, u), u), edgeColour(vid / 2, ends[vid], edges, dots, u), 0.0 };
}

// ---- the wireframe of an object that is not in Edit Mode
//
// As Blender's: each edge is a line a pixel wide that hides what is behind it,
// and beside it a pixel more, over what is there (overlay_antialiasing).

struct WireOut {
    float4 position [[position]];
    float4 color;
    float2 at [[center_no_perspective]];   // The nearest point of the line, in pixels.
    float2 across [[flat]];                // Square to the line.
};

// An end of an edge: its vertex, or in a mesh whose faces shade it the entry
// of the index buffer it is at in the first face along it (MeshData.faceEnds),
// and with the top bit set the vertex of an edge of no face.
static uint wireEnd(uint end, const device uint *corners, constant EditMeshUniforms &u)
{
    return u.flags.x == 0 ? end : (end >> 31) != 0 ? end & 0x7FFFFFFF : corners[end];
}

// The normal Blender shades that corner with (`shading_normal` of
// Shaders.metal), or none for an edge of no face.
static float3 wireNormal(uint end, const device uint *corners, const device uint *shading,
                         const device EditMeshIn *verts, constant EditMeshUniforms &u)
{
    if (u.flags.x == 0) { return verts[end].normal; }
    if ((end >> 31) != 0) { return float3(0.0); }
    if (u.flags.z == 0) { return verts[corners[end]].normal; }
    if (u.flags.z == 3) {
        const uint q = 4 * (end / 3);
        return cross(verts[shading[q]].position - verts[shading[q + 2]].position,
                     verts[shading[q + 1]].position - verts[shading[q + 3]].position);
    }
    const uint k = 3 * (u.flags.z == 1 ? end / 3 : end);
    return float3(as_type<float>(shading[k]), as_type<float>(shading[k + 1]), as_type<float>(shading[k + 2]));
}

// `selected` where the surface is seen edge-on or there is none, and up to
// 0.35 of the way to `plain` where it faces the view.
static float4 wireColour(uint end, const device uint *corners, const device uint *shading,
                         const device EditMeshIn *verts, constant EditMeshUniforms &u)
{
    if (u.flags.y == 0) { return u.selected; }
    const float3 normal = (u.normal * float4(wireNormal(end, corners, shading, verts, u), 0.0)).xyz;
    const float3 at = (u.model * float4(verts[wireEnd(end, corners, u)].position, 1.0)).xyz;
    const float size = length(normal);
    const float facing = size > 0.0 ? min(abs(dot(normal / size, normalize(u.eye.xyz - at * u.eye.w))), 1.0) : 0.0;
    return float4(toLinear(mix(toDisplay(u.selected.rgb), toDisplay(u.plain.rgb), 0.35 * facing)), 1.0);
}

static float2 inPixels(float4 p, constant EditMeshUniforms &u)
{
    return (float2(p.x, -p.y) / p.w * 0.5 + 0.5) * u.screen.xy;
}

// `corner` as in `spread`, or 0 and 2 for the ends of a line.
static WireOut wire(uint edge, uint corner, bool line, const device EditMeshIn *verts, constant EditMeshUniforms &u,
                    const device uint *ends, const device uint *shading, const device uint *corners)
{
    const uint first = ends[2 * edge], second = ends[2 * edge + 1];
    float4 a, b;
    if (!placedEdge(wireEnd(first, corners, u), wireEnd(second, corners, u), verts, u, a, b)) {
        return { float4(0.0, 0.0, -1.0, 1.0), float4(0.0), float2(0.0), float2(0.0) };
    }
    const float2 p = inPixels(a, u), q = inPixels(b, u), along = q - p;
    const float size = length(along);
    return { line ? nearer(corner < 2 ? a : b, u) : spread(a, b, corner, u),
             wireColour(corner < 2 ? first : second, corners, shading, verts, u),
             corner < 2 ? p : q, size > 0.0 ? float2(-along.y, along.x) / size : float2(0.0) };
}

vertex WireOut wire_line_vertex(uint vid [[vertex_id]],
                                const device EditMeshIn *verts [[buffer(0)]],
                                constant EditMeshUniforms &u [[buffer(1)]],
                                const device uint *ends [[buffer(2)]],
                                const device uint *shading [[buffer(5)]],
                                const device uint *corners [[buffer(6)]])
{
    return wire(vid / 2, vid % 2 * 2, true, verts, u, ends, shading, corners);
}

vertex WireOut wire_side_vertex(uint vid [[vertex_id]],
                                const device EditMeshIn *verts [[buffer(0)]],
                                constant EditMeshUniforms &u [[buffer(1)]],
                                const device uint *ends [[buffer(2)]],
                                const device uint *shading [[buffer(5)]],
                                const device uint *corners [[buffer(6)]])
{
    return wire(vid / 6, cornerOf(vid), false, verts, u, ends, shading, corners);
}

vertex EditDotOut edit_dot_vertex(uint vid [[vertex_id]],
                                  const device EditMeshIn *verts [[buffer(0)]],
                                  constant EditMeshUniforms &u [[buffer(1)]],
                                  const device uchar *dots [[buffer(4)]])
{
    const uchar state = dots[vid];
    float4 p = nearer(placed(vid, verts, u), u);
    // Of vertices in one place the active one is on top, then a selected one.
    p.z -= 5e-7 * float(state) * p.w;
    return { p, u.screen.z, state == 0 ? u.plain : state == 1 ? u.selected : u.active };
}

static float4 over(float4 behind, float3 color, float alpha)
{
    return float4(toDisplay(mix(toLinear(behind.rgb), color, alpha)), behind.a);
}

fragment float4 edit_face_fragment(EditMeshOut in [[stage_in]], float4 behind [[color(0)]])
{
    return over(behind, in.color.rgb, in.color.a);
}

// How much of a pixel a line covers whose middle is that far from it, in
// pixels (LINE_STEP, overlay_shader_shared.hh).
static float covered(float distance, constant EditMeshUniforms &u)
{
    return 1.0 - smoothstep(-0.0924, 1.0924, distance - max(u.screen.z - 0.5, 0.0));
}

fragment float4 edit_edge_fragment(EditMeshOut in [[stage_in]], float4 behind [[color(0)]],
                                   constant EditMeshUniforms &u [[buffer(1)]])
{
    return over(behind, in.color.rgb, in.color.a * covered(abs(in.side), u));
}

fragment float4 wire_fragment(WireOut in [[stage_in]], float4 behind [[color(0)]],
                              constant EditMeshUniforms &u [[buffer(1)]])
{
    const float2 off = in.position.xy - in.at;
    // The sides go over the lines, and the line has its own pixels already.
    if (u.flags.w != 0 && max(abs(off.x), abs(off.y)) <= 0.5) { discard_fragment(); }
    return over(behind, in.color.rgb, covered(abs(dot(off, in.across)), u));
}

fragment float4 edit_dot_fragment(EditDotOut in [[stage_in]], float2 at [[point_coord]], float4 behind [[color(0)]])
{
    const float2 off = at - 0.5;
    if (dot(off, off) > 0.25) { discard_fragment(); }
    return over(behind, in.color.rgb, in.color.a);
}
