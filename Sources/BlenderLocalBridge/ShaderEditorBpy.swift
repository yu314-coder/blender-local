import Foundation
import CoreGraphics

// The Shader Editor: a material's node tree as `_blenderkit_nodes.state`
// prints it, and the Python its tools send. The nodes, sockets, links and undo
// steps are Blender's; the canvas only places and draws them. See that module
// for what was measured.

/// What the Shader Editor shows.
public struct NodeTreeState: Decodable, Equatable, Sendable {
    public var object: String?
    public var mode: String?
    /// The object's type and its data's name: the editor's breadcrumb.
    public var type: String?
    public var data: String?
    /// Whether the object's data takes materials at all.
    public var takes: Bool?
    public var tree: Tree?
    /// WORLD where the editor shows the scene's world; its name.
    public var shader: String?
    public var world: String?

    public struct Socket: Decodable, Equatable, Sendable, Identifiable {
        /// The socket's index on its node, among every socket (hidden ones
        /// counted): what a link names it by.
        public var i: Int
        public var id: String
        public var name: String
        /// RGBA, VALUE, VECTOR, SHADER, BOOLEAN, INT, STRING, …
        public var type: String
        public var linked: Bool
        public var value: MaterialPanelState.Value?
        /// The node panel an input sits in (Subsurface, Specular, …), which
        /// the canvas draws closed, as Blender draws a new node's.
        public var panel: String?
        /// Its name inside its panel, where that is shorter.
        public var label: String?
        public var shown: String { label ?? name }
        /// The value's RNA subtype where it has one: FACTOR is a slider.
        public var sub: String?
        /// The range the interface drags within.
        public var min: Double?
        public var max: Double?

        /// How much of a Factor's slider is filled, 0 to 1; nil for a value
        /// drawn as a plain field.
        public var fill: Double? {
            guard sub == "FACTOR" || sub == "PERCENTAGE", !linked, let v = value?.number,
                  let lo = min, let hi = max, hi > lo else { return nil }
            return Swift.min(Swift.max((v - lo) / (hi - lo), 0), 1)
        }

        /// The three numbers of an unlinked vector Blender draws under its
        /// name (a Mapping node's Location); nil where only the name shows.
        public var fields: [Double]? {
            guard type == "VECTOR", !linked, let v = value?.vector, v.count == 3 else { return nil }
            return v
        }
        /// The rows the input takes on its node.
        public var span: Int { fields == nil ? 1 : 4 }
    }

    /// One of a node's own buttons: a menu, a checkbox or an image.
    public struct Button: Decodable, Equatable, Sendable {
        public var id: String
        public var label: String
        /// enum, bool or image.
        public var kind: String
        public var on: Bool?
    }

    /// A Color Ramp's band.
    public struct Ramp: Decodable, Equatable, Sendable {
        public var mode: String
        public var modeName: String
        public var modes: [[String]]
        public var interp: String
        public var interpName: String
        public var interps: [[String]]
        public var hue: String
        public var hueName: String
        public var hues: [[String]]
        /// Each stop: position, then its linear colour and alpha.
        public var stops: [[Double]]

        enum CodingKeys: String, CodingKey {
            case mode, modeName = "mode_name", modes, interp, interpName = "interp_name", interps
            case hue, hueName = "hue_name", hues, stops
        }

        /// The band's colour at `t`, linear, as Blender evaluates a Linear
        /// or Constant RGB ramp; the other interpolations are drawn Linear.
        public func colour(at t: Double) -> [Double] {
            let sorted = stops.filter { $0.count >= 5 }
            guard let first = sorted.first, let last = sorted.last else { return [0, 0, 0, 1] }
            if t <= first[0] { return Array(first[1...4]) }
            if t >= last[0] { return Array(last[1...4]) }
            for k in 1..<sorted.count where t <= sorted[k][0] {
                let a = sorted[k - 1], b = sorted[k]
                if interp == "CONSTANT" { return Array(a[1...4]) }
                let span = b[0] - a[0]
                let f = span > 1e-9 ? (t - a[0]) / span : 0
                return (1...4).map { a[$0] + (b[$0] - a[$0]) * f }
            }
            return Array(last[1...4])
        }
    }

