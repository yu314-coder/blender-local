import Foundation
import CoreGraphics

/// Which of Blender's two key editors: `area.ui_type` names them.
public enum AnimationEditorKind: String, CaseIterable, Sendable, Identifiable {
    case dopeSheet = "DOPESHEET"
    case graph = "FCURVES"

    public var id: String { rawValue }
    /// Blender's names for the editors.
    public var title: String { self == .graph ? "Graph Editor" : "Dope Sheet" }
}

/// What the Dope Sheet and the Graph Editor draw (`_blenderkit_fcurves.state`).
public struct AnimationEditorState: Decodable, Equatable, Sendable {
    public var blocks: [Block]
    /// The frames the curves' samples run from and to, and how many each has.
    public var first: Double?
    public var last: Double?
    public var sampled: Int
    public var only_selected: Bool
    public var start: Int
    public var end: Int

    /// One key: place, handles, and how it is set and selected.
    public struct Key: Equatable, Sendable {
        public var frame: Double, value: Double
        public var left: CGPoint, right: CGPoint
        public var interpolation: Int, leftType: Int, rightType: Int
        /// Key 1, left handle 2, right handle 4.
        public var selection: Int
        public var type: Int

        public var selected: Bool { selection & 1 != 0 }
        public var anySelected: Bool { selection != 0 }
        public var keyType: KeyframeType { KeyframeType(rawValue: type) ?? .keyframe }
    }

    public struct Curve: Decodable, Equatable, Sendable, Identifiable {
        public var key: String
        public var label: String
        public var axis: String
        public var `struct`: String
        public var valid: Bool
        public var group: String
        public var colour: [Double]
        public var select: Bool
        public var hide: Bool
        public var mute: Bool
        public var lock: Bool
        public var extrapolation: String
        public var modifiers: Int
        public var keys: [Key]
        public var samples: [Double]?
        /// What the Graph Editor multiplies this curve's values by to show
        /// them: 180/π for a rotation while the scene counts in degrees
        /// (`ANIM_unit_mapping_get_factor`), else 1.
        public var scale: Double

        public var id: String { key }

        /// "X Location", untranslated: what the channel filter matches.
        public var plainName: String {
            (axis.isEmpty ? "" : axis + " ") + label + (`struct`.isEmpty ? "" : " (" + `struct` + ")")
        }

        enum CodingKeys: String, CodingKey {
            case key, label, axis, `struct`, valid, group, colour, select, hide, mute, lock, extrapolation,
                 modifiers, keys, samples, scale
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            label = try c.decode(String.self, forKey: .label)
            axis = try c.decode(String.self, forKey: .axis)
            `struct` = try c.decode(String.self, forKey: .struct)
            valid = try c.decode(Bool.self, forKey: .valid)
            group = try c.decode(String.self, forKey: .group)
            colour = try c.decode([Double].self, forKey: .colour)
            select = try c.decode(Bool.self, forKey: .select)
            hide = try c.decode(Bool.self, forKey: .hide)
            mute = try c.decode(Bool.self, forKey: .mute)
            lock = try c.decode(Bool.self, forKey: .lock)
            extrapolation = try c.decode(String.self, forKey: .extrapolation)
            modifiers = try c.decode(Int.self, forKey: .modifiers)
            samples = try c.decodeIfPresent([Double].self, forKey: .samples)
            scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
            keys = try c.decode([[Double]].self, forKey: .keys).compactMap { row in
                guard row.count >= 11 else { return nil }
                return Key(frame: row[0], value: row[1], left: CGPoint(x: row[2], y: row[3]),
                           right: CGPoint(x: row[4], y: row[5]), interpolation: Int(row[6]), leftType: Int(row[7]),
                           rightType: Int(row[8]), selection: Int(row[9]), type: Int(row[10]))
            }
        }
    }

    /// One of an action's groups ("Object Transforms"), with Blender's own
    /// fold flags: `show_expanded` and, for the Graph Editor,
    /// `show_expanded_graph`.
    public struct Group: Decodable, Equatable, Sendable {
        public var name: String
        public var expanded: Bool
        public var expanded_graph: Bool
        public var select: Bool
    }

    public struct Block: Decodable, Equatable, Sendable, Identifiable {
        public var name: String
        public var kind: String
        public var curves: [Curve]
        /// An object's type ("MESH"), for its icon; empty for other data.
        public var type: String
        /// The action that animates it, the row under its own.
        public var action: String
        public var groups: [Group]
        public var select: Bool
        public var active: Bool
        public var id: String { kind + "/" + name }

