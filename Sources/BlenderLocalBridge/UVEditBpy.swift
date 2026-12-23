import Foundation
import CoreGraphics
import simd

// The UV Editor while a mesh is in Edit Mode: what `_blenderkit_uvedit.state`
// prints, and the Python its taps, drags and menu rows send. The UVs, the
// selection and the undo steps are Blender's; the canvas draws and previews.
// The selection is one flag per face corner, as Blender's has been since 5.0:
// a UV on a seam is selected without its vertex's UVs on other islands.

/// The edited mesh's active UV map, per face corner.
public struct UVEditState: Equatable, Sendable {
    public static let selected: UInt8 = 1
    public static let pinned: UInt8 = 2
    public static let faceSelected: UInt8 = 4
    public static let edgeSelected: UInt8 = 8
    public static let seam: UInt8 = 16

    public enum SelectMode: String, Sendable { case vertex = "VERT", edge = "EDGE", face = "FACE" }

    public var object: String?
    /// False outside Edit Mode, where the canvas only shows the map.
    public var editing = false
    /// Nil for a mesh with no UV map.
    public var mapName: String?
    public var mode: SelectMode = .vertex
    /// Island selection (`ToolSettings.use_uv_select_island`).
    public var island = false
    /// Blender's index of each face shown (hidden faces are left out).
    public var faces: [UInt32] = []
    /// The first corner of each face in the arrays below, and one past the last.
    public var starts: [Int] = [0]
    public var uvs: [SIMD2<Float>] = []
    public var vertices: [UInt32] = []
    public var flags: [UInt8] = []

    public init() {}

    private struct Wire: Decodable {
        var object: String?
        var edit: Bool
        var map: String?
        var mode: String?
        var island: Bool?
        var faces: String?
        var counts: String?
        var uvs: String?
        var verts: String?
        var flags: String?
    }

    /// Nil for text that is not the module's, or arrays that do not agree.
    public init?(json: String) {
        guard let start = json.firstIndex(of: "{"),
              let wire = try? JSONDecoder().decode(Wire.self, from: Data(json[start...].utf8)) else { return nil }
        object = wire.object
        editing = wire.edit
        mapName = wire.map
        mode = wire.mode.flatMap(SelectMode.init(rawValue:)) ?? .vertex
        island = wire.island ?? false
        guard wire.map != nil else { return }
        func bytes(_ text: String?) -> Data? { text.flatMap { Data(base64Encoded: $0) } }
        guard let f = bytes(wire.faces), let c = bytes(wire.counts), let u = bytes(wire.uvs),
              let v = bytes(wire.verts), let g = bytes(wire.flags) else { return nil }
        func array<T>(_ data: Data, _ type: T.Type) -> [T] {
            data.withUnsafeBytes { raw in
                Array(raw.bindMemory(to: T.self).prefix(data.count / MemoryLayout<T>.stride))
            }
        }
        faces = array(f, UInt32.self)
        let counts = array(c, UInt32.self)
        let values = array(u, Float.self)
        vertices = array(v, UInt32.self)
        flags = [UInt8](g)
        guard counts.count == faces.count, values.count == 2 * flags.count, vertices.count == flags.count else {
            return nil
        }
        var at = 0
        starts = [0]
        starts.reserveCapacity(counts.count + 1)
        for n in counts { at += Int(n); starts.append(at) }
        guard at == flags.count else { return nil }
        uvs = stride(from: 0, to: values.count, by: 2).map { SIMD2(values[$0], values[$0 + 1]) }
    }

    public var faceCount: Int { faces.count }
    public var cornerCount: Int { flags.count }
    public func corners(of face: Int) -> Range<Int> { starts[face]..<starts[face + 1] }
    /// The corner after `corner` around its face.
    public func next(_ corner: Int, in face: Int) -> Int {
        corner + 1 < starts[face + 1] ? corner + 1 : starts[face]
    }

    /// Whether a transform moves this corner's UV: the UV is selected.
    public func moves(_ corner: Int) -> Bool { flags[corner] & Self.selected != 0 }
    public var anySelected: Bool { flags.contains { $0 & Self.selected != 0 } }

    /// The bounding box of the selected UVs: Blender's default pivot in the
    /// UV Editor is its centre (Bounding Box Center).
    public var selectionBounds: (min: SIMD2<Float>, max: SIMD2<Float>)? {
        var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
        for i in flags.indices where moves(i) { lo = simd_min(lo, uvs[i]); hi = simd_max(hi, uvs[i]) }
        return lo.x <= hi.x ? (lo, hi) : nil
    }

    /// The bounds of every UV, for Frame All.
    public var bounds: (min: SIMD2<Float>, max: SIMD2<Float>)? {
        guard !uvs.isEmpty else { return nil }
        var lo = uvs[0], hi = uvs[0]
        for uv in uvs { lo = simd_min(lo, uv); hi = simd_max(hi, uv) }
        return (lo, hi)
    }

    /// What a tap picks.
    public struct Hit: Equatable, Sendable {
        /// The face's place in `faces`, and the corner's among its own.
        public var face: Int
        public var corner: Int
    }

