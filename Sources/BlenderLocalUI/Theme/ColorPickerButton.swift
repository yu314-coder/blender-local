import SwiftUI
import UIKit

/// The system colour picker, opened by a tap, a click or the Pencil anywhere
/// on `label`.
///
/// SwiftUI's `ColorPicker` only opens from its own small round well. Laid
/// invisibly over a swatch, it left most of the swatch dead: a user could not
/// change a material's Base Color by touching the colour (mail, 2026-12-02).
struct ColorPickerButton<Label: View>: View {
    let color: Color
    var supportsOpacity = false
    let onPick: (Color) -> Void
    @ViewBuilder var label: () -> Label
    @State private var shown = false

    var body: some View {
        Button { shown = true } label: { label().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .popover(isPresented: $shown) {
                SystemColorPicker(color: color, supportsOpacity: supportsOpacity, onPick: onPick)
                    .frame(minWidth: 340, minHeight: 620)
            }
    }
}

private struct SystemColorPicker: UIViewControllerRepresentable {
    let color: Color
    let supportsOpacity: Bool
    let onPick: (Color) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.selectedColor = UIColor(color)
        picker.supportsAlpha = supportsOpacity
        picker.delegate = context.coordinator
        return picker
    }

    /// The colour is the picker's own while it is open: writing the binding's
    /// back on every update would fight the finger.
    func updateUIViewController(_ picker: UIColorPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
    }

    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        var onPick: (Color) -> Void
        init(onPick: @escaping (Color) -> Void) { self.onPick = onPick }

        func colorPickerViewController(_ viewController: UIColorPickerViewController,
                                       didSelect color: UIColor, continuously: Bool) {
            onPick(Color(color))
        }
    }
}
