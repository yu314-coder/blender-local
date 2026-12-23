import Foundation

// Sculpt Mode with Blender's own brushes. Everything here is the Python the
// interface sends to `_blenderkit_sculpt` (Resources/python/site), and the
// shapes of what it prints back; the brushes, the strokes, the undo steps and
// the operators are Blender's. See that module for what was measured.

/// The app's 3D View camera, as `_blenderkit_sculpt.aim` takes it: the same
/// numbers `ViewportCamera` holds, so Blender's 3D View is aimed where the
/// reader is looking.
public struct SculptCamera: Equatable, Sendable {
    public var target: SIMD3<Float>
    public var distance: Float
    public var azimuth: Float
    public var elevation: Float
    public var fovY: Float
    public var orthographic: Bool
    public var near: Float
    public var far: Float
    /// The view's roll about its own axis (`ViewportCamera.roll`).
    public var roll: Float

    public init(target: SIMD3<Float>, distance: Float, azimuth: Float, elevation: Float,
                fovY: Float, orthographic: Bool, near: Float, far: Float, roll: Float = 0) {
        self.target = target; self.distance = distance
        self.azimuth = azimuth; self.elevation = elevation
        self.fovY = fovY; self.orthographic = orthographic
        self.near = near; self.far = far; self.roll = roll
    }

    /// The Python dict literal `_blenderkit_sculpt.begin` reads.
    public var python: String {
        func n(_ v: Float) -> String { String(format: "%.9g", Double(v)) }
        return "dict(target=(\(n(target.x)), \(n(target.y)), \(n(target.z))), "
            + "distance=\(n(distance)), azimuth=\(n(azimuth)), elevation=\(n(elevation)), "
            + "fov_y=\(n(fovY)), ortho=\(orthographic ? "True" : "False"), "
            + "near=\(n(near)), far=\(n(far))" + (roll == 0 ? "" : ", roll=\(n(roll))") + ")"
    }
}

/// One point of a stroke, in the 3D View's points (top-left origin), with the
/// pressure Blender's stroke takes (1 for a finger) and when it was made.
public struct SculptPoint: Equatable, Sendable {
    public var x: Float
    public var y: Float
    public var pressure: Float
    public var time: Double

    public init(x: Float, y: Float, pressure: Float = 1, time: Double) {
        self.x = x; self.y = y; self.pressure = pressure; self.time = time
    }
}

/// `brush_stroke`'s mode: a plain stroke, Blender's Ctrl (the brush's other
/// direction) or its Shift (Smooth).
public enum SculptStrokeMode: String, CaseIterable, Sendable {
    case normal = "NORMAL", invert = "INVERT", smooth = "SMOOTH"

    public var label: String {
        switch self {
        case .normal: return "Regular"
        case .invert: return "Invert"
        case .smooth: return "Smooth"
        }
    }
}

/// Mask ▸ Clear, Invert and Fill: `paint.mask_flood_fill`.
public enum SculptMaskAction: String, CaseIterable, Sendable {
    case clear = "CLEAR", invert = "INVERT", fill = "FILL"

    public var label: String {
        switch self {
        case .clear:  return "Clear Mask"
        case .invert: return "Invert Mask"
        case .fill:   return "Fill Mask"
        }
    }
}

/// Face Sets ▸ Initialize: `sculpt.face_sets_init(mode=…)`.
public enum SculptFaceSetInit: String, CaseIterable, Sendable {
    case looseParts = "LOOSE_PARTS", materials = "MATERIALS", normals = "NORMALS"
    case uvSeams = "UV_SEAMS", creases = "CREASES", sharpEdges = "SHARP_EDGES"

    public var label: String {
        switch self {
        case .looseParts: return "By Loose Parts"
        case .materials:  return "By Materials"
        case .normals:    return "By Normals"
        case .uvSeams:    return "By UV Seams"
        case .creases:    return "By Edge Creases"
        case .sharpEdges: return "By Sharp Edges"
        }
    }
}

/// What the sculpt header shows, as Blender holds it (`_blenderkit_sculpt.state`).
public struct SculptState: Decodable, Equatable, Sendable {
    public struct Multires: Decodable, Equatable, Sendable {
        public var name: String
        public var levels: Int
        public var sculptLevels: Int
        public var totalLevels: Int
        enum CodingKeys: String, CodingKey {
            case name, levels
            case sculptLevels = "sculpt_levels", totalLevels = "total_levels"
        }
    }

