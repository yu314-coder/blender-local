import Foundation
import simd

/// What a Curves (hair) object's Sculpt Mode shows for each brush, and how a
/// drag in it is taken: the part that is neither drawing
/// (CurvesSculptHeader.swift) nor what Blender is sent (`CurvesSculptBpy`).
public enum CurvesSculptTools {

    /// One control of Blender's tool settings, after the brush selector.
    public enum Setting: Equatable, Sendable {
        case size
        /// `pressure`: whether Blender puts the pressure button beside it.
        case strength(pressure: Bool)
        case direction, falloffShape, count, frontFaces, densityMode, distanceMin, countMax
        case popover(CurvesSculptBpy.Popover)

        /// The word on it in Blender's header; nil where Blender draws its
        /// choices alone (Direction, Falloff Shape, Density Mode).
        public var label: String? {
            switch self {
            case .size:                 return "Size"
            case .strength:             return "Strength"
            case .count:                return "Count"
            case .frontFaces:           return "Front Faces Only"
            case .distanceMin:          return "Distance Min"
            case .countMax:             return "Count Max"
            case .popover(let popover): return popover.label
            case .direction, .falloffShape, .densityMode: return nil
            }
        }

        /// The property it writes, by Blender's identifier: a key of
        /// `CurvesSculptState`'s switches, numbers and choices. Nil for a
        /// popover.
        public var property: String? {
            switch self {
            case .size:         return "size"
            case .strength:     return "strength"
            case .direction:    return "direction"
            case .falloffShape: return "falloff_shape"
            case .count:        return "add_amount"
            case .frontFaces:   return "use_frontface"
            case .densityMode:  return "density_mode"
            case .distanceMin:  return "minimum_distance"
            case .countMax:     return "density_add_attempts"
            case .popover:      return nil
            }
        }
    }

    /// The tool settings for a brush of this type
    /// (`CurvesSculptState.brushType`), in Blender's order
    /// (`_draw_tool_settings_context_mode.SCULPT_CURVES`, 5.2.1). None without
    /// a brush.
    ///
    /// Left out: Density's button that measures Distance Min off the surface
    /// (`sculpt_curves.min_distance_edit`), which follows a mouse until it is
    /// clicked. The number is dragged here instead.
    public static func settings(for brushType: String?) -> [Setting] {
        guard let brushType else { return [] }
        let popovers = CurvesSculptBpy.popovers(for: brushType).map(Setting.popover)
        let strength = Setting.strength(pressure: brushType != "SLIDE")
        switch brushType {
        case "ADD":     return [.size, .falloffShape, .count] + popovers + [.frontFaces]
        case "DELETE":  return [.size, .falloffShape]
        case "DENSITY": return [.size, strength, .falloffShape, .densityMode, .distanceMin, .countMax] + popovers
        case "SLIDE":   return [.size, strength] + popovers
        case "GROW_SHRINK", "SELECTION_PAINT", "PINCH":
            return [.size, strength, .direction, .falloffShape] + popovers
        default:        return [.size, strength, .falloffShape] + popovers
        }
    }

    /// One choice of a setting: Blender's identifier and its name for it.
    public struct Choice: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String

