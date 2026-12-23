import Foundation

/// A Geometry Nodes modifier's panel as Blender draws it, read from Blender
/// (`_blenderkit_nodepanel.state`, one JSON line): its node group's inputs in
/// the interface's order with their panels inside each other, what its nodes
/// warn of, and the attributes it keeps its outputs as.
///
/// Every row sends one of `GeometryNodesPanelBpy`'s commands, and the panel
/// shows what comes back.
public struct GeometryNodesPanel: Decodable, Equatable, Sendable {

    /// One of the group's inputs.
    public struct Input: Decodable, Equatable, Identifiable, Sendable {
        public enum Kind: String, Decodable, Sendable {
            case number = "FLOAT", whole = "INT", flag = "BOOLEAN", text = "STRING", menu = "MENU"
            /// A data-block, picked from the names `list` stands for.
            case dataBlock = "DATA"
            /// A Grease Pencil layer, by its name.
            case layer = "LAYER"
        }

        public var id: String
        public var label: String
        public var description: String
        public var type: Kind
        public var value: MaterialPanelState.Value?
        /// False for an input that changes nothing as the others are set:
        /// Blender greys it, and still takes a value for it.
        public var used: Bool
        /// Blender's unit for a number: DISTANCE, ANGLE, FACTOR, EULER, COLOR…
        public var subtype: String?
        /// The range a drag stays in, and the one a typed number is held to.
        public var soft: [Double]?
        public var hard: [Double]?
        /// A menu's choices, each its identifier and its name.
        public var options: [[String]]?
        /// Whether a menu is drawn as a row of buttons.
        public var expanded: Bool?
        /// The kind of data-block it takes, a key of `lists`.
        public var list: String?
        /// Whether it takes a field, and so has the button that gives it an
        /// attribute instead of a value.
        public var field: Bool?
        /// The attribute it reads; nil while it holds a value.
        public var attribute: String?

        public var isColour: Bool { subtype == "COLOR" }

        /// The unit a number or a component of a vector is written with. A
        /// small one is written to six places, which three would round away:
        /// a hair is a few millimetres thick.
        public func unit(of value: Double) -> NumberFieldUnit {
            let small = value != 0 && abs(value) < 0.1
            switch subtype {
            case "ANGLE", "EULER": return .degrees
            case "DISTANCE", "TRANSLATION", "XYZ_LENGTH":
                return small && !NumberFieldUnit.followsScene(BlenderUnits.current) ? .fineMeters : .meters
            default: return type == .whole ? .count : small ? .fine : .none
            }
        }

        /// The range of a Factor, which Blender draws as a slider.
        public var slider: ClosedRange<Double>? {
            guard subtype == "FACTOR" || subtype == "PERCENTAGE", let soft, soft.count == 2,
                  soft[1] > soft[0], soft[1] - soft[0] < 1e6 else { return nil }
            return soft[0]...soft[1]
        }

        /// Where a drag from `value` may go: the soft range, and as far as the
        /// value already is outside it.
        public func dragged(_ to: Double, from value: Double) -> Double {
            guard let soft, soft.count == 2 else { return to }
            return min(max(to, min(soft[0], value)), max(soft[1], value))
        }

        /// A typed number, which only the hard range holds.
        public func typed(_ number: Double) -> Double {
            guard let hard, hard.count == 2 else { return number }
            return min(max(number, hard[0]), hard[1])
        }

        /// What a drag adds for each point it moves. A slider crosses its
        /// range in a hundred; any other number doubles in a hundred, so a
        /// radius of 0.005 m and a Density of 1,000 both follow a finger.
        public func step(from value: Double) -> Double {
            if let slider { return (slider.upperBound - slider.lowerBound) / 100 }
            switch subtype {
            case "ANGLE", "EULER": return .pi / 360
            default: break
            }
            var step = value == 0 ? (subtype == "DISTANCE" || subtype == "TRANSLATION" ? 0.001 : 0.01)
                : Self.rounded(max(abs(value) / 100, 1e-5))
            if let soft, soft.count == 2, soft[1] > soft[0] { step = min(step, (soft[1] - soft[0]) / 100) }
            return type == .whole ? max(step, 0.1) : step
        }

        /// The nearest 1, 2 or 5 of its power of ten, which keeps a dragged
        /// number a round one.
        static func rounded(_ x: Double) -> Double {
            let power = pow(10, log10(x).rounded(.down))
            let lead = x / power
            return (lead < 1.5 ? 1 : lead < 3.5 ? 2 : lead < 7.5 ? 5 : 10) * power
        }
    }

    /// One of the interface's panels, with the checkbox in its header where
    /// its first input is its toggle.
    public struct Panel: Decodable, Equatable, Identifiable, Sendable {
        public struct Toggle: Decodable, Equatable, Sendable {
            public var id: String
            public var label: String
            public var on: Bool
        }

        public var id: String
        public var label: String
        public var description: String
        public var open: Bool
        public var used: Bool
        public var toggle: Toggle?
        public var items: [Item]
    }

    public enum Item: Decodable, Equatable, Identifiable, Sendable {
        case input(Input)
        case panel(Panel)

        public var id: String {
            switch self {
            case .input(let input): return input.id
            case .panel(let panel): return panel.id
            }
        }

        private enum Key: String, CodingKey { case kind }

        public init(from decoder: Decoder) throws {
            switch try decoder.container(keyedBy: Key.self).decode(String.self, forKey: .kind) {
            case "panel": self = .panel(try Panel(from: decoder))
            default: self = .input(try Input(from: decoder))
            }
        }
    }

