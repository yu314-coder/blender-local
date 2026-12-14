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

/// The active object, in an editor's header, with every object of the scene
/// under it: picking one selects it and makes it active, as a click on it in
/// the 3D View or the Outliner does. An import or a script can leave nothing
/// active, and the Shader Editor and the animation editors show the active
/// object's data — so the object can be picked where it is missed. Blender
/// has no such header control; the Outliner beside its editors does this job.
struct ActiveObjectMenu: View {
    var scene: BKScene
    var bridge: BpyBridge?
    /// Only the name's icon, where the header has no room for the name.
    var narrow = false
    /// The Blender types listed first: what the editor can show.
    var prefers: Set<String> = []
    /// The large form, for an editor with nothing to show.
    var prominent = false

    private var objects: [BKObject] {
        let all = scene.objects.filter { !$0.hiddenInViewLayer && !$0.disabledInViewports }
        func rank(_ o: BKObject) -> Int { prefers.isEmpty || prefers.contains(o.blenderType) ? 0 : 1 }
        return all.sorted {
            rank($0) != rank($1) ? rank($0) < rank($1)
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        let listed = objects
        Menu {
            ForEach(listed) { object in
                Button {
                    guard object.id != scene.activeID || !scene.selection.contains(object.id) else { return }
                    bridge?.select(Bpy.select(object.name))
                } label: {
                    Label(object.name, systemImage: object.id == scene.activeID ? "checkmark" : object.outlinerIcon)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: scene.active?.outlinerIcon ?? "cursorarrow.rays").font(.system(size: 12))
                if prominent || !narrow {
                    Text(verbatim: scene.active?.name ?? Translation.iface("Active Object"))
                        .font(BTheme.Font.ui(prominent ? 13 : 12)).lineLimit(1)
                        .frame(maxWidth: prominent ? 220 : 130, alignment: .leading)
                }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(BTheme.textDim)
            }
            .foregroundStyle(BTheme.text)
            .padding(.horizontal, prominent ? 12 : 8)
            .frame(height: prominent ? 34 : 26)
            .background(RoundedRectangle(cornerRadius: 4).fill(BTheme.widget))
            .contentShape(Rectangle())
        }
        .fixedSize()
        // Object Mode only: in another mode Blender keeps the object it is
        // editing active, and `object.select_all` is not there to call.
        .disabled(listed.isEmpty || bridge == nil || scene.mode != .object)
        .accessibilityLabel(Translation.iface("Active Object"))
        .accessibilityValue(scene.active?.name ?? "")
    }
}
