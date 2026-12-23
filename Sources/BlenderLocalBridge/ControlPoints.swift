import Foundation
import simd
import CoreGraphics

/// A curve's or a lattice's control points while it is in Edit Mode, as
/// Blender holds them (`_blenderkit_points.cage`): what the 3D View draws,
/// what a tap or a box picks, and what the gizmo moves.
///
/// A curve or a lattice is not edited by a mesh. A Bézier spline is edited by
/// each point's knot and its two handles, a NURBS or poly spline by its
/// control points, a lattice by its grid — none of which is in the wire or the
/// deformed mesh the mirror draws. So they travel on their own, numbered as
/// `cage` numbers them: three per Bézier point (left handle, knot, right
/// handle), one per NURBS or poly point, one per lattice point.
public struct ControlCage: Equatable, Sendable {

    /// Which part of a point an entry is.
    public enum Part: UInt8, Sendable {
        /// A Bézier knot, a NURBS or poly point, or a lattice point.
        case point = 0
        case leftHandle = 1
        case rightHandle = 2
    }

    /// A Bézier handle's type, in Blender's enum order (`HD_FREE` …
    /// `HD_ALIGN`) — the integer `foreach_get` reads for `handle_left_type`.
    public enum HandleType: UInt8, CaseIterable, Sendable {
        case free = 0, auto = 1, vector = 2, aligned = 3

        /// What `curve.handle_type_set` calls it, and its menu's words.
        public var label: String {
            switch self {
            case .free: return "Free"
            case .auto: return "Automatic"
            case .vector: return "Vector"
            case .aligned: return "Aligned"
            }
        }
    }

    public static let selectedFlag: UInt8 = 1
    public static let hiddenFlag: UInt8 = 2
    public static let polygonFlag: UInt8 = 64
    /// An end of a bone (`_blenderkit_bones.cage`).
    public static let boneFlag: UInt8 = 128

    /// In the object's own space.
    public var positions: [SIMD3<Float>]
    /// One byte per point: see `_blenderkit_points` for the bits.
    public var flags: [UInt8]
    /// Two indices per line: a handle to its knot, a NURBS or poly point to
    /// the next, a lattice point to its neighbours.
    public var lines: [UInt32]

    public init(positions: [SIMD3<Float>], flags: [UInt8], lines: [UInt32]) {
        self.positions = positions
        self.flags = flags
        self.lines = lines
    }

    /// The cage `sync_points` hands over, checked: a byte of flags per point,
    /// two indices per line, each naming a point. Nil for anything else.
    public init?(positions values: [Float], flags: [UInt8], lines: [UInt32]) {
        guard values.count % 3 == 0, values.count / 3 == flags.count, lines.count % 2 == 0,
              lines.allSatisfy({ Int($0) < flags.count }) else { return nil }
        self.positions = stride(from: 0, to: values.count, by: 3).map {
            SIMD3(values[$0], values[$0 + 1], values[$0 + 2])
        }
        self.flags = flags
        self.lines = lines
    }

    public var count: Int { positions.count }

    public func isSelected(_ i: Int) -> Bool { flags[i] & Self.selectedFlag != 0 }
    public func isHidden(_ i: Int) -> Bool { flags[i] & Self.hiddenFlag != 0 }
    public func part(_ i: Int) -> Part { Part(rawValue: (flags[i] >> 2) & 3) ?? .point }
    public func isHandle(_ i: Int) -> Bool { part(i) != .point }
    /// A handle's type; nil for anything that is not a handle.
    public func handleType(_ i: Int) -> HandleType? {
        isHandle(i) ? HandleType(rawValue: (flags[i] >> 4) & 3) : nil
    }
    /// A point of a NURBS or poly spline, which Blender joins by its control
    /// polygon rather than by handles.
    public func isPolygonPoint(_ i: Int) -> Bool { flags[i] & Self.polygonFlag != 0 }

    /// What Blender holds selected, by this numbering. Hidden points are
    /// never selected in Blender (hiding deselects), so none is left out.
    public var selected: Set<Int> {
        Set(flags.indices.filter { flags[$0] & Self.selectedFlag != 0 })
    }

    /// Whether the cage is a lattice's: no handle and no control polygon.
    public var isLattice: Bool {
        !isBones && !flags.contains { $0 & Self.polygonFlag != 0 || ($0 >> 2) & 3 != 0 }
    }

    /// Whether the cage is an armature's: two points a bone, a line between.
    public var isBones: Bool { flags.first.map { $0 & Self.boneFlag != 0 } ?? false }

    /// The bone whose line is nearest `point` within `radius`, as both its
    /// ends: Blender's click on a bone's body selects the bone.
    public func pickBone(at point: CGPoint, model: simd_float4x4, viewProjection: simd_float4x4,
                         size: CGSize, radius: CGFloat) -> Set<Int> {
        guard isBones else { return [] }
        let screen = screenPoints(model: model, viewProjection: viewProjection, size: size)
        var near: [(a: Int, b: Int, distance: CGFloat)] = []
        for e in stride(from: 0, to: lines.count - 1, by: 2) {
            let a = Int(lines[e]), b = Int(lines[e + 1])
            guard let p = screen[a], let q = screen[b] else { continue }
            let dx = q.x - p.x, dy = q.y - p.y
            let length = dx * dx + dy * dy
            let t = length > 0 ? max(0, min(1, ((point.x - p.x) * dx + (point.y - p.y) * dy) / length)) : 0
            let d = hypot(p.x + t * dx - point.x, p.y + t * dy - point.y)
            if d <= radius { near.append((a, b, d)) }
        }
        guard let least = near.map(\.distance).min() else { return [] }
        // Bones lying on one another (a bone just added over the first) are
        // equally near: a tap takes the one after the selected one, as
        // Blender's repeated click cycles through what is under the cursor.
        let tied = near.filter { $0.distance <= least + 1 }
        let chosen = selected
        if let at = tied.lastIndex(where: { chosen.contains($0.a) && chosen.contains($0.b) }) {
            let next = tied[(at + 1) % tied.count]
            return [next.a, next.b]
        }
        return [tied[0].a, tied[0].b]
    }

    /// What a tap on point `i` selects. Blender's click on a Bézier knot
    /// selects the knot and both its handles (`ed_curve_editnurb_select_pick`
    /// with the knot hit calls `select_beztriple`), on a handle that handle
    /// alone; a NURBS, poly or lattice point is itself.
    public func tapped(_ i: Int) -> Set<Int> {
        guard i >= 0, i < count else { return [] }
        if part(i) == .point, i > 0, i + 1 < count,
           part(i - 1) == .leftHandle, part(i + 1) == .rightHandle {
            return [i - 1, i, i + 1]
        }
        return [i]
    }

    /// Each point where the view shows it, or nil behind the eye.
    public func screenPoints(model: simd_float4x4, viewProjection: simd_float4x4,
                             size: CGSize) -> [CGPoint?] {
        positions.map { BoxSelect.project((model * SIMD4($0, 1)).xyz, viewProjection: viewProjection, size: size) }
    }

    /// The visible point nearest `point` within `radius` points of it, the
    /// way Blender's click picks the nearest control point on screen
    /// (`ED_curve_pick_vert`). A knot wins a tie with its own handle, which a
    /// short handle can sit on top of.
    public func pick(at point: CGPoint, model: simd_float4x4, viewProjection: simd_float4x4,
                     size: CGSize, radius: CGFloat) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (i, p) in screenPoints(model: model, viewProjection: viewProjection, size: size).enumerated() {
            guard let p, !isHidden(i) else { continue }
            let d = hypot(p.x - point.x, p.y - point.y)
            guard d <= radius else { continue }
            if let b = best {
                if d < b.distance - 0.5 || (abs(d - b.distance) <= 0.5 && part(i) == .point && part(b.index) != .point) {
                    best = (i, d)
                }
            } else {
                best = (i, d)
            }
        }
        return best?.index
    }

    /// The visible points a box, circle or lasso covers, each by itself:
    /// with handles shown, Blender's box selects a knot and each handle by
    /// whether it is inside (`do_nurbs_box_select__doSelect`), and a lattice
    /// point by whether it is (`do_lattice_box_select__doSelect`).
    public func inside(_ region: SelectionRegion, model: simd_float4x4,
                       viewProjection: simd_float4x4, size: CGSize) -> Set<Int> {
        var found: Set<Int> = []
        for (i, p) in screenPoints(model: model, viewProjection: viewProjection, size: size).enumerated() {
            guard let p, !isHidden(i), region.contains(p) else { continue }
            found.insert(i)
        }
        return found
    }

    /// The selected points in world space, where they are drawn: what a drag
    /// must start on to take hold of them.
    public func selectedWorld(model: simd_float4x4) -> [SIMD3<Float>] {
        flags.indices.filter { isSelected($0) && !isHidden($0) }
            .map { (model * SIMD4(positions[$0], 1)).xyz }
    }

    /// Each selected point where Blender's transform measures it from, in
    /// world space: what the gizmo pivots on (Median Point, Bounding Box
    /// Center) and what Snap With snaps. `createTransCurveVerts` gives a
    /// handle whose knot is selected the knot as its `td->center`, and the
    /// median (`calculateCenterMedian`), the bounds (`calculateCenterBound`)
    /// and Closest (`snap_source_closest_fn`) all read the `td->center` of
    /// the elements marked selected. So a tapped knot, whose handles are
    /// selected with it, is measured three times at the knot, however long
    /// its handles. The mean of the entries themselves put the pivot
    /// elsewhere: measured in 5.2.1 with a VIEW_3D override, a knot at
    /// (0, 0, 0) with Free handles at (-1, 0, 0) and (3, 0, 0) stayed put
    /// through Blender's own 180° turn, and the app's centre of (0.667, 0, 0)
    /// moved it to (1.333, 0, 0). Seven selections of a two-point curve with
    /// Free handles, under both pivots, now agree with Blender's own turn.
    public func transformCentres(model: simd_float4x4) -> [SIMD3<Float>] {
        flags.indices.filter { isSelected($0) && !isHidden($0) }
            .map { (model * SIMD4(positions[selectedKnot(of: $0) ?? $0], 1)).xyz }
    }

    /// The knot of handle `i`, when the knot is selected too.
    private func selectedKnot(of i: Int) -> Int? {
        let knot: Int
        switch part(i) {
        case .point: return nil
        case .leftHandle: knot = i + 1
        case .rightHandle: knot = i - 1
        }
        guard knot >= 0, knot < count, part(knot) == .point, isSelected(knot) else { return nil }
        return knot
    }

    /// The one point a selection moves when it moves only one — a Bézier
    /// point by any of its knot and handles, a NURBS, poly or lattice point —
    /// as its knot, or itself, in world space. Nil for none or several.
    ///
    /// Blender turns and scales such a selection about that point:
    /// `transform_around_single_fallback_ex` switches Median Point, Bounding
    /// Box Center and Active Element to Individual Origins for one point,
    /// where a handle's centre is its knot. Measured in 5.2.1: a Free left
    /// handle selected alone turned 180° about its knot, not about itself.
    /// The fallback is skipped for a `center_override`, so the commit has to
    /// be given the knot.
    public func singlePoint(model: simd_float4x4) -> SIMD3<Float>? {
        var found: Int?
        var i = 0
        while i < count {
            let members: ClosedRange<Int>
            let anchor: Int
            if part(i) == .leftHandle, i + 2 < count, part(i + 1) == .point, part(i + 2) == .rightHandle {
                members = i...(i + 2)
                anchor = i + 1
            } else {
                members = i...i
                anchor = i
            }
            i = members.upperBound + 1
            guard members.contains(where: { isSelected($0) && !isHidden($0) }) else { continue }
            if found != nil { return nil }
            found = anchor
        }
        return found.map { (model * SIMD4(positions[$0], 1)).xyz }
    }
}