    /// The element under a point of UV space, by the select mode: the nearest
    /// UV vertex or edge within `radius` (in UV units), or the face the point
    /// is inside.
    public func hit(at p: SIMD2<Float>, radius: Float) -> Hit? {
        // Island selection takes the island under the point, wherever on it.
        if island, let inside = face(at: p) { return Hit(face: inside, corner: 0) }
        switch mode {
        case .vertex:
            var best: (Hit, Float)?
            for f in 0..<faceCount {
                for c in corners(of: f) {
                    let d = simd_distance(uvs[c], p)
                    if d <= radius, d < (best?.1 ?? .infinity) { best = (Hit(face: f, corner: c - starts[f]), d) }
                }
            }
            return best?.0
        case .edge:
            var best: (Hit, Float)?
            for f in 0..<faceCount {
                for c in corners(of: f) {
                    let a = uvs[c], b = uvs[next(c, in: f)]
                    let ab = b - a
                    let t = simd_length_squared(ab) > 0 ? simd_clamp(simd_dot(p - a, ab) / simd_length_squared(ab), 0, 1) : 0
                    let d = simd_distance(a + ab * t, p)
                    if d <= radius, d < (best?.1 ?? .infinity) { best = (Hit(face: f, corner: c - starts[f]), d) }
                }
            }
            return best?.0
        case .face:
            return face(at: p).map { Hit(face: $0, corner: 0) }
        }
    }

    /// The face a point of UV space is inside (even-odd), the last drawn first.
    public func face(at p: SIMD2<Float>) -> Int? {
        for f in stride(from: faceCount - 1, through: 0, by: -1) {
            var inside = false
            for c in corners(of: f) {
                let a = uvs[c], b = uvs[next(c, in: f)]
                if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            }
            if inside { return f }
        }
        return nil
    }
}

/// A 2 x 3 matrix in UV space: (a u + b v + tx, c u + d v + ty).
public struct UVTransform: Equatable, Sendable {
    public var a: Float = 1, b: Float = 0, c: Float = 0, d: Float = 1, tx: Float = 0, ty: Float = 0

    public static let identity = UVTransform()

    public static func translation(_ by: SIMD2<Float>) -> UVTransform {
        UVTransform(tx: by.x, ty: by.y)
    }

    /// Counter-clockwise by `angle` about `pivot`.
    public static func rotation(_ angle: Float, about pivot: SIMD2<Float>) -> UVTransform {
        let s = sin(angle), k = cos(angle)
        return UVTransform(a: k, b: -s, c: s, d: k,
                           tx: pivot.x - k * pivot.x + s * pivot.y,
                           ty: pivot.y - s * pivot.x - k * pivot.y)
    }

    public static func scale(_ by: SIMD2<Float>, about pivot: SIMD2<Float>) -> UVTransform {
        UVTransform(a: by.x, d: by.y, tx: pivot.x * (1 - by.x), ty: pivot.y * (1 - by.y))
    }

    public func apply(_ uv: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2(a * uv.x + b * uv.y + tx, c * uv.x + d * uv.y + ty)
    }

    public var isIdentity: Bool { self == .identity }
}

public enum UVEditBpy {
    static let module = "import _blenderkit_uvedit\n"

    public static let state = module + "print(_blenderkit_uvedit.state())"

    public static func transform(_ m: UVTransform) -> String {
        module + "_blenderkit_uvedit.transform(\(m.a), \(m.b), \(m.c), \(m.d), \(m.tx), \(m.ty))"
    }

    public static func pick(face: UInt32, corner: Int, toggle: Bool) -> String {
        module + "_blenderkit_uvedit.pick(\(face), \(corner), '\(toggle ? "TOGGLE" : "SET")')"
    }

    public static func box(_ a: SIMD2<Float>, _ b: SIMD2<Float>, extend: Bool) -> String {
        module + "_blenderkit_uvedit.box(\(a.x), \(a.y), \(b.x), \(b.y), \(extend ? "True" : "False"))"
    }

    /// The Island selection button beside the select modes.
    public static func setIsland(_ on: Bool) -> String {
        module + "_blenderkit_uvedit.set_island(\(on ? "True" : "False"))"
    }

    private static func flat(_ points: [SIMD2<Float>]) -> String {
        "[" + points.map { "\($0.x),\($0.y)" }.joined(separator: ",") + "]"
    }

    /// Select Circle dragged through `points` of UV space with a brush of `radius`.
    public static func circle(_ points: [SIMD2<Float>], radius: Float, extend: Bool, deselect: Bool) -> String {
        module + "_blenderkit_uvedit.circle(\(flat(points)), \(radius), "
            + "\(extend ? "True" : "False"), \(deselect ? "True" : "False"))"
    }

    /// Select Lasso: the closed outline through `points`.
    public static func lasso(_ points: [SIMD2<Float>], extend: Bool, deselect: Bool) -> String {
        module + "_blenderkit_uvedit.lasso(\(flat(points)), "
            + "\(extend ? "True" : "False"), \(deselect ? "True" : "False"))"
    }

    public static func selectLinked(face: UInt32) -> String {
        module + "_blenderkit_uvedit.select_linked(\(face))"
    }

    /// UV ▸ Snap ▸ Selected to Pixels ("pixels") or to Adjacent Unselected
    /// ("adjacent"): `uv.snap_selected` needs an Image Editor area, so the
    /// module does what it does.
    public static func snap(_ target: String) -> String {
        module + "_blenderkit_uvedit.snap_\(target)()"
    }

    /// Select ▸ More and Less: `uv.select_more` and `uv.select_less` need an
    /// Image Editor, so the module grows and shrinks the UV selection.
    public static func more(less: Bool) -> String {
        module + "_blenderkit_uvedit.more(\(less ? "True" : "False"))"
    }

    /// Select ▸ All, None and Invert (`uv.select_all`, which runs without an
    /// Image Editor).
    public static func selectAll(_ action: String) -> String {
        "bpy.ops.uv.select_all(action='\(action)')"
    }

    public static func pin(clear: Bool) -> String {
        module + "_blenderkit_uvedit.pin(\(clear ? "True" : "False"))"
    }
}
