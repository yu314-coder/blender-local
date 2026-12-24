#include <metal_stdlib>
using namespace metal;

// The 3D View's grid and axis lines (ViewportGrid.swift).
//
// No vertex buffer: a vertex's number says which line it belongs to. Three
// sizes of grid are drawn at once, each about ten times the one before; the
// finest fades out as the view moves away and the next takes its place, so
// the grid never jumps. A line is a ribbon of a set width on screen, as the
// other overlay lines are (ObjectOverlays.metal), with soft edges in a view
// at an angle and one hard pixel in a straight one, as Blender draws them.
//
// In perspective the grid is drawn four times, an instance a turn, each
// fainter and a little nearer than the next, so that a line fades away where
// it goes behind a surface, and shows faintly on one that lies on the ground.

struct ViewportGridUniforms {
    float4x4 viewProjection;
    // Linear colour and alpha.
    float4 line, emphasis, axisX, axisY, axisZ;
    float4 eye;        // xyz: the eye. w: the clip end.
    float4 back;       // xyz: from what is looked at toward the eye. w: 1 in perspective.
    float4 place;      // xy: the grid's centre on its plane. zw: how far its lines may reach from it.
    float4 scale;      // x: the grid's level. y: a pixel's size in the scene (orthographic).
                       // z: pixels per point. w: the clip start.
    float4 axisCentre; // xyz: what the axis lines are centred on and fade away from.
    float4 viewport;   // xy: the drawable, in pixels.
    float4 steps[2];   // The eight distances between lines, finest first.
    uint4  flags;      // x: lines a direction, a level. y: the plane, 0 XY, 1 XZ, 2 YZ.
                       // z: the axis lines shown, X 1, Y 2, Z 4. w: 1 in a straight view.
};

struct ViewportGridOut {
    float4 position [[position]];
    float3 world;
    float2 reach;                                   // -1 to 1 along the line and across the level's lines.
    float  side [[center_no_perspective]];          // Pixels from the line's middle.
    float4 color [[flat]];
    float  plane [[flat]];                          // 1 for a line on the ground.
    uint   turn [[flat]];                           // 3, the nearest and faintest, to 0.
};

constant uint gridLevels = 3;
constant uint gridStepCount = 8;
constant uint gridTurns = 4;                        // In perspective; one in any other view.

static float gridStep(constant ViewportGridUniforms &u, int level)
{
    uint i = uint(clamp(level, 0, int(gridStepCount) - 1));
    return u.steps[i / 4][i % 4];
}

static float3 onPlane(float2 p, uint plane)
{
    if (plane == 1) { return float3(p.x, 0.0, p.y); }
    if (plane == 2) { return float3(0.0, p.x, p.y); }
    return float3(p.x, p.y, 0.0);
}

