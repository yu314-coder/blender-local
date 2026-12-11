import SwiftUI

/// An editor header's menus: side by side as Blender has them, or, where the
/// header is too narrow for their names (an iPhone held upright), under one
/// button, each a submenu with every row it has.
struct HeaderMenus<Content: View>: View {
    let folded: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        if folded {
            Menu { content() } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: BTheme.Metric.touchButton, height: 28)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Menus")
            .fixedSize()
        } else {
            content()
        }
    }
}
