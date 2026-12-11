#include <metal_stdlib>
using namespace metal;

// Solid-mode shading for the 3D viewport, matching what Blender's default
// "Studio" viewport shading looks like: a light grey surface lit by a three-way
// studio rig, an orange silhouette on the selection, and a fading floor grid.

struct Uniforms {
    float4x4 viewProjection;
    float4x4 model;
    float4x4 normalMatrix;
    float4    baseColor;
    float4    params;      // x = outline extrusion, y = camera distance
};

// ---------------------------------------------------------------- solid mesh

struct MeshIn {
    float3 position;
    float3 normal;
    float2 uv;
};

struct MeshOut {
    float4 position [[position]];
    float3 worldNormal;
    float3 worldPos;
    float2 uv;
};

vertex MeshOut mesh_vertex(uint vid [[vertex_id]],
                           const device MeshIn *verts [[buffer(0)]],
                           constant Uniforms &u [[buffer(1)]])
{
    MeshIn v = verts[vid];
    float4 world = u.model * float4(v.position, 1.0);

    MeshOut out;
    out.position    = u.viewProjection * world;
    out.worldNormal = normalize((u.normalMatrix * float4(v.normal, 0.0)).xyz);
    out.worldPos    = world.xyz;
    out.uv          = v.uv;
    return out;
}

// ------------------------------------------------- Blender's shading normals
//
// Blender's Solid view shades a flat face with its face's normal and a mesh
// with sharp edges or custom normals with each face corner's
// (`Mesh.normals_domain`, `corner_normals`); one normal per vertex cannot
// say either, since a cube's corner is in three faces. The vertex buffer stays
// one entry per Blender vertex — edit mode names vertices to Blender by that
// index — so these draw corner by corner, as texpaint_vertex does:
// `vertex_id` is an entry of the mesh's index buffer, bound at 6, and the
// normal is the triangle's (domain 1) or the corner's (domain 2) from the
// buffer at 5 (MeshData.shadingNormals).

//
// Domain 3 is a flat mesh under a sculpt stroke: the buffer at 5 holds four
// vertices per triangle, the corners of its face, and the face's normal is
// worked out here as Blender works it out (normal_tri_v3, normal_quad_v3: the
// cross of the diagonals, a triangle's third corner given twice), so a
// stroke's chunk sends no normals at all.

static inline float3 shading_normal(uint corner, const device uint *shading, uint domain,
                                    const device MeshIn *verts, float3 fallback)
{
    if (domain == 3) {
        uint q = 4 * (corner / 3);
        float3 n = cross(float3(verts[shading[q]].position) - float3(verts[shading[q + 2]].position),
                         float3(verts[shading[q + 1]].position) - float3(verts[shading[q + 3]].position));
        float l = length(n);
        return l > 0.0 && !isinf(l) && !isnan(l) ? n / l : fallback;
    }
    uint k = 3 * (domain == 1 ? corner / 3 : corner);
    return float3(as_type<float>(shading[k]), as_type<float>(shading[k + 1]), as_type<float>(shading[k + 2]));
}

vertex MeshOut mesh_shaded_vertex(uint corner [[vertex_id]],
                                  const device MeshIn *verts [[buffer(0)]],
                                  constant Uniforms &u [[buffer(1)]],
                                  const device uint *shading [[buffer(5)]],
                                  const device uint *corners [[buffer(6)]],
                                  constant uint &domain [[buffer(7)]])
{
    MeshIn v = verts[corners[corner]];
    float4 world = u.model * float4(v.position, 1.0);
    MeshOut out;
    out.position    = u.viewProjection * world;
    out.worldNormal = normalize((u.normalMatrix * float4(shading_normal(corner, shading, domain, verts, v.normal), 0.0)).xyz);
    out.worldPos    = world.xyz;
    out.uv          = v.uv;
    return out;
}

// ------------------------------------------------- vertex-attribute display
//
// Vertex Paint and Weight Paint colour the surface per vertex, not per object,
// so they need their own pair: the same studio lighting, but with the base
// colour coming from a parallel buffer indexed by vertex rather than from the
// uniform. Keeping it separate leaves MeshVertex — and therefore every other
// pass — untouched.

