import SwiftUI

/// Blender's Sculpt Mode tool header for a Grease Pencil object: the brush
/// (the Essentials Grease Pencil sculpt brushes: Smooth, Thickness, Strength,
/// Randomize, Grab, Pull, Twist, Pinch, Clone), its Size and Strength with
/// the pressure toggle, Direction where the brush has two ways to go, and
/// Affect for Smooth and Randomize.
///
/// Every value shown is Blender's, read back (`BpyBridge.greasePencilSculptState`)
/// whenever the history moves; each control writes through `bridge.run`.
struct GreasePencilSculptHeader: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?

    @State private var sizeDraft: Float?
    @State private var strengthDraft: Float?

    private var state: GPSculptState? { scene.greasePencilSculpt }

    /// Blender's names for Affect's four switches (`gpencil_settings.use_edit_*`).
    private static let affects: [(key: String, label: String)] = [
        ("use_edit_position", "Position"), ("use_edit_strength", "Strength"),
        ("use_edit_thickness", "Thickness"), ("use_edit_uv", "UV"),
    ]

    var body: some View {
        HStack(spacing: 8) {
            brushMenu
            sizeField
            strengthField
            directionControl
            affectMenu
        }
        .task(id: session.backendRevision) { refresh() }
    }

    private func refresh() {
        let next = bridge?.greasePencilSculptState()
        if next != scene.greasePencilSculpt { scene.greasePencilSculpt = next }
    }

    private func run(_ python: String) {
        guard let bridge, !session.isRunning, session.gestureHold == nil else { return }
        bridge.run(python)
        refresh()
    }

    private var brushMenu: some View {
        Menu {
            let names = state?.brushes ?? []
            if names.isEmpty { Text("Blender's Essentials brushes are not in this build") }
            ForEach(names, id: \.self) { name in
                Button { run(GreasePencilSculptBpy.activate(name)) } label: {
                    if state?.brush == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: InteractionMode.sculptGreasePencil.icon)
                Text(state?.brush ?? "No Brush").lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.55)
            }
            .padding(.horizontal, 10).frame(height: 40)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder private var sizeField: some View {
        if let size = state?.size {
            BNumberField("Size", value: Binding(get: { sizeDraft ?? Float(size) },
                                                set: { sizeDraft = min(max(1, $0), 2000) }),
                         step: 1, unit: .pixels,
                         commit: { value in
                             run(GreasePencilSculptBpy.setSize(Int(value.rounded())))
                             sizeDraft = nil
                         })
                .frame(width: 118)
        }
    }

    @ViewBuilder private var strengthField: some View {
        if let strength = state?.strength {
            HStack(spacing: 2) {
                BNumberField("Strength", value: Binding(get: { strengthDraft ?? strength },
                                                        set: { strengthDraft = min(max($0, 0), 1) }),
                             step: 0.005,
                             commit: { value in
                                 run(GreasePencilSculptBpy.setStrength(value))
                                 strengthDraft = nil
                             })
                    .frame(width: 132)
                let on = state?.usePressureStrength == true
                Button { run(GreasePencilSculptBpy.setOption("use_pressure_strength", !on)) } label: {
                    Image(systemName: on ? "hand.point.up.left.fill" : "hand.point.up.left")
                        .foregroundStyle(on ? Color.white : BTheme.textDim)
                        .frame(width: 36, height: 40)
                        .background(on ? BTheme.select.opacity(0.7) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Strength Pressure")
            }
        }
    }

    /// Direction, for the brushes that go two ways (Thickness, Strength,
    /// Pinch, Twist): Blender's header's two buttons.
    @ViewBuilder private var directionControl: some View {
        if let directions = state?.directions, directions.count > 1 {
            HStack(spacing: 0) {
                ForEach(directions, id: \.self) { item in
                    if item.count == 2 {
                        let on = state?.direction == item[0]
                        Button { if !on { run(GreasePencilSculptBpy.setDirection(item[0])) } } label: {
                            Text(item[1])
                                .foregroundStyle(on ? Color.white : BTheme.text)
                                .padding(.horizontal, 10).frame(height: 40)
                                .background(on ? BTheme.select : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var affectMenu: some View {
        if let affect = state?.affect {
            Menu {
                ForEach(Self.affects, id: \.key) { item in
                    if let on = affect[item.key] {
                        Button { run(GreasePencilSculptBpy.setOption(item.key, !on)) } label: {
                            if on { Label(item.label, systemImage: "checkmark") } else { Text(item.label) }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text("Affect")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.55)
                }
                .padding(.horizontal, 10).frame(height: 40)
                .contentShape(Rectangle())
            }
        }
    }
}