        enum CodingKeys: String, CodingKey { case name, kind, curves, type, action, groups, select, active }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            kind = try c.decode(String.self, forKey: .kind)
            curves = try c.decode([Curve].self, forKey: .curves)
            type = try c.decodeIfPresent(String.self, forKey: .type) ?? ""
            action = try c.decodeIfPresent(String.self, forKey: .action) ?? ""
            groups = try c.decodeIfPresent([Group].self, forKey: .groups) ?? []
            select = try c.decodeIfPresent(Bool.self, forKey: .select) ?? false
            active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
        }
    }

    public var curves: [Curve] { blocks.flatMap(\.curves) }
    public var hasSelection: Bool { curves.contains { $0.keys.contains(where: \.anySelected) } }
    /// A channel Delete Channels would take: a selected F-Curve.
    public var hasSelectedChannel: Bool { curves.contains(where: \.select) }

    public static func parse(_ text: String) -> AnimationEditorState? {
        SculptJSON.last(AnimationEditorState.self, in: text)
    }

    /// The frames and values every key (or every selected one) lies in.
    public func extent(selectedOnly: Bool) -> (frames: ClosedRange<Double>, values: ClosedRange<Double>)? {
        var f0 = Double.infinity, f1 = -Double.infinity, v0 = Double.infinity, v1 = -Double.infinity
        for curve in curves where !curve.hide {
            for key in curve.keys where !selectedOnly || key.anySelected {
                f0 = min(f0, key.frame); f1 = max(f1, key.frame)
                v0 = min(v0, key.value * curve.scale); v1 = max(v1, key.value * curve.scale)
            }
        }
        guard f0 <= f1 else { return nil }
        return (f0...f1, v0...v1)
    }
}

/// The choices of the Key menus, as Blender's operators list them
/// (`_blenderkit_fcurves.menus`).
public struct AnimationEditorMenus: Decodable, Equatable, Sendable {
    public var interpolation: [[String]]
    public var easing: [[String]]
    public var handle: [[String]]
    public var extrapolation: [[String]]
    public var snap_graph: [[String]]
    public var snap_action: [[String]]
    public var mirror_graph: [[String]]
    public var mirror_action: [[String]]
    public var key_type: [[String]]
    public var insert_graph: [[String]]
    public var insert_action: [[String]]
    public var codes: Codes

    public struct Codes: Decodable, Equatable, Sendable {
        public var interpolation: [String: Int]
        public var handle: [String: Int]
        public var key_type: [String: Int]
    }

    public static func parse(_ text: String) -> AnimationEditorMenus? {
        SculptJSON.last(AnimationEditorMenus.self, in: text)
    }
}

/// Which rows of the channel list are folded. A group's fold is Blender's own
/// flag; the Summary's, a data-block's and an action's are the editor's
/// (Blender keeps those in flags Python cannot reach), starting as Blender
/// starts them: everything open but the action.
public struct AnimationEditorFolds: Equatable, Sendable {
    public var summary = false
    /// Data-blocks folded shut, by `Block.id`.
    public var blocks: Set<String> = []
    /// Actions opened, by their data-block's `Block.id`.
    public var actions: Set<String> = []

    public init() {}
}

/// The rows both editors list, top to bottom, as Blender's channel list
/// nests them: the Dope Sheet's Summary, then each data-block, its action,
/// the action's groups and their F-Curves.
public enum AnimationEditorRow: Equatable, Identifiable {
    case summary(open: Bool)
    case block(AnimationEditorState.Block, open: Bool)
    case action(AnimationEditorState.Block, open: Bool)
    case group(AnimationEditorState.Block, AnimationEditorState.Group, open: Bool, curves: [AnimationEditorState.Curve])
    case curve(AnimationEditorState.Curve, depth: Int)

    public var id: String {
        switch self {
        case .summary: return "summary"
        case .block(let block, _): return "block/" + block.id
        case .action(let block, _): return "action/" + block.id
        case .group(let block, let group, _, _): return "group/" + block.id + "/" + group.name
        case .curve(let curve, _): return curve.key
        }
    }

