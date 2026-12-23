import SwiftUI
import UIKit

/// Holds on to the view that takes the Dope Sheet's and the Graph Editor's
/// keys, for a touch or the pointer to hand it the keyboard.
@MainActor
final class AnimationEditorKeyboard {
    weak var view: AnimationEditorKeyView?
    func take() { view?.takeKeyboard() }
    func giveBack() { view?.giveKeyboardBack() }
}

/// The keyboard of the Dope Sheet and the Graph Editor, as `TimelineInputView`
/// is the Timeline's: Blender's keys go to the editor in use, so X over the
/// keys deletes keys and never the object in the 3D View.
struct AnimationEditorKeys: UIViewRepresentable {
    let keyboard: AnimationEditorKeyboard
    var run: (String) -> Void

    func makeUIView(context: Context) -> AnimationEditorKeyView {
        let view = AnimationEditorKeyView()
        view.isUserInteractionEnabled = false
        view.run = run
        keyboard.view = view
        return view
    }

    func updateUIView(_ view: AnimationEditorKeyView, context: Context) {
        view.run = run
        keyboard.view = view
    }

    static func dismantleUIView(_ view: AnimationEditorKeyView, coordinator: ()) {
        view.giveKeyboardBack()
    }
}

final class AnimationEditorKeyView: UIView {
    var run: ((String) -> Void)?

    override var canBecomeFirstResponder: Bool { window != nil }

    func takeKeyboard() {
        guard window != nil, !isFirstResponder else { return }
        becomeFirstResponder()
    }

    func giveKeyboardBack() {
        guard isFirstResponder else { return }
        if let window { TimelineInputView.find(ViewportMTKView.self, in: window)?.takeKeyboard() }
        if isFirstResponder { resignFirstResponder() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, isFirstResponder { resignFirstResponder() }
    }

    /// Blender's Dope Sheet and Graph Editor keymaps, as far as the editors
    /// have the operators. The other letters stop here, so none of them
    /// reaches the 3D View behind.
    private static let commands: [UIKeyCommand] = {
        var keys: [(String, UIKeyModifierFlags, String)] = [
            ("a", [], "all"), ("a", .alternate, "none"), ("i", .control, "invert"), ("i", .command, "invert"),
            ("x", [], "delete"), (UIKeyCommand.inputDelete, [], "delete"),
            // Backspace, which types this, and the forward Delete's own.
            ("\u{8}", [], "delete"), ("\u{7F}", [], "delete"),
            ("d", .shift, "duplicate"), ("i", [], "insert"), (UIKeyCommand.inputHome, [], "view.all"),
            (UIKeyCommand.inputEscape, [], "cancel"),
            ("z", .control, "undo"), ("z", [.control, .shift], "redo"),
        ]
        let taken = Set(keys.map { "\($0.0)|\($0.1.rawValue)" })
        for c in "abcdefghijklmnopqrstuvwxyz0123456789" {
            for flags: UIKeyModifierFlags in [[], .shift] where !taken.contains("\(c)|\(flags.rawValue)") {
                keys.append((String(c), flags, "swallow"))
            }
        }
        keys.append(("\t", [], "swallow"))
        return keys.map { input, flags, token in
            let command = UIKeyCommand(title: "", action: #selector(keyPressed(_:)), input: input,
                                       modifierFlags: flags, propertyList: token)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }()

    override var keyCommands: [UIKeyCommand]? { Self.commands }

    @objc private func keyPressed(_ sender: UIKeyCommand) {
        guard let token = sender.propertyList as? String else { return }
        if token == "undo" || token == "redo" {
            // Undo is the scene's, which the 3D View's keys carry.
            let chord = token == "undo" ? "ctrl+z" : "shift+ctrl+z"
            if let window, let keys = TimelineInputView.find(ViewportMTKView.self, in: window)?.viewKeys,
               keys.canPress(chord) {
                keys.press(chord)
            }
            return
        }
        run?(token)
    }
}
