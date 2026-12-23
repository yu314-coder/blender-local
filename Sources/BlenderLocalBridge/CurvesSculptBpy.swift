import Foundation

/// The Python a Curves (hair) object's Sculpt Mode sends
/// (`_blenderkit_curvesculpt`): Blender's own mode (`SCULPT_CURVES`), its
/// Essentials brushes and its `sculpt_curves.brush_stroke` strokes.
public enum CurvesSculptBpy {
    static let lead = "import json, _blenderkit_curvesculpt as _bk_cs\n"

    /// Into Sculpt Mode on the active Curves object, refused in words for
    /// anything else.
    public static let enter = lead + "_bk_cs.enter()"
    public static let leave = lead + "_bk_cs.leave()"
    /// What Blender's history calls the step into or out of the mode
    /// (`curves.sculptmode_toggle`).
    public static let modeUndo = "Curve Sculpt Mode Toggle"
    /// A stroke's step (`sculpt_curves.brush_stroke`).
    public static let strokeName = "Stroke Curves Sculpt"

    public static let stateQuery = lead + "print(json.dumps(_bk_cs.state()))"

    /// Puts one of the toolbar's tools in hand (`wm.tool_set_by_id`), with the
    /// brush Blender keeps for it. Nil for a tool that is not hair's.
    public static func setTool(_ tool: ActiveTool) -> String? {
        tool.curvesTool.map { lead + "_bk_cs.set_tool('\($0)')" }
    }

    /// Makes an Essentials brush the mode's brush (the asset shelf). Blender
    /// may change the tool with it: read `CurvesSculptState.tool` back.
    public static func activate(_ brush: String) -> String {
        lead + "_bk_cs.activate(\(Bpy.quote(brush)))"
    }

    /// Blender's Size: the brush's diameter in the region's pixels, on the
    /// unified settings while the mode's Unified Size is on, as it is at first.
    public static func setSize(_ pixels: Int) -> String { lead + "_bk_cs.set_size(\(pixels))" }

    /// [ and ]: `brush.scale_size`, by Blender's 0.9 and 1 / 0.9.
    public static func scaleSize(up: Bool) -> String {
        lead + "_bk_cs.scale_size(\(up ? "1 / 0.9" : "0.9"))"
    }

    public static func setStrength(_ value: Float) -> String {
        lead + String(format: "_bk_cs.set_strength(%.4f)", min(max(value, 0), 1))
    }

    /// One of the brush's switches, by Blender's identifier: its own
    /// (`use_pressure_size`, `use_pressure_strength`, `use_frontface`) or its
    /// `curves_sculpt_settings`' (`use_length_interpolate`, …).
    public static func setOption(_ key: String, _ on: Bool) -> String {
        lead + "_bk_cs.set_option('\(key)', \(on ? "True" : "False"))"
    }

    /// One of its numbers: `add_amount`, `points_per_curve`, `curve_length`,
    /// `curve_radius`, `minimum_length`, `minimum_distance`,
    /// `density_add_attempts`.
    public static func setValue(_ key: String, _ value: Float) -> String {
        lead + String(format: "_bk_cs.set_value('%@', %.6g)", key, value)
    }

    /// One of its choices, by Blender's identifiers: `direction` (ADD,
    /// SUBTRACT), `falloff_shape` (SPHERE, PROJECTED), `density_mode` (AUTO,
    /// ADD, REMOVE).
    public static func setChoice(_ key: String, _ identifier: String) -> String {
        lead + "_bk_cs.set_choice('\(key)', \(Bpy.quote(identifier)))"
    }

    // What Blender keeps on the hair itself (`Curves`), not on the brush.

    /// Mirror X, Y or Z.
    public static func setMirror(_ axis: String, _ on: Bool) -> String {
        lead + "_bk_cs.set_mirror('\(axis)', \(on ? "True" : "False"))"
    }

    /// Surface Collision, and the distance it keeps.
    public static func setCollision(_ on: Bool) -> String {
        lead + "_bk_cs.set_collision(\(on ? "True" : "False"))"
    }

    public static func setCollisionDistance(_ value: Float) -> String {
        lead + String(format: "_bk_cs.set_collision_distance(%.6g)", value)
    }

    /// What a selection is made of: control points (POINT) or whole curves
    /// (CURVE).
    public static func setDomain(_ identifier: String) -> String {
        lead + "_bk_cs.set_domain('\(identifier)')"
    }