/// What the 3D View draws for a cage: each line with its colour, and the
/// points in colour groups, selected last so they sit on top. Blender's
/// default theme (`userdef_default_theme.c`): handles by their type, lighter
/// when selected; a NURBS or poly spline's control polygon in its NURBS line
/// colour; points black, and orange when selected, like a mesh's vertices.
public struct ControlCageOverlay: Sendable {
    public static let selected = SIMD4<Float>(1.0, 0.627, 0.157, 1)
    public static let unselected = SIMD4<Float>(0, 0, 0, 1)

    public static func handleColour(_ type: ControlCage.HandleType, selected: Bool) -> SIMD4<Float> {
        func hex(_ v: UInt32) -> SIMD4<Float> {
            SIMD4(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255, 1)
        }
        switch (type, selected) {
        case (.free, false):    return hex(0x000000)
        case (.free, true):     return hex(0x808080)
        case (.auto, false):    return hex(0x909000)
        case (.auto, true):     return hex(0xF0FF40)
        case (.vector, false):  return hex(0x409030)
        case (.vector, true):   return hex(0x40C030)
        case (.aligned, false): return hex(0x803060)
        case (.aligned, true):  return hex(0xF090A0)
        }
    }

    /// Each line's two points and colour. A hidden point has no line: the
    /// cage sends none for it.
    public let lines: [(a: Int, b: Int, colour: SIMD4<Float>)]
    /// The visible points by colour, unselected groups first.
    public let dots: [(colour: SIMD4<Float>, points: [UInt32])]

    public init(_ cage: ControlCage) {
        var lines: [(a: Int, b: Int, colour: SIMD4<Float>)] = []
        for e in stride(from: 0, to: cage.lines.count - 1, by: 2) {
            let a = Int(cage.lines[e]), b = Int(cage.lines[e + 1])
            let colour: SIMD4<Float>
            if let type = cage.handleType(a) ?? cage.handleType(b) {
                let handle = cage.isHandle(a) ? a : b
                colour = Self.handleColour(type, selected: cage.isSelected(handle))
            } else if cage.isPolygonPoint(a) {
                colour = cage.isSelected(a) && cage.isSelected(b)
                    ? SIMD4(0.941, 1.0, 0.251, 1) : SIMD4(0.565, 0.565, 0.0, 1)
            } else {
                colour = cage.isSelected(a) && cage.isSelected(b) ? Self.selected : Self.unselected
            }
            lines.append((a, b, colour))
        }
        var groups: [SIMD4<Float>: [UInt32]] = [:]
        var order: [SIMD4<Float>] = []
        for i in 0..<cage.count where !cage.isHidden(i) {
            let colour: SIMD4<Float>
            if cage.isSelected(i) {
                colour = Self.selected
            } else if let type = cage.handleType(i) {
                colour = Self.handleColour(type, selected: false)
            } else {
                colour = Self.unselected
            }
            if groups[colour] == nil { order.append(colour) }
            groups[colour, default: []].append(UInt32(i))
        }
        order = order.filter { $0 != Self.selected } + order.filter { $0 == Self.selected }
        self.lines = lines
        self.dots = order.map { ($0, groups[$0] ?? []) }
    }
}

/// A curve's or a lattice's settings, as `_blenderkit_points.record` reads
/// them and the Data tab shows them.
public enum ObjectDataSettings: Equatable, Sendable {
    case curve(CurveSettings)
    case lattice(LatticeSettings)
    /// A text object's (round 4, group 8): `_blenderkit_text.record`.
    case text(TextSettings)
    /// An armature's: `_blenderkit_bones.record`.
    case armature(ArmatureSettings)

    /// Nil for a type with no such settings or a record that does not parse.
    public static func parse(type: String, record: String) -> ObjectDataSettings? {
        var values: [String: String] = [:]
        for pair in record.split(separator: ";") {
            // Empty values are kept: a text whose body was cleared ends its
            // record with `body=`, and splitting that the default way dropped
            // the key, so the Data tab lost its text panels and the Body Text
            // sheet said the text had "not arrived yet" (round 4's review).
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        func float(_ key: String) -> Float? { values[key].flatMap(Float.init) }
        // Integers come as floats ("2.0"): `Int("2.0")` is nil.
        func int(_ key: String) -> Int? { float(key).map { Int($0.rounded()) } }
        switch type {
        case "CURVE":
            guard let resolution = int("resolution_u"), let depth = float("bevel_depth"),
                  let bevelResolution = int("bevel_resolution"), let extrude = float("extrude"),
                  let fill = values["fill_mode"], let dimensions = values["dimensions"]
            else { return nil }
            return .curve(CurveSettings(dimensions: dimensions, resolutionU: resolution,
                                        bevelDepth: depth, bevelResolution: bevelResolution,
                                        extrude: extrude, offset: float("offset") ?? 0,
                                        fillMode: fill, splines: int("splines") ?? 0,
                                        points: int("points") ?? 0, bezierSplines: int("bezier") ?? 0,
                                        cyclicSplines: int("cyclic") ?? 0))
        case "LATTICE":
            guard let u = int("points_u"), let v = int("points_v"), let w = int("points_w") else { return nil }
            return .lattice(LatticeSettings(pointsU: u, pointsV: v, pointsW: w,
                                            interpolation: [values["interpolation_type_u"] ?? "",
                                                            values["interpolation_type_v"] ?? "",
                                                            values["interpolation_type_w"] ?? ""],
                                            useOutside: values["use_outside"] == "1",
                                            resolutionEditable: values["points_editable"] != "0"))
        case "FONT":
            return TextSettings.parse(values).map(ObjectDataSettings.text)
        case "ARMATURE":
            guard let display = values["display_type"], let position = values["pose_position"] else { return nil }
            var armature = ArmatureSettings(displayType: display, posePosition: position,
                                            showNames: values["show_names"] == "1",
                                            showAxes: values["show_axes"] == "1",
                                            bones: int("bones") ?? 0, posing: values["posing"] == "1",
                                            activeBone: values["active"] ?? "")
            armature.inFront = values["show_in_front"] == "1"
            for (key, value) in values where key.hasPrefix("opt.") {
                armature.options[String(key.dropFirst(4))] = value == "1"
            }
            armature.activeCollection = values["active_collection"] ?? ""
            armature.collections = (values["collections"] ?? "").split(separator: "\t").compactMap { entry in
                let parts = entry.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 4 else { return nil }
                return BoneCollection(name: parts[0], visible: parts[1] == "1", solo: parts[2] == "1",
                                      holdsActiveBone: parts[3] == "1")
            }
            armature.shownNames = (values["shown_names"] ?? "").split(separator: "\t").map(String.init)
            armature.pointsPerBone = max(int("bone_points") ?? 6, 1)
            armature.bone = BoneSettings.parse(values)
            return .armature(armature)
        default:
            return nil
        }
    }
}

public struct CurveSettings: Equatable, Sendable {
    /// "2D" or "3D".
    public var dimensions: String
    public var resolutionU: Int
    public var bevelDepth: Float
    public var bevelResolution: Int
    public var extrude: Float
    public var offset: Float
    /// Blender's identifier: FULL, BACK, FRONT, HALF for a 3D curve; NONE,
    /// BACK, FRONT, BOTH for a 2D one.
    public var fillMode: String
    public var splines: Int
    public var points: Int
    public var bezierSplines: Int
    public var cyclicSplines: Int

    public init(dimensions: String, resolutionU: Int, bevelDepth: Float, bevelResolution: Int,
                extrude: Float, offset: Float, fillMode: String, splines: Int, points: Int,
                bezierSplines: Int, cyclicSplines: Int) {
        self.dimensions = dimensions; self.resolutionU = resolutionU
        self.bevelDepth = bevelDepth; self.bevelResolution = bevelResolution
        self.extrude = extrude; self.offset = offset; self.fillMode = fillMode
        self.splines = splines; self.points = points
        self.bezierSplines = bezierSplines; self.cyclicSplines = cyclicSplines
    }

