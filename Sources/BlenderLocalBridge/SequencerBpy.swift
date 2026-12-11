import Foundation
import CoreGraphics

/// What the Video Sequencer draws (`_blenderkit_sequencer.state`).
public struct SequencerState: Decodable, Equatable, Sendable {
    public var strips: [Strip]
    public var active: String?
    public var start: Int
    public var end: Int
    public var fps: Double
    public var width: Int
    public var height: Int
    public var uses: Bool

    public struct Strip: Decodable, Equatable, Sendable, Identifiable {
        public var name: String
        public var type: String
        public var channel: Int
        /// The first frame shown and the frame after the last.
        public var start: Int
        public var end: Int
        public var select: Bool
        public var left: Bool
        public var right: Bool
        public var mute: Bool
        public var lock: Bool
        public var colour: [Double]
        public var active: Bool
        public var blend: String
        public var opacity: Double
        public var text: String?
        public var size: Double?
        public var tint: [Double]?
        public var volume: Double?

        public var id: String { name }
    }

    public var selected: [Strip] { strips.filter(\.select) }
    public var activeStrip: Strip? { strips.first(where: \.active) }
    public var topChannel: Int { strips.map(\.channel).max() ?? 0 }

    public static func parse(_ text: String) -> SequencerState? {
        SculptJSON.last(SequencerState.self, in: text)
    }

    /// The frames every strip (or every selected one) lies in.
    public func extent(selectedOnly: Bool) -> ClosedRange<Double>? {
        let these = selectedOnly ? selected : strips
        guard let first = these.map(\.start).min(), let last = these.map(\.end).max() else { return nil }
        return Double(first)...Double(last)
    }
}

/// The operators' choices by Blender's names (`_blenderkit_sequencer.menus`).
public struct SequencerMenus: Decodable, Equatable, Sendable {
    public var effects: [[String]]
    public var fades: [[String]]
    public var blend: [[String]]

    public func effect(_ identifier: String) -> String {
        effects.first { $0.first == identifier }?.last ?? identifier
    }

    public static func parse(_ text: String) -> SequencerMenus? {
        SculptJSON.last(SequencerMenus.self, in: text)
    }
}

/// Where a strip is taken hold of.
public enum SequencerSide: String, Sendable {
    case none = "NONE", left = "LEFT", right = "RIGHT"
}

/// Python for the Video Sequencer. Every change is Blender's own operator
/// under a Sequencer (`_blenderkit_sequencer`), one undo step named as that
/// operator names it.
public enum SequencerBpy {
    static let module = "import _blenderkit_sequencer as _bk_seq"

    private static func q(_ s: String) -> String { Bpy.quote(s) }
    private static func f(_ v: Double) -> String { MaterialBpy.f(v) }
    private static func b(_ v: Bool) -> String { v ? "True" : "False" }

    private static func command(_ call: String, undo: String?, _ function: String,
                                _ arguments: [String]) -> MaterialBpy.Command {
        MaterialBpy.Command(call: call, undo: undo,
                            executed: module + "\n_bk_seq.\(function)(\(arguments.joined(separator: ", ")))")
    }

    public static let state = "import json\n" + module + "\nprint(json.dumps(_bk_seq.state()))"
    public static let menus = "import json\n" + module + "\nprint(json.dumps(_bk_seq.menus()))"

    /// The current frame rendered to `path`, `width` pixels across.
    public static func preview(path: String, width: Int) -> String {
        module + "\n_bk_seq.preview(\(q(path)), \(width))\nprint('BK_SEQ_PREVIEW')"
    }

    // MARK: selecting