    /// The F-Curves whose keys a folded row stands for.
    public var curves: [AnimationEditorState.Curve] {
        switch self {
        case .summary: return []
        case .block(let block, _), .action(let block, _): return block.curves
        case .group(_, _, _, let curves): return curves
        case .curve(let curve, _): return [curve]
        }
    }

    public static let height: CGFloat = 24

    /// The data-blocks left by the channel filter: a curve stays if its name
    /// holds the text, a data-block if any of its curves does
    /// (`dopesheet.filter_text`).
    public static func filtered(_ state: AnimationEditorState, by text: String) -> [AnimationEditorState.Block] {
        let wanted = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { return state.blocks }
        return state.blocks.compactMap { block in
            var kept = block
            kept.curves = block.curves.filter { $0.plainName.lowercased().contains(wanted) }
            return kept.curves.isEmpty ? nil : kept
        }
    }

    public static func rows(of state: AnimationEditorState, kind: AnimationEditorKind,
                            folds: AnimationEditorFolds = AnimationEditorFolds(),
                            filter: String = "") -> [AnimationEditorRow] {
        let blocks = filtered(state, by: filter)
        // A filter shows what it found, whatever is folded.
        let searching = !filter.trimmingCharacters(in: .whitespaces).isEmpty
        var rows: [AnimationEditorRow] = []
        if kind == .dopeSheet && !blocks.isEmpty {
            rows.append(.summary(open: !folds.summary))
            if folds.summary { return rows }
        }
        for block in blocks {
            let open = searching || !folds.blocks.contains(block.id)
            rows.append(.block(block, open: open))
            guard open else { continue }
            var depth = 1
            if !block.action.isEmpty {
                let actionOpen = searching || folds.actions.contains(block.id)
                rows.append(.action(block, open: actionOpen))
                guard actionOpen else { continue }
                depth = 2
            }
            var grouped = Set<String>()
            for group in block.groups {
                let curves = block.curves.filter { $0.group == group.name }
                guard !curves.isEmpty else { continue }
                grouped.insert(group.name)
                let groupOpen = searching || (kind == .graph ? group.expanded_graph : group.expanded)
                rows.append(.group(block, group, open: groupOpen, curves: curves))
                if groupOpen { rows += curves.map { .curve($0, depth: depth + 1) } }
            }
            rows += block.curves.filter { !grouped.contains($0.group) }.map { .curve($0, depth: depth) }
        }
        return rows
    }
}

/// The view of the keys: frames across, values up (the Graph Editor) or rows
/// down (the Dope Sheet).
public struct AnimationEditorWindow: Equatable, Sendable {
    /// The frame at the left edge and the points a frame takes.
    public var frame0: Double = -5
    public var perFrame: Double = 6
    /// The value in the middle of the Graph Editor and the points a unit takes.
    public var centre: Double = 0
    public var perUnit: Double = 30
    /// How far the Dope Sheet's rows are scrolled.
    public var scroll: Double = 0

    public init() {}

    public func x(_ frame: Double) -> Double { (frame - frame0) * perFrame }
    public func frame(atX x: Double) -> Double { x / perFrame + frame0 }
    public func y(_ value: Double, height: Double) -> Double { height / 2 - (value - centre) * perUnit }
    public func value(atY y: Double, height: Double) -> Double { centre - (y - height / 2) / perUnit }

    /// The view put round `frames` and `values`, with a margin.
    public mutating func fit(frames: ClosedRange<Double>, values: ClosedRange<Double>, size: CGSize) {
        let width = max(Double(size.width), 80), height = max(Double(size.height), 60)
        let span = max(frames.upperBound - frames.lowerBound, 10)
        perFrame = width * 0.86 / span
        frame0 = frames.lowerBound - (width / perFrame - span) / 2 - (span == 10 ? 0 : 0)
        let rise = max(values.upperBound - values.lowerBound, 1)
        perUnit = height * 0.76 / rise
        centre = (values.lowerBound + values.upperBound) / 2
    }

    /// A grid step of 1, 2 or 5 times a power of ten that keeps lines at
    /// least `minimum` points apart.
    public static func step(perUnit: Double, minimum: Double) -> Double {
        guard perUnit > 0 else { return 1 }
        let raw = minimum / perUnit
        let power = pow(10, floor(log10(raw)))
        for m in [1.0, 2.0, 5.0, 10.0] where m * power >= raw { return m * power }
        return 10 * power
    }
}