    /// The fill modes Blender accepts for this curve, with its words:
    /// `rna_Curve_fill_mode_itemf` gives a 3D curve one list and a 2D curve
    /// another, and assigning one from the other list is an error.
    public var fillModes: [(identifier: String, label: String)] {
        dimensions == "2D"
            ? [("NONE", "None"), ("BACK", "Back"), ("FRONT", "Front"), ("BOTH", "Both")]
            : [("FULL", "Full"), ("BACK", "Back"), ("FRONT", "Front"), ("HALF", "Half")]
    }
}

public extension BKObject {
    /// An armature's bones by name: the active one's full list when it has
    /// one (`BoneSettings.names`), else the bones drawn.
    var boneNames: [String] {
        guard case .armature(let armature)? = dataSettings else { return [] }
        if let names = armature.bone?.names, !names.isEmpty { return names }
        return armature.shownNames
    }

    /// The bone whose constraints the Bone Constraints tab shows: the active
    /// bone of an armature in Pose Mode.
    var constrainedBone: String? {
        guard case .armature(let armature)? = dataSettings, armature.posing, !armature.activeBone.isEmpty
        else { return nil }
        return armature.activeBone
    }
}

public struct ArmatureSettings: Equatable, Sendable {
    /// OCTAHEDRAL, STICK, BBONE, ENVELOPE or WIRE.
    public var displayType: String
    /// POSE or REST.
    public var posePosition: String
    public var showNames: Bool
    public var showAxes: Bool
    public var bones: Int
    public var posing: Bool
    public var activeBone: String
    /// The object's In Front, which Blender shows in this panel too.
    public var inFront = false
    /// The header's Options: `use_mirror_x` (Edit Mode's X-Axis Mirror),
    /// `pose.use_mirror_x`, `pose.use_auto_ik`.
    public var options: [String: Bool] = [:]
    /// Blender's bone collections, in its order, and the active one's name.
    public var collections: [BoneCollection] = []
    public var activeCollection = ""
    /// The bones drawn, in the wire's order, and the wire's points for each:
    /// where Names puts its labels.
    public var shownNames: [String] = []
    public var pointsPerBone = 6
    /// The active bone, for the Bone tab; nil with none.
    public var bone: BoneSettings?

    public init(displayType: String, posePosition: String, showNames: Bool, showAxes: Bool,
                bones: Int, posing: Bool, activeBone: String) {
        self.displayType = displayType; self.posePosition = posePosition
        self.showNames = showNames; self.showAxes = showAxes
        self.bones = bones; self.posing = posing; self.activeBone = activeBone
    }
}

/// One of an armature's bone collections, as the Data tab lists them.
public struct BoneCollection: Equatable, Sendable, Identifiable {
    public var name: String
    public var visible: Bool
    public var solo: Bool
    /// The active bone is assigned to it (Blender's dot beside the name).
    public var holdsActiveBone: Bool
    public var id: String { name }
}

/// The active bone as the Bone tab shows it (`_blenderkit_bones.record`).
public struct BoneSettings: Equatable, Sendable {
    /// Edit Mode: Head, Tail and Roll are shown; otherwise the pose channels.
    public var editing = false
    public var names: [String] = []
    public var parent = ""
    public var connected = false
    public var deform = true
    public var length: Float = 0
    public var head = SIMD3<Float>(repeating: 0)
    public var tail = SIMD3<Float>(repeating: 0)
    public var roll: Float = 0
    public var location = SIMD3<Float>(repeating: 0)
    /// QUATERNION, AXIS_ANGLE or an Euler order.
    public var rotationMode = "QUATERNION"
    /// Three values for an Euler order, four otherwise (W first).
    public var rotation: [Float] = []
    public var scale = SIMD3<Float>(repeating: 1)
    /// The other rows of the tab, by Blender's property name
    /// (`use_inherit_rotation`, `envelope_distance`, `lock_location` as
    /// "1,0,0"): present only when this Blender has the property.
    public var extras: [String: String] = [:]

    public func flag(_ key: String) -> Bool? { extras[key].map { $0 == "1" } }
    public func number(_ key: String) -> Float? { extras[key].flatMap { Float($0) } }
    public func locks(_ key: String) -> [Bool]? {
        guard let value = extras[key] else { return nil }
        let parts = value.split(separator: ",").map { $0 == "1" }
        return parts.count == 3 ? parts : nil
    }

    public init() {}

    static func parse(_ values: [String: String]) -> BoneSettings? {
        guard let editing = values["bone_editing"] else { return nil }
        func list(_ key: String) -> [Float] {
            (values[key] ?? "").split(separator: ",").compactMap { Float($0) }
        }
        func vector(_ key: String, _ fallback: Float) -> SIMD3<Float> {
            let v = list(key)
            return v.count == 3 ? SIMD3(v[0], v[1], v[2]) : SIMD3(repeating: fallback)
        }
        var bone = BoneSettings()
        bone.editing = editing == "1"
        bone.names = (values["bone_names"] ?? "").split(separator: "\t").map(String.init)
        bone.parent = values["bone_parent"] ?? ""
        bone.connected = values["bone_connect"] == "1"
        bone.deform = values["bone_deform"] != "0"
        bone.length = values["bone_length"].flatMap(Float.init) ?? 0
        bone.head = vector("bone_head", 0)
        bone.tail = vector("bone_tail", 0)
        bone.roll = values["bone_roll"].flatMap(Float.init) ?? 0
        bone.location = vector("bone_location", 0)
        bone.rotationMode = values["bone_rotation_mode"] ?? "QUATERNION"
        bone.rotation = list("bone_rotation")
        bone.scale = vector("bone_scale", 1)
        for (key, value) in values where key.hasPrefix("bx.") { bone.extras[String(key.dropFirst(3))] = value }
        return bone
    }
}

public struct LatticeSettings: Equatable, Sendable {
    public var pointsU: Int
    public var pointsV: Int
    public var pointsW: Int
    /// U, V and W: KEY_LINEAR, KEY_CARDINAL, KEY_CATMULL_ROM or KEY_BSPLINE.
    public var interpolation: [String]
    public var useOutside: Bool
    /// False on a lattice with shape keys, whose resolution Blender keeps:
    /// it greys the fields out, and a write is refused as read-only.
    public var resolutionEditable: Bool

    public init(pointsU: Int, pointsV: Int, pointsW: Int, interpolation: [String], useOutside: Bool,
                resolutionEditable: Bool = true) {
        self.pointsU = pointsU; self.pointsV = pointsV; self.pointsW = pointsW
        self.interpolation = interpolation; self.useOutside = useOutside
        self.resolutionEditable = resolutionEditable
    }

    /// Blender's range for a resolution (`rna_def_lattice`: 1 to 64).
    public static let resolutionRange = 1...64
    public static let interpolations: [(identifier: String, label: String)] = [
        ("KEY_LINEAR", "Linear"), ("KEY_CARDINAL", "Cardinal"),
        ("KEY_CATMULL_ROM", "Catmull-Rom"), ("KEY_BSPLINE", "BSpline"),
    ]
}

public extension SceneMirror {
    /// A curve's or a lattice's settings and its control points, onto the
    /// object of that name: the one the pass just pushed during a pass, the
    /// one on screen outside one (a drag's frame, a tap). False when there is
    /// no such object or the points do not parse.
    @discardableResult
    static func carryPoints(record: String, positions: [Float], flags: [UInt8], lines: [UInt32],
                            named name: String, pass: [BKObject]?, screen: [BKObject]) -> Bool {
        let target: BKObject?
        if let pass {
            target = pass.last?.name == name ? pass.last : pass.last { $0.name == name }
        } else {
            target = screen.first { $0.name == name }
        }
        guard let target else { return false }
        if flags.isEmpty {
            if target.controlCage != nil { target.controlCage = nil }
        } else {
            guard let cage = ControlCage(positions: positions, flags: flags, lines: lines) else { return false }
            if target.controlCage != cage { target.controlCage = cage }
        }
        let settings = ObjectDataSettings.parse(type: target.blenderType, record: record)
        if target.dataSettings != settings { target.dataSettings = settings }
        return true
    }
}

public extension BKScene {
    /// The object Edit Mode edits by its control points, when that is what
    /// is being edited.
    var editedPoints: (object: BKObject, cage: ControlCage)? {
        guard mode == .edit, let object = active, object.editsPoints,
              let cage = object.controlCage else { return nil }
        return (object, cage)
    }
}

/// The Python behind Edit Mode on a curve or a lattice.
public enum PointsBpy {

    static let module = "import _blenderkit_points as _bk_pts"

    /// Selects exactly `indices` of the edited object's points, by the
    /// numbering `ControlCage` has, and deselects the rest.
    public static func select(_ indices: Set<Int>, object name: String) -> String {
        "\(module)\n_bk_pts.select(\(Bpy.quote(name)), [\(indices.sorted().map(String.init).joined(separator: ", "))])"
    }

    /// Remembers the points before a drag; `followers` are the objects whose
    /// geometry follows them, mirrored with each frame.
    public static func beginDrag(object name: String, followers: [String]) -> String {
        "\(module)\n_bk_pts.begin_drag(\(Bpy.quote(name)), [\(followers.map(Bpy.quote).joined(separator: ", "))])"
    }

    /// One frame of a drag: the points put back, `call` run on them — the
    /// operator the release commits — and the result remembered and mirrored.
    /// `restore` raises, so `call` never runs, when the curve has left Edit
    /// Mode or been changed since the last frame (`_blenderkit_points._check`).
    public static func preview(_ call: String) -> String {
        "\(module)\n_bk_pts.restore()\n\(call)\n_bk_pts.settle()"
    }

    /// What runs before the commit's operator, in its evaluation: the points
    /// put back where the drag found them, so the operator moves them once —
    /// or a refusal, and no operator, when Blender no longer holds what the
    /// last frame left it.
    public static let commitSetup = "\(module)\n_bk_pts.restore(end=True)"

    /// A drag that ends without a commit: everything back as it was.
    public static let cancel = "\(module)\n_bk_pts.cancel()"

    // MARK: the Curve and Lattice menus

