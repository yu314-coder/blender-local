import Foundation

/// Material Preview's patterns: for a material whose Base Color is fed by
/// nodes Blender evaluates per pixel (a Noise Texture into a Color Ramp), a
/// small grid of colours over the object's Generated coordinates, worked out
/// by `_blenderkit_matvol` and sampled by the 3D View's shader.
///
/// A material's look names its grid by a key that follows everything the
/// pattern depends on (`MaterialLook.volume`). The grids are asked for only
/// while a 3D View shows Material Preview, and those no look names are let go.
public enum MaterialVolumes {
    /// What a grid's image is named by when Blender hands it over
    /// (`_blenderkit_matvol.MARK`).
    public static let mark = "\u{27E8}vol\u{27E9}"

    public struct Volume: Sendable {
        /// The grid's cells along x, y and z. A pattern that does not change
        /// along an axis has one cell there.
        public let width: Int
        public let height: Int
        public let depth: Int
        /// sRGB bytes, RGBA, x fastest, then y, then z.
        public let bytes: [UInt8]
    }

    nonisolated(unsafe) public private(set) static var byKey: [String: Volume] = [:]

    public static func volume(_ key: String) -> Volume? { byKey[key] }

    /// One grid arrived, named `<key>@nx,ny,nz`: `nx` by `ny·nz` pixels of
    /// sRGB floats, RGBA. False for anything else.
    @discardableResult
    public static func receive(key named: String, width: Int, height: Int, channels: Int,
                               floats: UnsafeBufferPointer<Float>) -> Bool {
        let parts = named.split(separator: "@", maxSplits: 1)
        guard parts.count == 2 else { return false }
        let key = String(parts[0])
        let shape = parts[1].split(separator: ",").compactMap { Int($0) }
        guard shape.count == 3, shape.allSatisfy({ $0 > 0 && $0 <= 1024 }),
              channels == 4, width == shape[0], height == shape[1] * shape[2],
              width * height <= 128 * 128 * 128,
              floats.count >= width * height * 4
        else { return false }
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<bytes.count {
            let v = floats[i]
            bytes[i] = UInt8(max(0, min(255, (v.isFinite ? v : 0) * 255 + 0.5)))
        }
        byKey[key] = Volume(width: shape[0], height: shape[1], depth: shape[2], bytes: bytes)
        return true
    }

    /// Forgets every grid not in `keys`.
    public static func keepOnly(_ keys: Set<String>) {
        guard byKey.keys.contains(where: { !keys.contains($0) }) else { return }
        byKey = byKey.filter { keys.contains($0.key) }
    }

    /// The materials whose grid the scene names and the store lacks, and
    /// every key the scene names.
    public static func wanted(in objects: [BKObject]) -> (missing: [(material: String, object: String)],
                                                          named: Set<String>) {
        var named = Set<String>()
        var missing: [(material: String, object: String)] = []
        for obj in objects {
            for look in obj.materialLooks {
                guard let key = look.volume, let material = look.material else { continue }
                // A pattern in the object's space is that object's own, so
                // each is asked for with an object that wears it.
                if named.insert(key).inserted, byKey[key] == nil { missing.append((material, obj.name)) }
            }
        }
        return (missing, named)
    }

    /// The Python that works the grids out and hands them over: each
    /// material with an object that wears it.
    public static func push(_ pairs: [(material: String, object: String)]) -> String {
        "import _blenderkit_matvol\n_blenderkit_matvol.push(["
            + pairs.map { "(\(Bpy.quote($0.material)), \(Bpy.quote($0.object)))" }.joined(separator: ", ") + "])"
    }
}