/// Python for the Dope Sheet and the Graph Editor. Every change is Blender's
/// own operator under the editor it belongs to (`_blenderkit_fcurves`), and
/// one undo step named as that operator names it.
public enum AnimationEditorsBpy {
    static let module = "import _blenderkit_fcurves as _bk_fc"

    private static func q(_ s: String) -> String { Bpy.quote(s) }
    private static func f(_ v: Double) -> String { MaterialBpy.f(v) }
    private static func b(_ v: Bool) -> String { v ? "True" : "False" }

    private static func command(_ call: String, undo: String?, _ function: String,
                                _ arguments: [String]) -> MaterialBpy.Command {
        MaterialBpy.Command(call: call, undo: undo,
                            executed: module + "\n_bk_fc.\(function)(\(arguments.joined(separator: ", ")))")
    }

    private static func ops(_ kind: AnimationEditorKind) -> String {
        kind == .graph ? "bpy.ops.graph" : "bpy.ops.action"
    }

    /// The channels and keys; with a width, the curves sampled across
    /// `first`…`last`.
    public static func state(first: Double? = nil, last: Double? = nil, samples: Int = 0) -> String {
        let range = first.flatMap { a in last.map { "\(f(a)), \(f($0)), \(samples)" } } ?? ""
        return "import json\n" + module + "\nprint(json.dumps(_bk_fc.state(\(range))))"
    }

    public static let menus = "import json\n" + module + "\nprint(json.dumps(_bk_fc.menus()))"

    // MARK: selecting

    public static func clickKey(_ curve: String, index: Int, part: Int, extend: Bool,
                                kind: AnimationEditorKind) -> MaterialBpy.Command {
        command("\(ops(kind)).clickselect(extend=\(b(extend)))", undo: "Select Keyframes", "click_key",
                [q(curve), "\(index)", "\(part)", b(extend)])
    }

    public static func clickColumn(frame: Double, extend: Bool) -> MaterialBpy.Command {
        command("bpy.ops.action.clickselect(extend=\(b(extend)))", undo: "Select Keyframes", "click_column",
                [f(frame), b(extend)])
    }

    public static func clickNothing(kind: AnimationEditorKind) -> MaterialBpy.Command {
        command("\(ops(kind)).select_all(action='DESELECT')", undo: "Select All", "click_nothing", [])
    }

    public static func clickChannel(_ curve: String, extend: Bool) -> MaterialBpy.Command {
        command("bpy.ops.anim.channels_click(extend=\(b(extend)))", undo: "Mouse Click on Channels", "click_channel",
                [q(curve), b(extend)])
    }

    /// A click on an object's row: the object selected and made active.
    public static func clickBlock(_ name: String, extend: Bool) -> MaterialBpy.Command {
        command("bpy.ops.anim.channels_click(extend=\(b(extend)))", undo: "Mouse Click on Channels", "click_block",
                [q(name), b(extend)])
    }

    /// A click on a group's row; `curve` is any F-Curve in it.
    public static func clickGroup(_ curve: String, extend: Bool) -> MaterialBpy.Command {
        command("bpy.ops.anim.channels_click(extend=\(b(extend)))", undo: "Mouse Click on Channels", "click_group",
                [q(curve), b(extend)])
    }

    /// A group's fold arrow; `curve` is any F-Curve in it. Folding is not an
    /// undo step in Blender either.
    public static func setGroupExpanded(_ curve: String, _ on: Bool, kind: AnimationEditorKind) -> MaterialBpy.Command {
        command("bpy.ops.anim.channels_\(on ? "expand" : "collapse")()", undo: nil, "set_group_expanded",
                [q(curve), b(on), q(kind.rawValue)])
    }

    public static func setChannel(_ curve: String, _ name: String, _ on: Bool) -> MaterialBpy.Command {
        command("fcurve.\(name) = \(b(on))", undo: "Toggle Channel Setting", "set_channel", [q(curve), q(name), b(on)])
    }

    public static func selectAll(_ action: String, kind: AnimationEditorKind) -> MaterialBpy.Command {
        command("\(ops(kind)).select_all(action=\(q(action)))", undo: "Select All", "select_all",
                [q(kind.rawValue), q(action)])
    }

    public static func setOnlySelected(_ on: Bool) -> MaterialBpy.Command {
        command("bpy.context.scene.show_keys_from_selected_only = \(b(on))", undo: nil, "set_only_selected", [b(on)])
    }

