import Foundation

/// The Python a Grease Pencil object's Sculpt Mode sends
/// (`_blenderkit_gpsculpt`): Blender's own mode (`SCULPT_GREASE_PENCIL`), its
/// Essentials brushes and its `grease_pencil.sculpt_paint` strokes.
public enum GreasePencilSculptBpy {
    static let lead = "import json, _blenderkit_gpsculpt as _bk_gps\n"

    /// Into Sculpt Mode on the active Grease Pencil object, refused in words
    /// for anything else.
    public static let enter = lead + "_bk_gps.enter()"
    public static let leave = lead + "_bk_gps.leave()"
    /// What Blender's history calls the step into or out of the mode
    /// (`grease_pencil.sculptmode_toggle`).
    public static let modeUndo = "Strokes Sculpt Mode Toggle"
    /// A stroke's step, before Blender names it.
    public static let strokeName = "Grease Pencil Sculpt"

    public static let stateQuery = lead + "print(json.dumps(_bk_gps.state()))"

    /// Makes an Essentials brush the mode's brush (the asset shelf).
    public static func activate(_ brush: String) -> String {
        lead + "_bk_gps.activate(\(Bpy.quote(brush)))"
    }

    /// Blender's Size: the brush's diameter in the region's pixels.
    public static func setSize(_ pixels: Int) -> String { lead + "_bk_gps.set_size(\(pixels))" }

    public static func setStrength(_ value: Float) -> String {
        lead + String(format: "_bk_gps.set_strength(%.4f)", min(max(value, 0), 1))
    }

    /// One of the brush's switches: `use_pressure_strength`, Affect's
    /// `use_edit_position` and its three neighbours.
    public static func setOption(_ key: String, _ on: Bool) -> String {
        lead + "_bk_gps.set_option('\(key)', \(on ? "True" : "False"))"
    }

    /// The brush's Direction, by Blender's identifier (ADD, SUBTRACT).
    public static func setDirection(_ identifier: String) -> String {
        lead + "_bk_gps.set_option('direction', \(Bpy.quote(identifier)))"
    }

    // The stroke, in the shapes a sculpt stroke answers with.

    public static func begin(object: String, camera: SculptCamera, viewWidth: Float,
                             viewHeight: Float, mode: SculptStrokeMode) -> String {
        lead + "print(json.dumps(_bk_gps.begin(\(Bpy.quote(object)), \(camera.python), "
            + String(format: "(%.3f, %.3f)", viewWidth, viewHeight) + ", '\(mode.rawValue)')))"
    }

    public static func chunk(_ points: [SculptPoint]) -> String {
        let list = points.map {
            String(format: "(%.3f, %.3f, %.4f, %.4f)", $0.x, $0.y, $0.pressure, $0.time)
        }.joined(separator: ", ")
        return lead + "print(json.dumps(_bk_gps.chunk([\(list)])))"
    }

    public static let end = lead + "print(json.dumps(_bk_gps.end()))"
}

/// What the Grease Pencil Sculpt Mode header shows, as Blender holds it
/// (`_blenderkit_gpsculpt.state`).
public struct GPSculptState: Decodable, Equatable, Sendable {
    public var sculpting: Bool
    /// False where this Blender's stroke operator can only be driven by a
    /// mouse (a bpy without the app's patch): the brush then cannot run.
    public var canStroke: Bool
    public var brushes: [String]?
    public var brush: String?
    /// `gpencil_sculpt_brush_type`: SMOOTH, THICKNESS, STRENGTH, RANDOMIZE,
    /// GRAB, PUSH, TWIST, PINCH or CLONE.
    public var brushType: String?
    public var size: Int?
    public var strength: Float?
    public var usePressureStrength: Bool?
    public var direction: String?
    /// [identifier, name] for each Direction the brush takes; empty for a
    /// brush with one way to go.
    public var directions: [[String]]?
    /// Affect ▸ Position, Strength, Thickness, UV, for Smooth and Randomize.
    public var affect: [String: Bool]?
    /// Blender's 3D View region, in its pixels: what Size is measured in.
    public var region: [Int]?

    enum CodingKeys: String, CodingKey {
        case sculpting, brushes, brush, size, strength, direction, directions, affect, region
        case canStroke = "can_stroke", brushType = "brush_type"
        case usePressureStrength = "use_pressure_strength"
    }

    /// Blender's pixels to one of the 3D View's points, as a stroke is sent
    /// (`_blenderkit_sculpt.aim` fits the view into the region).
    public func regionScale(viewWidth: Float, viewHeight: Float) -> Float {
        guard let region, region.count == 2, viewWidth > 0, viewHeight > 0 else { return 1 }
        return min(1, Float(region[0]) / viewWidth, Float(region[1]) / viewHeight)
    }
}
