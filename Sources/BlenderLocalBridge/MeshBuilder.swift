import Foundation
import simd

public struct MeshVertex: Sendable {
    public var position: SIMD3<Float>
    public var normal: SIMD3<Float>
    /// Texture coordinate, zero until the mesh is unwrapped. It lives on the
    /// vertex rather than beside it so the GPU gets one interleaved buffer.
    public var uv: SIMD2<Float> = .zero

    public init(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ uv: SIMD2<Float> = .zero) {
        position = p; normal = n; self.uv = uv
    }
}

public struct MeshData: Sendable {
    public var vertices: [MeshVertex]
    public var indices: [UInt32]
    /// Unique edges, two vertex indices each, for the lines Blender draws.
    public var edges: [UInt32]
    /// Whether `edges` are Blender's own, in its order, loose ones included:
    /// what the mirror sends. Otherwise they are the sides of the triangles
    /// (`buildEdges`), with a diagonal across every square that Blender has
    /// no edge for and draws no line along.
    public var hasBlenderEdges = false
    /// How many of `edges`, counted from the first, Blender draws. Fewer than
    /// all of them under a Subdivision Surface or Multires with Optimal
    /// Display on, Blender's default: only the ones the mesh's own edges
    /// became, which come first (`_blenderkit_sync._optimal_display`).
    public var drawnEdges: Int?
    /// One UV per vertex, empty until the mesh is unwrapped. Only the
    /// simulator's own projections write this; a mesh mirrored from Blender
    /// carries Blender's UVs in `cornerUVs` instead.
    public var uvs: [SIMD2<Float>] = []

    /// Blender's active UV map, one UV per entry of `indices` — per face
    /// corner, which is how Blender stores UVs, so a seam gives one vertex two
    /// UVs without splitting the vertex. Empty unless the mirror carried a UV
    /// map (`SceneMirror.installUVs`).
    public var cornerUVs: [SIMD2<Float>] = []
    /// The face corner — Blender's loop — behind each entry of `indices`, sent
    /// with `cornerUVs`. A loop belongs to exactly one polygon, which is what
    /// tells a polygon's own edges from the diagonals triangulation added
    /// (`uvDiagonals`).
    public var cornerLoops: [UInt32] = []
    /// Per triangle, which of its edges are triangulation diagonals rather
    /// than Blender's edges: bit k for the edge from corner k to corner k + 1.
    /// Derived from `cornerLoops` when they are installed; empty otherwise, and
    /// then every triangle edge is drawn.
    public var uvDiagonals: [UInt8] = []
    /// The name of the UV map `cornerUVs` came from, as Blender has it.
    public var uvMapName: String = ""
    /// Blender's seams: two vertex indices per edge marked as a seam. Carried
    /// whether or not the mesh has a UV map, since seams are marked before the
    /// unwrap that uses them.
    public var seamEdges: [UInt32] = []

    /// Which normals Blender's Solid view shades this mesh with
    /// (`Mesh.normals_domain`), when they are not the vertex normals in
    /// `vertices`. Blender draws a flat face with its face's normal, and a
    /// mesh with sharp edges or custom normals with its face corners'
    /// (`Mesh.corner_normals`); the 3D View used to draw every mesh with
    /// `vertices`' normals, so Shade Flat, Smooth by Angle and the Normals
    /// menu's custom normals changed a render and not the screen. Measured in
    /// desktop 5.2.1: 70 of the 80 meshes of the app's Scene.blend and all 48
    /// of Dinosaur Car Bike.blend are flat (`FACE`), and Point to Target… on
    /// a flat sphere leaves `CORNER`.
    public enum ShadingDomain: UInt32, Sendable {
        /// Blender's `POINT`: the vertex normals in `vertices`.
        case vertex = 0
        /// Blender's `FACE`: one normal per triangle, its face's.
        case triangle = 1
        /// Blender's `CORNER`: one normal per entry of `indices`.
        case corner = 2
        /// A flat mesh under a sculpt stroke: each triangle's face normal,
        /// worked out by the GPU from the face's corners in `shadingFaces`
        /// as Blender works it out (`normal_tri_v3`, `normal_quad_v3`), so a
        /// chunk sends no normals. Blender's `FACE`, for faces of three or
        /// four corners.
        case faceGeometry = 3
    }
    /// For `.faceGeometry`: four vertices per triangle, the corners of the
    /// face it is of in the face's order (a triangle's third one twice).
    public var shadingFaces: [UInt32] = []
    public var shadingDomain: ShadingDomain = .vertex
    /// Blender's normals for `shadingDomain`, x, y and z packed as the GPU
    /// reads them: three floats per triangle (`.triangle`) or per entry of
    /// `indices` (`.corner`); empty for `.vertex`. Installed by
    /// `SceneMirror.installShading` from Blender's `corner_normals`.
    public var shadingNormals: [Float] = []