    // MARK: editing

    private static func transform(_ kind: AnimationEditorKind, _ frames: Double, _ value: Double) -> String {
        kind == .graph
            ? "bpy.ops.transform.transform(mode='TRANSLATION', value=(\(f(frames)), \(f(value)), 0, 0))"
            : "bpy.ops.transform.transform(mode='TIME_TRANSLATE', value=(\(f(frames)), 0, 0, 0))"
    }

    public static func move(frames: Double, value: Double, kind: AnimationEditorKind) -> MaterialBpy.Command {
        command(transform(kind, frames, value), undo: "Move", "move", [q(kind.rawValue), f(frames), f(value)])
    }

    /// A drag begun on a key or handle: selected first if it is not.
    public static func drag(_ curve: String, index: Int, part: Int, frames: Double, value: Double,
                            kind: AnimationEditorKind) -> MaterialBpy.Command {
        command(transform(kind, frames, value), undo: "Move", "drag",
                [q(kind.rawValue), q(curve), "\(index)", "\(part)", f(frames), f(value)])
    }

    public static func duplicateMove(frames: Double, value: Double, kind: AnimationEditorKind) -> MaterialBpy.Command {
        command("\(ops(kind)).duplicate_move()", undo: "Duplicate", "duplicate_move",
                [q(kind.rawValue), f(frames), f(value)])
    }

    public static func delete(kind: AnimationEditorKind) -> MaterialBpy.Command {
        command("\(ops(kind)).delete(confirm=False)", undo: "Delete Keyframes", "delete", [q(kind.rawValue)])
    }

    /// Channel ▸ Delete Channels (`anim.channels_delete`).
    public static func deleteChannels() -> MaterialBpy.Command {
        command("bpy.ops.anim.channels_delete()", undo: "Delete Channels", "delete_channels", [])
    }

    /// Delete Channels from a row's own menu: that F-Curve, or the group
    /// `curve` is in.
    public static func deleteChannel(_ curve: String, group: Bool) -> MaterialBpy.Command {
        command("bpy.ops.anim.channels_delete()", undo: "Delete Channels", "delete_channel", [q(curve), b(group)])
    }

    private static func typed(_ op: String, _ function: String, undo: String, _ value: String,
                              kind: AnimationEditorKind) -> MaterialBpy.Command {
        command("\(ops(kind)).\(op)(type=\(q(value)))", undo: undo, function, [q(kind.rawValue), q(value)])
    }

    public static func interpolation(_ value: String, kind: AnimationEditorKind) -> MaterialBpy.Command {
        typed("interpolation_type", "interpolation", undo: "Set Keyframe Interpolation", value, kind: kind)
    }

    public static func easing(_ value: String, kind: AnimationEditorKind) -> MaterialBpy.Command {
        typed("easing_type", "easing", undo: "Set Keyframe Easing Type", value, kind: kind)
    }

    public static func handleType(_ value: String, kind: AnimationEditorKind) -> MaterialBpy.Command {
        typed("handle_type", "handle_type", undo: "Set Keyframe Handle Type", value, kind: kind)
    }

    public static func extrapolation(_ value: String, kind: AnimationEditorKind) -> MaterialBpy.Command {
        typed("extrapolation_type", "extrapolation", undo: "Set F-Curve Extrapolation", value, kind: kind)
    }

    public static func keyframeType(_ value: String) -> MaterialBpy.Command {
        typed("keyframe_type", "keyframe_type", undo: "Set Keyframe Type", value, kind: .dopeSheet)
    }

    public static func snap(_ value: String, kind: AnimationEditorKind) -> MaterialBpy.Command {
        typed("snap", "snap", undo: "Snap Keys", value, kind: kind)
    }

    public static func mirror(_ value: String, kind: AnimationEditorKind) -> MaterialBpy.Command {
        typed("mirror", "mirror", undo: "Mirror Keys", value, kind: kind)
    }

    public static func insert(_ value: String, kind: AnimationEditorKind) -> MaterialBpy.Command {
        typed("keyframe_insert", "insert", undo: "Insert Keyframes", value, kind: kind)
    }

    public static func clean(kind: AnimationEditorKind) -> MaterialBpy.Command {
        command("\(ops(kind)).clean()", undo: "Clean Keyframes", "clean", [q(kind.rawValue)])
    }
}