    public struct Node: Decodable, Equatable, Sendable, Identifiable {
        public var name: String
        public var label: String
        public var idname: String
        /// Blender's `color_tag`: SHADER, OUTPUT, INPUT, TEXTURE, COLOR,
        /// VECTOR, CONVERTER, …
        public var tag: String
        /// The top-left corner in the tree's units, Y up.
        public var x: Double
        public var y: Double
        public var width: Double
        public var hide: Bool
        public var mute: Bool
        public var select: Bool
        /// The node's own buttons, as the names they show.
        public var props: [String]
        /// The same buttons with their kind: menus, checkboxes, an image.
        public var buttons: [Button]?
        public var shownButtons: [Button] {
            buttons ?? props.map { Button(id: "", label: $0, kind: "enum", on: nil) }
        }
        /// A Color Ramp node's band.
        public var ramp: Ramp?
        /// The panels drawn open on the node; the editor's own, as Blender
        /// keeps a panel's state with its node.
        public var open: [String]?
        public func isOpen(_ panel: String) -> Bool { open?.contains(panel) == true }
        /// The menu a panel draws as its first row (Method, Distribution).
        public var panelProps: [String: Button]?
        enum CodingKeys: String, CodingKey {
            case name, label, idname, tag, x, y, width, hide, mute, select, props, buttons, ramp, open
            case panelProps = "panel_props", ins, outs, panels, holds, frame, parent
        }
        public func inputs(in panel: String) -> [Socket] { ins.filter { $0.panel == panel } }
        public var ins: [Socket]
        public var outs: [Socket]
        public var panels: [String]?
        /// The inputs with a row of their own: those in no panel.
        public var freeIns: [Socket] { ins.filter { $0.panel == nil } }
        public var panelNames: [String] {
            (panels ?? []).filter { name in ins.contains { $0.panel == name } }
        }
        /// An RGB or Value node's own value.
        public var holds: MaterialPanelState.Value?
        public var frame: Bool?
        public var parent: String?

        public var id: String { name }
        public var isFrame: Bool { frame == true }
    }

    public struct Link: Decodable, Equatable, Sendable, Identifiable {
        public var fn: String
        public var fs: Int
        public var tn: String
        public var ts: Int
        public var valid: Bool
        public var muted: Bool
        public var type: String

        public var id: String { "\(fn)#\(fs)>\(tn)#\(ts)" }
    }

    public struct Tree: Decodable, Equatable, Sendable {
        public var material: String
        public var library: Bool?
        public var nodes: [Node]
        public var links: [Link]
        public var active: String?
        /// The active node's rows, as the Material tab draws a node's.
        public var inspector: MaterialPanelState.Node?

        public var selected: [String] { nodes.filter(\.select).map(\.name) }
        /// The owner's own name: a World's comes marked.
        public var shownName: String {
            material.hasPrefix(ShaderEditorBpy.worldMark) ? String(material.dropFirst(ShaderEditorBpy.worldMark.count)) : material
        }
        public func node(_ name: String) -> Node? { nodes.first { $0.name == name } }
    }

    public static func parse(_ text: String) -> NodeTreeState? {
        SculptJSON.last(NodeTreeState.self, in: text)
    }

    public var editing: Bool { mode == "EDIT" }
}

/// Blender's Add menu for a material's nodes (`_blenderkit_nodes.add_menu`).
public struct NodeAddMenu: Decodable, Equatable, Sendable, Identifiable {
    public var menu: String
    public var items: [Item]
    public var id: String { menu }

    public indirect enum Item: Decodable, Equatable, Sendable {
        case node(idname: String, label: String)
        case menu(NodeAddMenu)
        case separator

        enum CodingKeys: String, CodingKey { case node, label, menu, items, sep }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let idname = try c.decodeIfPresent(String.self, forKey: .node) {
                self = .node(idname: idname, label: try c.decode(String.self, forKey: .label))
            } else if c.contains(.menu) {
                self = .menu(try NodeAddMenu(from: decoder))
            } else {
                self = .separator
            }
        }
    }

    public static func parse(_ text: String) -> [NodeAddMenu] {
        SculptJSON.last([NodeAddMenu].self, in: text) ?? []
    }
}