    /// Whether `shadingNormals` describes these triangles; when not (another
    /// topology made by a preview, a weld), the renderer draws the vertex
    /// normals rather than read past the buffer.
    public var shadingFits: Bool {
        switch shadingDomain {
        case .vertex:   return false
        case .triangle: return !indices.isEmpty && indices.count % 3 == 0 && shadingNormals.count == indices.count
        case .corner:   return !indices.isEmpty && shadingNormals.count == 3 * indices.count
        case .faceGeometry:
            return !indices.isEmpty && indices.count % 3 == 0 && 3 * shadingFaces.count == 4 * indices.count
        }
    }

    /// The normal this mesh is shaded with at one entry of `indices`, as
    /// Blender's Solid view shades it: what the renderer reads.
    public func shadingNormal(corner: Int) -> SIMD3<Float> {
        guard shadingFits else { return vertices[Int(indices[corner])].normal }
        if shadingDomain == .faceGeometry {
            let q = 4 * (corner / 3)
            let p = (0..<4).map { vertices[Int(shadingFaces[q + $0])].position }
            let n = simd_cross(p[0] - p[2], p[1] - p[3])
            let length = simd_length(n)
            return length > 0 && length.isFinite ? n / length : vertices[Int(indices[corner])].normal
        }
        let k = shadingDomain == .triangle ? 3 * (corner / 3) : 3 * corner
        return SIMD3(shadingNormals[k], shadingNormals[k + 1], shadingNormals[k + 2])
    }

    /// Turns Blender's shading normals with their triangles, from `old`'s
    /// positions to these: the live preview of a drag moves vertices and
    /// Blender sends its normals only at the commit. Each normal is turned by
    /// the rotation that takes its triangle's old normal to its new one, so a
    /// flat face's normal stays its face's (exactly, for a planar face) and a
    /// custom normal keeps its angle to its face. Nothing is done unless
    /// `old` has these triangles; a degenerate triangle keeps its normals.
    public mutating func carryShading(from old: MeshData) {
        // `.faceGeometry` follows the positions by itself.
        guard shadingFits, shadingDomain != .faceGeometry,
              old.indices == indices, old.vertices.count == vertices.count else { return }
        let perTriangle = shadingDomain == .triangle
        for t in 0..<(indices.count / 3) {
            let a = Int(indices[3 * t]), b = Int(indices[3 * t + 1]), c = Int(indices[3 * t + 2])
            let before = simd_cross(old.vertices[b].position - old.vertices[a].position,
                                    old.vertices[c].position - old.vertices[a].position)
            let after = simd_cross(vertices[b].position - vertices[a].position,
                                   vertices[c].position - vertices[a].position)
            let lb = simd_length(before), la = simd_length(after)
            guard lb > 1e-12, la > 1e-12, lb.isFinite, la.isFinite else { continue }
            let turn = simd_quatf(from: before / lb, to: after / la)
            // No array of the places made for each triangle: on a mesh of
            // half a million of them that was most of a frame change.
            let first = perTriangle ? 3 * t : 9 * t
            var k = first
            while k < first + (perTriangle ? 3 : 9) {
                let n = turn.act(SIMD3(shadingNormals[k], shadingNormals[k + 1], shadingNormals[k + 2]))
                shadingNormals[k] = n.x; shadingNormals[k + 1] = n.y; shadingNormals[k + 2] = n.z
                k += 3
            }
        }
    }

    public var hasUVs: Bool {
        (!uvs.isEmpty && uvs.count == vertices.count)
            || (!cornerUVs.isEmpty && cornerUVs.count == indices.count)
    }

    /// The UV at one entry of `indices`: Blender's per-corner UV when the mesh
    /// has one, the simulator's per-vertex UV otherwise. Only meaningful while
    /// `hasUVs`.
    public func cornerUV(_ corner: Int) -> SIMD2<Float> {
        if cornerUVs.count == indices.count { return cornerUVs[corner] }
        return uvs[Int(indices[corner])]
    }

