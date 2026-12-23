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

// The four lights: where each is, its colours, and how far it wraps round.
constant float3 studio_dir[4] = { float3(-0.352546, 0.170931, -0.920051), float3(-0.408163, 0.346939, 0.844415),
                                  float3( 0.521739, 0.826087,  0.212999), float3( 0.624519, -0.562067, -0.542269) };
constant float3 studio_diff[4] = { float3(0.033103, 0.033103, 0.033103), float3(0.521083, 0.538226, 0.538226),
                                   float3(0.038403, 0.034357, 0.049530), float3(0.090838, 0.082080, 0.072255) };
constant float3 studio_spec[4] = { float3(0.266761, 0.266761, 0.266761), float3(0.599030, 0.599030, 0.599030),
                                   float3(0.106102, 0.125981, 0.158523), float3(0.106535, 0.084771, 0.066080) };
constant float studio_wrap[4] = { 0.526620, 0.0, 0.478261, 0.2 };

static float3 workbench_studio(float3 base, float3 N)
{
    const float roughness = 0.4;
    const float3 I = float3(0.0, 0.0, 1.0);
    float3 R = -reflect(I, N);
    float3 specular = float3(0.0), diffuse = float3(0.0);
    for (int i = 0; i < 4; i++) {
        float3 L = studio_dir[i];
        float w = studio_wrap[i];
        float nl = saturate(dot(L, N));
        float angle = saturate(dot(normalize(L + I), N));
        float gloss = (1.0 - roughness) * (1.0 - w);
        float shininess = exp2(10.0 * gloss + 1.0);
        float blinn = pow(angle, shininess) * nl * (shininess * 0.125 + 1.0);
        float env = workbench_wrapped(dot(L, R), mix(w, 1.0, roughness)).x;
        specular += mix(blinn, env, w * w) * studio_spec[i];
        diffuse += workbench_wrapped(dot(L, N), w) * studio_diff[i];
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

// The World's Environment Texture, when Material Preview lights with it
// (WorldEnvironment.swift).
struct EnvironmentUniforms {
    float4 params;            // x on, y Strength, z last mip level
};

// Where a direction falls in an equirectangular image, as Blender's
// Environment Texture maps it (`direction_to_equirectangular`): -Y at the
// middle, +Z at the top.
static inline float2 equirect_uv(float3 d)
{
    float u = atan2(d.y, -d.x) / (2.0 * 3.14159265) + 0.5;
    float v = atan2(d.z, length(d.xy)) / 3.14159265 + 0.5;
    return float2(u, 1.0 - v);
}

fragment float4 pbr_fragment(MeshOut in [[stage_in]],
                             bool front [[front_facing]],
                             constant PBRUniforms &u [[buffer(1)]],
                             constant VolumeUniforms &vol [[buffer(2)]],
                             texture2d<float> albedoMap [[texture(0)]],
                             texture3d<float> albedoVolume [[texture(1)]],
                             texture2d<float> environment [[texture(2)]],
                             constant EnvironmentUniforms &env [[buffer(8)]],
                             sampler albedoSampler [[sampler(0)]],
                             sampler environmentSampler [[sampler(1)]])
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
    bool world = env.params.x > 0.5 && !is_null_texture(environment);
    if (world) {
        // The image lights the surface: its blurred levels for the diffuse
        // part, and for the reflection the level the roughness asks for.
        float last = env.params.z;
        float nv = max(dot(n, v), 0.0);
        float3 irradiance = environment.sample(environmentSampler, equirect_uv(n), level(max(last - 2.0, 0.0))).rgb;
        float3 r = reflect(-v, n);
        float3 reflected = environment.sample(environmentSampler, equirect_uv(r),
                                              level(roughness * max(last - 2.0, 0.0))).rgb;
        float3 f = f0 + (max(float3(1.0 - roughness), f0) - f0) * pow(1.0 - nv, 5.0);
        float3 kd = (1.0 - f) * (1.0 - metallic);
        lit = (kd * albedo * irradiance + f * reflected) * env.params.y;
    }
    for (int i = 0; i < 3 && !world; i++) {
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
    if (!world) lit += albedo * (1.0 - metallic) * 0.06;
    lit += u.emission.rgb * u.emission.a;

    // Reinhard, then gamma, so bright speculars roll off instead of clipping.
    lit = lit / (lit + 1.0);
    return float4(pow(lit, 1.0 / 2.2), u.baseColor.a);
}

// ------------------------------------------------------------------- hair
//
// The strands of a Curves object (HairPass.swift), read straight from the
// tables they are kept in (HairCurves.swift): an instance is a strand, and its
// vertices are places along it, so nothing is made per strand on the CPU. The
// curve, the frame and the light are Blender's, so that a furred ball looks
// here as it does in its Solid view (`draw_curves_lib.glsl`,
// `workbench_prepass.bsl.hh`, `workbench_world_light_lib.glsl`; the numbers
// tests/shaders holds them to are desktop 5.2.1's pixels).

struct HairStrand {
    uint first;               // its first point
    ushort points;            // 2 or more
    ushort noise;             // Blender's random number of the curve, 0 to 2, in 1/32768ths
};

struct HairUniforms {
    float4x4 viewProjection;
    float4x4 model;
    float4   right;           // the view's axes in world space
    float4   up;
    float4   back;            // towards the viewer
    float4   eye;             // w 0: where the eye is. w 1, no perspective: the way to it
    float4   colour;          // scene-linear; the screen's own where flat. a: the alpha written
    float4   size;            // x the radius's scale; y the least half width and z what an outline adds,
                              // in world units for each unit of clip w; w how much nearer to draw, likewise
    float4   surface;         // x roughness, y metallic, z the depth's scale (In Front)
    float4   sculpt;          // x how dark what is not selected is, y how white the cage is
    uint4    drawn;           // x places along a strand, y the flags below
};

constant uint hair_straight = 1;      // from point to point, no curve
constant uint hair_flat = 2;          // one colour, no light
constant uint hair_picks = 4;         // a selection is bound; without one all of it is selected
constant uint hair_seethrough = 8;    // X-Ray, which keeps roughness and metallic unrounded
constant uint hair_cylinder = 16;     // rounded across; without it a strip
constant uint hair_veil = 32;         // only the darkness of what is not selected
constant uint hair_cage = 64;         // only the cage

struct HairPoint { float3 position; float3 along; float radius; float noise; float selected; };
struct HairFrame { float3 world; float3 T; float3 B; float3 N; float3 V; float w; };

// Place `k` of a strand: Blender's Catmull-Rom with the end points doubled, or
// straight from point to point.
static HairPoint hair_point(uint k, HairStrand s, const device float4 *points,
                            const device uchar *selection, constant HairUniforms &u)
{
    uint last = max(uint(s.points), 2u) - 1, places = max(u.drawn.x, 2u);
    bool straight = (u.drawn.y & hair_straight) != 0;
    // Points of their own: the corners of a straight strand are kept, and what
    // is left over lies on its tip.
    float x = straight && last < places ? float(min(k, last)) : float(k) * float(last) / float(places - 1);
    uint i = min(uint(x), last - 1);
    float t = x - float(i), r = 1.0 - t;
    const device float4 *p = points + s.first;
    float4 a = p[i == 0 ? 0 : i - 1], b = p[i], c = p[i + 1], d = p[min(i + 2, last)];
    HairPoint out;
    float4 at;
    if (straight) {
        at = mix(b, c, t);
        out.along = t > 0.0 || i == 0 ? c.xyz - b.xyz : b.xyz - a.xyz;
    } else {
        at = 0.5 * (a * (-t * r * r) + b * (2.0 + t * t * (3.0 * t - 5.0))
                    + c * (2.0 + r * r * (3.0 * r - 5.0)) + d * (-r * t * t));
        out.along = a.xyz * (r * (2.0 * t - r)) + b.xyz * (t * (9.0 * t - 10.0))
                  + c.xyz * (r * (10.0 - 9.0 * r)) + d.xyz * (t * (t - 2.0 * r));
    }
    out.position = at.xyz;
    out.radius = max(at.w, 0.0);
    out.noise = float(s.noise) / 32768.0;
    out.selected = 1.0;
    if ((u.drawn.y & hair_picks) != 0) {
        const device uchar *picked = selection + s.first;
        out.selected = mix(float(picked[i]), float(picked[i + 1]), t) / 255.0;
    }
    return out;
}

// Where it is in the world, and the frame Blender shades and widens it in: T
// from root to tip, B across the view, N towards the viewer.
static HairFrame hair_frame(HairPoint p, constant HairUniforms &u)
{
    HairFrame f;
    f.world = (u.model * float4(p.position, 1.0)).xyz;
    f.w = (u.viewProjection * float4(f.world, 1.0)).w;
    f.V = u.eye.w > 0.5 ? u.eye.xyz : normalize(u.eye.xyz - f.world);
    float3 along = (u.model * float4(p.along, 0.0)).xyz;
    float far = dot(along, along);
    f.T = far > 1e-24 ? along * rsqrt(far) : u.up.xyz;
    float3 side = cross(f.T, f.V);
    // Seen end on, any way across will do.
    if (dot(side, side) < 1e-10) side = cross(f.T, u.right.xyz + u.up.xyz);
    f.B = normalize(side);
    f.N = cross(f.B, f.T);
    return f;
}

static float4 hair_clip(float3 world, HairFrame f, constant HairUniforms &u)
{
    float4 clip = u.viewProjection * float4(world + f.V * (u.size.w * f.w), 1.0);
    clip.z *= u.surface.z;
    return clip;
}

static float hair_half_width(HairPoint p, HairFrame f, constant HairUniforms &u)
{
    return max(p.radius * u.size.x, u.size.y * f.w) + u.size.z * f.w;
}

// Blender's quick stand-in for 1 / v, which its Solid light keeps: exact, the
// light comes out 3 to 4 levels brighter.
static float workbench_reciprocal(float v) { return as_type<float>(0x7eef370b - as_type<int>(v)); }

static float workbench_wrap(float nl, float w)
{
    return saturate((nl + w) * workbench_reciprocal((w + 1.0) * (w + 1.0)));
}

// `get_world_lighting` whole: any roughness and metallic, and `I`, the way to
// the eye. N and I are in the view's axes.
static float3 workbench_light(float3 base, float3 N, float3 I, float roughness, float metallic)
{
    float3 R = -reflect(I, N);
    float3 specular = float3(0.0), diffuse = float3(0.0);
    for (int i = 0; i < 4; i++) {
        float3 L = studio_dir[i];
        float w = studio_wrap[i];
        float nl = saturate(dot(L, N));
        float angle = saturate(dot(normalize(L + I), N));
        float shininess = exp2(10.0 * (1.0 - roughness) * (1.0 - w) + 1.0);
        float blinn = pow(angle, shininess) * nl * (shininess * 0.125 + 1.0);
        float env = workbench_wrap(dot(L, R), mix(w, 1.0, roughness));
        specular += mix(blinn, env, w * w) * studio_spec[i];
        diffuse += workbench_wrap(dot(L, N), w) * studio_diff[i];
    }
    float edge = exp2(-8.35 * saturate(dot(N, I))) * (1.0 - roughness);
    float3 shine = mix(mix(float3(0.05), base, metallic), float3(1.0), edge);
    return diffuse * base * (1.0 - metallic) * (1.0 - dot(shine, float3(0.33333))) + specular * shine;
}

// What the Sculpt Mode overlay leaves of the light where a strand is not
// selected (`overlay_sculpt_curves_selection`: black over the linear picture).
static float hair_darkness(float selected, constant HairUniforms &u)
{
    return 1.0 - u.sculpt.x * (1.0 - selected);
}

// The strand's own colour, a little off the material's by its random number,
// under Solid's light, as the screen shows it. `n` and `v` in world space.
static float3 hair_studio(float3 n, float3 v, float noise, float selected, constant HairUniforms &u)
{
    float k = (noise - 0.5) * 0.1;
    float3 base = saturate(u.colour.rgb + k * (u.colour.rgb + 0.05));
    float roughness = saturate(u.surface.x + k), metallic = saturate(u.surface.y + k);
    // The opaque picture keeps them in 5 and 3 bits.
    if ((u.drawn.y & hair_seethrough) == 0) {
        roughness = floor(roughness * 31.0) / 31.0;
        metallic = floor(metallic * 7.0) / 7.0;
    }
    float3 N = float3(dot(n, u.right.xyz), dot(n, u.up.xyz), dot(n, u.back.xyz));
    float3 I = u.eye.w > 0.5 ? float3(0.0, 0.0, 1.0)
                             : float3(dot(v, u.right.xyz), dot(v, u.up.xyz), dot(v, u.back.xyz));
    float3 lit = workbench_light(base, normalize(N), normalize(I), roughness, metallic);
    return srgb_from_linear(lit * hair_darkness(selected, u));
}

struct HairOut {
    float4 position [[position]];
    half4 colour;
};

// Shape: Strand. A line strip, one pixel wide at any distance, lit at its
// places with the normal Workbench gives a strand: towards the viewer, leaning
// to the tip and to a side by the strand's random number.
vertex HairOut hair_strand_vertex(uint k [[vertex_id]], uint i [[instance_id]],
                                  const device float4 *points [[buffer(0)]],
                                  constant HairUniforms &u [[buffer(1)]],
                                  const device HairStrand *strands [[buffer(2)]],
                                  const device uchar *selection [[buffer(3)]])
{
    HairPoint p = hair_point(k, strands[i], points, selection, u);
    HairFrame f = hair_frame(p, u);
    HairOut out;
    out.position = hair_clip(f.world, f, u);
    // The Curves Cage overlay: white where selected, half see-through, over
    // the picture as the screen shows it (`overlay_sculpt_curves_cage`).
    float cage = p.selected * u.sculpt.y;
    if ((u.drawn.y & hair_cage) != 0) {
        out.colour = half4(half3(p.selected), half(cage));
        return out;
    }
    if ((u.drawn.y & hair_flat) != 0) {
        out.colour = half4(u.colour);
        return out;
    }
    float lean = (p.noise * 2.0 - 1.0) * 0.2;
    float3 n = normalize(mix(f.N, f.T, p.noise * 0.1)) * sqrt(1.0 - lean * lean) + f.B * lean;
    float3 lit = hair_studio(n, f.V, p.noise, p.selected, u);
    out.colour = half4(half3(mix(lit, float3(p.selected), cage)), half(u.colour.a));
    return out;
}

fragment half4 hair_strand_fragment(HairOut in [[stage_in]]) { return in.colour; }

// A share of a strand over what is drawn already. Blender mixes its linear
// picture, where more of a light strand is left over a dark ground than on the
// screen's scale; squares are near enough to that.
static half3 hair_over(half3 under, half3 strand, half share)
{
    return sqrt(mix(under * under, strand * strand, share));
}

// X-Ray. The alpha under it stays as it is.
fragment half4 hair_strand_xray_fragment(HairOut in [[stage_in]], half4 under [[color(0)]])
{
    return half4(hair_over(under.rgb, in.colour.rgb, in.colour.a), under.a);
}

struct HairRibbonOut {
    float4 position [[position]];
    float3 normal;
    float3 side;
    float3 toEye;
    float across;             // -1 to 1
    float selected;
    float cover;              // how much of the width it is drawn at is its own
    float noise [[flat]];
};

// Shapes Strip and Cylinder, and the outline: a triangle strip that faces the
// viewer, as wide as the strand.
vertex HairRibbonOut hair_ribbon_vertex(uint vid [[vertex_id]], uint i [[instance_id]],
                                        const device float4 *points [[buffer(0)]],
                                        constant HairUniforms &u [[buffer(1)]],
                                        const device HairStrand *strands [[buffer(2)]],
                                        const device uchar *selection [[buffer(3)]])
{
    HairPoint p = hair_point(vid >> 1, strands[i], points, selection, u);
    HairFrame f = hair_frame(p, u);
    HairRibbonOut out;
    out.across = (vid & 1) != 0 ? 1.0 : -1.0;
    out.position = hair_clip(f.world + f.B * (out.across * hair_half_width(p, f, u)), f, u);
    out.cover = saturate(p.radius * u.size.x / max(u.size.y * f.w, 1e-12));
    out.normal = f.N;
    out.side = f.B;
    out.toEye = f.V;
    out.selected = p.selected;
    out.noise = p.noise;
    return out;
}

// Lit. A strand thinner than a pixel is drawn a pixel wide and lets through
// what it does not cover: Blender's view is smoothed, and without that such a
// strand would be a row of dots.
fragment half4 hair_ribbon_fragment(HairRibbonOut in [[stage_in]], constant HairUniforms &u [[buffer(1)]],
                                    half4 under [[color(0)]])
{
    float round = (u.drawn.y & hair_cylinder) != 0 ? sqrt(saturate(1.0 - in.across * in.across)) : 1.0;
    float3 n = in.side * in.across + in.normal * round;
    half3 lit = half3(hair_studio(n, normalize(in.toEye), in.noise, in.selected, u));
    bool through = (u.drawn.y & hair_seethrough) != 0;
    half share = half(in.cover * (through ? u.colour.a : 1.0));
    return half4(hair_over(under.rgb, lit, share), through ? under.a : half(u.colour.a));
}

// One colour; or, over a picture that is already the screen's, the darkness of
// what is not selected.
fragment half4 hair_ribbon_flat_fragment(HairRibbonOut in [[stage_in]], constant HairUniforms &u [[buffer(1)]])
{
    if ((u.drawn.y & hair_veil) == 0) return half4(u.colour);
    return half4(0.0h, 0.0h, 0.0h, half(1.0 - pow(hair_darkness(in.selected, u), 1.0 / 2.2)));
}

// The outline: the ribbon a little wider than the strand, in the selection's
// colour, only where no strand of a selected object is drawn. Those leave
// alpha 0 behind them, and so does this, so that no rim is drawn twice.
fragment half4 hair_rim_fragment(HairRibbonOut in [[stage_in]], constant HairUniforms &u [[buffer(1)]],
                                 half4 under [[color(0)]])
{
    if (under.a < 0.02h) return under;
    return half4(mix(under.rgb, half3(u.colour.rgb), half(u.colour.a)), 0.0h);
}

// The picture's alpha, back to 1 all over once the outlines are drawn.
vertex float4 hair_restore_vertex(uint vid [[vertex_id]])
{
    return float4(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0, 0.5, 1.0);
}

fragment half4 hair_restore_fragment() { return half4(0.0h, 0.0h, 0.0h, 1.0h); }

// Material Preview: the ribbon as a surface, into pbr_fragment.
vertex MeshOut hair_preview_vertex(uint vid [[vertex_id]], uint i [[instance_id]],
                                   const device float4 *points [[buffer(0)]],
                                   constant HairUniforms &u [[buffer(1)]],
                                   const device HairStrand *strands [[buffer(2)]],
                                   const device uchar *selection [[buffer(3)]])
{
    HairPoint p = hair_point(vid >> 1, strands[i], points, selection, u);
    HairFrame f = hair_frame(p, u);
    float side = (vid & 1) != 0 ? 1.0 : -1.0;
    MeshOut out;
    out.worldPos = f.world + f.B * (side * hair_half_width(p, f, u));
    out.position = hair_clip(out.worldPos, f, u);
    out.worldNormal = f.N + f.B * side;
    out.uv = float2(0.0);
    return out;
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
        // roughly constant on-screen width as the user dollies in and out,
        // and with the vertex's own depth where that is more: zoomed in to a
        // point inside a large object, a hull a hair's breadth off its far
        // side fought with it for the depth buffer and showed through.
        float4x4 vp = u.viewProjection;
        float depth = any(float3(vp[0].w, vp[1].w, vp[2].w) != 0.0) ? (vp * world).w : 0.0;
        world.xyz += n * rsqrt(lengthSquared) * u.params.x * max(u.params.y, depth);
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