struct AttributeOut {
    float4 position [[position]];
    float3 worldNormal;
    float4 colour;
    // The triangle the corner belongs to where the mesh is drawn corner by
    // corner, ~0 where it is drawn by its index buffer: for the GPUs with no
    // [[primitive_id]] (attribute_fragment_flat).
    uint triangle [[flat]];
};

vertex AttributeOut attribute_vertex(uint vid [[vertex_id]],
                                     const device MeshIn *verts [[buffer(0)]],
                                     constant Uniforms &u [[buffer(1)]],
                                     const device float4 *attr [[buffer(2)]])
{
    MeshIn v = verts[vid];
    AttributeOut out;
    out.position    = u.viewProjection * (u.model * float4(v.position, 1.0));
    out.worldNormal = normalize((u.normalMatrix * float4(v.normal, 0.0)).xyz);
    out.colour      = attr[vid];
    out.triangle    = 0xFFFFFFFFu;
    return out;
}

// The same, corner by corner, for a mesh Blender shades by its faces or
// corners (see mesh_shaded_vertex): the colour is still the vertex's.
vertex AttributeOut attribute_shaded_vertex(uint corner [[vertex_id]],
                                            const device MeshIn *verts [[buffer(0)]],
                                            constant Uniforms &u [[buffer(1)]],
                                            const device float4 *attr [[buffer(2)]],
                                            const device uint *shading [[buffer(5)]],
                                            const device uint *corners [[buffer(6)]],
                                            constant uint &domain [[buffer(7)]])
{
    uint vid = corners[corner];
    MeshIn v = verts[vid];
    AttributeOut out;
    out.position    = u.viewProjection * (u.model * float4(v.position, 1.0));
    out.worldNormal = normalize((u.normalMatrix * float4(shading_normal(corner, shading, domain, verts, v.normal), 0.0)).xyz);
    out.colour      = attr[vid];
    out.triangle    = corner / 3;
    return out;
}

// Every surface pass draws both sides of a face, as Blender's 3D View does by
// default (`show_backface_culling` is False on all five startup screens of
// desktop 5.2.1), and lights a back face with its normal turned towards the
// view, as Blender's workbench does (`workbench_normal_encode` flips the
// normal when the fragment is not front facing).
static float3 facing_normal(float3 worldNormal, bool front)
{
    float3 n = normalize(worldNormal);
    return front ? n : -n;
}

// Blender's Studio lighting is fixed to the view (Shading ▸ World Space
// Lighting is off by default): the key light stays at the viewer's upper left
// however the view is orbited. The rig's directions are view space — x right,
// y up, z towards the viewer — so the normal is turned into it, with the
// view's axes read back from the view-projection's rows. Lit in world space,
// the key came from behind the default view, and whatever faced the viewer —
// the side of a form being sculpted — was the darkest thing on screen.
static float3 view_normal(float3 n, float4x4 vp)
{
    float3 right = normalize(float3(vp[0][0], vp[1][0], vp[2][0]));
    float3 up    = normalize(float3(vp[0][1], vp[1][1], vp[2][1]));
    float3 back  = cross(right, up);
    return float3(dot(n, right), dot(n, up), dot(n, back));
}

static float3 workbench_studio(float3 base, float3 N);
static float3 srgb_from_linear(float3 c);

static float4 attribute_shade(AttributeOut in, bool front, uint triangle, constant Uniforms &u,
                              const device packed_float3 *tints);

fragment float4 attribute_fragment(AttributeOut in [[stage_in]],
                                   bool front [[front_facing]],
                                   uint triangle [[primitive_id]],
                                   constant Uniforms &u [[buffer(1)]],
                                   const device packed_float3 *tints [[buffer(3)]])
{
    return attribute_shade(in, front, triangle, u, tints);
}