    public init(vertices: [MeshVertex], indices: [UInt32], uvs: [SIMD2<Float>] = []) {
        self.vertices = vertices
        self.indices = indices
        self.edges = MeshData.buildEdges(indices)
        self.uvs = uvs
        // Keep the per-vertex copy in step, since that is what the GPU reads.
        if uvs.count == vertices.count {
            for i in self.vertices.indices { self.vertices[i].uv = uvs[i] }
        }
    }

    /// The same triangles as a mesh already built, with other vertices: its
    /// edges are the ones those triangles gave, not hashed again. Measured
    /// (optimized build, 500,000 triangles): hashing the edges is most of
    /// what building such a mesh costs.
    public init(vertices: [MeshVertex], indices: [UInt32], edgesOf same: MeshData) {
        self.vertices = vertices
        self.indices = indices
        self.edges = same.edges
        self.hasBlenderEdges = same.hasBlenderEdges
        self.drawnEdges = same.drawnEdges
    }

    /// Blender's triangles with Blender's edges (`hasBlenderEdges`).
    public init(vertices: [MeshVertex], indices: [UInt32], blenderEdges: [UInt32], drawn: Int? = nil) {
        self.vertices = vertices
        self.indices = indices
        self.edges = blenderEdges
        self.hasBlenderEdges = true
        self.drawnEdges = drawn
    }

    /// A mesh with no faces — a wire circle, an unfilled curve, an edge-only
    /// mesh — whose edges are Blender's own, since there are no triangles to
    /// derive them from. The renderer draws these as lines.
    public init(vertices: [MeshVertex], wireEdges: [UInt32]) {
        self.vertices = vertices
        self.indices = []
        self.edges = wireEdges
        self.hasBlenderEdges = true
    }

    /// Edges and no faces: drawn and picked by its lines.
    public var isWire: Bool { indices.isEmpty && !edges.isEmpty }

    /// The entries of `edges` the 3D View draws (`drawnEdges`).
    public var drawnEdgeIndices: Int { min(2 * max(drawnEdges ?? .max / 4, 0), edges.count) }

    /// Added to a vertex in `faceEnds`, for an edge that no face has.
    public static let looseEnd: UInt32 = 1 << 31

    /// The drawn edges by the first face along each, whose normal Blender's
    /// wireframe is shaded with: two entries of `indices` an edge, in the
    /// order of `edges`. An edge no face has goes by its vertices, with
    /// `looseEnd` added.
    public func faceEnds() -> [UInt32] {
        let count = drawnEdgeIndices / 2
        var ends = edges[..<(2 * count)].map { $0 | Self.looseEnd }
        // The edges still waiting for a face, listed under their lower vertex.
        var first = [Int32](repeating: -1, count: vertices.count)
        var next = [Int32](repeating: -1, count: count)
        for e in (0..<count).reversed() {
            let low = Int(min(edges[2 * e], edges[2 * e + 1]))
            next[e] = first[low]
            first[low] = Int32(e)
        }
        for corner in indices.indices {
            let after = corner % 3 == 2 ? corner - 2 : corner + 1
            let a = indices[corner], b = indices[after]
            let low = Int(min(a, b)), high = max(a, b)
            var before = -1, e = Int(first[low])
            while e >= 0, max(edges[2 * e], edges[2 * e + 1]) != high { (before, e) = (e, Int(next[e])) }
            guard e >= 0 else { continue }
            let same = edges[2 * e] == a
            (ends[2 * e], ends[2 * e + 1]) = (UInt32(same ? corner : after), UInt32(same ? after : corner))
            if before < 0 { first[low] = next[e] } else { next[before] = next[e] }
        }
        return ends
    }

    /// Whether these are its edges, and as many of them drawn.
    func hasEdges(_ blender: UnsafeBufferPointer<UInt32>, drawn: Int?) -> Bool {
        (hasBlenderEdges || blender.isEmpty) && drawnEdges == drawn && Self.same(edges, blender)
    }

    static func same(_ values: [UInt32], _ other: UnsafeBufferPointer<UInt32>) -> Bool {
        guard values.count == other.count else { return false }
        guard let bytes = other.baseAddress, !values.isEmpty else { return true }
        return values.withUnsafeBytes { memcmp($0.baseAddress!, bytes, $0.count) == 0 }
    }