        public init(_ id: String, _ name: String) {
            self.id = id
            self.name = name
        }
    }

    /// Falloff Shape, Density Mode and what a selection is made of, in
    /// Blender's order (rna, 5.2.1). A brush's Direction names its own two ways
    /// (`CurvesSculptState.directions`).
    public static let falloffShapes = [Choice("SPHERE", "Sphere"), Choice("PROJECTED", "Projected")]
    public static let densityModes = [Choice("AUTO", "Auto"), Choice("ADD", "Add"), Choice("REMOVE", "Remove")]
    public static let domains = [Choice("POINT", "Control Point"), Choice("CURVE", "Curve")]

    /// The catalogs Blender's shelf files the brushes under, a tab each.
    public static let catalogs = ["Deform", "Density", "General"]

    /// The property that holds a setting's pressure button, where it has one.
    public static func pressure(of setting: Setting) -> String? {
        switch setting {
        case .size:                     return "use_pressure_size"
        case .strength(pressure: true): return "use_pressure_strength"
        default:                        return nil
        }
    }

    /// Density's Distance Min and Count Max as Blender greys them: nothing is
    /// added while Density Mode is Remove.
    public static func isLive(_ setting: Setting, in state: CurvesSculptState) -> Bool {
        setting != .countMax || state.choices?["density_mode"] != "REMOVE"
    }

    /// What the brush in hand cannot do without and `hair` has not got, in
    /// words, before it is used; nil when nothing is missing. Add, Density and
    /// Slide place roots on the surface by its UV map, Puff turns strands to
    /// the surface's normals, and every brush that plants none needs strands
    /// to work on (`strands`, nil when they are not known).
    public static func missing(_ state: CurvesSculptState, on hair: String, strands: Int?) -> String? {
        guard let brush = state.brush, let type = state.brushType else { return nil }
        let surface = state.surface ?? ""
        if ["ADD", "DENSITY", "SLIDE", "PUFF"].contains(type), surface.isEmpty {
            return "The \(brush) brush needs the mesh this hair grows on. Choose one as Surface in the Data tab."
        }
        let plants = type == "ADD" || type == "DENSITY" && state.choices?["density_mode"] != "REMOVE"
        if plants || type == "SLIDE", state.attached == false {
            return "The \(brush) brush places hair by its surface's UV map. Give \(surface) a UV map, "
                + "then choose it as UV Map in the Data tab."
        }
        if !plants, strands == 0 {
            return "\(hair) has no hair to sculpt yet. Plant some with the Add brush first."
        }
        return nil
    }

    /// Why a row of the Select or Curves menu that Blender greys, or that would
    /// change nothing, cannot run, in words; nil for one that can. Endpoints
    /// selects control points, the Curves menu's rows need the surface the hair
    /// grows on, and all but the first three need strands.
    public static func refusal(of row: CurvesSculptBpy.Row, in state: CurvesSculptState?, on hair: String = "",
                               strands: Int? = nil) -> String? {
        switch row {
        case .all, .none, .invert:
            return nil
        case .endpoints where state?.domain == "CURVE":
            return "Endpoints are control points. Set the selection to Control Point first."
        case .snapDeformed, .snapNearest, .toParticles:
            guard state?.surface?.isEmpty == false else {
                return "This hair has no surface. Choose one as Surface in the Data tab."
            }
        default:
            break
        }
        return strands == 0 ? "\(hair) has no hair yet. Plant some with the Add brush first." : nil
    }

    /// How far Grow Selection reaches at first, printed as a number: to the
    /// next control point along a strand, or for whole curves to the strands
    /// beside the selected ones.
    public static let growDistanceQuery = CurvesSculptBpy.lead
        + "print(json.dumps(_bk_cs._grow_step(_bk_cs._require_mode('Select Grow').data)))"

    /// What a drag does with a hair tool in hand, and what the keys held with
    /// it do (Blender's Sculpt Curves keymap): Ctrl turns round the brushes
    /// that go two ways, Shift smooths, and with Selection Paint keeps what is
    /// selected already.
    public static func hints(_ tool: ActiveTool, _ state: CurvesSculptState?) -> [(gesture: String, action: String)] {
        guard tool.curvesTool != nil else { return [("Drag", tool.label)] }
        if tool == .curvesSelect || state?.brushType == "SELECTION_PAINT" {
            return [("Drag", "Select"), ("Ctrl Drag", "Deselect"), ("Shift Drag", "Extend"),
                    ("Drag elsewhere", "Rotate View")]
        }
        let inverts = state?.inverts == true
        return [("Drag", tool == .curvesBrush ? "Sculpt" : tool.label)] + (inverts ? [("Ctrl Drag", "Invert")] : [])
            + [("Shift Drag", "Smooth"), ("Drag elsewhere", "Rotate View")]
    }

    /// The least a brush reaches for `fingerOrbits`: about a fingertip, in the
    /// 3D View's points.
    public static let leastReach: Float = 22

    /// Whether a finger's drag that came down at `down` turns the view rather
    /// than strokes: no strand is within the brush's `reach`, and the surface
    /// the hair grows on is not under it. `down`, `view` and `reach` in the 3D
    /// View's points, `toClip` from the hair's space to the view.
    public static func fingerOrbits(from down: SIMD2<Float>, strands: HairStrands?, toClip: simd_float4x4,
                                    view: SIMD2<Float>, reach: Float, overSurface: () -> Bool) -> Bool {
        if overSurface() { return false }
        return strands?.nearest(to: down, toClip: toClip, size: view, within: max(reach, leastReach)) == nil
    }
}

