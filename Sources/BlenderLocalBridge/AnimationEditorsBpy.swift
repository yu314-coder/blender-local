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
    /// Whether the objects listed have drawings: the Dope Sheet's rows, and
    /// what an otherwise empty Graph Editor points to.
    public var drawn: Bool?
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
        /// A Grease Pencil layer, the Dope Sheet's other kind of channel: its
        /// keys are its drawings. `active` is the layer Draw Mode draws on.
        public var layer: Bool
        public var active: Bool
        /// Locked itself or by its group: Blender's operators pass over it.
        public var held: Bool

        public var id: String { key }

        /// "X Location", untranslated: what the channel filter matches.
        public var plainName: String {
            (axis.isEmpty ? "" : axis + " ") + label + (`struct`.isEmpty ? "" : " (" + `struct` + ")")
        }

        enum CodingKeys: String, CodingKey {
            case key, label, axis, `struct`, valid, group, colour, select, hide, mute, lock, extrapolation,
                 modifiers, keys, samples, scale, layer, active, held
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
            layer = try c.decodeIfPresent(Bool.self, forKey: .layer) ?? false
            active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? false
            held = try c.decodeIfPresent(Bool.self, forKey: .held) ?? lock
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

    /// A Grease Pencil layer group, with the Layers panel's own fold.
    public struct Folder: Decodable, Equatable, Sendable {
        public var name: String
        public var expanded: Bool
        public var select: Bool
        public var hide: Bool
        public var lock: Bool
    }

    /// One row under a Grease Pencil data-block, `depth` groups in: a layer,
    /// or a layer group with what follows it deeper inside it.
    public struct Drawing: Decodable, Equatable, Sendable {
        public var depth: Int
        public var layer: Curve?
        public var folder: Folder?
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
        /// The object it is listed under; empty for an object and for the
        /// scene's own.
        public var owner: String
        /// A Grease Pencil data-block's layers and layer groups, top first.
        public var drawings: [Drawing]
        public var id: String { kind + "/" + name }
        /// Every channel of its own: its F-Curves, then its layers.
        public var channels: [Curve] { curves + drawings.compactMap(\.layer) }

        enum CodingKeys: String, CodingKey {
            case name, kind, curves, type, action, groups, select, active, owner, drawings
        }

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
            owner = try c.decodeIfPresent(String.self, forKey: .owner) ?? ""
            drawings = try c.decodeIfPresent([Drawing].self, forKey: .drawings) ?? []
        }

        /// The layers inside the group on row `index` of `drawings`.
        public func layers(inFolder index: Int) -> [Curve] {
            drawings[(index + 1)...].prefix { $0.depth > drawings[index].depth }.compactMap(\.layer)
        }
    }

    public var curves: [Curve] { blocks.flatMap(\.channels) }
    public var hasSelection: Bool { curves.contains { $0.keys.contains(where: \.anySelected) } }
    /// A channel Delete Channels would take: a selected F-Curve or layer.
    public var hasSelectedChannel: Bool { curves.contains(where: \.select) }

    public static func parse(_ text: String) -> AnimationEditorState? {
        SculptJSON.last(AnimationEditorState.self, in: text)
    }

    /// The frames and values every key (or every selected one) lies in.
    public func extent(selectedOnly: Bool) -> (frames: ClosedRange<Double>, values: ClosedRange<Double>)? {
        var f0 = Double.infinity, f1 = -Double.infinity, v0 = Double.infinity, v1 = -Double.infinity
        // The eye hides a curve in the Graph Editor and a layer in the 3D
        // View: the layer's keys stay on their row.
        for curve in curves where !curve.hide || curve.layer {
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
/// nests them: the Dope Sheet's Summary, then each object with its
/// data-blocks under it, a data-block's action, the action's groups and their
/// F-Curves, and a Grease Pencil data-block's layers after those. `depth` is
/// how far a row is set in.
public enum AnimationEditorRow: Equatable, Identifiable {
    case summary(open: Bool)
    /// `under`: every channel below the row, an object's data-blocks' too.
    case block(AnimationEditorState.Block, open: Bool, depth: Int, under: [AnimationEditorState.Curve])
    case action(AnimationEditorState.Block, open: Bool, depth: Int)
    case group(AnimationEditorState.Block, AnimationEditorState.Group, open: Bool, depth: Int,
               curves: [AnimationEditorState.Curve])
    /// A layer group: `curves` are the layers inside it.
    case folder(AnimationEditorState.Block, AnimationEditorState.Folder, open: Bool, depth: Int,
                curves: [AnimationEditorState.Curve])
    case curve(AnimationEditorState.Curve, depth: Int)

    public var id: String {
        switch self {
        case .summary: return "summary"
        case .block(let block, _, _, _): return "block/" + block.id
        case .action(let block, _, _): return "action/" + block.id
        case .group(let block, let group, _, _, _): return "group/" + block.id + "/" + group.name
        case .folder(let block, let folder, _, _, _): return "folder/" + block.id + "/" + folder.name
        case .curve(let curve, _): return curve.key
        }
    }

    /// The channels whose keys the row stands for.
    public var curves: [AnimationEditorState.Curve] {
        switch self {
        case .summary: return []
        case .block(_, _, _, let under): return under
        case .action(let block, _, _): return block.curves
        case .group(_, _, _, _, let curves), .folder(_, _, _, _, let curves): return curves
        case .curve(let curve, _): return [curve]
        }
    }

    public static let height: CGFloat = 24

    /// The data-blocks left by the channel filter: a curve or a layer stays
    /// if its name holds the text, a layer group and a data-block if any of
    /// theirs does (`dopesheet.filter_text`), an object over what is left.
    public static func filtered(_ state: AnimationEditorState, by text: String) -> [AnimationEditorState.Block] {
        let wanted = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { return state.blocks }
        func named(_ curve: AnimationEditorState.Curve) -> Bool { curve.plainName.lowercased().contains(wanted) }
        let kept = state.blocks.map { block in
            var kept = block
            kept.curves = block.curves.filter(named)
            kept.drawings = block.drawings.indices.filter { i in
                block.drawings[i].layer.map(named) ?? block.layers(inFolder: i).contains(where: named)
            }.map { block.drawings[$0] }
            return kept
        }
        let owners = Set(kept.filter { !$0.channels.isEmpty }.map(\.owner))
        return kept.filter { !$0.channels.isEmpty || ($0.kind == "OBJECT" && owners.contains($0.name)) }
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
        // An object folded shut takes its data-blocks' rows with it.
        var shut = Set<String>()
        for block in blocks where !shut.contains(block.owner) {
            let object = block.kind == "OBJECT"
            let base = block.owner.isEmpty ? 0 : 1
            let open = searching || !folds.blocks.contains(block.id)
            let under = object ? block.channels + blocks.filter { $0.owner == block.name }.flatMap(\.channels)
                               : block.channels
            rows.append(.block(block, open: open, depth: base, under: under))
            guard open else {
                if object { shut.insert(block.name) }
                continue
            }
            rows += curveRows(of: block, kind: kind, folds: folds, searching: searching, depth: base + 1)
            rows += drawingRows(of: block, searching: searching, depth: base + 1)
        }
        return rows
    }

    /// A data-block's action, the action's groups and their F-Curves.
    private static func curveRows(of block: AnimationEditorState.Block, kind: AnimationEditorKind,
                                  folds: AnimationEditorFolds, searching: Bool, depth base: Int) -> [AnimationEditorRow] {
        guard !block.curves.isEmpty else { return [] }
        var rows: [AnimationEditorRow] = []
        var depth = base
        if !block.action.isEmpty {
            let open = searching || folds.actions.contains(block.id)
            rows.append(.action(block, open: open, depth: depth))
            guard open else { return rows }
            depth += 1
        }
        var grouped = Set<String>()
        for group in block.groups {
            let curves = block.curves.filter { $0.group == group.name }
            guard !curves.isEmpty else { continue }
            grouped.insert(group.name)
            let open = searching || (kind == .graph ? group.expanded_graph : group.expanded)
            rows.append(.group(block, group, open: open, depth: depth, curves: curves))
            if open { rows += curves.map { .curve($0, depth: depth + 1) } }
        }
        return rows + block.curves.filter { !grouped.contains($0.group) }.map { .curve($0, depth: depth) }
    }

    /// A Grease Pencil data-block's layers, in and out of its layer groups.
    private static func drawingRows(of block: AnimationEditorState.Block, searching: Bool,
                                    depth: Int) -> [AnimationEditorRow] {
        var rows: [AnimationEditorRow] = []
        // Deeper than this is inside a group folded shut.
        var shut = Int.max
        for (i, drawing) in block.drawings.enumerated() where drawing.depth <= shut {
            shut = .max
            if let layer = drawing.layer {
                rows.append(.curve(layer, depth: depth + drawing.depth))
            } else if let folder = drawing.folder {
                let open = searching || folder.expanded
                if !open { shut = drawing.depth }
                rows.append(.folder(block, folder, open: open, depth: depth + drawing.depth,
                                    curves: block.layers(inFolder: i)))
            }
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

    /// `command` for a channel list searched by `text`: Blender's operators
    /// then work on the channels the search leaves (`dopesheet.filter_text`).
    public static func searching(_ text: String, _ command: MaterialBpy.Command) -> MaterialBpy.Command {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, command.executed.hasPrefix(module + "\n") else { return command }
        let call = command.executed.dropFirst(module.count + 1)
        return MaterialBpy.Command(call: command.call, undo: command.undo,
                                   executed: module + "\nwith _bk_fc.searching(\(q(text))):\n    " + call)
    }

    private static func ops(_ kind: AnimationEditorKind) -> String {
        kind == .graph ? "bpy.ops.graph" : "bpy.ops.action"
    }

    /// The Dope Sheet's channels and keys, drawings with them.
    public static let dopeSheet = "import json\n" + module + "\nprint(json.dumps(_bk_fc.state(drawings=True)))"

    /// The Graph Editor's: the curves sampled across `first`…`last`.
    public static func graph(first: Double, last: Double, samples: Int) -> String {
        "import json\n" + module + "\nprint(json.dumps(_bk_fc.state(\(f(first)), \(f(last)), \(samples))))"
    }

    public static let menus = "import json\n" + module + "\nprint(json.dumps(_bk_fc.menus()))"

    // MARK: selecting

    public static func clickKey(_ curve: String, index: Int, part: Int, extend: Bool,
                                kind: AnimationEditorKind) -> MaterialBpy.Command {
        command("\(ops(kind)).clickselect(extend=\(b(extend)))", undo: "Select Keyframes", "click_key",
                [q(curve), "\(index)", "\(part)", b(extend)])
    }

    /// A click on a key of the summary, or with `channels` of a row that
    /// stands for those: an object's, a group's.
    public static func clickColumn(frame: Double, extend: Bool, channels: [String]? = nil) -> MaterialBpy.Command {
        command("bpy.ops.action.clickselect(extend=\(b(extend)))", undo: "Select Keyframes", "click_column",
                [f(frame), b(extend)] + (channels.map { ["[" + $0.map(q).joined(separator: ", ") + "]"] } ?? []))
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

    /// A layer group's fold arrow, `data` its Grease Pencil data-block.
    public static func setFolderExpanded(_ data: String, _ name: String, _ on: Bool) -> MaterialBpy.Command {
        command("bpy.ops.anim.channels_\(on ? "expand" : "collapse")()", undo: nil, "set_folder_expanded",
                [q(data), q(name), b(on)])
    }

    /// A layer group's eye and lock.
    public static func setFolder(_ data: String, _ name: String, _ setting: String, _ on: Bool) -> MaterialBpy.Command {
        command("layer_group.\(setting) = \(b(on))", undo: "Toggle Channel Setting", "set_folder",
                [q(data), q(name), q(setting), b(on)])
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
        command(transform(kind, frames, value), undo: moveUndo(kind), "move", [q(kind.rawValue), f(frames), f(value)])
    }

    /// A drag begun on a key or handle: selected first if it is not.
    public static func drag(_ curve: String, index: Int, part: Int, frames: Double, value: Double,
                            kind: AnimationEditorKind) -> MaterialBpy.Command {
        command(transform(kind, frames, value), undo: moveUndo(kind), "drag",
                [q(kind.rawValue), q(curve), "\(index)", "\(part)", f(frames), f(value)])
    }

    /// The Dope Sheet's G is `transform.transform`, the Graph Editor's
    /// `transform.translate`: their names.
    private static func moveUndo(_ kind: AnimationEditorKind) -> String { kind == .graph ? "Move" : "Transform" }

    /// A drag begun on a row that stands for several channels, `channels` nil
    /// for every one: its keys on `frame`, with the selection when one of them
    /// is in it.
    public static func dragColumn(frame: Double, channels: [String]?, frames: Double) -> MaterialBpy.Command {
        command(transform(.dopeSheet, frames, 0), undo: moveUndo(.dopeSheet), "drag_column",
                [f(frame), channels.map { "[" + $0.map(q).joined(separator: ", ") + "]" } ?? "None", f(frames)])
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