    /// The rows of the mode's Select and Curves menus.
    public enum Row: String, CaseIterable, Sendable {
        case all = "ALL", none = "NONE", invert = "INVERT", random = "RANDOM", endpoints = "ENDS", grow = "GROW"
        case snapDeformed = "SNAP_DEFORM", snapNearest = "SNAP_NEAREST", toParticles = "PARTICLES"

        public var label: String {
            switch self {
            case .all: return "All"
            case .none: return "None"
            case .invert: return "Invert"
            case .random: return "Select Random"
            case .endpoints: return "Endpoints"
            case .grow: return "Grow Selection"
            case .snapDeformed: return "Snap to Deformed Surface"
            case .snapNearest: return "Snap to Nearest Surface"
            case .toParticles: return "Convert to Particle System"
            }
        }

        /// What Blender's history calls it.
        public var undo: String {
            switch self {
            case .all, .none, .invert: return "(De)select All"
            case .random: return "Select Random"
            case .endpoints: return "Select Ends"
            case .grow: return "Select Grow"
            case .snapDeformed, .snapNearest: return "Snap Curves to Surface"
            case .toParticles: return "Convert Curves to Particle System"
            }
        }

        public var python: String { CurvesSculptBpy.lead + "_bk_cs.menu('\(rawValue)')" }

        /// Select, in Blender's order and with its separators.
        public static let select: [[Row]] = [[.all, .none, .invert], [.random], [.endpoints, .grow]]
        /// Curves.
        public static let curves: [[Row]] = [[.snapDeformed, .snapNearest], [.toParticles]]
    }

    // The brush's panels: the popovers of the tool header, and the Tool tab.

    /// The brush's panels, printed for `SculptBrushPanels.parse`: Blender's own
    /// panel code run for the brush in hand, so the rows are Blender's, in its
    /// order and words, greyed where it greys them, and `SculptBrushPanelsView`
    /// draws them as it draws mesh Sculpt Mode's. A panel Blender does not have
    /// for the brush is not in the answer (Add and Delete have no Falloff). The
    /// keys are those of `Popover.panels` and `toolTab`. Ask when one of them
    /// opens, and after each change while it is open.
    public static let panelsQuery = SculptBpy.panelsQuery

    /// One row written to the property it was drawn for: `owner` and `name` are
    /// the row's, `value` is Python (`True`, `0.5`, `'PROJECTED'`; for a curve,
    /// `SculptBrushPanels.python(points:)` or a `CurvePreset`). Refused in words
    /// while a stroke is down.
    public static func setPanelValue(owner: String, name: String, value: String) -> String {
        SculptBpy.setPanelValue(owner: owner, name: name, value: value)
    }

    /// The Tool tab's panels in Blender's order: Brush Settings, Stroke,
    /// Stabilize Stroke (inside Stroke), Falloff, Cursor, Symmetry.
    public static let toolTab = ["settings", "stroke", "smooth_stroke", "falloff", "cursor", "symmetry"]

    /// A popover of Blender's tool header: the words on its button, and the
    /// keys of the panels in it.
    public struct Popover: Identifiable, Equatable, Sendable {
        public let label: String
        public let panels: [String]
        public var id: String { label }
    }

    /// The popovers Blender's tool header has for a brush of this type
    /// (`CurvesSculptState.brushType`), in its order.
    public static func popovers(for brushType: String?) -> [Popover] {
        let falloff = Popover(label: "Falloff", panels: ["falloff"])
        let shape = Popover(label: "Curve Shape", panels: ["curve_shape"])
        switch brushType {
        case "COMB":
            return [Popover(label: "Brush Falloff", panels: ["falloff"]),
                    Popover(label: "Curve Falloff", panels: ["curve_falloff"])]
        case "ADD": return [shape]
        case "GROW_SHRINK": return [Popover(label: "Scaling", panels: ["scaling"]), falloff]
        case "DENSITY": return [falloff, shape]
        case "SNAKE_HOOK", "SELECTION_PAINT", "PINCH", "SMOOTH", "PUFF", "SLIDE": return [falloff]
        default: return []
        }
    }

    // The stroke, in the shapes a sculpt stroke answers with.

    public static func begin(object: String, camera: SculptCamera, viewWidth: Float,
                             viewHeight: Float, mode: SculptStrokeMode) -> String {
        lead + "print(json.dumps(_bk_cs.begin(\(Bpy.quote(object)), \(camera.python), "
            + String(format: "(%.3f, %.3f)", viewWidth, viewHeight) + ", '\(mode.rawValue)')))"
    }