public extension CurvesSculptState {
    /// The brushes in the shelf's order: by catalog, then by name.
    var shelf: [(name: String, catalog: String)] {
        let order = CurvesSculptTools.catalogs
        return (brushes ?? []).filter { $0.count == 2 }.map { (name: $0[0], catalog: $0[1]) }.sorted {
            let a = order.firstIndex(of: $0.catalog) ?? order.count, b = order.firstIndex(of: $1.catalog) ?? order.count
            return a != b ? a < b : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    /// The brush's circle in the 3D View's points: Blender's Size is its
    /// diameter in the region's pixels.
    func brushDiameter(viewWidth: Float, viewHeight: Float) -> Float? {
        guard let size else { return nil }
        return Float(size) / regionScale(viewWidth: viewWidth, viewHeight: viewHeight)
    }
}

public extension SculptStrokeMode {
    /// How a stroke begun with these keys down runs, as Blender's keymaps have
    /// it in every Sculpt Mode: Ctrl turns the brush round, Shift smooths. With
    /// both down, which Blender gives to no stroke, Ctrl counts.
    static func held(control: Bool, shift: Bool) -> SculptStrokeMode {
        control ? .invert : shift ? .smooth : .normal
    }
}

public extension InteractionMode {
    /// One of Blender's three Sculpt Modes: a mesh's, hair's or a Grease
    /// Pencil object's. All are labelled "Sculpt Mode", so a mode is never
    /// looked up by its label.
    var isSculptMode: Bool { self == .sculpt || self == .sculptCurves || self == .sculptGreasePencil }

    /// Whether a tool can be in hand in this mode. Hair's and a Grease Pencil
    /// object's Sculpt Modes have the tools of their toolbars and no others: a
    /// select tool there would pick objects under a mode that has none to pick.
    func takes(_ tool: ActiveTool) -> Bool {
        switch self {
        case .sculptCurves:       return ActiveTool.groups(for: self).joined().contains(tool)
        case .sculptGreasePencil: return tool.annotateMode != nil || ActiveTool.groups(for: self).joined().contains(tool)
        default:                  return true
        }
    }
}

public extension LastOperator {
    /// Select Random, Endpoints and Grow Selection of the hair Select menu, run
    /// so that Blender's settings for them open in Adjust Last Operation, with
    /// its labels and defaults (rna and each operator's own panel, 5.2.1). Nil
    /// for the rows that have none to adjust.
    ///
    /// Grow Selection is a drag in Blender, whose distance its panel holds
    /// afterwards; here the row grows by `distance`
    /// (`CurvesSculptTools.growDistanceQuery`) and the panel's number is the
    /// drag.
    static func curvesSculpt(_ row: CurvesSculptBpy.Row, distance: Double = 0.1) -> LastOperator? {
        let call: String, parameters: [Parameter]
        switch row {
        case .random:
            var min = factor("min", "Min", 0), probability = factor("probability", "Probability", 0.5)
            min.shownWhen = Parameter.Condition("partial", is: 1)
            probability.shownWhen = Parameter.Condition("partial", isNot: 1)
            call = "bpy.ops.sculpt_curves.select_random"
            parameters = [
                Parameter(key: "seed", label: "Seed", kind: .integer, value: 0,
                          softMin: 0, softMax: 10_000, step: 0.1),
                check("constant_per_curve", "Constant per Curve", true),
                check("partial", "Partial", false),
                min, probability,
            ]
        case .endpoints:
            call = "bpy.ops.curves.select_ends"
            parameters = [count("amount_start", "Amount Start", 0), count("amount_end", "End", 1)]
        case .grow:
            call = "bpy.ops.sculpt_curves.select_grow"
            parameters = [Parameter(key: "distance", label: "Distance", kind: .float, value: distance,
                                    softMin: -10, softMax: 10, step: max(distance / 50, 0.0001))]
        default:
            return nil
        }
        var op = LastOperator(name: row.undo, call: call, parameters: parameters, restoration: .throughBlenderUndo)
        op.modeOverride = InteractionMode.sculptCurves.bpyMode
        op.within = "_blenderkit_context.temp_override_view3d(\(Bpy.quote(row.undo)))"
        if row == .grow {
            // Blender measures from what is selected to what is not.
            op.refusal = "Grow Selection needs some of the hair selected and some of it not."
        }
        return op
    }

    private static func check(_ key: String, _ label: String, _ on: Bool) -> Parameter {
        Parameter(key: key, label: label,
                  kind: .literal([Parameter.Option("False", "Off"), Parameter.Option("True", "On")]),
                  value: on ? 1 : 0, softMin: 0, softMax: 1, step: 0.02)
    }

    private static func factor(_ key: String, _ label: String, _ value: Double) -> Parameter {
        Parameter(key: key, label: label, kind: .float, value: value,
                  softMin: 0, softMax: 1, step: 0.005, unit: NumberFieldUnit.none)
    }

    private static func count(_ key: String, _ label: String, _ value: Double) -> Parameter {
        Parameter(key: key, label: label, kind: .integer, value: value, softMin: 0, softMax: 1000, step: 0.05)
    }
}

public extension BKObject {
    /// The Sculpt Mode Blender's mode menu has for this object, nil for a kind
    /// that has none.
    var sculptMode: InteractionMode? {
        switch blenderType {
        case "MESH":         return .sculpt
        case "CURVES":       return .sculptCurves
        case "GREASEPENCIL": return .sculptGreasePencil
        default:             return nil
        }
    }
}