// For a GPU with no [[primitive_id]] in a fragment function (before Apple's
// A14: every iPad with an A10, A12 or A13, which iPadOS 17 still runs on).
// A pipeline with attribute_fragment cannot be made there, and with one
// pipeline missing the 3D View had no renderer at all: black, with the
// Outliner still listing the scene (a user's mail, December 9). The triangle
// comes from the vertex function instead, which knows it where the mesh is
// drawn corner by corner; drawn by its index buffer, face sets go untinted.
fragment float4 attribute_fragment_flat(AttributeOut in [[stage_in]],
                                        bool front [[front_facing]],
                                        constant Uniforms &u [[buffer(1)]],
                                        const device packed_float3 *tints [[buffer(3)]])
{
    return attribute_shade(in, front, in.triangle, u, tints);
}

static float4 attribute_shade(AttributeOut in, bool front, uint triangle, constant Uniforms &u,
                              const device packed_float3 *tints)
{
    float3 n = view_normal(facing_normal(in.worldNormal, front), u.viewProjection);
    // Face sets: params.z says a colour per triangle is bound, which
    // multiplies the surface's as Blender's Face Sets overlay does, a whole
    // face at a time.
    if (u.params.z > 0.5 && triangle != 0xFFFFFFFFu) {
        in.colour.rgb *= float3(tints[triangle]);
    }
    // Sculpt Mode's mask and face sets are the surface's colour under
    // Blender's Solid lighting; params.w says Vertex or Weight Paint, which
    // keep the lighter shading below.
    if (u.params.w < 0.5) {
        return float4(srgb_from_linear(workbench_studio(in.colour.rgb, n)), 1.0);
    }
    const float3 keyDir  = normalize(float3(-0.35,  0.55,  0.75));
    const float3 fillDir = normalize(float3( 0.70, -0.30,  0.35));
    float key  = saturate(dot(n, keyDir));
    float fill = saturate(dot(n, fillDir));
    // Flatter than the solid pass on purpose: Blender's paint modes keep the
    // shading light so the attribute itself stays readable.
    float3 lit = in.colour.rgb * (0.55 + 0.50 * key) + float3(0.10) * fill * 0.4;
    return float4(saturate(lit), 1.0);
}

// Blender's Solid lighting, as its workbench engine computes it
// (workbench_world_light_lib.glsl, `get_world_lighting`) with the four lights
// a new 3D View has (Preferences ▸ Lights ▸ Studio Lights, "Default"; read
// from desktop 5.2.1: `preferences.system.solid_lights`, ambient 0), Specular
// Lighting on, the roughness 0.4 and metallic 0 a material's Viewport Display
// starts with. The lights are fixed to the view: x right, y up, z towards
// the viewer. The result is scene-linear and goes to the screen through the
// sRGB curve, as the workbench's does.
//
// It replaces a three-lobe stand-in, measured against desktop on the same
// cube from the same camera (raw pixels of both, 2026-12-03): a face turned
// up came out 190 where Blender draws 142, one turned right 85 (bluish)
// where Blender draws 59.
static float3 workbench_wrapped(float nl, float w)
{
    return float3(saturate((nl + w) / ((w + 1.0) * (w + 1.0))));
}