/// How the canvas lays a node out. Blender's own node height comes from its
/// region's drawing, which a headless Blender never does (`dimensions` reads
/// 0), so the rows are the canvas's own, sized for a finger; the corner and
/// the width are Blender's.
public enum NodeLayout {
    public static let header: Double = 26
    public static let row: Double = 24
    public static let pad: Double = 6
    /// A socket's dot, and how far from it a touch still takes it.
    public static let socket: Double = 6
    public static let reach: Double = 20

    /// The rows a Color Ramp's widget takes: its buttons, its band, the
    /// active stop's index and position, the stop's colour.
    public static let rampRows = 4

    public static func rows(_ node: NodeTreeState.Node) -> Int {
        node.hide ? 0 : above(node) + freeRows(node) + panelRows(node, before: node.panelNames.count)
    }

    /// The rows the inputs in no panel take.
    public static func freeRows(_ node: NodeTreeState.Node) -> Int { node.freeIns.reduce(0) { $0 + $1.span } }

    /// The rows the first `count` panels take: one each, and their inputs
    /// where they are open.
    public static func panelRows(_ node: NodeTreeState.Node, before count: Int) -> Int {
        node.panelNames.prefix(count).reduce(0) { $0 + 1 + inside(node, $1) }
    }

    /// The rows inside an open panel: its menu, then its inputs.
    public static func inside(_ node: NodeTreeState.Node, _ panel: String) -> Int {
        node.isOpen(panel) ? (node.panelProps?[panel] != nil ? 1 : 0) + node.inputs(in: panel).reduce(0) { $0 + $1.span } : 0
    }

    /// An input with a row of its own — in no panel, or in an open one —
    /// and that row, counted from under the header.
    public struct InputRow: Sendable {
        public var socket: NodeTreeState.Socket
        public var row: Int
        public var panel: String?
    }

    public static func inputRows(_ node: NodeTreeState.Node) -> [InputRow] {
        guard !node.hide else { return [] }
        var rows: [InputRow] = []
        var row = above(node)
        for socket in node.freeIns { rows.append(InputRow(socket: socket, row: row, panel: nil)); row += socket.span }
        for name in node.panelNames {
            row += 1
            guard node.isOpen(name) else { continue }
            if node.panelProps?[name] != nil { row += 1 }
            for socket in node.inputs(in: name) { rows.append(InputRow(socket: socket, row: row, panel: name)); row += socket.span }
        }
        return rows
    }

    /// Each panel's header row, counted from under the header.
    public static func panelHeaders(_ node: NodeTreeState.Node) -> [(name: String, row: Int)] {
        guard !node.hide else { return [] }
        var row = above(node) + freeRows(node)
        var found: [(name: String, row: Int)] = []
        for name in node.panelNames {
            found.append((name, row))
            row += 1 + inside(node, name)
        }
        return found
    }

    /// The centre of the dot of the input in row `row`.
    public static func dot(_ node: NodeTreeState.Node, row: Int) -> CGPoint {
        let f = frame(node)
        return CGPoint(x: f.minX, y: f.minY + header + (Double(row) + 0.5) * Self.row)
    }

    /// The first row of the Color Ramp's widget.
    public static func rampRow(_ node: NodeTreeState.Node) -> Int {
        node.outs.count + node.shownButtons.count + (node.holds != nil ? 1 : 0)
    }

    /// A row's box in canvas space, by its place under the header.
    public static func rowBox(_ node: NodeTreeState.Node, _ row: Int, count: Int = 1) -> CGRect {
        let f = frame(node)
        return CGRect(x: f.minX, y: f.minY + header + Double(row) * Self.row, width: f.width,
                      height: Double(count) * Self.row)
    }

    /// The Color Ramp's band.
    public static func rampBand(_ node: NodeTreeState.Node) -> CGRect {
        rowBox(node, rampRow(node) + 1).insetBy(dx: 12, dy: 2)
    }