    /// What the group's nodes say about the last time they ran, the errors
    /// first.
    public struct Warnings: Decodable, Equatable, Sendable {
        public var open: Bool
        /// Each its kind (ERROR, WARNING, INFO) and its words.
        public var items: [[String]]

        /// The parts of the panel's title: "Errors (1), Warnings (2), Info (3)".
        public var counts: [(name: String, count: Int)] {
            [("Errors", "ERROR"), ("Warnings", "WARNING"), ("Info", "INFO")].compactMap { name, kind in
                let count = items.count { $0.first == kind }
                return count > 0 ? (name, count) : nil
            }
        }
    }

    public struct Outputs: Decodable, Equatable, Sendable {
        public struct Output: Decodable, Equatable, Identifiable, Sendable {
            public var id: String
            public var label: String
            public var description: String
            /// The attribute it is kept as, "" for none.
            public var attribute: String
        }

        public var open: Bool
        public var items: [Output]
    }

    public var group: String?
    /// Whether the modifier shows its Node Group row, and what that offers.
    public var selector: Bool?
    public var groups: [String]?
    public var items: [Item]
    /// The data-blocks the rows pick from, by kind: names alone.
    public var lists: [String: [String]]?
    /// The attributes a row can be given: name, domain and data type.
    public var attributes: [[String]]?
    public var layers: [String]?
    public var warnings: Warnings?
    public var outputs: Outputs?

    public static func read(_ text: String) -> GeometryNodesPanel? {
        SculptJSON.last(GeometryNodesPanel.self, in: text)
    }

    /// Every input drawn, the panels' among them.
    public var inputs: [Input] { Self.inputs(in: items) }

    private static func inputs(in items: [Item]) -> [Input] {
        items.flatMap { item -> [Input] in
            switch item {
            case .input(let input): return [input]
            case .panel(let panel): return inputs(in: panel.items)
            }
        }
    }
}

/// What the rows of a Geometry Nodes modifier's panel send
/// (`_blenderkit_nodepanel`): the line Blender's Info log would show, the undo
/// step Blender makes for it, and the Python that runs.
public enum GeometryNodesPanelBpy {
    static let module = "import _blenderkit_nodepanel as _bk_panel"

    private static func q(_ s: String) -> String { Bpy.quote(s) }

    /// The modifier as the Info log names it.
    private static func path(_ object: String, _ modifier: String) -> String {
        "bpy.data.objects[\(q(object))].modifiers[\(q(modifier))]"
    }

    private static func command(_ call: String, undo: String?, _ function: String, _ object: String,
                                _ modifier: String, _ arguments: String...) -> MaterialBpy.Command {
        MaterialBpy.Command(call: call, undo: undo,
                            executed: module + "\n_bk_panel.\(function)("
                                + ([q(object), q(modifier)] + arguments).joined(separator: ", ") + ")")
    }

    /// The whole panel, printed.
    public static func state(object: String, modifier: String) -> String {
        "import json\n" + module + "\nprint(json.dumps(_bk_panel.state(\(q(object)), \(q(modifier)))))"
    }

    /// An input's value; `value` is Python. Blender names the step after the
    /// input.
    public static func setValue(_ input: String, label: String, value: String, modifier: String,
                                object: String) -> MaterialBpy.Command {
        command(path(object, modifier) + ".properties.inputs.\(input).value = \(value)",
                undo: label, "set_value", object, modifier, q(input), value)
    }

    /// The button at a row's end: an attribute instead of the value, or the
    /// value again.
    public static func toggleAttribute(_ input: String, modifier: String, object: String) -> MaterialBpy.Command {
        command("bpy.ops.object.geometry_nodes_input_attribute_toggle(input_name=\(q(input)), modifier_name=\(q(modifier)))",
                undo: "Input Attribute Toggle", "toggle_attribute", object, modifier, q(input))
    }

    /// The attribute an input reads, or an output is kept as.
    public static func setAttribute(_ socket: String, to name: String, output: Bool = false, modifier: String,
                                    object: String) -> MaterialBpy.Command {
        command(path(object, modifier) + ".properties.\(output ? "outputs" : "inputs").\(socket).attribute_name = \(q(name))",
                undo: "Assign Attribute Name", "set_attribute", object, modifier, q(socket), q(name),
                "output=\(output ? "True" : "False")")
    }

    public static func setLayer(_ input: String, to name: String, modifier: String,
                                object: String) -> MaterialBpy.Command {
        command(path(object, modifier) + ".properties.inputs.\(input).layer_name = \(q(name))",
                undo: "Assign Layer Name", "set_layer", object, modifier, q(input), q(name))
    }

    /// A panel's triangle, which Blender keeps in the modifier and makes no
    /// undo step for.
    public static func setOpen(_ panel: String, _ open: Bool, modifier: String,
                               object: String) -> MaterialBpy.Command {
        let owner = panel.dropFirst("open_".count).allSatisfy(\.isNumber) ? ".properties.panels" : ""
        return command(path(object, modifier) + owner + ".\(panel) = \(open ? "True" : "False")",
                       undo: nil, "set_open", object, modifier, q(panel), open ? "True" : "False")
    }

    /// The panels of the modifier itself (`setOpen`).
    public static let warningsPanel = "open_warnings_panel"
    public static let outputsPanel = "open_output_attributes_panel"

    /// An Image row's Open: the picture at `path`, made ready for Blender,
    /// loaded and given to the input.
    public static func openImage(_ input: String, path: String, modifier: String,
                                 object: String) -> MaterialBpy.Command {
        command("bpy.ops.image.open(filepath=\(q((path as NSString).lastPathComponent)))",
                undo: "Open Image", "open_image", object, modifier, q(input), q(path))
    }
}