    /// Each triangle contributes three edges; a shared edge appears twice, so
    /// deduplicate on the unordered pair.
    static func buildEdges(_ indices: [UInt32]) -> [UInt32] {
        var seen = Set<UInt64>()
        var out: [UInt32] = []
        out.reserveCapacity(indices.count)
        for tri in stride(from: 0, to: indices.count, by: 3) {
            let v = (indices[tri], indices[tri + 1], indices[tri + 2])
            for (a, b) in [(v.0, v.1), (v.1, v.2), (v.2, v.0)] {
                let lo = min(a, b), hi = max(a, b)
                let key = UInt64(lo) << 32 | UInt64(hi)
                if seen.insert(key).inserted { out.append(lo); out.append(hi) }
            }
        }
        return out
    }
}

/// Generates the same primitives as `bpy.ops.mesh.primitive_*`, at Blender's
/// default sizes: a 2m cube, a 1m-radius sphere, a 2m-diameter cylinder.
public enum MeshBuilder {

    /// The same primitives, built to the arguments the add operator was given
    /// rather than to Blender's defaults.
    ///
    /// This is what lets the redo panel do something visible without the real
    /// module: adjusting Vertices on a cylinder has to change the cylinder, and
    /// in the simulator there is no Blender to change it. The keys are bpy's
    /// own — `radius1`, `major_segments` — because the caller is parsing a bpy
    /// call, not inventing a vocabulary.
    public static func make(_ kind: PrimitiveKind,
                            arguments a: [String: Double]) -> MeshData {
        func f(_ key: String, _ fallback: Float) -> Float {
            a[key].map(Float.init) ?? fallback
        }
        func i(_ key: String, _ fallback: Int) -> Int {
            a[key].map { Int($0.rounded()) } ?? fallback
        }
        switch kind {
        case .plane:     return plane(size: f("size", 2))
        case .cube:      return cube(size: f("size", 2))
        case .circle:    return circle(radius: f("radius", 1), segments: i("vertices", 32))
        case .uvSphere:  return uvSphere(radius: f("radius", 1),
                                         segments: i("segments", 32), rings: i("ring_count", 16))
        case .icoSphere: return icoSphere(radius: f("radius", 1),
                                          subdivisions: i("subdivisions", 2))
        case .cylinder:  return cylinder(radius: f("radius", 1), depth: f("depth", 2),
                                         segments: i("vertices", 32))
        case .cone:      return cone(radius: f("radius1", 1), depth: f("depth", 2),
                                     segments: i("vertices", 32))
        case .torus:     return torus(major: f("major_radius", 1), minor: f("minor_radius", 0.25),
                                      majorSeg: i("major_segments", 48),
                                      minorSeg: i("minor_segments", 12))
        case .grid:      return grid(size: f("size", 2), divisions: i("x_subdivisions", 10))
        case .monkey:    return uvSphere(radius: f("size", 2) / 2, segments: 24, rings: 12)
        }
    }

    public static func make(_ kind: PrimitiveKind) -> MeshData {
        switch kind {
        case .plane:     return plane(size: 2)
        case .cube:      return cube(size: 2)
        case .circle:    return circle(radius: 1, segments: 32)
        case .uvSphere:  return uvSphere(radius: 1, segments: 32, rings: 16)
        case .icoSphere: return icoSphere(radius: 1, subdivisions: 2)
        case .cylinder:  return cylinder(radius: 1, depth: 2, segments: 32)
        case .cone:      return cone(radius: 1, depth: 2, segments: 32)
        case .torus:     return torus(major: 1, minor: 0.25, majorSeg: 48, minorSeg: 12)
        case .grid:      return grid(size: 2, divisions: 10)
        // Suzanne's mesh is a Blender datafile, not something to synthesise.
        // The real backend has her; the shim substitutes a sphere and the
        // Add menu marks it accordingly.
        case .monkey:    return uvSphere(radius: 1, segments: 24, rings: 12)
        }
    }

    // MARK: Flat-shaded primitives

    public static func plane(size: Float) -> MeshData {
        let h = size / 2
        let n = SIMD3<Float>(0, 0, 1)
        let v = [
            MeshVertex(SIMD3(-h, -h, 0), n), MeshVertex(SIMD3( h, -h, 0), n),
            MeshVertex(SIMD3( h,  h, 0), n), MeshVertex(SIMD3(-h,  h, 0), n),
        ]
        return MeshData(vertices: v, indices: [0, 1, 2, 0, 2, 3])
    }