    /// One row of the Curve or Lattice menu: the call, its undo name, and
    /// what to say when Blender returns CANCELLED without a word.
    public struct Command: Equatable, Sendable {
        public let label: String
        /// The call, as the Info log shows it.
        public let python: String
        public let undo: String
        public let refusal: String
        /// Refused before the call when nothing is selected.
        public var needsSelection = true
        /// Refused after a FINISHED call too when Blender holds exactly what
        /// it held before (`_blenderkit_points.fingerprint`): Subdivide with
        /// one point selected returns FINISHED and does nothing. A CANCELLED
        /// call is refused only on the same condition, so a refusal is never
        /// said over a change Blender made, which would then have no undo step.
        public var changesPoints = false
        /// A context manager the call runs inside (`with <within>:`), for an
        /// operator whose poll asks for a 3D View region.
        public var within: String?
        /// Told by the active object's drawings (`_blenderkit_gpencil.fingerprint`)
        /// instead of the points being edited: a row of Draw Mode's menus,
        /// which every Grease Pencil mode has.
        public var onDrawings = false
        /// Which layers a drawings row works on, for the reason it changed
        /// nothing (`_blenderkit_gpencil.unchanged`); nil keeps `refusal`.
        public var layers: Layers?

        /// What a Grease Pencil operator works on, and what it passes over.
        public struct Layers: Equatable, Sendable {
            public var every: Bool
            /// "lock" and "hide", a layer group's too.
            public var skips: [String]
            /// The operator's poll asks for an active layer.
            public var needsActive = false
        }

        public init(label: String, python: String, undo: String, refusal: String,
                    needsSelection: Bool = true, changesPoints: Bool = false, within: String? = nil,
                    onDrawings: Bool = false, layers: Layers? = nil) {
            self.layers = layers
            self.label = label; self.python = python; self.undo = undo; self.refusal = refusal
            self.needsSelection = needsSelection; self.changesPoints = changesPoints; self.within = within
            self.onDrawings = onDrawings
        }

        /// What runs: `python`, held to its preconditions, a CANCELLED and a
        /// call that changed nothing said in `refusal`'s words.
        ///
        /// "Changed nothing" is the whole curve, not its point count: Delete
        /// ▸ Segments on a cyclic spline keeps every point and opens it
        /// (measured in 5.2.1), and held to the count it said "Delete
        /// Segments needs two neighbouring points selected" over the opened
        /// curve, with no undo step for it.
        /// Stands in `within` for the camera and size of the 3D View on
        /// screen, which only the caller knows: `executed(camera:…)` fills it.
        public static let onScreenView = "__BK_ON_SCREEN_VIEW__"
        public var needsOnScreenView: Bool { within?.contains(Self.onScreenView) ?? false }

        /// The command with the view on screen given to a row that works along it.
        public func aimed(camera: SculptCamera, viewWidth: Float, viewHeight: Float) -> Command {
            var copy = self
            copy.within = within?.replacingOccurrences(
                of: Self.onScreenView,
                with: camera.python + String(format: ", (%.3f, %.3f)", viewWidth, viewHeight))
            return copy
        }