    public var real: Bool
    public var essentials: Bool
    public var object: String?
    public var mode: String
    public var brush: String?
    /// Blender's 3D View region, in pixels.
    public var region: [Int]?
    /// Brush Size: a diameter in the region's pixels.
    public var size: Int?
    public var strength: Double?
    public var unifiedSize: Bool?
    public var unifiedStrength: Bool?
    public var brushType: String?
    public var strokeMethod: String?
    public var strategy: String?
    public var detailType: String?
    public var detailSize: Double?
    public var detailPercent: Double?
    public var detailResolution: Double?
    public var dyntopo: Bool?
    public var voxelSize: Double?
    public var vertices: Int?
    public var faces: Int?
    public var multires: Multires?
    /// Masked vertices; nil where Blender holds a mask no script can read —
    /// on a Multires level, whose mask is in grid layers.
    public var masked: Int?
    public var faceSets: Int?
    /// The object's world scale: the voxel size is in its own units.
    public var scale: [Double]?
    /// The most base-mesh vertices a Multires is sculpted on here
    /// (`_blenderkit_sculpt.MULTIRES_BASE_BUDGET`).
    public var multiresBaseBudget: Int?
    /// How many steps Blender's undo stack holds, read from it; nil where it
    /// cannot be read, and then a stroke's steps are counted as they are made.
    public var undoStack: Int?
    /// Blender's sculpt pivot in world space, where it can be read (`pivot_now`).
    public var pivot: [Double]?

    enum CodingKeys: String, CodingKey {
        case real, essentials, object, mode, brush, region, size, strength, strategy
        case unifiedSize = "unified_size", unifiedStrength = "unified_strength"
        case brushType = "brush_type", strokeMethod = "stroke_method"
        case detailType = "detail_type", detailSize = "detail_size"
        case detailPercent = "detail_percent", detailResolution = "detail_resolution"
        case dyntopo, voxelSize = "voxel_size", vertices, faces, multires, masked, scale
        case faceSets = "face_sets", undoStack = "undo_stack", pivot
        case multiresBaseBudget = "multires_base_budget"
    }

    /// Whether the object's scale makes its own units — the voxel size's —
    /// differ from the scene's.
    public var isScaled: Bool {
        guard let scale, scale.count == 3 else { return false }
        return scale.contains { abs(abs($0) - 1) > 1e-4 }
    }

    /// The voxel size in the scene's metres, where the object's scale is the
    /// same on every axis; nil otherwise.
    public var voxelSizeInScene: Double? {
        guard let voxelSize, let scale, scale.count == 3 else { return nil }
        let s = scale.map(abs)
        guard let first = s.first, s.allSatisfy({ abs($0 - first) <= 1e-6 * max(1, first) }) else { return nil }
        return voxelSize * first
    }

    /// Whether a Multires on this mesh would be over the base budget.
    public var multiresOverBudget: Bool {
        guard let vertices, let multiresBaseBudget else { return false }
        return vertices > multiresBaseBudget
    }

    /// The last line of `text` that decodes.
    public static func parse(_ text: String) -> SculptState? {
        SculptJSON.last(SculptState.self, in: text)
    }

    /// The Detailing value the header edits: Blender's field for the method
    /// in use — pixels for Relative, a percentage of the brush for Brush, a
    /// resolution for Constant and Manual.
    public var detailValue: Double? {
        switch detailType {
        case "RELATIVE": return detailSize
        case "BRUSH":    return detailPercent
        case .some:      return detailResolution
        case .none:      return nil
        }
    }

    /// What Blender's Dyntopo popover calls that field: the property's own
    /// name (`Sculpt.detail_size`, `detail_percent`,
    /// `constant_detail_resolution` in 5.2.1).
    public var detailLabel: String {
        switch detailType {
        case "RELATIVE": return "Detail Size"
        case "BRUSH":    return "Detail Percentage"
        default:         return "Resolution"
        }
    }

    public var detailUnit: String {
        switch detailType {
        case "RELATIVE": return "px"
        case "BRUSH":    return "%"
        default:         return ""
        }
    }

    /// Region pixels per 3D View point for a view of this size — the scale
    /// `_blenderkit_sculpt.mapping` strokes with — so Blender's Size can be
    /// drawn as the circle it covers. 1 when Blender's region is not known.
    public func regionScale(viewWidth: Float, viewHeight: Float) -> Float {
        guard let region, region.count == 2, viewWidth > 0, viewHeight > 0 else { return 1 }
        return min(1, Float(region[0]) / viewWidth, Float(region[1]) / viewHeight)
    }
}

/// `_blenderkit_sculpt.begin`'s answer.
public struct SculptStrokeStart: Decodable, Equatable, Sendable {
    public var strategy: String
    public var brush: String
    public var scale: Double
    public var region: [Int]
}

/// `_blenderkit_sculpt.transform_preview`'s answer: where the pivot is in the
/// 3D View's points, and what the preview cost.
public struct SculptTransformPreview: Decodable, Equatable, Sendable {
    public var pivot: [Double]?
    public var ms: Double
    public var pushed: Bool
}

/// `_blenderkit_sculpt.chunk`'s answer.
public struct SculptChunkResult: Decodable, Equatable, Sendable {
    public var dabs: Int
    public var applied: Bool
    public var strategy: String
    public var strokeMs: Double
    public var mirrorMs: Double
    public var runMs: Double?
    public var undoMs: Double?
    public var cut: Bool?