    /// The row a node's button `index` is drawn in.
    public static func buttonRow(_ node: NodeTreeState.Node, _ index: Int) -> Int { node.outs.count + index }

    public static func height(_ node: NodeTreeState.Node) -> Double {
        node.hide ? header : header + Double(rows(node)) * row + pad
    }

    /// The node's box in canvas space: X as Blender's, Y down.
    public static func frame(_ node: NodeTreeState.Node) -> CGRect {
        CGRect(x: node.x, y: -node.y, width: node.width, height: height(node))
    }

    /// The centre of an output's dot, by its place among the shown outputs.
    public static func output(_ node: NodeTreeState.Node, at place: Int) -> CGPoint {
        let f = frame(node)
        if node.hide { return CGPoint(x: f.maxX, y: f.midY) }
        return CGPoint(x: f.maxX, y: f.minY + header + (Double(place) + 0.5) * row)
    }

    /// The rows above a node's inputs: its outputs, its buttons, its value.
    public static func above(_ node: NodeTreeState.Node) -> Int {
        rampRow(node) + (node.ramp != nil ? rampRows : 0)
    }

    /// The centre of an input's dot, by its place among the inputs in no panel.
    public static func input(_ node: NodeTreeState.Node, at place: Int) -> CGPoint {
        let f = frame(node)
        if node.hide { return CGPoint(x: f.minX, y: f.midY) }
        return CGPoint(x: f.minX, y: f.minY + header + (Double(above(node) + place) + 0.5) * row)
    }

    /// Where a link into a closed panel's input ends: the panel's own row.
    public static func panel(_ node: NodeTreeState.Node, at place: Int) -> CGPoint {
        input(node, at: freeRows(node) + panelRows(node, before: place))
    }

    /// Where a link into input `index` ends.
    public static func inputEnd(_ node: NodeTreeState.Node, socket index: Int) -> CGPoint? {
        if node.hide { return input(node, at: 0) }
        if let found = inputRows(node).first(where: { $0.socket.i == index && $0.panel == nil }) {
            return dot(node, row: found.row)
        }
        if let name = node.ins.first(where: { $0.i == index })?.panel,
           let place = node.panelNames.firstIndex(of: name) {
            if node.isOpen(name), let found = inputRows(node).first(where: { $0.socket.i == index }) {
                return dot(node, row: found.row)
            }
            return panel(node, at: place)
        }
        return nil
    }

    /// A link's ends, or nil when a socket it names is not shown.
    public static func ends(_ link: NodeTreeState.Link, in tree: NodeTreeState.Tree) -> (CGPoint, CGPoint)? {
        guard let a = tree.node(link.fn), let b = tree.node(link.tn),
              let out = a.outs.firstIndex(where: { $0.i == link.fs }) ?? (a.hide ? 0 : nil),
              let end = inputEnd(b, socket: link.ts) else { return nil }
        return (output(a, at: out), end)
    }