    public static func click(_ name: String, side: SequencerSide, extend: Bool) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.select(extend=\(b(extend)))", undo: "Select", "click_strip",
                [q(name), q(side.rawValue), b(extend)])
    }

    public static let clickNothing = command("bpy.ops.sequencer.select_all(action='DESELECT')",
                                             undo: "(De)select All", "click_nothing", [])

    public static func selectAll(_ action: String) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.select_all(action=\(q(action)))", undo: "(De)select All", "select_all", [q(action)])
    }

    // MARK: adding

    public static func addEffect(_ type: String) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.effect_strip_add(type=\(q(type)))", undo: "Add Effect Strip", "add_effect", [q(type)])
    }

    public static func addMovie(_ path: String) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.movie_strip_add(filepath=\(q(path)))", undo: "Add Movie Strip", "add_movie", [q(path)])
    }

    public static func addSound(_ path: String) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.sound_strip_add(filepath=\(q(path)))", undo: "Add Sound Strip", "add_sound", [q(path)])
    }

    public static func addImage(_ path: String) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.image_strip_add(filepath=\(q(path)))", undo: "Add Image Strip", "add_image", [q(path)])
    }

    // MARK: editing

    private static func slide(_ frames: Double, _ channels: Double) -> String {
        "bpy.ops.transform.seq_slide(value=(\(f(frames)), \(f(channels))))"
    }

    public static func move(frames: Double, channels: Double) -> MaterialBpy.Command {
        command(slide(frames, channels), undo: "Sequence Slide", "move", [f(frames), f(channels)])
    }

    /// A drag begun on a strip or one of its handles: selected first.
    public static func drag(_ name: String, side: SequencerSide, frames: Double, channels: Double) -> MaterialBpy.Command {
        command(slide(frames, channels), undo: "Sequence Slide", "drag",
                [q(name), q(side.rawValue), f(frames), f(channels)])
    }

    public static func duplicateMove(frames: Double, channels: Double) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.duplicate_move()", undo: "Duplicate Strips", "duplicate_move", [f(frames), f(channels)])
    }

    public static let split = command("bpy.ops.sequencer.split(type='SOFT', side='BOTH')", undo: "Split Strips",
                                      "split", [])
    public static let delete = command("bpy.ops.sequencer.delete()", undo: "Delete Strips", "delete", [])

    public static func mute(_ on: Bool) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.\(on ? "mute" : "unmute")(unselected=False)", undo: on ? "Mute Strips" : "Unmute Strips",
                "mute", [b(on)])
    }

    public static func lock(_ on: Bool) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.\(on ? "lock" : "unlock")()", undo: on ? "Lock Strips" : "Unlock Strips", "lock", [b(on)])
    }

    public static func fadesAdd(_ type: String) -> MaterialBpy.Command {
        command("bpy.ops.sequencer.fades_add(type=\(q(type)))", undo: "Add Fades", "fades_add", [q(type)])
    }

    public static let fadesClear = command("bpy.ops.sequencer.fades_clear()", undo: "Clear Fades", "fades_clear", [])
    public static let gapRemove = command("bpy.ops.sequencer.gap_remove(all=False)", undo: "Remove Gaps", "gap_remove", [])
    public static let setRangeToStrips = command("bpy.ops.sequencer.set_range_to_strips()", undo: "Set Range to Strips",
                                                 "set_range_to_strips", [])
    public static let metaMake = command("bpy.ops.sequencer.meta_make()", undo: "Make Meta Strip", "meta_make", [])
    public static let metaSeparate = command("bpy.ops.sequencer.meta_separate()", undo: "UnMeta Strip", "meta_separate", [])

    // MARK: the active strip's settings

    private static func strip(_ name: String) -> String { "bpy.context.scene.sequence_editor.strips[\(q(name))]" }

    private static func set(_ name: String, _ key: String, rna: String, _ value: String, undo: String) -> MaterialBpy.Command {
        command("\(strip(name)).\(rna) = \(value)", undo: undo, "set_property", [q(name), q(key), value])
    }

    public static func setName(_ name: String, to new: String) -> MaterialBpy.Command {
        set(name, "name", rna: "name", q(new), undo: "Name")
    }

    public static func setText(_ name: String, _ text: String) -> MaterialBpy.Command {
        set(name, "text", rna: "text", q(text), undo: "Text")
    }

    public static func setSize(_ name: String, _ size: Double) -> MaterialBpy.Command {
        set(name, "size", rna: "font_size", f(size), undo: "Size")
    }

    public static func setOpacity(_ name: String, _ value: Double) -> MaterialBpy.Command {
        set(name, "opacity", rna: "blend_alpha", f(value), undo: "Opacity")
    }

    public static func setBlend(_ name: String, _ value: String) -> MaterialBpy.Command {
        set(name, "blend", rna: "blend_type", q(value), undo: "Blend")
    }

    public static func setVolume(_ name: String, _ value: Double) -> MaterialBpy.Command {
        set(name, "volume", rna: "volume", f(value), undo: "Volume")
    }

    public static func setTint(_ name: String, _ rgba: [Double]) -> MaterialBpy.Command {
        set(name, "tint", rna: "color", "(" + rgba.map(f).joined(separator: ", ") + ")", undo: "Color")
    }
}