    enum CodingKeys: String, CodingKey {
        case dabs, applied, strategy, cut
        case strokeMs = "stroke_ms", mirrorMs = "mirror_ms", runMs = "run_ms", undoMs = "undo_ms"
    }
}

/// `_blenderkit_sculpt.end`'s answer: how many of Blender's undo steps the
/// stroke is, and what it cost.
public struct SculptStrokeEnd: Decodable, Equatable, Sendable {
    public var pushed: Int
    public var counted: Bool
    public var chunks: Int
    public var cuts: Int
    public var dabs: Int
    public var strategy: String
    public var strokeMs: [Double]
    public var mirrorMs: [Double]
    /// Why a stroke gathered for the lift (on a Multires level) was not made.
    public var refused: String?
    /// The name Blender's undo history gave the stroke — its brush's, "Draw
    /// Brush" — which the app's history records it under too. Nil when the
    /// stack could not be read.
    public var step: String?
    /// How many vertices lay inside the brush where the stroke began, on a
    /// mesh coarse enough for that to matter (`_under_brush`); nil otherwise.
    public var under: Int?

    enum CodingKeys: String, CodingKey {
        case pushed, counted, chunks, cuts, dabs, strategy, refused, step, under
        case strokeMs = "stroke_ms", mirrorMs = "mirror_ms"
    }
}

enum SculptJSON {
    /// Blender's operators may print before the answer, so the last line that
    /// decodes wins.
    static func last<T: Decodable>(_ type: T.Type, in text: String) -> T? {
        for line in text.split(separator: "\n").reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("{") || trimmed.hasPrefix("["),
                  let data = trimmed.data(using: .utf8),
                  let value = try? JSONDecoder().decode(T.self, from: data) else { continue }
            return value
        }
        return nil
    }
}

/// When a stroke's points go to Blender.
///
/// Each chunk replays the stroke so far as one of Blender's strokes and
/// mirrors the object, on the main thread, so it holds the interface while it
/// runs. Sending one per touch event would spend every frame in Blender on a
/// heavy mesh; sending only at the end would show nothing while the finger
/// moves. So the first point goes at once — the dab appears under the finger —
/// and then a chunk goes once `interval` has passed since the last one, and
/// never sooner than the last one's cost again: the interface keeps at least
/// half of every second to draw and take touches in.
public struct SculptStreamPolicy: Equatable, Sendable {
    /// Seconds between chunks at the least.
    public var interval: Double
    /// Times the last chunk's cost the next one waits, at the least.
    public var costFactor: Double

    public private(set) var lastSent: Double?
    public private(set) var lastCost: Double = 0

    public init(interval: Double = 1.0 / 30.0, costFactor: Double = 1.0) {
        self.interval = interval
        self.costFactor = costFactor
    }

    /// Whether the points waiting at `now` go now.
    public func shouldSend(at now: Double, pending: Int) -> Bool {
        guard pending > 0 else { return false }
        guard let lastSent else { return true }
        return now - lastSent >= max(interval, lastCost * costFactor)
    }

    /// A chunk went at `now` and took `cost` seconds.
    public mutating func sent(at now: Double, cost: Double) {
        lastSent = now + cost
        lastCost = cost
    }
}

/// The Python for Sculpt Mode.
public enum SculptBpy {
    static let lead = "import json, _blenderkit_sculpt as _bk_sculpt\n"

    /// What the header shows (`SculptState`), printed as one line of JSON.
    public static let stateQuery = lead + "print(json.dumps(_bk_sculpt.state()))"

    /// Blender's Essentials sculpt brushes, by name.
    public static let brushesQuery = lead + "print(json.dumps(_bk_sculpt.brushes()))"

    public static func begin(object: String, camera: SculptCamera, viewWidth: Float,
                             viewHeight: Float, mode: SculptStrokeMode) -> String {
        lead + "print(json.dumps(_bk_sculpt.begin(\(Bpy.quote(object)), \(camera.python), "
            + String(format: "(%.3f, %.3f)", viewWidth, viewHeight)
            + ", '\(mode.rawValue)')))"
    }

    public static func chunk(_ points: [SculptPoint]) -> String {
        let list = points.map {
            String(format: "(%.3f, %.3f, %.4f, %.4f)", $0.x, $0.y, $0.pressure, $0.time)
        }.joined(separator: ", ")
        return lead + "print(json.dumps(_bk_sculpt.chunk([\(list)])))"
    }

    public static let end = lead + "print(json.dumps(_bk_sculpt.end()))"

    // Settings: no undo step, as Blender pushes none for a brush setting.