vertex ViewportGridOut viewport_grid_vertex(uint vid [[vertex_id]],
                                            uint instance [[instance_id]],
                                            constant ViewportGridUniforms &u [[buffer(0)]])
{
    ViewportGridOut out;
    out.position = float4(0.0, 0.0, -1.0, 1.0);     // Outside, until the line is known to be drawn.
    out.world = float3(0.0); out.reach = float2(0.0); out.side = 0.0;
    out.color = float4(0.0); out.plane = 0.0;

    const bool perspective = u.back.w > 0.5, straight = u.flags.w == 1;
    // The nearest first: where a turn shows, all before it do.
    out.turn = perspective ? gridTurns - 1 - instance : 0;
    const uint count = u.flags.x, half_ = count / 2, corner = vid % 6;
    uint line = vid / 6;
    // 0, 1 at the line's start and 4 at its other end's near side; the
    // ribbon's corners in ObjectOverlayPass's order.
    const bool atEnd = corner == 2 || corner == 4 || corner == 5;
    const float edge = (corner == 1 || corner == 2 || corner == 4) ? 1.0 : -1.0;

    // A straight view draws from the level's own size; any other from one below.
    const int base = int(u.scale.x) - (straight ? 0 : 1);
    const float fraction = fract(u.scale.x);
    float3 a, b;
    float2 reachA, reachB;
    float alpha, stepSize;
    uint size = gridLevels - 1;                     // An axis goes with the largest level.

    if (line < 3) {
        // An axis, all the way across the largest level.
        if ((u.flags.z & (1u << line)) == 0) { return out; }
        stepSize = gridStep(u, base + int(gridLevels) - 1);
        const float limit = line == 0 ? u.place.z : (line == 1 ? (u.flags.y == 2 ? u.place.z : u.place.w)
                                                               : (u.flags.y == 0 ? u.place.z : u.place.w));
        const float length_ = min(stepSize * float(half_), limit);
        a = float3(0.0); b = float3(0.0);
        a[line] = u.axisCentre[line] - length_;
        b[line] = u.axisCentre[line] + length_;
        reachA = float2(-1.0, 0.0); reachB = float2(1.0, 0.0);
        alpha = 1.0;
        out.color = line == 0 ? u.axisX : (line == 1 ? u.axisY : u.axisZ);
        out.plane = line == 2 ? 0.0 : 1.0;
    } else {
        line -= 3;
        const uint axis = line % 2;
        line /= 2;
        const uint level = gridLevels - 1 - line / count;      // The largest first.
        size = level;
        const int index = clamp(base + int(level), 0, int(gridStepCount) - 1);
        stepSize = gridStep(u, index);
        const float number = float(line % count) - float(half_);
        const float across = (round(u.place[1 - axis] / stepSize) + number) * stepSize;

        // Under the next level's line at the same place: that one is drawn.
        if (level < gridLevels - 1 && index < int(gridStepCount) - 1) {
            float n = abs(across) / gridStep(u, index + 1);
            if (abs(n - floor(n)) <= 1e-4) { return out; }
        }
        const float limitAlong = axis == 0 ? u.place.z : u.place.w;
        const float limitAcross = axis == 0 ? u.place.w : u.place.z;
        if (abs(across - u.place[1 - axis]) > limitAcross) { return out; }
        const float length_ = min(stepSize * float(half_), limitAlong);
        float2 pa, pb;
        pa[axis] = u.place[axis] - length_; pb[axis] = u.place[axis] + length_;
        pa[1 - axis] = across; pb[1 - axis] = across;
        a = onPlane(pa, u.flags.y); b = onPlane(pb, u.flags.y);
        reachA[axis] = -1.0; reachB[axis] = 1.0;       // The ends it is cut to.
        reachA[1 - axis] = number / float(half_); reachB[1 - axis] = reachA[1 - axis];

        // Under an axis line that is drawn.
        if (abs(across) <= 2e-7) {
            uint world = u.flags.y == 0 ? axis : (u.flags.y == 1 ? axis * 2 : axis + 1);
            if ((u.flags.z & (1u << world)) != 0) { return out; }
        }
        alpha = saturate(float(level) + 1.0 - fraction);
        out.color = mix(u.line, u.emphasis, saturate(float(level) - fraction));
        out.plane = u.flags.y == 0 ? 1.0 : 0.0;
    }
    if (!perspective) {
        // Lines closer together than a few pixels fade away.
        alpha *= 1.0 - smoothstep(stepSize * 0.015625, stepSize * 0.25, u.scale.y);
    }
    if (alpha <= 0.0) { return out; }
    out.color.a *= alpha;

    // On screen, cut at the clip start, and spread sideways.
    float4 ca = u.viewProjection * float4(a, 1.0), cb = u.viewProjection * float4(b, 1.0);
    if (perspective) {
        const float nearW = u.scale.w;
        if (ca.w < nearW && cb.w < nearW) { return out; }
        if (ca.w < nearW) {
            float t = (nearW - ca.w) / (cb.w - ca.w);
            ca = mix(ca, cb, t); a = mix(a, b, t); reachA = mix(reachA, reachB, t);
        } else if (cb.w < nearW) {
            float t = (nearW - cb.w) / (ca.w - cb.w);
            cb = mix(cb, ca, t); b = mix(b, a, t); reachB = mix(reachB, reachA, t);
        }
    }
    const float2 halfViewport = u.viewport.xy * 0.5;
    const float2 sa = ca.xy / ca.w * halfViewport, sb = cb.xy / cb.w * halfViewport;
    const float2 d = sb - sa;
    const float len = length(d);
    const float2 normal = len > 1e-6 ? float2(-d.y, d.x) / len : float2(0.0, 1.0);
    const float width = straight ? 0.5 : max(u.scale.z, 1.0) * 0.5 + 0.6;
    float4 clip = atEnd ? cb : ca;
    clip.xy += normal * width * edge / halfViewport * clip.w;
    if (straight) {
        clip.z = 0.999999 * clip.w;                 // Behind everything.
    } else if (perspective) {
        // From 1.25 % of the way to it behind the ground to 1 % in front,
        // which Blender's offsets come to at its own clip start.
        const float nearer = float(out.turn * gridLevels + size) / float(gridTurns * gridLevels);
        clip.z += mix(0.0125, -0.01, nearer) * u.scale.w * u.eye.w / (u.eye.w - u.scale.w);
    } else {
        // Behind a surface that lies on the ground. Blender's flickers there.
        clip.z += 3e-7 * clip.w;
    }
    out.position = clip;
    out.world = atEnd ? b : a;
    out.reach = atEnd ? reachB : reachA;
    out.side = width * edge;
    return out;
}

