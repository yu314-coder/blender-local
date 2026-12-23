import Foundation

/// What Blender's status bar counts of a scene (`info_stats.cc`), from the
/// objects as the mirror holds them. Measured in 5.2.1 with
/// `scene.statistics`: a mesh and the surface of a text or a beveled curve
/// give vertices and triangles; a curve drawn as a line, a camera, a light, an
/// empty, hair and a drawing give none; hair gives points.
///
/// Those that give none have one vertex here all the same, at their origin,
/// for selecting and framing them. It is no vertex of Blender's. (Of two
/// objects that share a mesh Blender counts one; here both are counted.)
public struct SceneStatistics: Equatable, Sendable {
    public private(set) var vertices = 0, triangles = 0
    /// Of the hair's curves as Blender evaluated them.
    public private(set) var hairPoints = 0

    /// Only what is drawn: a hidden object keeps the mesh it was last drawn
    /// with (`SceneMirror.merge`), or is its origin alone.
    public init(_ objects: [BKObject]) {
        for object in objects where object.visible {
            if object.blenderType == "MESH" || !object.mesh.indices.isEmpty {
                vertices += object.mesh.vertices.count
                triangles += object.mesh.indices.count / 3
            }
            hairPoints += object.hairInfo?.points ?? 0
        }
    }

    /// Object Mode's line of the status bar, whose last part the active object
    /// decides, in Blender's words: hair's points, a drawing's layers and
    /// frames, else the scene's vertices and triangles. (Blender adds a
    /// drawing's strokes and points on every frame; the mirror has the current
    /// frame's alone.) Each is one literal: the translations are by whole line.
    public static func line(selected: Int, active: BKObject?, in objects: [BKObject]) -> String {
        if let drawing = active?.greasePencilInfo {
            let layers = drawing.layers.count, frames = drawing.layers.reduce(0) { $0 + $1.keyframes.count }
            return "Objects \(selected)/\(objects.count)  |  Layers \(layers)  |  Frames \(frames)"
        }
        let counts = SceneStatistics(objects)
        if active?.isHairCurves == true {
            return "Objects \(selected)/\(objects.count)  |  Points \(counts.hairPoints)"
        }
        return "Objects \(selected)/\(objects.count)  |  Verts \(counts.vertices)  |  Tris \(counts.triangles)"
    }
}