    public static func cube(size: Float) -> MeshData {
        let h = size / 2
        var verts: [MeshVertex] = []
        var idx: [UInt32] = []
        // (normal, tangent, bitangent) per face — Blender's Z-up axes.
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3( 0,  0,  1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),   // +Z top
            (SIMD3( 0,  0, -1), SIMD3(1, 0, 0), SIMD3(0, -1, 0)),  // -Z bottom
            (SIMD3( 1,  0,  0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)),   // +X
            (SIMD3(-1,  0,  0), SIMD3(0, -1, 0), SIMD3(0, 0, 1)),  // -X
            (SIMD3( 0,  1,  0), SIMD3(-1, 0, 0), SIMD3(0, 0, 1)),  // +Y
            (SIMD3( 0, -1,  0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),   // -Y
        ]
        for (n, t, b) in faces {
            let base = UInt32(verts.count)
            let c = n * h
            verts.append(MeshVertex(c - t * h - b * h, n))
            verts.append(MeshVertex(c + t * h - b * h, n))
            verts.append(MeshVertex(c + t * h + b * h, n))
            verts.append(MeshVertex(c - t * h + b * h, n))
            idx += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return MeshData(vertices: verts, indices: idx)
    }

    public static func circle(radius: Float, segments: Int) -> MeshData {
        let n = SIMD3<Float>(0, 0, 1)
        var verts = [MeshVertex(.zero, n)]
        for i in 0..<segments {
            let a = Float(i) / Float(segments) * 2 * .pi
            verts.append(MeshVertex(SIMD3(cos(a) * radius, sin(a) * radius, 0), n))
        }
        var idx: [UInt32] = []
        for i in 0..<segments {
            idx += [0, UInt32(i + 1), UInt32((i + 1) % segments + 1)]
        }
        return MeshData(vertices: verts, indices: idx)
    }

    public static func uvSphere(radius: Float, segments: Int, rings: Int) -> MeshData {
        var verts: [MeshVertex] = []
        // Blender's UV sphere is Z-up: rings run from the -Z pole to +Z.
        for r in 0...rings {
            let phi = Float(r) / Float(rings) * .pi
            for s in 0...segments {
                let theta = Float(s) / Float(segments) * 2 * .pi
                let n = SIMD3(sin(phi) * cos(theta), sin(phi) * sin(theta), cos(phi))
                verts.append(MeshVertex(n * radius, n))
            }
        }
        var idx: [UInt32] = []
        let stride = segments + 1
        for r in 0..<rings {
            for s in 0..<segments {
                let a = UInt32(r * stride + s)
                let b = UInt32((r + 1) * stride + s)
                idx += [a, b, b + 1, a, b + 1, a + 1]
            }
        }
        return MeshData(vertices: verts, indices: idx)
    }

    public static func cylinder(radius: Float, depth: Float, segments: Int) -> MeshData {
        let h = depth / 2
        var verts: [MeshVertex] = []
        var idx: [UInt32] = []

        // Side wall — duplicated rims so the side normals stay radial and the
        // caps stay flat, which is what Blender's flat shading looks like.
        let sideBase = UInt32(verts.count)
        for s in 0...segments {
            let a = Float(s) / Float(segments) * 2 * .pi
            let n = SIMD3(cos(a), sin(a), 0)
            verts.append(MeshVertex(SIMD3(n.x * radius, n.y * radius, -h), n))
            verts.append(MeshVertex(SIMD3(n.x * radius, n.y * radius,  h), n))
        }
        for s in 0..<segments {
            let a = sideBase + UInt32(s * 2)
            idx += [a, a + 2, a + 3, a, a + 3, a + 1]
        }

        for (zSign, normal) in [(Float(1), SIMD3<Float>(0, 0, 1)), (Float(-1), SIMD3<Float>(0, 0, -1))] {
            let center = UInt32(verts.count)
            verts.append(MeshVertex(SIMD3(0, 0, h * zSign), normal))
            for s in 0..<segments {
                let a = Float(s) / Float(segments) * 2 * .pi
                verts.append(MeshVertex(SIMD3(cos(a) * radius, sin(a) * radius, h * zSign), normal))
            }
            for s in 0..<segments {
                let i0 = center + 1 + UInt32(s)
                let i1 = center + 1 + UInt32((s + 1) % segments)
                idx += zSign > 0 ? [center, i0, i1] : [center, i1, i0]
            }
        }
        return MeshData(vertices: verts, indices: idx)
    }

    public static func cone(radius: Float, depth: Float, segments: Int) -> MeshData {
        let h = depth / 2
        var verts: [MeshVertex] = []
        var idx: [UInt32] = []

        // Side: the apex is duplicated per segment so each face gets its own
        // normal rather than a degenerate averaged one at the tip.
        let slant = atan2(radius, depth)
        for s in 0..<segments {
            let a0 = Float(s) / Float(segments) * 2 * .pi
            let a1 = Float(s + 1) / Float(segments) * 2 * .pi
            let am = (a0 + a1) / 2
            let n = SIMD3(cos(am) * cos(slant), sin(am) * cos(slant), sin(slant))
            let base = UInt32(verts.count)
            verts.append(MeshVertex(SIMD3(cos(a0) * radius, sin(a0) * radius, -h), n))
            verts.append(MeshVertex(SIMD3(cos(a1) * radius, sin(a1) * radius, -h), n))
            verts.append(MeshVertex(SIMD3(0, 0, h), n))
            idx += [base, base + 1, base + 2]
        }

        let down = SIMD3<Float>(0, 0, -1)
        let center = UInt32(verts.count)
        verts.append(MeshVertex(SIMD3(0, 0, -h), down))
        for s in 0..<segments {
            let a = Float(s) / Float(segments) * 2 * .pi
            verts.append(MeshVertex(SIMD3(cos(a) * radius, sin(a) * radius, -h), down))
        }
        for s in 0..<segments {
            let i0 = center + 1 + UInt32(s)
            let i1 = center + 1 + UInt32((s + 1) % segments)
            idx += [center, i1, i0]
        }
        return MeshData(vertices: verts, indices: idx)
    }

    /// Blender's Ico Sphere: an icosahedron with each triangle split and the
    /// new vertices pushed back onto the sphere, giving evenly sized faces
    /// rather than the poles a UV sphere has.
    public static func icoSphere(radius: Float, subdivisions: Int) -> MeshData {
        let t = (1 + sqrt(5.0) as Float) / 2
        var positions: [SIMD3<Float>] = [
            SIMD3(-1, t, 0), SIMD3(1, t, 0), SIMD3(-1, -t, 0), SIMD3(1, -t, 0),
            SIMD3(0, -1, t), SIMD3(0, 1, t), SIMD3(0, -1, -t), SIMD3(0, 1, -t),
            SIMD3(t, 0, -1), SIMD3(t, 0, 1), SIMD3(-t, 0, -1), SIMD3(-t, 0, 1),
        ].map { normalize($0) }

        var faces: [(Int, Int, Int)] = [
            (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
            (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
            (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
            (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
        ]

        for _ in 0..<max(0, subdivisions) {
            var cache: [UInt64: Int] = [:]
            func midpoint(_ a: Int, _ b: Int) -> Int {
                let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                if let hit = cache[key] { return hit }
                positions.append(normalize((positions[a] + positions[b]) * 0.5))
                cache[key] = positions.count - 1
                return positions.count - 1
            }
            var next: [(Int, Int, Int)] = []
            next.reserveCapacity(faces.count * 4)
            for (a, b, c) in faces {
                let ab = midpoint(a, b), bc = midpoint(b, c), ca = midpoint(c, a)
                next += [(a, ab, ca), (ab, b, bc), (ca, bc, c), (ab, bc, ca)]
            }
            faces = next
        }

        // On a unit sphere the position is the normal.
        let verts = positions.map { MeshVertex($0 * radius, $0) }
        var indices: [UInt32] = []
        indices.reserveCapacity(faces.count * 3)
        for (a, b, c) in faces {
            indices += [UInt32(a), UInt32(b), UInt32(c)]
        }
        return MeshData(vertices: verts, indices: indices)
    }

    /// Blender's Grid: a subdivided plane.
    public static func grid(size: Float, divisions: Int) -> MeshData {
        let n = max(1, divisions)
        let h = size / 2
        let normal = SIMD3<Float>(0, 0, 1)
        var verts: [MeshVertex] = []
        for row in 0...n {
            for col in 0...n {
                let x = -h + size * Float(col) / Float(n)
                let y = -h + size * Float(row) / Float(n)
                verts.append(MeshVertex(SIMD3(x, y, 0), normal))
            }
        }
        var indices: [UInt32] = []
        let stride = n + 1
        for row in 0..<n {
            for col in 0..<n {
                let a = UInt32(row * stride + col)
                let b = UInt32((row + 1) * stride + col)
                indices += [a, b + 1, b, a, a + 1, b + 1]
            }
        }
        return MeshData(vertices: verts, indices: indices)
    }

    public static func torus(major: Float, minor: Float, majorSeg: Int, minorSeg: Int) -> MeshData {
        var verts: [MeshVertex] = []
        for i in 0...majorSeg {
            let u = Float(i) / Float(majorSeg) * 2 * .pi
            let center = SIMD3(cos(u) * major, sin(u) * major, 0)
            for j in 0...minorSeg {
                let v = Float(j) / Float(minorSeg) * 2 * .pi
                let n = SIMD3(cos(u) * cos(v), sin(u) * cos(v), sin(v))
                verts.append(MeshVertex(center + n * minor, n))
            }
        }
        var idx: [UInt32] = []
        let stride = minorSeg + 1
        for i in 0..<majorSeg {
            for j in 0..<minorSeg {
                let a = UInt32(i * stride + j)
                let b = UInt32((i + 1) * stride + j)
                idx += [a, b, b + 1, a, b + 1, a + 1]
            }
        }
        return MeshData(vertices: verts, indices: idx)
    }
}

// MARK: - Matrix helpers

public extension simd_float4x4 {
    init(translation t: SIMD3<Float>) {
        self.init(SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(t.x, t.y, t.z, 1))
    }

    init(scale s: SIMD3<Float>) {
        self.init(SIMD4(s.x, 0, 0, 0), SIMD4(0, s.y, 0, 0), SIMD4(0, 0, s.z, 0), SIMD4(0, 0, 0, 1))
    }

    /// XYZ Euler, applied X then Y then Z — Blender's default rotation mode.
    init(eulerXYZ e: SIMD3<Float>) {
        let (sx, cx) = (sin(e.x), cos(e.x))
        let (sy, cy) = (sin(e.y), cos(e.y))
        let (sz, cz) = (sin(e.z), cos(e.z))
        let rx = simd_float4x4(SIMD4(1, 0, 0, 0), SIMD4(0, cx, sx, 0), SIMD4(0, -sx, cx, 0), SIMD4(0, 0, 0, 1))
        let ry = simd_float4x4(SIMD4(cy, 0, -sy, 0), SIMD4(0, 1, 0, 0), SIMD4(sy, 0, cy, 0), SIMD4(0, 0, 0, 1))
        let rz = simd_float4x4(SIMD4(cz, sz, 0, 0), SIMD4(-sz, cz, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1))
        self = rz * ry * rx
    }

    /// Right-handed look-at, matching Metal's clip-space conventions.
    static func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let f = normalize(center - eye)
        let s = normalize(cross(f, up))
        let u = cross(s, f)
        return simd_float4x4(
            SIMD4(s.x, u.x, -f.x, 0),
            SIMD4(s.y, u.y, -f.y, 0),
            SIMD4(s.z, u.z, -f.z, 0),
            SIMD4(-dot(s, eye), -dot(u, eye), dot(f, eye), 1)
        )
    }

    /// Orthographic projection, Metal depth range [0, 1].
    static func orthographic(halfWidth: Float, halfHeight: Float,
                             near: Float, far: Float) -> simd_float4x4 {
        let x = 1 / max(halfWidth, 1e-4)
        let y = 1 / max(halfHeight, 1e-4)
        let z = 1 / (near - far)
        return simd_float4x4(
            SIMD4(x, 0, 0, 0),
            SIMD4(0, y, 0, 0),
            SIMD4(0, 0, z, 0),
            SIMD4(0, 0, near * z, 1)
        )
    }

    /// Metal depth range is [0, 1], not OpenGL's [-1, 1].
    static func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
        let y = 1 / tan(fovY * 0.5)
        let x = y / aspect
        let z = far / (near - far)
        return simd_float4x4(
            SIMD4(x, 0, 0, 0),
            SIMD4(0, y, 0, 0),
            SIMD4(0, 0, z, -1),
            SIMD4(0, 0, z * near, 0)
        )
    }
}


public extension SIMD4 where Scalar == Float {
    /// Drops the w of a homogeneous point or direction.
    ///
    /// Lives in the bridge rather than beside the camera that first needed it:
    /// the geometry code here uses it too, and a lower layer must not depend on
    /// an extension declared above it.
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