    /// The box around every node, for Frame All.
    /// Where a node added from the menu goes: `corner` if nothing is there,
    /// else the nearest place on a 40-point grid around it that is clear of
    /// every node, the left tried first (what is added is mostly an input to
    /// what is there). Blender's new node follows the mouse until it is put
    /// down; a finger choosing from the Add menu has no pointer, and the
    /// middle of the view is where the material's own nodes already are —
    /// a Noise Texture and a Bump added there lay one over the other on the
    /// Principled BSDF (2026-12-09).
    public static func freeCorner(near corner: CGPoint, size: CGSize = CGSize(width: 260, height: 320),
                                  in tree: NodeTreeState.Tree) -> CGPoint {
        let taken = tree.nodes.filter { !$0.isFrame }.map { frame($0).insetBy(dx: -20, dy: -20) }
        func clear(_ c: CGPoint) -> Bool {
            let box = CGRect(origin: c, size: size)
            return !taken.contains { $0.intersects(box) }
        }
        if clear(corner) { return corner }
        let step: CGFloat = 40
        // Straight to the left first, as far as a view is wide: the size is
        // a guess before the node exists (a Color Ramp is 240 wide, a
        // Principled BSDF 16 rows tall), and beside the others at the same
        // height is where it is looked for.
        for k in 1...15 {
            let left = CGPoint(x: corner.x - CGFloat(k) * step, y: corner.y)
            if clear(left) { return left }
        }
        for ring in 1...60 {
            let d = CGFloat(ring) * step
            // The ring's left side, then above and below, then its right.
            var tries: [CGPoint] = []
            for k in -ring...ring { tries.append(CGPoint(x: corner.x - d, y: corner.y + CGFloat(k) * step)) }
            for k in -ring...ring { tries.append(CGPoint(x: corner.x + CGFloat(k) * step, y: corner.y - d)) }
            for k in -ring...ring { tries.append(CGPoint(x: corner.x + CGFloat(k) * step, y: corner.y + d)) }
            for k in -ring...ring { tries.append(CGPoint(x: corner.x + d, y: corner.y + CGFloat(k) * step)) }
            // On a side, the nearest to the middle first.
            for side in 0..<4 {
                let part = tries[(side * (2 * ring + 1))..<((side + 1) * (2 * ring + 1))]
                    .sorted { abs($0.x - corner.x) + abs($0.y - corner.y) < abs($1.x - corner.x) + abs($1.y - corner.y) }
                if let found = part.first(where: clear) { return found }
            }
        }
        return corner
    }

    public static func bounds(_ tree: NodeTreeState.Tree) -> CGRect? {
        tree.nodes.filter { !$0.isFrame }.map(frame).reduce(nil) { $0?.union($1) ?? $1 }
    }

    /// Blender's socket colours (`std_node_socket_colors`, read from
    /// `draw_color_simple` in 5.2.1).
    public static func socketRGB(_ type: String) -> (Double, Double, Double) {
        switch type {
        case "RGBA":    return (0.78, 0.78, 0.16)
        case "VECTOR":  return (0.39, 0.39, 0.78)
        case "SHADER":  return (0.39, 0.78, 0.39)
        case "BOOLEAN": return (0.80, 0.65, 0.84)
        case "INT":     return (0.35, 0.55, 0.36)
        case "STRING":  return (0.44, 0.70, 1.00)
        default:        return (0.63, 0.63, 0.63)
        }
    }

    /// The header colour for a node's `color_tag`, from Blender's default
    /// theme's node editor (5.2.1).
    public static func headerRGB(_ tag: String) -> (Double, Double, Double) {
        switch tag {
        case "SHADER":    return (0.1686, 0.3961, 0.1686)
        case "OUTPUT":    return (0.2431, 0.1373, 0.1647)
        case "INPUT":     return (0.5098, 0.2078, 0.2980)
        case "TEXTURE":   return (0.4745, 0.2745, 0.1137)
        case "COLOR":     return (0.4314, 0.4314, 0.1373)
        case "VECTOR":    return (0.2353, 0.2353, 0.5137)
        case "CONVERTER": return (0.1412, 0.3843, 0.5137)
        case "ATTRIBUTE": return (0.1137, 0.1451, 0.2745)
        case "GEOMETRY":  return (0.1137, 0.4471, 0.3686)
        case "FILTER":    return (0.2549, 0.1686, 0.3176)
        case "DISTORT":   return (0.2431, 0.3529, 0.3569)
        case "MATTE":     return (0.3529, 0.2196, 0.2196)
        case "SCRIPT":    return (0.1255, 0.2353, 0.2353)
        case "GROUP":     return (0.2157, 0.2784, 0.1451)
        default:          return (0.1137, 0.1137, 0.1137)
        }
    }
}

/// The Python the Shader Editor sends, and the undo step each tool makes,
/// named as Blender's operator names it.
public enum ShaderEditorBpy {
    static let module = "import _blenderkit_nodes as _bk_nodes"

    private static func q(_ s: String) -> String { Bpy.quote(s) }
    private static func f(_ v: Double) -> String { MaterialBpy.f(v) }
    private static func list(_ names: [String]) -> String { "[" + names.map(q).joined(separator: ", ") + "]" }