static float3 workbench_studio(float3 base, float3 N)
{
    const float3 dir[4] = { float3(-0.352546, 0.170931, -0.920051), float3(-0.408163, 0.346939, 0.844415),
                            float3( 0.521739, 0.826087,  0.212999), float3( 0.624519, -0.562067, -0.542269) };
    const float3 diff[4] = { float3(0.033103, 0.033103, 0.033103), float3(0.521083, 0.538226, 0.538226),
                             float3(0.038403, 0.034357, 0.049530), float3(0.090838, 0.082080, 0.072255) };
    const float3 spec[4] = { float3(0.266761, 0.266761, 0.266761), float3(0.599030, 0.599030, 0.599030),
                             float3(0.106102, 0.125981, 0.158523), float3(0.106535, 0.084771, 0.066080) };
    const float wrap[4] = { 0.526620, 0.0, 0.478261, 0.2 };
    const float roughness = 0.4;
    const float3 I = float3(0.0, 0.0, 1.0);
    float3 R = -reflect(I, N);
    float3 specular = float3(0.0), diffuse = float3(0.0);
    for (int i = 0; i < 4; i++) {
        float3 L = dir[i];
        float w = wrap[i];
        float nl = saturate(dot(L, N));
        float angle = saturate(dot(normalize(L + I), N));
        float gloss = (1.0 - roughness) * (1.0 - w);
        float shininess = exp2(10.0 * gloss + 1.0);
        float blinn = pow(angle, shininess) * nl * (shininess * 0.125 + 1.0);
        float env = workbench_wrapped(dot(L, R), mix(w, 1.0, roughness)).x;
        specular += mix(blinn, env, w * w) * spec[i];
        diffuse += workbench_wrapped(dot(L, N), w) * diff[i];
    }
    float nv = saturate(dot(N, I));
    float3 specularColour = mix(float3(0.05), float3(1.0), exp2(-8.35 * nv) * (1.0 - roughness));
    float energy = dot(specularColour, float3(0.33333));
    return diffuse * base * (1.0 - energy) + specular * specularColour;
}

static float3 srgb_from_linear(float3 c)
{
    c = max(c, float3(0.0));
    float3 low = c * 12.92;
    float3 high = 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055;
    return saturate(mix(low, high, step(float3(0.0031308), c)));
}

fragment float4 mesh_fragment(MeshOut in [[stage_in]],
                              bool front [[front_facing]],
                              constant Uniforms &u [[buffer(1)]])
{
    float3 n = view_normal(facing_normal(in.worldNormal, front), u.viewProjection);
    return float4(srgb_from_linear(workbench_studio(u.baseColor.rgb, n)), u.baseColor.a);
}

// ------------------------------------------------------------------ PBR
//
// Material Preview shades with a metallic/roughness workflow — the same inputs
// Blender's Principled BSDF takes — using Cook-Torrance GGX. There is no
// environment map, so the specular reflects the same three studio lights the
// solid pass uses rather than a real surrounding.

struct PBRUniforms {
    float4x4 viewProjection;
    float4x4 model;
    float4x4 normalMatrix;
    float4   baseColor;
    float4   emission;        // rgb = colour, a = strength
    float4   params;          // x metallic, y roughness, z ior, w camera dist
    float4   cameraPos;
};

static inline float distributionGGX(float3 n, float3 h, float roughness)
{
    float a = roughness * roughness;
    float a2 = a * a;
    float ndoth = max(dot(n, h), 0.0);
    float d = ndoth * ndoth * (a2 - 1.0) + 1.0;
    return a2 / max(3.14159265 * d * d, 1e-6);
}

static inline float geometrySmith(float3 n, float3 v, float3 l, float roughness)
{
    float r = roughness + 1.0;
    float k = (r * r) / 8.0;
    float ndotv = max(dot(n, v), 0.0);
    float ndotl = max(dot(n, l), 0.0);
    float gv = ndotv / (ndotv * (1.0 - k) + k);
    float gl = ndotl / (ndotl * (1.0 - k) + k);
    return gv * gl;
}