    public static func activate(_ brush: String) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.activate(\(Bpy.quote(brush)))"
    }

    public static func setSize(_ pixels: Int) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.set_size(\(max(1, pixels)))"
    }

    public static func setStrength(_ value: Float) -> String {
        "import _blenderkit_sculpt\n"
            + String(format: "_blenderkit_sculpt.set_strength(%.4f)", min(max(value, 0), 10))
    }

    public static func setDetail(_ value: Float) -> String {
        "import _blenderkit_sculpt\n" + String(format: "_blenderkit_sculpt.set_detail(%.4f)", value)
    }

    public static func setVoxelSize(_ value: Float) -> String {
        "import _blenderkit_sculpt\n" + String(format: "_blenderkit_sculpt.set_voxel_size(%.6f)", value)
    }

    // Operations: each an undo step, named as Blender names the operator.

    public static func dyntopo(_ on: Bool) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.dyntopo(\(on ? "True" : "False"))"
    }
    public static let dyntopoUndo = "Dynamic Topology Toggle"

    public static let voxelRemesh = "import _blenderkit_sculpt\n_blenderkit_sculpt.voxel_remesh()"
    public static let voxelRemeshUndo = "Voxel Remesh"
    /// Shade Smooth or Shade Flat from Sculpt Mode (`shade`).
    public static func shade(smooth: Bool) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.shade(\(smooth ? "True" : "False"))"
    }
    /// The too-few-vertices card's Remesh (`remesh_for_sculpting`).
    public static let remeshForSculpting = "import _blenderkit_sculpt\n_blenderkit_sculpt.remesh_for_sculpting()"

    public static let multiresSubdivide = "import _blenderkit_sculpt\n_blenderkit_sculpt.multires_subdivide()"
    public static let multiresSubdivideUndo = "Multires Subdivide"

    public static func mask(_ action: SculptMaskAction) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.mask('\(action.rawValue)')"
    }
    public static let maskUndo = "Mask Flood Fill"

    public static func faceSetsInit(_ mode: SculptFaceSetInit) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.face_sets_init('\(mode.rawValue)')"
    }
    public static let faceSetsInitUndo = "Init Face Sets"

    public static let faceSetFromMask = "import _blenderkit_sculpt\n_blenderkit_sculpt.face_set_from_mask()"
    public static let faceSetFromMaskUndo = "Create Face Set"

    // The toolbar's gesture tools, Visibility, Mesh Filter and the Brush panel.

    public static func gesture(tool: String, shape: String, points: [CGPoint], camera: SculptCamera,
                               viewWidth: Float, viewHeight: Float, invert: Bool, trimMode: String) -> String {
        let list = points.map { String(format: "(%.2f, %.2f)", $0.x, $0.y) }.joined(separator: ", ")
        return "import _blenderkit_sculpt\n_blenderkit_sculpt.gesture('\(tool)', '\(shape)', [\(list)], \(camera.python), "
            + String(format: "(%.3f, %.3f)", viewWidth, viewHeight)
            + ", invert=\(invert ? "True" : "False"), trim_mode='\(trimMode)')"
    }

    public static let trimModes: [(id: String, name: String)] =
        [("DIFFERENCE", "Difference"), ("UNION", "Union"), ("JOIN", "Join")]

    /// One row of Blender's Sculpt, Mask or Face Sets menu
    /// (`_blenderkit_sculpt.MENU`).
    public static func menu(_ key: String) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.menu('\(key)')"
    }

    /// A menu row: the key, the name Blender's menu gives it and the undo
    /// step Blender names its operator. An empty key is a separator.
    public struct MenuRow: Sendable, Identifiable {
        public let key: String
        public let name: String
        public let undo: String
        public var id: String { key + name }
        public static let separator = MenuRow(key: "", name: "", undo: "")
        init(_ key: String, _ name: String, _ undo: String) { self.key = key; self.name = name; self.undo = undo }
        init(key: String, name: String, undo: String) { self.key = key; self.name = name; self.undo = undo }
    }

    // VIEW3D_MT_sculpt, 5.2.1, in its order.
    public static let sculptVisibilityRows: [MenuRow] = [
        MenuRow("fs_toggle_visibility", "Toggle Visibility", "Face Sets Visibility"),
        MenuRow("fs_hide_active", "Hide Active Face Set", "Face Sets Visibility"),
        MenuRow("show_all", "Show All", "Hide/Show All"),
        MenuRow("invert_visible", "Invert Visible", "Invert Visibility"),
        MenuRow("hide_masked", "Hide Masked", "Hide/Show Masked"),
        MenuRow("grow_visibility", "Grow Visibility", "Visibility Filter"),
        MenuRow("shrink_visibility", "Shrink Visibility", "Visibility Filter")]
    public static let sculptFairRows: [MenuRow] = [
        MenuRow("fair_positions", "Fair Positions", "Edit Face Set"),
        MenuRow("fair_tangency", "Fair Tangency", "Edit Face Set")]
    public static let sculptFilterRows: [MenuRow] = [
        MenuRow("filter_SMOOTH", "Smooth", "Filter Mesh"),
        MenuRow("filter_SURFACE_SMOOTH", "Surface Smooth", "Filter Mesh"),
        MenuRow("filter_INFLATE", "Inflate", "Filter Mesh"),
        MenuRow("filter_RELAX", "Relax Topology", "Filter Mesh"),
        MenuRow("filter_RELAX_FACE_SETS", "Relax Face Sets", "Filter Mesh"),
        MenuRow("filter_SHARPEN", "Sharpen", "Filter Mesh"),
        MenuRow("filter_ENHANCE_DETAILS", "Enhance Details", "Filter Mesh"),
        MenuRow("filter_ERASE_DISPLACEMENT", "Erase Multires Displacement", "Filter Mesh"),
        MenuRow("filter_RANDOM", "Randomize", "Filter Mesh")]
    public static let sculptPivotRows: [MenuRow] = [
        MenuRow("pivot_ORIGIN", "Pivot to Origin", "Set Pivot Position"),
        MenuRow("pivot_UNMASKED", "Pivot to Unmasked", "Set Pivot Position"),
        MenuRow("pivot_BORDER", "Pivot to Mask Border", "Set Pivot Position")]
    public static let toSphereRow = MenuRow("to_sphere", "To Sphere", "Filter Mesh")
    public static let optimizeRow = MenuRow("optimize", "Rebuild BVH", "Rebuild BVH")

    // VIEW3D_MT_mask, 5.2.1, in its order; the gesture rows between the
    // first and second group pick the toolbar's tools.
    public static let maskFillRows: [MenuRow] = [
        MenuRow("mask_fill", "Fill Mask", "Mask Flood Fill"),
        MenuRow("mask_clear", "Clear Mask", "Mask Flood Fill"),
        MenuRow("mask_invert", "Invert Mask", "Mask Flood Fill")]
    public static let maskFilterRows: [MenuRow] = [
        MenuRow("mask_smooth", "Smooth Mask", "Mask Filter"),
        MenuRow("mask_sharpen", "Sharpen Mask", "Mask Filter"),
        MenuRow("mask_grow", "Grow Mask", "Mask Filter"),
        MenuRow("mask_shrink", "Shrink Mask", "Mask Filter"),
        MenuRow("mask_contrast_increase", "Increase Contrast", "Mask Filter"),
        MenuRow("mask_contrast_decrease", "Decrease Contrast", "Mask Filter")]
    public static let maskSliceRows: [MenuRow] = [
        MenuRow("mask_slice", "Mask Slice", "Mask Slice"),
        MenuRow("mask_slice_fill", "Mask Slice and Fill Holes", "Mask Slice")]
    public static let maskFromRows: [MenuRow] = [
        MenuRow("mask_from_cavity", "Mask from Cavity", "Mask From Cavity"),
        MenuRow("mask_from_boundary", "Mask from Mesh Boundary", "Mask From Boundary"),
        MenuRow("mask_from_face_sets", "Mask from Face Sets Boundary", "Mask From Boundary")]
    public static let maskRandomRows: [MenuRow] = [
        MenuRow("mask_random_vertex", "Per Vertex", "Init Mask"),
        MenuRow("mask_random_face_set", "Per Face Set", "Init Mask"),
        MenuRow("mask_random_loose", "Per Loose Part", "Init Mask")]

    // VIEW3D_MT_face_sets and VIEW3D_MT_face_sets_init, 5.2.1.
    public static let faceSetCreateRows: [MenuRow] = [
        MenuRow("fs_from_masked", "Face Set from Masked", "Create Face Set"),
        MenuRow("fs_from_visible", "Face Set from Visible", "Create Face Set"),
        MenuRow("fs_from_selection", "Face Set from Edit Mode Selection", "Create Face Set")]
    public static let faceSetInitRows: [MenuRow] = [
        MenuRow("fs_init_LOOSE_PARTS", "By Loose Parts", "Init Face Sets"),
        MenuRow("fs_init_FACE_SET_BOUNDARIES", "By Face Set Boundaries", "Init Face Sets"),
        MenuRow("fs_init_MATERIALS", "By Materials", "Init Face Sets"),
        MenuRow("fs_init_NORMALS", "By Normals", "Init Face Sets"),
        MenuRow("fs_init_UV_SEAMS", "By UV Seams", "Init Face Sets"),
        MenuRow("fs_init_CREASES", "By Edge Creases", "Init Face Sets"),
        MenuRow("fs_init_BEVEL_WEIGHT", "By Edge Bevel Weight", "Init Face Sets"),
        MenuRow("fs_init_SHARP_EDGES", "By Sharp Edges", "Init Face Sets")]
    public static let faceSetEditRows: [MenuRow] = [
        MenuRow("fs_grow", "Grow Face Set", "Edit Face Set"),
        MenuRow("fs_shrink", "Shrink Face Set", "Edit Face Set")]
    public static let faceSetRandomizeRow = MenuRow("fs_randomize_colors", "Randomize Colors", "Randomize Face Sets Colors")

    public static func visibility(_ action: String) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.visibility('\(action)')"
    }
    /// Sculpt ▸ Show All, Invert Visible and Hide Masked, with the steps
    /// Blender names their operators.
    public static let visibilityRows: [(id: String, name: String, undo: String)] =
        [("SHOW_ALL", "Show All", "Hide/Show All"), ("INVERT", "Invert Visible", "Visibility Invert"),
         ("HIDE_MASKED", "Hide Masked", "Hide/Show Masked")]

    public static func meshFilter(_ type: String, strength: Float) -> String {
        "import _blenderkit_sculpt\n" + String(format: "_blenderkit_sculpt.mesh_filter('%@', %.4f)", type, strength)
    }
    public static let meshFilterUndo = "Filter Mesh"

    private static func point(_ p: CGPoint) -> String { String(format: "(%.2f, %.2f)", p.x, p.y) }
    private static func flag(_ on: Bool) -> String { on ? "True" : "False" }

    public static func colorFilter(_ type: String, strength: Float, fill: SIMD3<Float>) -> String {
        "import _blenderkit_sculpt\n" + String(format: "_blenderkit_sculpt.color_filter('%@', %.4f, (%.5f, %.5f, %.5f))",
                                               type, strength, fill.x, fill.y, fill.z)
    }
    public static let colorFilterUndo = "Filter Color"

    public static let faceSetEditModes: [(id: String, name: String)] =
        [("GROW", "Grow Face Set"), ("SHRINK", "Shrink Face Set"), ("DELETE_GEOMETRY", "Delete Geometry"),
         ("FAIR_POSITIONS", "Fair Positions"), ("FAIR_TANGENCY", "Fair Tangency")]

    public static func faceSetEdit(at p: CGPoint, camera: SculptCamera, viewWidth: Float, viewHeight: Float,
                                   mode: String, modifyHidden: Bool) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.face_set_edit(\(point(p)), \(camera.python), "
            + String(format: "(%.3f, %.3f)", viewWidth, viewHeight)
            + ", mode='\(mode)', modify_hidden=\(flag(modifyHidden)))"
    }
    public static let faceSetEditUndo = "Edit Face Set"

    public static func maskByColor(at p: CGPoint, camera: SculptCamera, viewWidth: Float, viewHeight: Float,
                                   threshold: Float, contiguous: Bool, invert: Bool, preserve: Bool) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.mask_by_color(\(point(p)), \(camera.python), "
            + String(format: "(%.3f, %.3f), threshold=%.4f", viewWidth, viewHeight, threshold)
            + ", contiguous=\(flag(contiguous)), invert=\(flag(invert)), preserve=\(flag(preserve)))"
    }
    public static let maskByColorUndo = "Mask by Color"

    public static let pivots: [(id: String, name: String)] =
        [("ORIGIN", "Origin"), ("UNMASKED", "Unmasked"), ("BORDER", "Mask Border")]

    public static func transform(_ kind: String, from a: CGPoint, to b: CGPoint, camera: SculptCamera,
                                 viewWidth: Float, viewHeight: Float, pivot: String? = nil,
                                 value: SculptGizmoValue? = nil) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.transform('\(kind)', \(point(a)), \(point(b)), \(camera.python), "
            + String(format: "(%.3f, %.3f)", viewWidth, viewHeight) + (pivot.map { ", pivot='\($0)'" } ?? "")
            + (value.map { ", value=\($0.python)" } ?? "") + ")"
    }

    /// The transform so far, shown while the drag is down
    /// (`_blenderkit_sculpt.transform_preview`): no step of the history.
    public static func transformPreview(_ kind: String, from a: CGPoint, to b: CGPoint, camera: SculptCamera,
                                        viewWidth: Float, viewHeight: Float, pivot: String? = nil,
                                        value: SculptGizmoValue? = nil) -> String {
        lead + "print(json.dumps(_bk_sculpt.transform_preview('\(kind)', \(point(a)), \(point(b)), \(camera.python), "
            + String(format: "(%.3f, %.3f)", viewWidth, viewHeight) + (pivot.map { ", pivot='\($0)'" } ?? "")
            + (value.map { ", value=\($0.python)" } ?? "") + ")))"
    }

    /// What a handle of the gizmo worked out for Move, Rotate or Scale in
    /// Sculpt Mode, in world space (`_blenderkit_sculpt._transform_apply`).
    public enum SculptGizmoValue: Equatable, Sendable {
        case move(SIMD3<Float>)
        /// A right-handed turn about `axis`.
        case rotate(axis: SIMD3<Float>, angle: Float)
        /// Factors along the gizmo's `axes`.
        case scale(SIMD3<Float>, axes: [SIMD3<Float>])

        var python: String {
            func tuple(_ v: SIMD3<Float>) -> String { String(format: "(%.6f, %.6f, %.6f)", v.x, v.y, v.z) }
            switch self {
            case .move(let v): return "dict(vector=\(tuple(v)))"
            case .rotate(let axis, let angle): return "dict(axis=\(tuple(axis)), angle=" + String(format: "%.6f", angle) + ")"
            case .scale(let f, let axes):
                return "dict(factors=\(tuple(f)), axes=(" + axes.map(tuple).joined(separator: ", ") + "))"
            }
        }
    }

    /// Gives the shown transform up, the mesh back as it was.
    public static let transformPreviewEnd = lead + "print(json.dumps(_bk_sculpt.preview_end(show=True)))"

    private static func list(_ xs: [CGFloat]) -> String {
        "[" + xs.map { String(format: "%.1f", $0) }.joined(separator: ",") + "]"
    }

    /// The Mesh Filter tool's drag, through every x the pointer was at
    /// (`_blenderkit_sculpt.mesh_filter_drag`).
    public static func meshFilterDrag(_ type: String, strength: Float, xs: [CGFloat]) -> String {
        "import _blenderkit_sculpt\n" + String(format: "_blenderkit_sculpt.mesh_filter_drag('%@', %.4f, ", type, strength)
            + list(xs) + ")"
    }

    /// The drag so far, shown (`_blenderkit_sculpt.mesh_filter_preview`).
    public static func meshFilterPreview(_ type: String, strength: Float, xs: [CGFloat]) -> String {
        lead + String(format: "print(json.dumps(_bk_sculpt.mesh_filter_preview('%@', %.4f, ", type, strength)
            + list(xs) + ")))"
    }

    /// The Cloth Filter tool's options, as `_blenderkit_sculpt.cloth_filter_drag` takes them.
    public struct ClothFilter {
        public var type: String, strength: Float, axes: Set<String>, orientation: String
        public var mass: Float, damping: Float, faceSets: Bool, collisions: Bool
        public init(type: String, strength: Float, axes: Set<String>, orientation: String,
                    mass: Float, damping: Float, faceSets: Bool, collisions: Bool) {
            self.type = type; self.strength = strength; self.axes = axes; self.orientation = orientation
            self.mass = mass; self.damping = damping; self.faceSets = faceSets; self.collisions = collisions
        }
        fileprivate func call(_ name: String, start: CGPoint, xs: [CGFloat], camera: SculptCamera,
                              viewWidth: Float, viewHeight: Float) -> String {
            name + String(format: "('%@', %.4f, ", type, strength) + SculptBpy.point(start) + ", " + SculptBpy.list(xs)
                + ", \(camera.python), " + String(format: "(%.3f, %.3f)", viewWidth, viewHeight)
                + ", axes='\(axes.sorted().joined())', orientation='\(orientation)'"
                + String(format: ", mass=%.4f, damping=%.4f", mass, damping)
                + ", face_sets=\(SculptBpy.flag(faceSets)), collisions=\(SculptBpy.flag(collisions)))"
        }
    }

    /// The Cloth Filter tool's drag, begun at `start` (`_blenderkit_sculpt.cloth_filter_drag`).
    public static func clothFilterDrag(_ filter: ClothFilter, start: CGPoint, xs: [CGFloat], camera: SculptCamera,
                                       viewWidth: Float, viewHeight: Float) -> String {
        "import _blenderkit_sculpt\n" + filter.call("_blenderkit_sculpt.cloth_filter_drag", start: start, xs: xs,
                                                    camera: camera, viewWidth: viewWidth, viewHeight: viewHeight)
    }

    /// The drag so far, shown (`_blenderkit_sculpt.cloth_filter_preview`).
    public static func clothFilterPreview(_ filter: ClothFilter, start: CGPoint, xs: [CGFloat], camera: SculptCamera,
                                          viewWidth: Float, viewHeight: Float) -> String {
        lead + "print(json.dumps(" + filter.call("_bk_sculpt.cloth_filter_preview", start: start, xs: xs,
                                                 camera: camera, viewWidth: viewWidth, viewHeight: viewHeight) + "))"
    }
    public static let clothFilterUndo = "Filter Cloth"

    /// The Color Filter tool's drag, `drag` points to the right.
    public static func colorFilterDrag(_ type: String, strength: Float, fill: SIMD3<Float>, drag: CGFloat) -> String {
        "import _blenderkit_sculpt\n"
            + String(format: "_blenderkit_sculpt.color_filter('%@', %.4f, (%.5f, %.5f, %.5f), drag=%.1f)",
                     type, strength, fill.x, fill.y, fill.z, drag)
    }

    public static func colorFilterPreview(_ type: String, strength: Float, fill: SIMD3<Float>, drag: CGFloat) -> String {
        lead + String(format: "print(json.dumps(_bk_sculpt.color_filter_preview('%@', %.4f, (%.5f, %.5f, %.5f), %.1f)))",
                      type, strength, fill.x, fill.y, fill.z, drag)
    }

    public static let settingsQuery = lead + "print(json.dumps(_bk_sculpt.settings()))"

    /// The brush's panels as Blender draws them (`_blenderkit_brushpanel`).
    public static let panelsQuery =
        "import json, _blenderkit_brushpanel as _bk_bp\nprint(json.dumps(_bk_bp.panels()))"

    /// One row of a brush panel, written to the property it was drawn for;
    /// `value` is Python.
    public static func setPanelValue(owner: String, name: String, value: String) -> String {
        "import _blenderkit_brushpanel as _bk_bp\n_bk_bp.set_value(\(Bpy.quote(owner)), \(Bpy.quote(name)), \(value))"
    }

    /// One of the brush's settings; `value` is Python.
    public static func setBrush(_ name: String, value: String) -> String {
        "import _blenderkit_sculpt\n_blenderkit_sculpt.set_brush('\(name)', \(value))"
    }

    /// Sculpt Mode, in and out: Blender's own, so its brushes, dynamic
    /// topology and mask work on the mesh itself. The way in is refused, in
    /// words and before Blender enters, for a Multires level too heavy to
    /// sculpt here (`_blenderkit_sculpt.refuse_heavy_multires`): entering
    /// would read the level back, 26.8 s on a 49,922-vertex base.
    public static let enter = Bpy.needsAMesh(for: InteractionMode.sculpt.label)
        + "\nimport _blenderkit_sculpt\n_blenderkit_sculpt.refuse_heavy_multires()"
        + "\nbpy.ops.object.mode_set(mode='\(InteractionMode.sculpt.bpyMode)')"
    public static let leave = "bpy.ops.object.mode_set(mode='OBJECT')"

    /// `sculpt.brush_stroke`'s name, which a stroke's failure is reported
    /// under before Blender has named its step (`SculptStrokeEnd.step`).
    public static let strokeName = "Sculpt"
    public static let modeUndo = "Sculpt Mode"
}