static float3 toLinear(float3 c)
{
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

static float3 toDisplay(float3 c)
{
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}

// Blender mixes its overlays with what is behind them in linear light. The
// view's own pixels are display values, so the mixing is done here, from the
// pixel already there.
fragment float4 viewport_grid_fragment(ViewportGridOut in [[stage_in]],
                                       float4 behind [[color(0)]],
                                       constant ViewportGridUniforms &u [[buffer(0)]])
{
    float alpha = in.color.a;
    const bool perspective = u.back.w > 0.5, straight = u.flags.w == 1;
    if (perspective) {
        // Toward the ends of the level's lines, at a flat angle to the
        // ground, and toward the clip end.
        alpha *= 1.0 - min(1.0, length(in.reach));
        const float3 toEye = u.eye.xyz - in.world;
        const float distance_ = length(toEye);
        if (in.plane > 0.5) {
            const float flat_ = 1.0 - abs(toEye.z / distance_);
            alpha *= 1.0 - flat_ * flat_ * flat_;
        }
        alpha *= 1.0 - smoothstep(0.0, 0.5 * u.eye.w, distance_ - 0.5 * u.eye.w);
    } else {
        const float fade = 1.0 - min(1.0, dot(in.reach, in.reach));
        alpha *= fade * fade;
        if (u.flags.y == 0) {
            const float flat_ = 1.0 - abs(u.back.z);
            alpha *= 1.0 - flat_ * flat_ * flat_;
        }
    }
    // Blender breaks its faintest lines into dashes; here they are as faint
    // as those dashes are on average, without the breaks.
    float covered = min(1.0, alpha * 10.0);
    if (!straight) {
        // Soft edges: Blender's line filter.
        const float inner = max(u.scale.z, 1.0) * 0.5 - 0.5;
        covered *= 1.0 - smoothstep(-0.0924, 1.0924, abs(in.side) - inner);
    }
    // What this turn adds to the nearer ones. The line's edges are softened
    // once, over all of them.
    float through = 1.0;
    for (uint n = perspective ? gridTurns - 1 : 0; n > in.turn; n--) { through *= 1.0 - alpha / float(1u << n); }
    const float after = through * (1.0 - alpha / float(1u << in.turn));
    alpha = 1.0 - (1.0 - covered * (1.0 - after)) / (1.0 - covered * (1.0 - through));
    if (alpha <= 0.0) { discard_fragment(); }
    return float4(toDisplay(mix(toLinear(behind.rgb), in.color.rgb, alpha)), behind.a);
}
