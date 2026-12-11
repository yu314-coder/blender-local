import SwiftUI
import UIKit

/// Blender's toolbar pictures (Resources/ToolIcons, drawn from Blender's own
/// icon files by scripts/tool-icons.py), by Blender's icon name.
enum ToolIcons {
    @MainActor private static var images: [String: UIImage] = [:]
    @MainActor private static var small: [String: UIImage] = [:]

    @MainActor static func image(_ name: String) -> UIImage? {
        if let cached = images[name] { return cached }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "ToolIcons"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        images[name] = image
        return image
    }

    /// The picture at a menu row's size: a menu draws an image as large as it
    /// is, so it is handed a small one.
    @MainActor static func menuImage(_ name: String, side: CGFloat = 24) -> UIImage? {
        if let cached = small[name] { return cached }
        guard let image = image(name) else { return nil }
        let size = CGSize(width: side, height: side)
        let drawn = UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.withRenderingMode(.alwaysOriginal)
        small[name] = drawn
        return drawn
    }
}

/// A tool's picture: Blender's own where it has one, a symbol otherwise.
struct ToolIcon: View {
    var blender: String?
    var symbol: String
    var side: CGFloat = 30
    var tint: Color = BTheme.text

    var body: some View {
        if let blender, let image = ToolIcons.image(blender) {
            Image(uiImage: image).resizable().interpolation(.high)
                .frame(width: side, height: side)
        } else {
            Image(systemName: symbol).font(.system(size: side * 0.62, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: side, height: side)
        }
    }
}

/// A menu row for a tool: its name beside Blender's picture of it.
struct ToolMenuLabel: View {
    var title: String
    var blender: String?
    var symbol: String

    var body: some View {
        if let blender, let image = ToolIcons.menuImage(blender) {
            Label { Text(verbatim: title) } icon: { Image(uiImage: image) }
        } else {
            Label { Text(verbatim: title) } icon: { Image(systemName: symbol) }
        }
    }
}