/// What the Brush panel shows (`_blenderkit_sculpt.settings`).
public struct SculptBrushSettings: Decodable, Equatable, Sendable {
    public enum Value: Decodable, Equatable, Sendable {
        case flag(Bool)
        case choice(String)
        /// A number with the range its field drags within.
        case number(Double, min: Double, max: Double)

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let b = try? c.decode(Bool.self) { self = .flag(b); return }
            if let s = try? c.decode(String.self) { self = .choice(s); return }
            let v = try c.decode([Double].self)
            self = .number(v.first ?? 0, min: v.count > 1 ? v[1] : 0, max: v.count > 2 ? v[2] : 1)
        }
    }

    public var brush: String?
    public var values: [String: Value]
    public var choices: [String: [[String]]]
    public var filters: [[String]]?
    public var colorFilters: [[String]]?
    /// Cloth Filter's `type`, `force_axis` and `orientation` items.
    public var clothFilters: [String: [[String]]]?
    /// Whether this Blender carries the app's Sculpt Mode changes (`_blenderkit_sculpt.patched`).
    public var patched: Bool?

    public static func parse(_ text: String) -> SculptBrushSettings? {
        SculptJSON.last(SculptBrushSettings.self, in: text)
    }
}

/// The brush's panels, as Blender's own panel code draws them for the brush
/// in hand (`_blenderkit_brushpanel.panels`): Brush Settings, Advanced, Color
/// Picker, Texture, Stroke, Stabilize Stroke, Falloff; in a hair object's
/// Sculpt Mode, that mode's (`CurvesSculptBpy.panelsQuery`).
public struct SculptBrushPanels: Decodable, Equatable, Sendable {
    public enum Value: Decodable, Equatable, Sendable {
        case flag(Bool), number(Double), choice(String), colour([Double])

        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let b = try? c.decode(Bool.self) { self = .flag(b); return }
            if let n = try? c.decode(Double.self) { self = .number(n); return }
            if let s = try? c.decode(String.self) { self = .choice(s); return }
            self = .colour(try c.decode([Double].self))
        }
    }

    public struct Row: Decodable, Equatable, Sendable {
        public var kind: String
        public var owner: String?
        public var name: String?
        public var label: String
        public var enabled: Bool?
        public var heading: String?
        /// A picture-only button in Blender (pressure, unified, invert): it
        /// rides on the row before it.
        public var inline: Bool?
        public var value: Value?
        public var min: Double?
        public var max: Double?
        public var subtype: String?
        public var whole: Bool?
        public var items: [[String]]?
        /// A row of kind "curve": one of the brush's curves, as the node
        /// editor's curves are (a Custom falloff, a hair brush's Curve Falloff).
        public var curves: NodeTreeState.Curves?

        public var id: String { (owner ?? "") + "/" + (name ?? label) }
        public var isLive: Bool { enabled ?? true }
    }

    public struct Panel: Decodable, Equatable, Sendable, Identifiable {
        public var key: String
        public var title: String
        public var parent: String?
        public var header: Row?
        public var rows: [Row]
        public var id: String { key }
    }

    public var brush: String?
    public var panels: [Panel]

    public static func parse(_ text: String) -> SculptBrushPanels? {
        SculptJSON.last(SculptBrushPanels.self, in: text)
    }
}