    private static func command(_ call: String, undo: String?, _ function: String,
                                _ arguments: [String]) -> MaterialBpy.Command {
        MaterialBpy.Command(call: call, undo: undo,
                            executed: module + "\n_bk_nodes.\(function)(\(arguments.joined(separator: ", ")))")
    }

    /// What a World's name is marked with (`_blenderkit_material.WORLD`).
    public static let worldMark = "\u{27E8}World\u{27E9}"

    private static func tree(_ material: String) -> String {
        material.hasPrefix(worldMark)
            ? "bpy.data.worlds[\(q(String(material.dropFirst(worldMark.count))))].node_tree"
            : "bpy.data.materials[\(q(material))].node_tree"
    }

    public static func state(object name: String, world: Bool = false) -> String {
        "import json\n" + module + "\nprint(json.dumps(_bk_nodes.state(\(q(name)), \(q(world ? "WORLD" : "OBJECT")))))"
    }

    public static func addMenu(world: Bool = false) -> String {
        "import json\n" + module + "\nprint(json.dumps(_bk_nodes.add_menu(\(q(world ? "WORLD" : "OBJECT")))))"
    }

    /// The header's New with the type set to World (`world.new`).
    public static func newWorld() -> MaterialBpy.Command {
        command("bpy.ops.world.new()", undo: "New World", "world_new", [])
    }

    /// Add ▸ a node (`node.add_node`, "Add Node").
    public static func add(_ idname: String, at point: CGPoint, material: String, editing: Bool) -> MaterialBpy.Command {
        command("\(tree(material)).nodes.new(\(q(idname)))", undo: editing ? nil : "Add Node", "add_node",
                [q(material), q(idname), f(point.x), f(-point.y)])
    }

    /// A tap on a node: selection is Blender's, and makes no undo step of its
    /// own worth keeping.
    public static func select(_ names: [String], extend: Bool, material: String) -> MaterialBpy.Command {
        command("\(tree(material)).nodes.active = …", undo: nil, "select",
                [q(material), list(names), extend ? "True" : "False"])
    }

    /// A drag's end: each moved node's new corner, in canvas space ("Move").
    public static func move(_ places: [(name: String, corner: CGPoint)], material: String,
                            editing: Bool) -> MaterialBpy.Command {
        let rows = places.map { "[\(q($0.name)), \(f($0.corner.x)), \(f(-$0.corner.y))]" }
        return command("\(tree(material)).nodes[…].location = …", undo: editing ? nil : "Move", "move",
                       [q(material), "[" + rows.joined(separator: ", ") + "]"])
    }

    /// X (`node.delete`, "Delete").
    public static func delete(_ names: [String], material: String, editing: Bool) -> MaterialBpy.Command {
        command("\(tree(material)).nodes.remove(…)", undo: editing ? nil : "Delete", "delete",
                [q(material), list(names)])
    }

    /// Shift D (`node.duplicate_move`, "Duplicate").
    public static func duplicate(_ names: [String], material: String, editing: Bool) -> MaterialBpy.Command {
        command("bpy.ops.node.duplicate_move()", undo: editing ? nil : "Duplicate", "duplicate",
                [q(material), list(names)])
    }

    /// A link dragged between two sockets (`node.link`, "Link Nodes").
    public static func link(from: String, output: Int, to: String, input: Int, material: String,
                            editing: Bool) -> MaterialBpy.Command {
        command("\(tree(material)).links.new(…)", undo: editing ? nil : "Link Nodes", "link",
                [q(material), q(from), "\(output)", q(to), "\(input)"])
    }

    /// A link pulled off its input (`node.links_cut`, "Cut Links").
    public static func unlink(to: String, input: Int, material: String, editing: Bool) -> MaterialBpy.Command {
        command("\(tree(material)).links.remove(…)", undo: editing ? nil : "Cut Links", "unlink",
                [q(material), q(to), "\(input)"])
    }

    /// M (`node.mute_toggle`, "Toggle Node Mute").
    public static func mute(_ names: [String], material: String, editing: Bool) -> MaterialBpy.Command {
        command("bpy.ops.node.mute_toggle()", undo: editing ? nil : "Toggle Node Mute", "mute",
                [q(material), list(names)])
    }