        public var executed: String {
            let refusal = Bpy.quote(self.refusal)
            let fingerprint = onDrawings ? "_blenderkit_gpencil.fingerprint()" : "_bk_pts.fingerprint()"
            var lines = [onDrawings ? "import _blenderkit_gpencil" : PointsBpy.module,
                         layers?.needsActive == true ? "_blenderkit_gpencil.require_active_layer()" : "",
                         needsSelection ? "_bk_before = _bk_pts.require_selection(\(refusal))"
                                        : "_bk_before = \(fingerprint)",
                         within.map { "import _blenderkit_context, _blenderkit_sculpt\nwith \($0):\n    _bk_result = \(python)" }
                            ?? "_bk_result = \(python)"]
            let cancelled = changesPoints ? "" : "'CANCELLED' in _bk_result and "
            let reason = layers.map {
                "_blenderkit_gpencil.unchanged(\(refusal), every=\($0.every ? "True" : "False"), "
                    + "skips=[\($0.skips.map(Bpy.quote).joined(separator: ", "))])"
            } ?? refusal
            lines += ["if \(cancelled)\(fingerprint) == _bk_before:", "    raise RuntimeError(\(reason))"]
            return lines.filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    /// Blender's curve Edit Mode menu rows (`VIEW3D_MT_edit_curve`,
    /// `VIEW3D_MT_edit_curve_ctrlpoints`, `VIEW3D_MT_edit_curve_segments`).
    public static func subdivide(cuts: Int) -> Command {
        Command(label: cuts == 1 ? "1 Cut" : "\(cuts) Cuts",
                python: "bpy.ops.curve.subdivide(number_cuts=\(cuts))", undo: "Subdivide",
                refusal: "Subdivide needs two neighbouring points selected", changesPoints: true)
    }

    /// Extrude in place, as E does before the mouse moves: the new points
    /// sit on the old and are selected, and the Move tool takes them from
    /// there.
    public static let extrude = Command(
        label: "Extrude Curve and Move",
        python: "bpy.ops.curve.extrude_move(CURVE_OT_extrude={\"mode\": 'TRANSLATION'}, "
            + "TRANSFORM_OT_translate={\"value\": (0, 0, 0)})",
        undo: "Extrude Curve and Move",
        refusal: "Extrude needs a selected point", changesPoints: true)

    public static func delete(segments: Bool) -> Command {
        Command(label: segments ? "Segments" : "Vertices",
                python: "bpy.ops.curve.delete(type='\(segments ? "SEGMENT" : "VERT")')",
                undo: "Delete", refusal: segments ? "Delete Segments needs two neighbouring points selected"
                    : "Nothing is selected to delete", changesPoints: true)
    }

    /// `curve.handle_type_set`'s five types, in its menu's order.
    public static let handleTypes: [(identifier: String, label: String)] = [
        ("AUTOMATIC", "Automatic"), ("VECTOR", "Vector"), ("ALIGNED", "Aligned"),
        ("FREE_ALIGN", "Free"), ("TOGGLE_FREE_ALIGN", "Toggle Free/Align"),
    ]

    public static func handleType(_ identifier: String) -> Command {
        let label = handleTypes.first { $0.identifier == identifier }?.label ?? identifier
        return Command(label: label, python: "bpy.ops.curve.handle_type_set(type='\(identifier)')",
                       undo: "Set Handle Type", refusal: "Set Handle Type works on selected Bézier points")
    }

    public static let toggleCyclic = Command(
        label: "Toggle Cyclic", python: "bpy.ops.curve.cyclic_toggle(direction='CYCLIC_U')",
        undo: "Toggle Cyclic", refusal: "Toggle Cyclic needs a selected point on a spline of two or more")

    public static let switchDirection = Command(
        label: "Switch Direction", python: "bpy.ops.curve.switch_direction()",
        undo: "Switch Direction", refusal: "Switch Direction needs a selected point")

    // Blender's Select menu in a curve's Edit Mode (`VIEW3D_MT_select_edit_curve`),
    // the rows that need no pointer; nil is a separator.
    public static let curveSelectRows: [(label: String, python: String, undo: String)?] = [
        ("Select Random", "bpy.ops.curve.select_random()", "Select Random"),
        ("Checker Deselect", "bpy.ops.curve.select_nth()", "Checker Deselect"),
        nil,
        ("More", "bpy.ops.curve.select_more()", "Select More"),
        ("Less", "bpy.ops.curve.select_less()", "Select Less"),
        nil,
        ("Select Linked", "bpy.ops.curve.select_linked()", "Select Linked All"),
    ]

    /// Select ▸ Select Similar's types (`curve.select_similar`).
    public static let curveSelectSimilar: [(label: String, python: String, undo: String)] =
        [("TYPE", "Type"), ("RADIUS", "Radius"), ("WEIGHT", "Weight"), ("DIRECTION", "Direction")].map {
            ($0.1, "bpy.ops.curve.select_similar(type='\($0.0)')", "Select Similar")
        }

    public static let curveSelectEnds: [(label: String, python: String, undo: String)] = [
        ("(De)select First", "bpy.ops.curve.de_select_first()", "(De)select First"),
        ("(De)select Last", "bpy.ops.curve.de_select_last()", "(De)select Last"),
        ("Select Next", "bpy.ops.curve.select_next()", "Select Next"),
        ("Select Previous", "bpy.ops.curve.select_previous()", "Select Previous"),
    ]

    /// Control Points ▸ rows (`VIEW3D_MT_edit_curve_ctrlpoints`); nil is a
    /// separator. Tilt itself is a drag in Blender (Ctrl T) and is set per
    /// point in the Item panel here.
    public static let curveControlPointRows: [Command?] = [
        Command(label: "Make Segment", python: "bpy.ops.curve.make_segment()", undo: "Make Segment",
                refusal: "Make Segment needs the end points of two splines, or both ends of one, selected",
                changesPoints: true),
        nil,
        Command(label: "Clear Tilt", python: "bpy.ops.curve.tilt_clear()", undo: "Clear Tilt",
                refusal: "Clear Tilt needs a selected point"),
        Command(label: "Recalculate Handles", python: "bpy.ops.curve.normals_make_consistent()",
                undo: "Recalculate Handles", refusal: "Recalculate Handles works on selected Bézier points"),
        nil,
        Command(label: "Smooth", python: "bpy.ops.curve.smooth()", undo: "Smooth",
                refusal: "Smooth needs selected points between two others"),
        Command(label: "Smooth Curve Tilt", python: "bpy.ops.curve.smooth_tilt()", undo: "Smooth Curve Tilt",
                refusal: "Smooth Curve Tilt needs selected points"),
        Command(label: "Smooth Curve Radius", python: "bpy.ops.curve.smooth_radius()", undo: "Smooth Curve Radius",
                refusal: "Smooth Curve Radius needs selected points"),
        Command(label: "Smooth Curve Weight", python: "bpy.ops.curve.smooth_weight()", undo: "Smooth Curve Weight",
                refusal: "Smooth Curve Weight needs selected points"),
    ]

    /// Curve ▸ Set Spline Type (`curve.spline_type_set`).
    public static func splineType(_ identifier: String, _ label: String) -> Command {
        Command(label: label, python: "bpy.ops.curve.spline_type_set(type='\(identifier)')",
                undo: "Set Spline Type", refusal: "Set Spline Type needs a selected point", changesPoints: true)
    }
    public static let splineTypes: [(identifier: String, label: String)] =
        [("POLY", "Poly"), ("BEZIER", "Bézier"), ("NURBS", "NURBS")]

    /// Curve ▸ Clean Up ▸ Decimate Curve, at a Ratio (Blender's is a field in
    /// its redo panel; 1.0, its default, removes nothing).
    public static func decimate(ratio: Double) -> Command {
        Command(label: "\(Int((ratio * 100).rounded()))%",
                python: String(format: "bpy.ops.curve.decimate(ratio=%.2f)", ratio), undo: "Decimate Curve",
                refusal: "Decimate Curve needs a run of selected Bézier points to thin", changesPoints: true)
    }

    public static let curveSplit = Command(label: "Split", python: "bpy.ops.curve.split()", undo: "Split",
                                           refusal: "Split needs selected points", changesPoints: true)
    public static let curveSeparate = Command(label: "Separate", python: "bpy.ops.curve.separate()", undo: "Separate",
                                              refusal: "Separate needs selected points", changesPoints: true)
    public static let curveDissolve = Command(label: "Dissolve Vertices", python: "bpy.ops.curve.dissolve_verts()",
                                              undo: "Dissolve Vertices",
                                              refusal: "Nothing is selected to dissolve", changesPoints: true)

    // MARK: Grease Pencil's Edit Mode menus

    /// A row of a Grease Pencil menu: a command, a submenu, or a separator.
    public indirect enum PencilRow: Sendable {
        case row(Command)
        case menu(String, [PencilRow])
        case separator

        /// Every command under it, for a check to find one by its call.
        public var commands: [Command] {
            switch self {
            case .row(let c): return [c]
            case .menu(_, let rows): return rows.flatMap(\.commands)
            case .separator: return []
            }
        }
    }

    private static func pencil(_ label: String, _ call: String, undo: String, needs: String? = "selected strokes",
                               changes: Bool = false, inView: Bool = false) -> PencilRow {
        .row(Command(label: label, python: "bpy.ops.grease_pencil." + call, undo: undo,
                     refusal: needs.map { "\(undo) needs \($0)" } ?? "\(undo) had nothing to change",
                     needsSelection: needs != nil, changesPoints: changes, within: view(call, undo, inView)))
    }

    /// The 3D View a call runs in: View and Surface project along it, and are
    /// aimed as the one on screen first (`_blenderkit_sculpt.aimed_view`).
    private static func view(_ call: String, _ undo: String, _ inView: Bool) -> String? {
        if call.contains("'VIEW'") || call.contains("'SURFACE'") {
            return "_blenderkit_sculpt.aimed_view(\(Bpy.quote(undo)), \(Command.onScreenView))"
        }
        return inView ? "_blenderkit_context.temp_override_view3d(\(Bpy.quote(undo)))" : nil
    }

    private static func choices(_ title: String, _ op: String, _ argument: String, undo: String,
                                _ items: [(String, String)], needs: String? = "selected strokes",
                                changes: Bool = false, inView: Bool = false) -> PencilRow {
        .menu(title, items.map {
            pencil($0.1, "\(op)(\(argument)='\($0.0)')", undo: undo, needs: needs, changes: changes, inView: inView)
        })
    }

    /// A row that works on the active object's drawings, in any of its modes.
    /// `refusal` is said when nothing changed, unless `on` finds that its
    /// layers were passed over.
    private static func drawing(_ label: String, _ call: String, undo: String, refusal: String,
                                on layers: Command.Layers? = nil, inView: Bool = false) -> PencilRow {
        .row(Command(label: label, python: "bpy.ops.grease_pencil." + call, undo: undo, refusal: refusal,
                     needsSelection: false, changesPoints: !inView, within: view(call, undo, inView), onDrawings: true,
                     layers: layers))
    }

    // What the operators pass over, by their C++ (grease_pencil_frames.cc,
    // grease_pencil_edit.cc): some neither lock nor eye, some the lock alone.
    private static let activeLayer = Command.Layers(every: false, skips: [])
    private static let activeUnlocked = Command.Layers(every: false, skips: ["lock"])
    private static let activeEditable = Command.Layers(every: false, skips: ["lock", "hide"])
    private static let everyLayer = Command.Layers(every: true, skips: [])
    private static let everyUnlocked = Command.Layers(every: true, skips: ["lock"])
    private static let everyEditable = Command.Layers(every: true, skips: ["lock", "hide"])

    /// Animation ▸ Insert Blank Keyframe (Active Layer), and Shift+I in every
    /// Grease Pencil mode.
    public static let insertBlankKeyframe = Command(
        label: "Insert Blank Keyframe (Active Layer)", python: "bpy.ops.grease_pencil.insert_blank_frame(all_layers=False)",
        undo: "Insert Blank Frame", refusal: "The active layer already has a keyframe on this frame",
        needsSelection: false, changesPoints: true, onDrawings: true, layers: activeLayer)

    /// The Animation menu (`VIEW3D_MT_edit_greasepencil_animation`), I in
    /// every Grease Pencil mode.
    public static let pencilAnimationRows: [PencilRow] = [
        .row(insertBlankKeyframe),
        drawing("Insert Blank Keyframe (All Layers)", "insert_blank_frame(all_layers=True)",
                undo: "Insert Blank Frame", refusal: "Every layer already has a keyframe on this frame",
                on: everyEditable),
        .separator,
        drawing("Duplicate Active Keyframe (Active Layer)", "frame_duplicate(all=False)",
                undo: "Duplicate Active Frame(s)", refusal: "Duplicate needs a frame after the active layer's keyframe",
                on: activeLayer),
        drawing("Duplicate Active Keyframe (All Layers)", "frame_duplicate(all=True)",
                undo: "Duplicate Active Frame(s)", refusal: "Duplicate needs a frame after the layers' keyframes",
                on: everyLayer),
        .separator,
        drawing("Delete Active Keyframe (Active Layer)", "active_frame_delete(all=False)",
                undo: "Delete Active Frame(s)", refusal: "The active layer has no keyframe here", on: activeUnlocked),
        drawing("Delete Active Keyframe (All Layers)", "active_frame_delete(all=True)",
                undo: "Delete Active Frame(s)", refusal: "No layer has a keyframe here", on: everyUnlocked),
    ]

    /// Alt+I in every Grease Pencil mode (`GREASE_PENCIL_MT_draw_delete`).
    public static let pencilDeleteRows: [PencilRow] = [
        drawing("Delete Active Keyframe (Active Layer)", "delete_frame(type='ACTIVE_FRAME')",
                undo: "Delete Frame", refusal: "The active layer has no keyframe here", on: activeEditable),
        drawing("Delete Active Keyframes (All Layers)", "delete_frame(type='ALL_FRAMES')",
                undo: "Delete Frame", refusal: "No layer has a keyframe here", on: everyEditable),
    ]

    /// Show/Hide (`VIEW3D_MT_edit_greasepencil_showhide`), and H, Shift+H and
    /// Alt+H in a Grease Pencil mode: it hides layers, not points.
    public static func showHideLayers(_ what: Bpy.ShowHide) -> Command {
        switch what {
        case .reveal:
            return Command(label: "Show All Layers", python: "bpy.ops.grease_pencil.layer_reveal()",
                           undo: "Show All Layers", refusal: "No layer is hidden",
                           needsSelection: false, changesPoints: true, onDrawings: true)
        case .hideSelected:
            return Command(label: "Hide Active Layer", python: "bpy.ops.grease_pencil.layer_hide(unselected=False)",
                           undo: "Hide Layer(s)", refusal: "The active layer is already hidden",
                           needsSelection: false, changesPoints: true, onDrawings: true)
        case .hideUnselected:
            return Command(label: "Hide Inactive Layers", python: "bpy.ops.grease_pencil.layer_hide(unselected=True)",
                           undo: "Hide Layer(s)", refusal: "Every other layer is already hidden",
                           needsSelection: false, changesPoints: true, onDrawings: true)
        }
    }

    /// Draw Mode's Draw menu below Active Layer (`VIEW3D_MT_paint_grease_pencil`).
    /// Its last row, Sample Color, waits for a click and is left out.
    public static let pencilDrawRows: [PencilRow] = [
        .menu("Animation", pencilAnimationRows),
        drawing("Interpolate Sequence", "interpolate_sequence()", undo: "Interpolate Sequence",
                refusal: "Interpolate Sequence needs a keyframe on or before this frame, one after it, and an empty frame between the two",
                on: activeLayer),
        .separator,
        .menu("Show/Hide", [.row(showHideLayers(.reveal)), .separator,
                            .row(showHideLayers(.hideSelected)), .row(showHideLayers(.hideUnselected))]),
        .menu("Clean Up", [
            drawing("Clean Loose Points", "clean_loose(limit=1)", undo: "Clean Loose Points",
                    refusal: "There are no loose points on this frame",
                    on: .init(every: true, skips: ["lock", "hide"], needsActive: true)),
            drawing("Delete Duplicate Frames", "frame_clean_duplicate()", undo: "Delete Duplicate Frames",
                    refusal: "No keyframe repeats the one before it", on: everyEditable),
            .menu("Reproject Strokes", [("FRONT", "Front"), ("SIDE", "Side"), ("TOP", "Top"), ("VIEW", "View"),
                                        ("SURFACE", "Surface"), ("CURSOR", "Cursor")].map {
                drawing($0.1, "reproject(type='\($0.0)')", undo: "Reproject Strokes",
                        refusal: "Reproject Strokes had nothing to change", inView: true)
            }),
            drawing("Remove Fill Guides", "remove_fill_guides()", undo: "Remove Fill Guides",
                    refusal: "There are no fill guides on this frame"),
        ]),
    ]

    /// What Blender's Grease Pencil menu has beyond Duplicate and Delete
    /// (`VIEW3D_MT_edit_greasepencil`): Animation, Split, Copy and Paste,
    /// Separate and Clean Up.
    public static let pencilMenuRows: [PencilRow] = [
        .menu("Animation", pencilAnimationRows),
        .separator,
        pencil("Split", "stroke_split()", undo: "Split stroke", needs: "some of a stroke's points selected", changes: true),
        pencil("Copy", "copy()", undo: "Copy Strokes"),
        pencil("Paste", "paste(type='ACTIVE')", undo: "Paste Strokes", needs: nil, changes: true),
        pencil("Paste by Layer", "paste(type='LAYER')", undo: "Paste Strokes", needs: nil, changes: true),
        .separator,
        choices("Separate", "separate", "mode", undo: "Separate",
                [("SELECTED", "Selection"), ("MATERIAL", "By Material"), ("LAYER", "By Layer")], changes: true),
        .menu("Clean Up", [
            pencil("Clean Loose Points", "clean_loose(limit=1)", undo: "Clean Loose Points", needs: nil, changes: true),
            pencil("Delete Duplicate Frames", "frame_clean_duplicate()", undo: "Delete Duplicate Frames", needs: nil),
            pencil("Merge by Distance", "stroke_merge_by_distance()", undo: "Merge by Distance",
                   needs: "selected points closer than the Threshold", changes: true),
            choices("Reproject Strokes", "reproject", "type", undo: "Reproject Strokes",
                    [("FRONT", "Front"), ("SIDE", "Side"), ("TOP", "Top"), ("VIEW", "View"),
                     ("SURFACE", "Surface"), ("CURSOR", "Cursor")], inView: true),
            pencil("Remove Fill Guides", "remove_fill_guides()", undo: "Remove Fill Guides", needs: nil),
        ]),
    ]

    /// The Stroke menu's rows after Switch Direction (`VIEW3D_MT_edit_greasepencil_stroke`).
    /// Set Uniform Thickness, Set Uniform Opacity and Set Resolution take a
    /// number in Blender's panel; here each offers a few.
    public static let pencilStrokeRows: [PencilRow] = [
        pencil("Subdivide and Smooth", "stroke_subdivide_smooth()", undo: "Subdivide and Smooth",
               needs: "two neighbouring points selected", changes: true),
        choices("Outline", "outline", "type", undo: "Outline",
                [("VIEW", "View"), ("FRONT", "Front"), ("SIDE", "Side"), ("TOP", "Top"), ("CURSOR", "Cursor"),
                 ("CAMERA", "Camera")], changes: true, inView: true),
        choices("Join", "join_selection", "type", undo: "Join Selection",
                [("JOINSTROKES", "Join Strokes"), ("SPLITCOPY", "Split and Copy"), ("SPLIT", "Split")], changes: true),
        .separator,
        pencil("Set Active Material", "set_active_material()", undo: "Set Active Material"),
        choices("Arrange", "reorder", "direction", undo: "Reorder",
                [("TOP", "Bring to Front"), ("UP", "Bring Forward"), ("DOWN", "Send Backward"), ("BOTTOM", "Send to Back")]),
        .separator,
        choices("Set Caps", "caps_set", "type", undo: "Set Curve Caps",
                [("ROUND", "Rounded"), ("FLAT", "Flat"), ("START", "Toggle Start"), ("END", "Toggle End")]),
        pencil("Set Start Point", "set_start_point()", undo: "Set Start Point", needs: "one selected point on a closed stroke"),
        .separator,
        .menu("Set Uniform Thickness", [0.005, 0.01, 0.02, 0.05, 0.1].map {
            pencil(String(format: "%g m", $0), String(format: "set_uniform_thickness(thickness=%g)", $0),
                   undo: "Set Uniform Thickness")
        }),
        .menu("Set Uniform Opacity", [0.25, 0.5, 0.75, 1.0].map {
            pencil("\(Int($0 * 100))%", String(format: "set_uniform_opacity(opacity_stroke=%g, opacity_fill=%g)", $0, $0),
                   undo: "Set Uniform Opacity")
        }),
        .separator,
        choices("Convert Type", "convert_curve_type", "type", undo: "Convert Curve Type",
                [("CATMULL_ROM", "Catmull Rom"), ("POLY", "Poly"), ("BEZIER", "Bézier"), ("NURBS", "NURBS")], changes: true),
        .menu("Set Resolution", [4, 8, 12, 16, 32].map {
            pencil("\($0)", "set_curve_resolution(resolution=\($0))", undo: "Set Curve Resolution")
        }),
        .separator,
        choices("Set Stroke Type", "set_stroke_type", "type", undo: "Set Stroke Type",
                [("STROKE", "Stroke"), ("FILL", "Fill"), ("BOTH", "Both")]),
        .separator,
        pencil("Reset UVs", "reset_uvs()", undo: "Reset UVs"),
        pencil("Join Fills", "join_fills()", undo: "Join Fills", needs: "two or more selected fills", changes: true),
        pencil("Separate Fills", "separate_fills()", undo: "Separate Fills", needs: "a selected fill with holes", changes: true),
    ]

    /// The Point menu's rows after Smooth (`VIEW3D_MT_edit_greasepencil_point`).
    public static let pencilPointRows: [PencilRow] = [
        choices("Set Handle Type", "set_handle_type", "type", undo: "Set Handle Type",
                [("AUTO", "Auto"), ("VECTOR", "Vector"), ("ALIGN", "Align"), ("FREE_ALIGN", "Free"),
                 ("TOGGLE_FREE_ALIGN", "Toggle Free/Align")], needs: "selected Bézier points"),
        choices("Set Corner Type", "set_corner_type", "corner_type", undo: "Set Corner Type",
                [("ROUND", "Round"), ("FLAT", "Flat"), ("SHARP", "Sharp")], needs: "selected points"),
    ]

    /// Select ▸ All, None and Invert on a Grease Pencil object's strokes.
    public static func selectAllStrokes(_ action: String) -> String {
        "bpy.ops.grease_pencil.select_all(action='\(action)')"
    }

    /// Select ▸ More, Less, Linked, Random and Alternate, by Blender's rows
    /// (`VIEW3D_MT_select_edit_grease_pencil`).
    public static let strokeSelectRows: [(label: String, python: String, undo: String)] = [
        ("More", "bpy.ops.grease_pencil.select_more()", "Select More"),
        ("Less", "bpy.ops.grease_pencil.select_less()", "Select Less"),
        ("Linked", "bpy.ops.grease_pencil.select_linked()", "Select Linked"),
        ("Select Random", "bpy.ops.grease_pencil.select_random()", "Select Random"),
        ("Select Alternate", "bpy.ops.grease_pencil.select_alternate()", "Select Alternate"),
    ]

    /// Blender's Stroke, Point and Grease Pencil menu rows in a Grease Pencil
    /// object's Edit Mode (`VIEW3D_MT_edit_greasepencil_stroke`, `_point`,
    /// `VIEW3D_MT_edit_greasepencil`), each its own operator; the undo names
    /// are the operators' (5.2.1).
    public static func strokeSubdivide(cuts: Int) -> Command {
        Command(label: cuts == 1 ? "1 Cut" : "\(cuts) Cuts",
                python: "bpy.ops.grease_pencil.stroke_subdivide(number_cuts=\(cuts))", undo: "Subdivide Stroke",
                refusal: "Subdivide needs two neighbouring points selected", changesPoints: true)
    }

    public static let strokeSimplify = Command(
        label: "Simplify", python: "bpy.ops.grease_pencil.stroke_simplify(mode='ADAPTIVE', factor=0.01)",
        undo: "Simplify Stroke", refusal: "Simplify found no point of the selected strokes to remove",
        changesPoints: true)

    public static let strokeSmooth = Command(
        label: "Smooth", python: "bpy.ops.grease_pencil.stroke_smooth()", undo: "Smooth Stroke",
        refusal: "Smooth needs selected points that are not a stroke's ends", changesPoints: true)

    public static let strokeExtrude = Command(
        label: "Extrude", python: "bpy.ops.grease_pencil.extrude()", undo: "Extrude Stroke Points",
        refusal: "Extrude needs a selected point", changesPoints: true)

    public static let strokeDuplicate = Command(
        label: "Duplicate", python: "bpy.ops.grease_pencil.duplicate()", undo: "Duplicate",
        refusal: "Duplicate needs a selected point", changesPoints: true)

    public static let strokeClose = Command(
        label: "Close", python: "bpy.ops.grease_pencil.cyclical_set(type='CLOSE')", undo: "Set Cyclical State",
        refusal: "Close needs a selected stroke that is open", changesPoints: true)

    public static let strokeToggleCyclic = Command(
        label: "Toggle Cyclic", python: "bpy.ops.grease_pencil.cyclical_set(type='TOGGLE')",
        undo: "Set Cyclical State", refusal: "Toggle Cyclic needs a selected stroke", changesPoints: true)

    public static let strokeSwitchDirection = Command(
        label: "Switch Direction", python: "bpy.ops.grease_pencil.stroke_switch_direction()",
        undo: "Switch Direction", refusal: "Switch Direction needs a selected stroke")

    public static let strokeJoin = Command(
        label: "Join", python: "bpy.ops.grease_pencil.join_selection(type='JOINSTROKES')", undo: "Join Selection",
        refusal: "Join needs points selected on two strokes", changesPoints: true)

    public static let strokeDelete = Command(
        label: "Delete", python: "bpy.ops.grease_pencil.delete()", undo: "Delete",
        refusal: "Nothing is selected to delete", changesPoints: true)

    public static let strokeDissolve = Command(
        label: "Dissolve", python: "bpy.ops.grease_pencil.dissolve(type='POINTS')", undo: "Dissolve",
        refusal: "Nothing is selected to dissolve", changesPoints: true)

    // MARK: the Armature and Pose menus

    /// Extrude in place, as E does before the mouse moves: the new bone's
    /// tail sits on the old and is selected, and the Move tool takes it.
    public static let extrudeBone = Command(
        label: "Extrude",
        python: "bpy.ops.armature.extrude_move(ARMATURE_OT_extrude={\"forked\": False}, "
            + "TRANSFORM_OT_translate={\"value\": (0, 0, 0)})",
        undo: "Extrude", refusal: "Extrude needs a selected bone end", changesPoints: true)

    public static let addBone = Command(
        label: "Single Bone", python: "bpy.ops.armature.bone_primitive_add()",
        undo: "Add Bone", refusal: "Add Bone works in an armature's Edit Mode",
        needsSelection: false, changesPoints: true)

    public static let duplicateBones = Command(
        label: "Duplicate", python: "bpy.ops.armature.duplicate_move()",
        undo: "Duplicate", refusal: "Duplicate needs a selected bone", changesPoints: true)

    public static func subdivideBones(cuts: Int) -> Command {
        Command(label: cuts == 1 ? "1 Cut" : "\(cuts) Cuts",
                python: "bpy.ops.armature.subdivide(number_cuts=\(cuts))", undo: "Subdivide",
                refusal: "Subdivide needs a selected bone", changesPoints: true)
    }

    public static let deleteBones = Command(
        label: "Bones", python: "bpy.ops.armature.delete(confirm=False)", undo: "Delete Selected Bone(s)",
        refusal: "No bone is selected to delete", changesPoints: true)

    public static let dissolveBones = Command(
        label: "Dissolve Bones", python: "bpy.ops.armature.dissolve()", undo: "Dissolve Selected Bone(s)",
        refusal: "Dissolve needs a selected bone", changesPoints: true)

    public static let switchBoneDirection = Command(
        label: "Switch Direction", python: "bpy.ops.armature.switch_direction()",
        undo: "Switch Direction", refusal: "Switch Direction needs a selected bone", changesPoints: true)

    public static let symmetrizeBones = Command(
        label: "Symmetrize", python: "bpy.ops.armature.symmetrize()",
        undo: "Symmetrize", refusal: "Symmetrize needs selected bones named with a side (.L or .R)",
        changesPoints: true)

    /// Armature ▸ Parent ▸ Make: Connected or Keep Offset, to the active bone.
    public static func boneParent(connected: Bool) -> Command {
        Command(label: connected ? "Connected" : "Keep Offset",
                python: "bpy.ops.armature.parent_set(type='\(connected ? "CONNECTED" : "OFFSET")')",
                undo: "Make Parent", refusal: "Make Parent needs two bones selected, the parent last",
                changesPoints: true)
    }

    public static func boneParentClear(disconnect: Bool) -> Command {
        Command(label: disconnect ? "Disconnect Bone" : "Clear Parent",
                python: "bpy.ops.armature.parent_clear(type='\(disconnect ? "DISCONNECT" : "CLEAR")')",
                undo: "Clear Parent", refusal: "Clear Parent needs a selected bone with a parent",
                changesPoints: true)
    }

    /// `armature.calculate_roll`'s types, in the Recalculate Roll menu's
    /// order and groups. View Axis needs the 3D View's own region and is left out.
    public static let boneRollTypes: [[(identifier: String, label: String)]] = [
        [("POS_X", "Local +X Tangent"), ("POS_Z", "Local +Z Tangent"),
         ("GLOBAL_POS_X", "Global +X Axis"), ("GLOBAL_POS_Y", "Global +Y Axis"), ("GLOBAL_POS_Z", "Global +Z Axis")],
        [("NEG_X", "Local -X Tangent"), ("NEG_Z", "Local -Z Tangent"),
         ("GLOBAL_NEG_X", "Global -X Axis"), ("GLOBAL_NEG_Y", "Global -Y Axis"), ("GLOBAL_NEG_Z", "Global -Z Axis")],
        [("ACTIVE", "Active Bone"), ("CURSOR", "Cursor")],
    ]

    public static func recalculateRoll(_ type: String, label: String) -> Command {
        Command(label: label, python: "bpy.ops.armature.calculate_roll(type='\(type)')",
                undo: "Recalculate Roll", refusal: "Recalculate Roll needs a selected bone")
    }

    public static let clearRoll = Command(
        label: "Clear Roll", python: "bpy.ops.armature.roll_clear()",
        undo: "Clear Roll", refusal: "Clear Roll needs a selected bone")

    public static let fillBones = Command(
        label: "Fill Between Joints", python: "bpy.ops.armature.fill()", undo: "Fill Between Joints",
        refusal: "Fill Between Joints needs one or two bone ends selected", changesPoints: true)

    public static let splitBones = Command(
        label: "Split", python: "bpy.ops.armature.split()", undo: "Split",
        refusal: "Split needs a selected bone")

    public static let separateBones = Command(
        label: "Separate Bones", python: "bpy.ops.armature.separate()", undo: "Separate Bones",
        refusal: "Separate Bones needs a selected bone", changesPoints: true)

    /// Armature ▸ Names: `armature.autoside_names` by axis, and Flip Names.
    public static let autoNameAxes: [(identifier: String, label: String)] = [
        ("XAXIS", "Auto-Name Left/Right"), ("YAXIS", "Auto-Name Front/Back"), ("ZAXIS", "Auto-Name Top/Bottom"),
    ]

    public static func autoName(_ axis: String, label: String) -> Command {
        Command(label: label, python: "bpy.ops.armature.autoside_names(type='\(axis)')",
                undo: "Auto-Name by Axis", refusal: "Auto-Name needs a selected bone")
    }

    public static let flipBoneNames = Command(
        label: "Flip Names", python: "bpy.ops.armature.flip_names()",
        undo: "Flip Names", refusal: "Flip Names needs a selected bone")

    /// The Select menu's rows on bones (`VIEW3D_MT_select_edit_armature`,
    /// `VIEW3D_MT_select_pose`), each Blender's operator with its undo name.
    public static func boneSelectRows(posing: Bool) -> [[(label: String, python: String, undo: String)]] {
        let ops = "bpy.ops.\(posing ? "pose" : "armature")"
        var rows: [[(label: String, python: String, undo: String)]] = []
        if !posing {
            rows.append([("More", "\(ops).select_more()", "Select More"),
                         ("Less", "\(ops).select_less()", "Select Less")])
        }
        rows.append([("Mirror", "\(ops).select_mirror(extend=False)", posing ? "Select Mirror" : "Mirror Select")])
        rows.append([("Linked", "\(ops).select_linked()", posing ? "Select Connected" : "Select Linked All")])
        rows.append([("Parent", "\(ops).select_hierarchy(direction='PARENT', extend=False)", "Select Hierarchy"),
                     ("Child", "\(ops).select_hierarchy(direction='CHILD', extend=False)", "Select Hierarchy"),
                     ("Extend Parent", "\(ops).select_hierarchy(direction='PARENT', extend=True)", "Select Hierarchy"),
                     ("Extend Child", "\(ops).select_hierarchy(direction='CHILD', extend=True)", "Select Hierarchy")])
        if posing {
            rows.append([("Constraint Target", "\(ops).select_constraint_target()", "Select Constraint Target")])
        }
        return rows
    }

    /// Select ▸ Similar in an armature's Edit Mode (`armature.select_similar`)
    /// and Select ▸ Grouped in Pose Mode (`pose.select_grouped`).
    public static func boneSelectSimilar(posing: Bool) -> [(label: String, python: String, undo: String)] {
        if posing {
            return [("COLLECTION", "Collection"), ("COLOR", "Color"), ("KEYINGSET", "Keying Set"),
                    ("CHILDREN", "Children"), ("CHILDREN_IMMEDIATE", "Immediate Children"),
                    ("PARENT", "Parents"), ("SIBLINGS", "Siblings")].map {
                ($0.1, "bpy.ops.pose.select_grouped(type='\($0.0)')", "Select Grouped")
            }
        }
        return [("CHILDREN", "Children"), ("CHILDREN_IMMEDIATE", "Immediate Children"), ("SIBLINGS", "Siblings"),
                ("LENGTH", "Length"), ("DIRECTION", "Direction (Y Axis)"), ("PREFIX", "Prefix"), ("SUFFIX", "Suffix"),
                ("BONE_COLLECTION", "Bone Collection"), ("COLOR", "Color"), ("SHAPE", "Shape")].map {
            ($0.1, "bpy.ops.armature.select_similar(type='\($0.0)')", "Select Similar")
        }
    }

    /// The Pose menu's rows that are one operator each (`VIEW3D_MT_pose`),
    /// by submenu, with Blender's labels and undo names.
    public typealias PoseRow = (label: String, python: String, undo: String)
    public static let poseApply: [PoseRow] = [
        ("Apply Pose as Rest Pose", "bpy.ops.pose.armature_apply(selected=False)", "Apply Pose as Rest Pose"),
        ("Apply Selected as Rest Pose", "bpy.ops.pose.armature_apply(selected=True)", "Apply Pose as Rest Pose"),
        ("Apply Visual Transform to Pose", "bpy.ops.pose.visual_transform_apply()", "Apply Visual Transform to Pose"),
    ]
    public static let poseCopyPaste: [PoseRow] = [
        ("Copy Pose", "bpy.ops.pose.copy()", "Copy Pose"),
        ("Paste Pose", "bpy.ops.pose.paste(flipped=False)", "Paste Pose"),
        ("Paste Pose Flipped", "bpy.ops.pose.paste(flipped=True)", "Paste Pose"),
    ]
    public static let posePropagate: [PoseRow] = [
        ("To Next Keyframe", "bpy.ops.pose.propagate(mode='NEXT_KEY')", "Propagate Pose"),
        ("To Last Keyframe (Make Cyclic)", "bpy.ops.pose.propagate(mode='LAST_KEY')", "Propagate Pose"),
        ("On Selected Keyframes", "bpy.ops.pose.propagate(mode='SELECTED_KEYS')", "Propagate Pose"),
        ("On Selected Markers", "bpy.ops.pose.propagate(mode='SELECTED_MARKERS')", "Propagate Pose"),
    ]
    public static let poseIK: [PoseRow] = [
        ("Add IK to Bone", "bpy.ops.pose.ik_add(with_targets=True)", "Add IK to Bone"),
        ("Clear IK", "bpy.ops.pose.ik_clear()", "Remove IK"),
    ]
    public static let poseConstraints: [PoseRow] = [
        ("Copy Constraints to Selected Bones", "bpy.ops.pose.constraints_copy()", "Copy Constraints to Selected Bones"),
        ("Clear Pose Constraints", "bpy.ops.pose.constraints_clear()", "Clear Pose Constraints"),
    ]
    public static let poseNames: [PoseRow] = [
        ("Auto-Name Left/Right", "bpy.ops.pose.autoside_names(axis='XAXIS')", "Auto-Name by Axis"),
        ("Auto-Name Front/Back", "bpy.ops.pose.autoside_names(axis='YAXIS')", "Auto-Name by Axis"),
        ("Auto-Name Top/Bottom", "bpy.ops.pose.autoside_names(axis='ZAXIS')", "Auto-Name by Axis"),
        ("Flip Names", "bpy.ops.pose.flip_names()", "Flip Names"),
    ]
    public static let poseFlipQuats: PoseRow =
        ("Flip Quats", "bpy.ops.pose.quaternions_flip()", "Flip Quats")
    public static let poseResetUnkeyed: PoseRow =
        ("Reset Unkeyed", "bpy.ops.pose.user_transforms_clear()", "Clear User Transforms")

    /// Pose ▸ Clear Transform's rows.
    public static let poseClears: [(label: String, python: String, undo: String)] = [
        ("All", "bpy.ops.pose.transforms_clear()", "Clear Pose Transforms"),
        ("Location", "bpy.ops.pose.loc_clear()", "Clear Pose Location"),
        ("Rotation", "bpy.ops.pose.rot_clear()", "Clear Pose Rotation"),
        ("Scale", "bpy.ops.pose.scale_clear()", "Clear Pose Scale"),
    ]

    /// Pose ▸ Animation ▸ Insert Keyframe's kinds.
    public static let poseKeyKinds = ["Location", "Rotation", "Scale", "LocRotScale"]
    public static func poseInsertKeyframe(_ kind: String) -> String {
        "__import__('_blenderkit_bones').insert_keyframe('\(kind)')"
    }

    public static let applyPose = "bpy.ops.pose.armature_apply(selected=False)"

    /// Select All, None and Invert on bones.
    public static func selectAllBones(_ action: String, posing: Bool) -> String {
        "bpy.ops.\(posing ? "pose" : "armature").select_all(action='\(action)')"
    }

    public static func showHideBones(_ what: Bpy.ShowHide, posing: Bool) -> String {
        let ops = "bpy.ops.\(posing ? "pose" : "armature")"
        switch what {
        case .hideSelected:   return "\(ops).hide(unselected=False)"
        case .hideUnselected: return "\(ops).hide(unselected=True)"
        case .reveal:         return "\(ops).reveal()"
        }
    }

    /// Select All, None and Invert in curve or lattice Edit Mode.
    public static func selectAll(_ action: String, lattice: Bool) -> String {
        "bpy.ops.\(lattice ? "lattice" : "curve").select_all(action='\(action)')"
    }

    public static let makeRegular = Command(
        label: "Make Regular", python: "bpy.ops.lattice.make_regular()",
        undo: "Make Regular", refusal: "Make Regular needs a lattice in Edit Mode", needsSelection: false)

    /// Lattice ▸ Flip (Distortion Free), one row per axis, as Blender's
    /// `lattice.flip` names them (its `axis` enum, 5.2.1).
    public static func flip(_ axis: String) -> Command {
        let label = ["U": "U (X) Axis", "V": "V (Y) Axis", "W": "W (Z) Axis"][axis] ?? axis
        return Command(label: label, python: "bpy.ops.lattice.flip(axis='\(axis)')",
                       undo: "Flip (Distortion Free)", refusal: "Flip (Distortion Free) needs a lattice in Edit Mode",
                       needsSelection: false)
    }

    /// H, Shift+H and Alt+H in curve Edit Mode.
    public static func showHide(_ what: Bpy.ShowHide) -> String {
        switch what {
        case .hideSelected:   return "bpy.ops.curve.hide(unselected=False)"
        case .hideUnselected: return "bpy.ops.curve.hide(unselected=True)"
        case .reveal:         return "bpy.ops.curve.reveal()"
        }
    }

    // MARK: the Data tab

    /// One setting of the object's curve or lattice, by Blender's property
    /// name. `value` is already Python: a number, or a quoted identifier.
    ///
    /// Priced first by the vertex budget (`_blenderkit_budget.price`), for
    /// every setting: round 4's review found Resolution Preview U, Bevel Depth,
    /// Bevel Resolution and Extrude sent bare, which grew a curve's base after
    /// its modifiers had been priced (two Arrays at 64 on a Bézier curve,
    /// 53,248 vertices, then 18,104,320 by the app's own count). A lattice's
    /// settings make no mesh, and pass.
    /// One field of the Bone tab, on the armature's active bone.
    public static func setBone(_ property: String, to value: String, object name: String) -> String {
        "import _blenderkit_bones\n_blenderkit_bones.set_bone(\(Bpy.quote(name)), \(Bpy.quote(property)), \(value))"
    }

    /// The object's own In Front.
    public static func setInFront(_ on: Bool, object name: String) -> String {
        "bpy.data.objects[\(Bpy.quote(name))].show_in_front = \(on ? "True" : "False")"
    }

    /// The Data tab's Bone Collections panel (`_blenderkit_bones.collection`).
    public static func boneCollection(_ action: String, group: String = "", value: String = "None",
                                      object name: String) -> String {
        "__import__('_blenderkit_bones').collection(\(Bpy.quote(name)), '\(action)', \(Bpy.quote(group)), \(value))"
    }

    /// A header option of the armature or its pose (`_blenderkit_bones.set_option`).
    public static func setArmatureOption(_ property: String, to on: Bool, object name: String) -> String {
        "__import__('_blenderkit_bones').set_option(\(Bpy.quote(name)), '\(property)', \(on ? "True" : "False"))"
    }

    public static func set(_ property: String, to value: String, object name: String) -> String {
        let data = "bpy.data.objects[\(Bpy.quote(name))].data"
        return "__import__('_blenderkit_budget').price(\(data), \(Bpy.quote(property)), \(value))\n"
            + "\(data).\(property) = \(value)"
    }
}

public extension LastOperator {
    /// Add ▸ Lattice, as Blender's Add menu adds one: `object.add` with the
    /// type, which takes Radius and the placement (read out of
    /// `get_rna_type()` in 5.2.1). Its resolution is the lattice's own
    /// setting, in the Data tab, not an argument: `object.add` has none.
    /// Add ▸ Armature (`object.armature_add`): one bone, a metre tall.
    static func addArmature(at location: SIMD3<Float>) -> LastOperator {
        let place = SIMD3<Double>(Double(location.x), Double(location.y), Double(location.z))
        var op = LastOperator(
            name: "Add Armature", call: "bpy.ops.object.armature_add",
            parameters: [Parameter(key: "radius", label: "Radius", kind: .float,
                                   value: 1, softMin: 0.001, softMax: 100, step: 0.01)],
            location: place, restoration: .removeCreated)
        op.dataCollection = "armatures"
        return op
    }