static inline float3 fresnelSchlick(float cosTheta, float3 f0)
{
    return f0 + (1.0 - f0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

vertex MeshOut pbr_vertex(uint vid [[vertex_id]],
                          const device MeshIn *verts [[buffer(0)]],
                          constant PBRUniforms &u [[buffer(1)]])
{
    MeshIn v = verts[vid];
    float4 world = u.model * float4(v.position, 1.0);
    MeshOut out;
    out.position    = u.viewProjection * world;
    out.worldNormal = normalize((u.normalMatrix * float4(v.normal, 0.0)).xyz);
    out.worldPos    = world.xyz;
    out.uv          = v.uv;
    return out;
}

// Material Preview corner by corner (see mesh_shaded_vertex).
vertex MeshOut pbr_shaded_vertex(uint corner [[vertex_id]],
                                 const device MeshIn *verts [[buffer(0)]],
                                 constant PBRUniforms &u [[buffer(1)]],
                                 const device uint *shading [[buffer(5)]],
                                 const device uint *corners [[buffer(6)]],
                                 constant uint &domain [[buffer(7)]])
{
    MeshIn v = verts[corners[corner]];
    float4 world = u.model * float4(v.position, 1.0);
    MeshOut out;
    out.position    = u.viewProjection * world;
    out.worldNormal = normalize((u.normalMatrix * float4(shading_normal(corner, shading, domain, verts, v.normal), 0.0)).xyz);
    out.worldPos    = world.xyz;
    out.uv          = v.uv;
    return out;
}

// A material's pattern (MaterialVolumes): a grid of colours over the object's
// Generated coordinates — its bounding box, 0 to 1 — sampled where the
// surface is. invSize.w is 1 when one is bound.
struct VolumeUniforms {
    float4x4 inverseModel;
    float4   boundsMin;
    float4   invSize;
};

fragment float4 pbr_fragment(MeshOut in [[stage_in]],
                             bool front [[front_facing]],
                             constant PBRUniforms &u [[buffer(1)]],
                             constant VolumeUniforms &vol [[buffer(2)]],
                             texture2d<float> albedoMap [[texture(0)]],
                             texture3d<float> albedoVolume [[texture(1)]],
                             sampler albedoSampler [[sampler(0)]])
{
    float3 n = facing_normal(in.worldNormal, front);
    float3 v = normalize(u.cameraPos.xyz - in.worldPos);

    float metallic  = clamp(u.params.x, 0.0, 1.0);
    float roughness = clamp(u.params.y, 0.045, 1.0);
    float3 albedo   = u.baseColor.rgb;

    // cameraPos.w flags a painted texture; it multiplies the base colour, the
    // way Blender wires an Image Texture into Base Color.
    if (u.cameraPos.w > 0.5 && !is_null_texture(albedoMap)) {
        albedo *= albedoMap.sample(albedoSampler, in.uv).rgb;
    }
    // The pattern replaces the socket's own value, as a link does.
    if (vol.invSize.w > 0.5 && !is_null_texture(albedoVolume)) {
        float3 local = (vol.inverseModel * float4(in.worldPos, 1.0)).xyz;
        float3 generated = (local - vol.boundsMin.xyz) * vol.invSize.xyz;
        albedo = albedoVolume.sample(albedoSampler, generated).rgb;
    }

    // Dielectric reflectance from IOR, as the Principled BSDF derives it.
    float ior = max(u.params.z, 1.0);
    float f0d = pow((ior - 1.0) / (ior + 1.0), 2.0);
    float3 f0 = mix(float3(f0d), albedo, metallic);

    // The studio rig the solid pass uses, so the two modes agree on lighting.
    const float3 dirs[3] = {
        normalize(float3(-0.35,  0.55,  0.75)),
        normalize(float3( 0.70, -0.30,  0.35)),
        normalize(float3( 0.10, -0.85, -0.45)),
    };
    const float3 colors[3] = {
        float3(1.00, 0.98, 0.95) * 3.0,
        float3(0.55, 0.62, 0.78) * 1.1,
        float3(0.70, 0.70, 0.75) * 0.8,
    };

    float3 lit = float3(0.0);
    for (int i = 0; i < 3; i++) {
        float3 l = dirs[i];
        float3 h = normalize(v + l);
        float ndotl = max(dot(n, l), 0.0);
        if (ndotl <= 0.0) continue;

        float  ndf = distributionGGX(n, h, roughness);
        float  g   = geometrySmith(n, v, l, roughness);
        float3 f   = fresnelSchlick(max(dot(h, v), 0.0), f0);

        float3 spec = (ndf * g * f) / max(4.0 * max(dot(n, v), 0.0) * ndotl, 1e-4);
        float3 kd = (1.0 - f) * (1.0 - metallic);
        lit += (kd * albedo / 3.14159265 + spec) * colors[i] * ndotl;
    }

    // A little ambient so unlit sides are not pure black, standing in for the
    // world lighting a render engine would provide.
    lit += albedo * (1.0 - metallic) * 0.06;
    lit += u.emission.rgb * u.emission.a;

    // Reinhard, then gamma, so bright speculars roll off instead of clipping.
    lit = lit / (lit + 1.0);
    return float4(pow(lit, 1.0 / 2.2), u.baseColor.a);
}

// ------------------------------------------------------------- outline pass
//
// Inverted-hull silhouette: push each vertex out along its normal and draw only
// back faces, so the flat colour survives exactly where the object's outline is.

vertex float4 outline_vertex(uint vid [[vertex_id]],
                             const device MeshIn *verts [[buffer(0)]],
                             constant Uniforms &u [[buffer(1)]])
{
    MeshIn v = verts[vid];
    float4 world = u.model * float4(v.position, 1.0);
    // Blender gives a wire or loose vertex at the object's origin the normal
    // (0,0,0) (measured in 5.2.1: the first vertex of a line from the origin,
    // the middle of a NURBS path). normalize(0) is NaN and NaN times a zero
    // extrusion is still NaN, so every wire, Wireframe shading and the
    // edit-mode wire lost each edge touching such a vertex while it stayed
    // tappable (tests/shaders measures it). Such a vertex is not extruded.
    float3 n = (u.normalMatrix * float4(v.normal, 0.0)).xyz;
    float lengthSquared = dot(n, n);
    if (u.params.x != 0.0 && lengthSquared > 1e-12) {
        // Scale the extrusion with camera distance so the outline keeps a
        // roughly constant on-screen width as the user dollies in and out.
        world.xyz += n * rsqrt(lengthSquared) * u.params.x * max(u.params.y, 0.5);
    }
    return u.viewProjection * world;
}

fragment float4 outline_fragment(constant Uniforms &u [[buffer(1)]])
{
    return u.baseColor;
}

// ------------------------------------------------------------- edit points
//
// Edit mode draws every vertex as a square dot, which is what makes a mesh
// look editable. Metal needs an explicit point size from the vertex stage.

struct PointOut {
    float4 position [[position]];
    float  size     [[point_size]];
    float4 color;
};

vertex PointOut point_vertex(uint vid [[vertex_id]],
                             const device MeshIn *verts [[buffer(0)]],
                             constant Uniforms &u [[buffer(1)]])
{
    MeshIn v = verts[vid];
    PointOut out;
    out.position = u.viewProjection * (u.model * float4(v.position, 1.0));
    // params.x carries the dot size in pixels.
    out.size  = u.params.x;
    out.color = u.baseColor;
    return out;
}

fragment float4 point_fragment(PointOut in [[stage_in]],
                               float2 coord [[point_coord]])
{
    return in.color;
}

// --------------------------------------------------------------- floor grid

struct GridIn {
    float3 position;
    float4 color;
};

struct GridOut {
    float4 position [[position]];
    float4 color;
    float3 worldPos;
};

vertex GridOut grid_vertex(uint vid [[vertex_id]],
                           const device GridIn *verts [[buffer(0)]],
                           constant Uniforms &u [[buffer(1)]])
{
    GridIn v = verts[vid];
    GridOut out;
    out.position = u.viewProjection * float4(v.position, 1.0);
    out.color    = v.color;
    out.worldPos = v.position;
    return out;
}

fragment float4 grid_fragment(GridOut in [[stage_in]],
                              constant Uniforms &u [[buffer(1)]])
{
    // Blender fades the grid toward the horizon rather than cutting it off.
    //
    // This has to be per-fragment: each grid line is two vertices at opposite
    // far ends, so both endpoints sit beyond the fade radius. Computing the
    // fade in the vertex shader would interpolate zero across the whole line
    // and the grid would vanish entirely.
    float d = length(in.worldPos.xy);
    float fade = 1.0 - smoothstep(u.params.x * 0.45, u.params.x, d);
    return float4(in.color.rgb, in.color.a * fade);
}