    /// H (`node.hide_toggle`, "Collapse").
    public static func collapse(_ names: [String], material: String, editing: Bool) -> MaterialBpy.Command {
        command("bpy.ops.node.hide_toggle()", undo: editing ? nil : "Collapse", "collapse",
                [q(material), list(names)])
    }

    private static func py(_ on: Bool) -> String { on ? "True" : "False" }

    /// A node's checkbox (Normalize, Clamp, …), the step named by it.
    public static func setBool(_ button: NodeTreeState.Button, to on: Bool, node: String, material: String,
                               editing: Bool) -> MaterialBpy.Command {
        command("\(tree(material)).nodes[\(q(node))].\(button.id) = \(py(on))", undo: editing ? nil : button.label,
                "set_bool", [q(material), q(node), q(button.id), py(on)])
    }

    private static func ramp(_ material: String, _ node: String) -> String {
        "\(tree(material)).nodes[\(q(node))].color_ramp"
    }

    /// The Color Ramp's + ("Add Color Stop").
    public static func rampAdd(active: Int, node: String, material: String, editing: Bool) -> MaterialBpy.Command {
        command("\(ramp(material, node)).elements.new(…)", undo: editing ? nil : "Add Color Stop", "ramp_add",
                [q(material), q(node), "\(active)"])
    }

    /// The Color Ramp's − ("Delete Color Stop").
    public static func rampRemove(_ index: Int, node: String, material: String, editing: Bool) -> MaterialBpy.Command {
        command("\(ramp(material, node)).elements.remove(…)", undo: editing ? nil : "Delete Color Stop", "ramp_remove",
                [q(material), q(node), "\(index)"])
    }

    /// A stop dragged along the band.
    public static func rampMove(_ index: Int, to position: Double, node: String, material: String,
                                editing: Bool) -> MaterialBpy.Command {
        command("\(ramp(material, node)).elements[\(index)].position = \(f(position))", undo: editing ? nil : "Position",
                "ramp_set", [q(material), q(node), "\(index)", "position=\(f(position))"])
    }

    /// A stop's colour, picked in sRGB and written linear.
    public static func rampColour(_ index: Int, srgb: SIMD3<Float>, node: String, material: String,
                                  editing: Bool) -> MaterialBpy.Command {
        let value = MaterialBpy.linearTuple(srgb)
        return command("\(ramp(material, node)).elements[\(index)].color[:3] = \(value)", undo: editing ? nil : "Color",
                       "ramp_set", [q(material), q(node), "\(index)", "color=\(value)"])
    }

    /// The ramp's Color Mode, Interpolation or hue interpolation.
    public static func rampProp(_ identifier: String, to value: String, label: String, node: String,
                                material: String, editing: Bool) -> MaterialBpy.Command {
        command("\(ramp(material, node)).\(identifier) = \(q(value))", undo: editing ? nil : label, "ramp_prop",
                [q(material), q(node), q(identifier), q(value)])
    }

    /// The ramp's Flip Color Ramp.
    public static func rampFlip(node: String, material: String, editing: Bool) -> MaterialBpy.Command {
        command("\(ramp(material, node)).elements[:] = reversed(…)", undo: editing ? nil : "Flip Color Ramp", "ramp_flip",
                [q(material), q(node)])
    }

    /// The ramp's Distribute Stops from Left, or Evenly.
    public static func rampDistribute(evenly: Bool, node: String, material: String, editing: Bool) -> MaterialBpy.Command {
        let name = evenly ? "Distribute Stops Evenly" : "Distribute Stops from Left"
        return command("# \(name): \(ramp(material, node))", undo: editing ? nil : name, "ramp_distribute",
                       [q(material), q(node), py(evenly)])
    }

    /// The ramp's Reset Color Ramp.
    public static func rampReset(node: String, material: String, editing: Bool) -> MaterialBpy.Command {
        command("# Reset Color Ramp: \(ramp(material, node))", undo: editing ? nil : "Reset Color Ramp", "ramp_reset",
                [q(material), q(node)])
    }
}