    public static func chunk(_ points: [SculptPoint]) -> String {
        let list = points.map {
            String(format: "(%.3f, %.3f, %.4f, %.4f)", $0.x, $0.y, $0.pressure, $0.time)
        }.joined(separator: ", ")
        return lead + "print(json.dumps(_bk_cs.chunk([\(list)])))"
    }

    public static let end = lead + "print(json.dumps(_bk_cs.end()))"
}

/// A brush's curve in a panel: a row of kind "curve" has it in `Row.curves`,
/// one curve without a label over its clip range, to draw as the node editor
/// draws one. Written whole through `setPanelValue`.
extension SculptBrushPanels {
    /// The value for a curve whose points were dragged, added, deleted or given
    /// another handle: all of its points, in any order.
    public static func python(points: [NodeTreeState.Curves.Point]) -> String {
        "[" + points.map { String(format: "(%.5f, %.5f, '%@')", $0.x, $0.y, $0.handle) }.joined(separator: ", ") + "]"
    }

    /// The buttons Blender has under the curve, in its order and with its
    /// tooltips.
    public enum CurvePreset: String, CaseIterable, Identifiable, Sendable {
        case smooth = "SMOOTH", round = "ROUND", root = "ROOT", sharp = "SHARP", linear = "LINE", constant = "MAX"

        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .smooth: return "Smooth preset"
            case .round: return "Round preset"
            case .root: return "Root preset"
            case .sharp: return "Sharp preset"
            case .linear: return "Linear preset"
            case .constant: return "Constant preset"
            }
        }

        /// The value to write: the preset's points take the place of the curve's.
        public var python: String { "'\(rawValue)'" }
    }
}

/// What a hair object's Sculpt Mode shows, as Blender holds it
/// (`_blenderkit_curvesculpt.state`).
public struct CurvesSculptState: Decodable, Equatable, Sendable {
    public var sculpting: Bool
    /// False where this Blender's stroke operator can only be driven by a
    /// mouse (a bpy without the app's patch): the brush then cannot run.
    public var canStroke: Bool
    /// The Essentials brushes: [name, catalog under Curve Sculpt] each, the
    /// catalog Deform, Density or General.
    public var brushes: [[String]]?
    public var brush: String?
    /// `curves_sculpt_brush_type`: SELECTION_PAINT, ADD, COMB, DELETE,
    /// DENSITY, GROW_SHRINK, PINCH, PUFF, SLIDE, SMOOTH or SNAKE_HOOK.
    public var brushType: String?
    /// The tool in hand, by Blender's name (`ActiveTool.curvesTool`).
    public var tool: String?
    public var size: Int?
    public var strength: Float?
    /// The brush's switches, numbers and choices by Blender's identifier, as
    /// `setOption`, `setValue` and `setChoice` take them.
    public var options: [String: Bool]?
    public var values: [String: Float]?
    public var choices: [String: String]?
    /// [identifier, name] for each Direction the brush takes; empty for a
    /// brush with one way to go.
    public var directions: [[String]]?
    /// Mirror X, Y and Z.
    public var mirror: [Bool]?
    public var collision: Bool?
    public var collisionDistance: Float?
    /// POINT or CURVE.
    public var domain: String?
    /// The mesh the hair grows on, "" for none, and whether hair can be added
    /// to it: it has a UV map the hair is attached by.
    public var surface: String?
    public var attached: Bool?
    /// Blender's 3D View region, in its pixels: what Size is measured in.
    public var region: [Int]?

    enum CodingKeys: String, CodingKey {
        case sculpting, brushes, brush, tool, size, strength, options, values, choices, directions
        case mirror, collision, domain, surface, attached, region
        case canStroke = "can_stroke", brushType = "brush_type", collisionDistance = "collision_distance"
    }

    /// The toolbar's tool Blender has in hand.
    public var activeTool: ActiveTool? { tool.flatMap { ActiveTool(curvesTool: $0) } }

    /// Whether Ctrl turns the brush round: Grow/Shrink, Pinch, Selection
    /// Paint, and Density while its mode is Add or Remove.
    public var inverts: Bool {
        switch brushType {
        case "GROW_SHRINK", "PINCH", "SELECTION_PAINT": return true
        case "DENSITY": return choices?["density_mode"] != "AUTO"
        default: return false
        }
    }

    /// Blender's pixels to one of the 3D View's points, as a stroke is sent
    /// (`_blenderkit_sculpt.aim` fits the view into the region).
    public func regionScale(viewWidth: Float, viewHeight: Float) -> Float {
        guard let region, region.count == 2, viewWidth > 0, viewHeight > 0 else { return 1 }
        return min(1, Float(region[0]) / viewWidth, Float(region[1]) / viewHeight)
    }
}