    static func addLattice(at location: SIMD3<Float>) -> LastOperator {
        let place = SIMD3<Double>(Double(location.x), Double(location.y), Double(location.z))
        var op = LastOperator(
            // `object.add`'s name: Blender's Add ▸ Lattice row runs it, and
            // its redo panel and undo step say "Add Object".
            name: "Add Object", call: "bpy.ops.object.add",
            parameters: [Parameter(key: "radius", label: "Radius", kind: .float,
                                   value: 1, softMin: 0.001, softMax: 100, step: 0.01)],
            location: place, restoration: .removeCreated)
        op.fixedArguments = ["type='LATTICE'"]
        op.dataCollection = "lattices"
        return op
    }
}

public extension BpyBridge {
    /// Starts a drag of the edited curve's or lattice's points: Blender
    /// remembers them as they are. False, with Blender's reason on the
    /// banner, when it refuses — then nothing may move.
    func beginPointDrag(object name: String, followers: [String], undo label: String) -> Bool {
        guard usesRealBlender else { return false }
        // A drag whose end never came — its view went away mid-gesture — is
        // cancelled first, so its hold cannot outlive it.
        if pointDragOpen { cancelPointDrag() }
        // The frame path's name index is built per frame change; a drag's
        // frames use it too (`anim_mesh`), so it starts from the screen as it
        // is now.
        SceneMirror.frameIndex.invalidate()
        guard captureReporting(PointsBpy.beginDrag(object: name, followers: followers), failing: label) != nil
        else { return false }
        // From here until the commit or the cancel nothing else runs, undoes
        // or redoes (BpySession.pointDragOpen).
        pointDragOpen = true
        return true
    }

    /// One frame of the drag: Blender puts the points back and runs `call` —
    /// the very call the release commits — and the result is mirrored. False
    /// when Blender raised, the curve having left Edit Mode or been changed
    /// since the last frame among the reasons; the drag should then be
    /// cancelled.
    func previewPointDrag(_ call: String, undo label: String) -> Bool {
        captureReporting(PointsBpy.preview(call), failing: label) != nil
    }

    /// The release: the points put back and `call` run once, as one undo step
    /// named `label`, logged as the bare call. The hold ends first: the
    /// commit is a command like any other, which the hold would refuse.
    @discardableResult
    func commitPointDrag(_ call: String, undo label: String) -> Outcome {
        pointDragOpen = false
        return run(call, undo: label, setup: PointsBpy.commitSetup)
    }

    /// A drag that ends without moving anything, or is abandoned.
    func cancelPointDrag() {
        pointDragOpen = false
        _ = capture(PointsBpy.cancel)
    }
}
