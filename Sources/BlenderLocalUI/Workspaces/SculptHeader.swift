import SwiftUI

/// Blender's sculpt header, for its own Sculpt Mode: the brush, its Size and
/// Strength, then Dynamic Topology, Remesh, Multires, Mask and Face Sets.
///
/// Every control writes through `bridge.run` into Blender (`SculptBpy`), and
/// every value shown is Blender's, read back (`BpyBridge.sculptState`)
/// whenever the history moves — a control never shows a value Blender does
/// not hold, and a script that changes the brush is seen here too.
struct SculptHeader: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    /// The toolbar's tool: the Trim tools and Mesh Filter bring their own
    /// settings to the header, as Blender's tool settings follow the tool.
    var tool: ActiveTool = .sculptDraw

    @State private var brushes: [String] = []
    @State private var settings: SculptBrushSettings?
    @State private var showBrush = false
    @State private var showStroke = false
    @State private var showTexture = false
    @State private var panels: SculptBrushPanels?
    @State private var showFalloff = false
    @State private var showDyntopo = false
    @State private var showRemesh = false
    @State private var filterDraft: Float?
    @State private var colorDraft: Float?
    @State private var clothDraft: Float?
    @State private var massDraft: Float?
    @State private var dampingDraft: Float?
    @State private var thresholdDraft: Float?
    /// Size and Strength while they are dragged; Blender's once written.
    @State private var sizeDraft: Float?
    @State private var strengthDraft: Float?
    @State private var detailDraft: Float?
    @State private var voxelDraft: Float?

    private var state: SculptState? { scene.sculptBlender }

    var body: some View {
        HStack(spacing: 6) {
            if tool.sculptGesture != nil {
                // A gesture tool's own settings, as Blender's tool settings
                // follow the tool in hand.
                Label { Text(verbatim: Translation.iface(tool.label)) } icon: {
                    ToolIcon(blender: tool.blenderIcon, symbol: tool.icon, side: 22)
                }
                    .font(BTheme.Font.ui(12, weight: .semibold))
                    .padding(.horizontal, 8)
                if tool.sculptGesture?.tool == "TRIM" { trimModeMenu }
                if tool.sculptGesture?.tool == "MASK" || tool.sculptGesture?.tool == "HIDE" { invertToggle }
            } else if tool == .meshFilter {
                toolName
                meshFilterControls
            } else if tool == .clothFilter {
                toolName
                clothFilterControls
            } else if tool == .colorFilter {
                toolName
                colorFilterControls
            } else if tool == .faceSetEdit {
                toolName
                Menu {
                    ForEach(SculptBpy.faceSetEditModes, id: \.id) { item in
                        Button { scene.sculpt.faceSetEditMode = item.id } label: {
                            checkRow(Translation.iface(item.name), checked: scene.sculpt.faceSetEditMode == item.id)
                        }
                    }
                } label: {
                    pill(Translation.iface(SculptBpy.faceSetEditModes.first { $0.id == scene.sculpt.faceSetEditMode }?.name
                                           ?? "Grow Face Set"), icon: "square.grid.3x3.square")
                }
                toggle("Modify Hidden", on: Binding(get: { scene.sculpt.faceSetModifyHidden }, set: { scene.sculpt.faceSetModifyHidden = $0 }))
            } else if tool == .maskByColor {
                toolName
                BNumberField("Threshold", value: Binding(get: { thresholdDraft ?? scene.sculpt.maskThreshold },
                                                         set: { thresholdDraft = min(max($0, 0), 1) }),
                             step: 0.005,
                             commit: { value in
                                 scene.sculpt.maskThreshold = value
                                 thresholdDraft = nil
                             })
                    .frame(width: 140)
                toggle("Contiguous", on: Binding(get: { scene.sculpt.maskContiguous }, set: { scene.sculpt.maskContiguous = $0 }))
                toggle("Invert", on: Binding(get: { scene.sculpt.maskInvert }, set: { scene.sculpt.maskInvert = $0 }))
                toggle("Preserve Previous Mask", on: Binding(get: { scene.sculpt.maskPreserve }, set: { scene.sculpt.maskPreserve = $0 }))
            } else if tool.sculptTransform != nil {
                toolName
                // Blender's Sculpt ▸ Set Pivot: the pivot stays where it is
                // put, and Move takes it along.
                Menu {
                    ForEach(SculptBpy.pivots, id: \.id) { item in
                        Button(Translation.iface(item.id == "ORIGIN" ? "Pivot to Origin"
                                                     : item.id == "UNMASKED" ? "Pivot to Unmasked" : "Pivot to Mask Border")) {
                            run(SculptBpy.menu("pivot_" + item.id), undo: "Set Pivot Position")
                        }
                    }
                } label: {
                    pill(Translation.iface("Set Pivot"), icon: "scope")
                }
            } else {
                brushPicker
                if let size = state?.size {
                    BNumberField("Size", value: Binding(get: { sizeDraft ?? Float(size) },
                                                        set: { sizeDraft = max(1, $0) }),
                                 step: 1, unit: .pixels,
                                 commit: { value in
                                     run(SculptBpy.setSize(Int(value.rounded())))
                                     sizeDraft = nil
                                 })
                        .frame(width: 118)
                }
                if let strength = state?.strength {
                    BNumberField("Strength", value: Binding(get: { strengthDraft ?? Float(strength) },
                                                            set: { strengthDraft = min(max($0, 0), 1) }),
                                 step: 0.005,
                                 commit: { value in
                                     run(SculptBpy.setStrength(value))
                                     strengthDraft = nil
                                 })
                        .frame(width: 132)
                }
                directionButtons
                // Blender's tool settings popovers, each with the panels
                // Blender's own panel code draws for the brush in hand.
                panelButton("Brush", shown: $showBrush) { brushPanels(["settings", "advanced", "color"]) }
                panelButton("Texture", shown: $showTexture) { brushPanels(["texture"]) }
                panelButton("Stroke", shown: $showStroke) { brushPanels(["stroke", "smooth_stroke"]) }
                panelButton("Falloff", shown: $showFalloff) { brushPanels(["falloff", "frontface", "normal"]) }
            }
            Spacer(minLength: 8)
            panelButton("Dyntopo", shown: $showDyntopo, active: state?.dyntopo == true) { dyntopoPanel }
            panelButton("Remesh", shown: $showRemesh) { remeshPanel }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .task { brushes = bridge?.sculptBrushes() ?? [] }
        // Blender's values, again whenever the history moves: a stroke, an
        // Undo, a script, a setting written here.
        .task(id: session.backendRevision) { refresh() }
        #if DEBUG
        // `-sculpt-panel Brush|Texture|Stroke|Falloff`: that popover, open.
        .task {
            let args = ProcessInfo.processInfo.arguments
            guard let i = args.firstIndex(of: "-sculpt-panel"), i + 1 < args.count else { return }
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            refresh()
            switch args[i + 1] {
            case "Texture": showTexture = true
            case "Stroke": showStroke = true
            case "Falloff": showFalloff = true
            default: showBrush = true
            }
        }
        #endif
    }

    /// One of the tool settings' popovers, titled as Blender titles it.
    private func panelButton<Content: View>(_ title: String, shown: Binding<Bool>, active: Bool = false,
                                            @ViewBuilder _ content: @escaping () -> Content) -> some View {
        Button { shown.wrappedValue = true } label: {
            HStack(spacing: 4) {
                Text(Translation.iface(title)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.55)
            }
            .font(BTheme.Font.ui(12))
            .foregroundStyle(active ? Color.white : BTheme.text)
            .padding(.horizontal, 10).frame(height: 32)
            .background(active ? BTheme.select : BTheme.field)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: shown) {
            ScrollView { content().padding(14) }
                .frame(width: 320)
                .frame(maxHeight: 460)
        }
    }

    /// The brush in hand, with Blender's picture of it: the brush selector
    /// at the left of Blender's tool settings.
    private var brushPicker: some View {
        Menu {
            if state?.essentials == false || brushes.isEmpty {
                Text("Blender's Essentials brushes are not in this build")
            }
            ForEach(BrushPreviews.offered(brushes), id: \.self) { name in
                Button { run(SculptBpy.activate(name)) } label: {
                    checkRow(Translation.iface(name), checked: state?.brush == name)
                }
            }
        } label: {
            HStack(spacing: 6) {
                BrushThumbnail(name: state?.brush ?? "", side: 30)
                Text(verbatim: Translation.iface(state?.brush ?? "No Brush")).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.55)
            }
            .font(BTheme.Font.ui(12, weight: .semibold))
            .foregroundStyle(BTheme.text)
            .padding(.trailing, 10).padding(.leading, 3).frame(height: 36)
            .background(BTheme.field)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Brush")
    }

    /// Blender's + and − beside Strength: the brush's Direction, written
    /// into the brush. A brush with no direction (Smooth, Grab) has neither.
    @ViewBuilder private var directionButtons: some View {
        if case .choice(let chosen)? = settings?.values["direction"],
           let items = settings?.choices["direction"], items.count == 2 {
            HStack(spacing: 1) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    Button { run(SculptBpy.setBrush("direction", value: Bpy.quote(item[0]))) } label: {
                        Image(systemName: index == 0 ? "plus" : "minus")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 34, height: 32)
                            .foregroundStyle(item[0] == chosen ? Color.white : BTheme.text)
                            .background(item[0] == chosen ? BTheme.select : BTheme.field)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Translation.iface(item.count > 1 ? item[1] : item[0]))
                    .accessibilityAddTraits(item[0] == chosen ? .isSelected : [])
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func refresh() {
        scene.sculptBlender = bridge?.sculptState()
        if let text = bridge?.capture(SculptBpy.settingsQuery) { settings = SculptBrushSettings.parse(text) }
        if let text = bridge?.capture(SculptBpy.panelsQuery) { panels = SculptBrushPanels.parse(text) }
    }

    // MARK: the tool's settings

    /// The Trim tools' Trim Mode.
    private var trimModeMenu: some View {
        Menu {
            ForEach(SculptBpy.trimModes, id: \.id) { mode in
                Button { scene.sculpt.trimMode = mode.id } label: {
                    checkRow(mode.name, checked: scene.sculpt.trimMode == mode.id)
                }
            }
        } label: {
            pill(SculptBpy.trimModes.first { $0.id == scene.sculpt.trimMode }?.name ?? "Difference", icon: "scissors")
        }
    }

    /// The tool in hand, named, at the head of its settings.
    private var toolName: some View {
        Label { Text(verbatim: Translation.iface(tool.label)) } icon: {
            ToolIcon(blender: tool.blenderIcon, symbol: tool.icon, side: 22)
        }
            .font(BTheme.Font.ui(12, weight: .semibold))
            .padding(.horizontal, 8)
    }

    /// One of a tool's checkboxes, as a button that stays lit.
    private func toggle(_ title: String, on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: {
            Label(Translation.iface(title), systemImage: on.wrappedValue ? "checkmark.square.fill" : "square")
                .foregroundStyle(on.wrappedValue ? Color.white : BTheme.text)
                .padding(.horizontal, 10).frame(height: 32)
                .background(on.wrappedValue ? BTheme.select : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
    }

    /// Color Filter: Filter Type, Strength and Fill's colour. The drag in the
    /// 3D View applies it (`sculptFilterDrag`).
    private var colorFilterControls: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(settings?.colorFilters ?? [], id: \.self) { item in
                    if item.count > 1 {
                        Button { scene.sculpt.colorFilterType = item[0] } label: {
                            checkRow(Translation.iface(item[1]), checked: scene.sculpt.colorFilterType == item[0])
                        }
                    }
                }
            } label: {
                pill(Translation.iface(settings?.colorFilters?.first { $0.first == scene.sculpt.colorFilterType }?.last ?? "Fill"),
                     icon: "paintpalette")
            }
            BNumberField("Strength", value: Binding(get: { colorDraft ?? scene.sculpt.colorFilterStrength },
                                                    set: { colorDraft = min(max($0, -10), 10) }),
                         step: 0.01,
                         commit: { value in
                             scene.sculpt.colorFilterStrength = value
                             colorDraft = nil
                         })
                .frame(width: 132)
            if scene.sculpt.colorFilterType == "FILL" {
                ColorPicker(selection: Binding(
                    get: {
                        let c = scene.sculpt.fillColour
                        return Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z))
                    },
                    set: { new in
                        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                        UIColor(new).getRed(&r, green: &g, blue: &b, alpha: &a)
                        scene.sculpt.fillColour = SIMD3<Float>(Float(r), Float(g), Float(b))
                    }), supportsOpacity: false) { Text(Translation.iface("Fill Color")) }
                    .fixedSize()
            }
        }
    }

    /// Cloth Filter: Blender's tool settings for it, in its order. The drag in
    /// the 3D View applies it.
    private var clothFilterControls: some View {
        let items = settings?.clothFilters ?? [:]
        func name(_ key: String, _ id: String, _ fallback: String) -> String {
            Translation.iface(items[key]?.first { $0.first == id }?.last ?? fallback)
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(items["type"] ?? [], id: \.self) { item in
                        if item.count > 1 {
                            Button { scene.sculpt.clothFilterType = item[0] } label: {
                                checkRow(Translation.iface(item[1]), checked: scene.sculpt.clothFilterType == item[0])
                            }
                        }
                    }
                } label: {
                    pill(name("type", scene.sculpt.clothFilterType, "Gravity"), icon: "wind")
                }
                BNumberField("Strength", value: Binding(get: { clothDraft ?? scene.sculpt.clothFilterStrength },
                                                        set: { clothDraft = min(max($0, -10), 10) }),
                             step: 0.01,
                             commit: { value in
                                 scene.sculpt.clothFilterStrength = value
                                 clothDraft = nil
                             })
                    .frame(width: 132)
                Menu {
                    ForEach(["X", "Y", "Z"], id: \.self) { axis in
                        Button {
                            if scene.sculpt.clothForceAxis.contains(axis) { scene.sculpt.clothForceAxis.remove(axis) }
                            else { scene.sculpt.clothForceAxis.insert(axis) }
                        } label: {
                            checkRow(axis, checked: scene.sculpt.clothForceAxis.contains(axis))
                        }
                    }
                } label: {
                    pill(Translation.iface("Force Axis") + "  " + scene.sculpt.clothForceAxis.sorted().joined(separator: " "),
                         icon: "arrow.up.and.down.and.arrow.left.and.right")
                }
                Menu {
                    ForEach(items["orientation"] ?? [], id: \.self) { item in
                        if item.count > 1 {
                            Button { scene.sculpt.clothOrientation = item[0] } label: {
                                checkRow(Translation.iface(item[1]), checked: scene.sculpt.clothOrientation == item[0])
                            }
                        }
                    }
                } label: {
                    pill(name("orientation", scene.sculpt.clothOrientation, "Local"), icon: "move.3d")
                }
                BNumberField("Cloth Mass", value: Binding(get: { massDraft ?? scene.sculpt.clothMass },
                                                          set: { massDraft = min(max($0, 0), 2) }),
                             step: 0.01,
                             commit: { value in
                                 scene.sculpt.clothMass = value
                                 massDraft = nil
                             })
                    .frame(width: 150)
                BNumberField("Cloth Damping", value: Binding(get: { dampingDraft ?? scene.sculpt.clothDamping },
                                                             set: { dampingDraft = min(max($0, 0), 1) }),
                             step: 0.01,
                             commit: { value in
                                 scene.sculpt.clothDamping = value
                                 dampingDraft = nil
                             })
                    .frame(width: 170)
                toggle("Use Face Sets", on: Binding(get: { scene.sculpt.clothUseFaceSets }, set: { scene.sculpt.clothUseFaceSets = $0 }))
                toggle("Use Collisions", on: Binding(get: { scene.sculpt.clothUseCollisions }, set: { scene.sculpt.clothUseCollisions = $0 }))
            }
        }
    }

    /// Mesh Filter: Filter Type and Strength. The drag in the 3D View applies it.
    private var meshFilterControls: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(settings?.filters ?? [], id: \.self) { item in
                    if item.count > 1 {
                        Button { scene.sculpt.filterType = item[0] } label: {
                            checkRow(Translation.iface(item[1]), checked: scene.sculpt.filterType == item[0])
                        }
                    }
                }
            } label: {
                pill(Translation.iface(settings?.filters?.first { $0.first == scene.sculpt.filterType }?.last ?? "Inflate"),
                     icon: "camera.filters")
            }
            BNumberField("Strength", value: Binding(get: { filterDraft ?? scene.sculpt.filterStrength },
                                                    set: { filterDraft = min(max($0, -10), 10) }),
                         step: 0.01,
                         commit: { value in
                             scene.sculpt.filterStrength = value
                             filterDraft = nil
                         })
                .frame(width: 132)
        }
    }

    private func pill(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(title).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.55)
        }
        .padding(.horizontal, 10).frame(height: 40)
        .contentShape(Rectangle())
    }

    // MARK: the Brush, Stroke and Falloff panels

    private func brushPanels(_ keys: [String]) -> some View {
        SculptBrushPanelsView(panels: (panels?.panels ?? []).filter { keys.contains($0.key) }) { row, value in
            guard let owner = row.owner, let name = row.name else { return }
            run(SculptBpy.setPanelValue(owner: owner, name: name, value: value))
        }
    }

    private func run(_ python: String, undo: String? = nil) {
        // Not while a stroke is down: its chunks rewind the step on top of
        // Blender's stack (BpySession.sculptStrokeOpen). The bridge refuses it
        // too, in words; here nothing is sent at all.
        guard let bridge, !session.isRunning, !session.sculptStrokeOpen else { return }
        bridge.run(python, undo: undo)
        refresh()
    }

    /// A menu row with Blender's check mark when `checked`, and no image
    /// otherwise: `Label(_, systemImage: "")` asks SwiftUI for a symbol named
    /// "", and it logs a missing-symbol error for every row each time the
    /// menu is built (64 brushes).
    @ViewBuilder
    private func checkRow(_ title: String, checked: Bool) -> some View {
        if checked { Label(title, systemImage: "checkmark") } else { Text(title) }
    }

    /// Blender's Ctrl held during a stroke: the brush's other direction
    /// (`brush_stroke(mode='INVERT')`). Held here, as the key is, not written
    /// into the brush.
    private var invertToggle: some View {
        Button {
            scene.sculpt.invert.toggle()
        } label: {
            Label("Invert", systemImage: scene.sculpt.invert ? "minus.circle.fill" : "minus.circle")
                .foregroundStyle(scene.sculpt.invert ? Color.white : BTheme.text)
                .padding(.horizontal, 10).frame(height: 32)
                .background(scene.sculpt.invert ? BTheme.select : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        // `brush_stroke`'s Invert mode, Blender's Ctrl.
        .accessibilityLabel("Invert")
    }

    // MARK: Dyntopo, Remesh and Multires

    /// Blender's Dyntopo popover.
    private var dyntopoPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Dynamic Topology").font(BTheme.Font.ui(12, weight: .semibold))
            Toggle("Dynamic Topology", isOn: Binding(
                get: { state?.dyntopo ?? false },
                set: { run(SculptBpy.dyntopo($0), undo: SculptBpy.dyntopoUndo) }))
                .font(BTheme.Font.ui(12))
                .disabled(state?.multires != nil)
            if let detail = state?.detailValue {
                BNumberField(state?.detailLabel ?? "Detail Size",
                             value: Binding(get: { detailDraft ?? Float(detail) },
                                            set: { detailDraft = max(0.1, $0) }),
                             step: 0.1,
                             commit: { value in
                                 run(SculptBpy.setDetail(value))
                                 detailDraft = nil
                             })
            }
        }
        .buttonStyle(.bordered)
        .foregroundStyle(BTheme.text)
    }

    /// Blender's Remesh popover, and Multires's Subdivide under it.
    private var remeshPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remesh").font(BTheme.Font.ui(12, weight: .semibold))
            if let voxel = state?.voxelSize {
                // Blender remeshes at this size in the mesh's own units
                // (voxel_remesh_exec), so it is metres only on an unscaled
                // object; on a scaled one the field shows the number Blender
                // holds, and the line under it what that is in the scene.
                let scaled = state?.isScaled == true
                BNumberField("Voxel Size", value: Binding(get: { voxelDraft ?? Float(voxel) },
                                                          set: { voxelDraft = max(0.0001, $0) }),
                             step: 0.001, unit: scaled ? .fine : .fineMeters,
                             commit: { value in
                                 run(SculptBpy.setVoxelSize(value))
                                 voxelDraft = nil
                             })
                if scaled, let object = state?.object {
                    Text(state?.voxelSizeInScene.map {
                        "In \(object)'s own units: its scale makes this \(NumberFieldUnit.fineMeters.format(Float($0))) in the scene."
                    } ?? "In \(object)'s own units, which its scale stretches differently on each axis.")
                        .font(BTheme.Font.ui(10)).foregroundStyle(BTheme.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Blender's Remesh popover names this button Remesh
            // (VIEW3D_PT_sculpt_voxel_remesh, 5.2.1); its step is the
            // operator's name, Voxel Remesh.
            Button("Remesh") { run(SculptBpy.voxelRemesh, undo: SculptBpy.voxelRemeshUndo) }
                .disabled(state?.dyntopo == true || state?.multires != nil)
            // Object Mode's Shade Smooth and Shade Flat, to hand here: a
            // flat-shaded mesh shows each face as a square under a stroke.
            HStack(spacing: 8) {
                Button("Shade Smooth") { run(SculptBpy.shade(smooth: true), undo: UndoStep.shadeSmooth) }
                Button("Shade Flat") { run(SculptBpy.shade(smooth: false), undo: UndoStep.shadeFlat) }
            }
            Divider()
            Text("Multiresolution").font(BTheme.Font.ui(12, weight: .semibold))
            if let multires = state?.multires {
                Text("\(multires.name): \(multires.totalLevels) level\(multires.totalLevels == 1 ? "" : "s"), "
                     + "sculpting at \(multires.sculptLevels)")
                    .font(BTheme.Font.ui(11)).foregroundStyle(BTheme.textDim)
            }
            Button(state?.multires == nil ? "Add Multires and Subdivide" : "Subdivide") {
                run(SculptBpy.multiresSubdivide, undo: SculptBpy.multiresSubdivideUndo)
            }
            // Offered over the budget too: Blender's refusal says why, with
            // the measurements, where a greyed button would say nothing.
            .disabled(state?.dyntopo == true)
            if state?.multiresOverBudget == true, let budget = state?.multiresBaseBudget {
                Text("Multires is sculpted here on base meshes of up to \(budget.formatted()) vertices.")
                    .font(BTheme.Font.ui(10)).foregroundStyle(BTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let v = state?.vertices, let f = state?.faces {
                Text("\(v) vertices, \(f) faces in Blender's mesh")
                    .font(BTheme.Font.ui(10)).foregroundStyle(BTheme.textDim)
            }
        }
        .buttonStyle(.bordered)
        .foregroundStyle(BTheme.text)
    }
}

/// Brush panels drawn from Blender's rows: each row is the property Blender
/// draws there, under Blender's label, greyed where Blender greys it.
struct SculptBrushPanelsView: View {
    let panels: [SculptBrushPanels.Panel]
    /// False in a popover whose button says what it is: Blender draws the
    /// panel there without its own title.
    var titled = true
    /// A row and its new value, as Python.
    let set: (SculptBrushPanels.Row, String) -> Void

    /// A row with the picture-only buttons Blender puts at its end.
    private struct Line: Identifiable {
        var row: SculptBrushPanels.Row
        var chips: [SculptBrushPanels.Row] = []
        var id: String { row.id }
    }

    private func lines(_ rows: [SculptBrushPanels.Row]) -> [Line] {
        var out: [Line] = []
        for row in rows {
            if row.inline == true, row.kind == "boolean", !out.isEmpty, out[out.count - 1].row.kind != "label" {
                out[out.count - 1].chips.append(row)
            } else {
                out.append(Line(row: row))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if panels.isEmpty {
                Text("No brush in hand.").foregroundStyle(BTheme.textDim)
            }
            ForEach(panels) { panel in
                if panel.id != panels.first?.id { Divider() }
                if let header = panel.header, case .flag(let on)? = header.value {
                    Toggle(isOn: Binding(get: { on }, set: { set(header, $0 ? "True" : "False") })) {
                        Text(verbatim: Translation.iface(panel.title)).font(BTheme.Font.ui(13, weight: .semibold))
                    }
                } else if titled || panel.id != panels.first?.id {
                    Text(verbatim: Translation.iface(panel.title)).font(BTheme.Font.ui(13, weight: .semibold))
                }
                ForEach(lines(panel.rows)) { line in
                    HStack(spacing: 6) {
                        rowView(line.row)
                        ForEach(line.chips, id: \.id) { chip in chipView(chip) }
                    }
                    .disabled(!line.row.isLive)
                    .opacity(line.row.isLive ? 1 : 0.45)
                }
            }
        }
        .font(BTheme.Font.ui(12))
        .foregroundStyle(BTheme.text)
    }

    private func title(_ row: SculptBrushPanels.Row) -> String {
        let label = Translation.iface(row.label)
        guard let heading = row.heading, !heading.isEmpty else { return label }
        return Translation.iface(heading) + ": " + label
    }

    /// The unit Blender writes behind a number of this row, by its subtype.
    private func unit(_ row: SculptBrushPanels.Row) -> NumberFieldUnit {
        switch row.subtype {
        case "PIXEL", "PIXEL_DIAMETER": return .pixels
        case "ANGLE":                   return .degrees
        case "DISTANCE", "DISTANCE_DIAMETER": return .meters
        default:                        return row.whole == true ? .count : .none
        }
    }

    @ViewBuilder
    private func rowView(_ row: SculptBrushPanels.Row) -> some View {
        switch row.value {
        case _ where row.curves != nil:
            if let curves = row.curves { BrushCurveRow(curves: curves) { set(row, $0) } }
        case .flag(let on)?:
            Toggle(title(row), isOn: Binding(get: { on }, set: { set(row, $0 ? "True" : "False") }))
        case .number(let number)?:
            let low = Float(row.min ?? 0), high = Float(row.max ?? 1)
            BrushSettingField(label: title(row), value: Float(number), range: low...Swift.max(high, low + 0.001),
                              whole: row.whole == true, unit: unit(row)) { new in
                set(row, String(format: "%.5f", new))
            }
        case .choice(let chosen)?:
            HStack {
                Text(verbatim: title(row))
                Spacer()
                Menu {
                    ForEach(row.items ?? [], id: \.self) { item in
                        if item.count > 1 {
                            Button { set(row, Bpy.quote(item[0])) } label: {
                                if item[0] == chosen { Label(Translation.iface(item[1]), systemImage: "checkmark") }
                                else { Text(verbatim: Translation.iface(item[1])) }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: Translation.iface(row.items?.first { $0.first == chosen }?.last ?? chosen))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.55)
                    }
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(BTheme.field)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        case .colour(let rgb)? where rgb.count >= 3:
            BrushColourRow(label: title(row), rgb: rgb) { new in
                set(row, "(" + new.map { String(format: "%.5f", $0) }.joined(separator: ", ") + ")")
            }
        default:
            Text(verbatim: title(row)).font(BTheme.Font.ui(12, weight: .semibold)).foregroundStyle(BTheme.textDim)
        }
    }

    /// Blender's picture-only toggles: pen pressure, the unified setting,
    /// invert. Named for VoiceOver by the property's own name.
    private func chipView(_ row: SculptBrushPanels.Row) -> some View {
        let on: Bool = { if case .flag(let v)? = row.value { return v } else { return false } }()
        let name = (row.name ?? "").lowercased()
        let icon = name.contains("unified") ? "globe"
            : name.contains("invert") || name.contains("inverse") ? "arrow.left.arrow.right" : "pencil.tip"
        return Button { set(row, on ? "False" : "True") } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(on ? Color.white : BTheme.text)
                .frame(width: 34, height: 32)
                .background(on ? BTheme.select : BTheme.field)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!row.isLive)
        .accessibilityLabel(Translation.iface(row.label))
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(Translation.iface(row.label))
    }
}

/// A colour of the brush, in sRGB as Blender's picker shows it; written when
/// the picker settles on one.
private struct BrushColourRow: View {
    let label: String
    let rgb: [Double]
    let commit: ([Double]) -> Void
    @State private var draft: Color?

    var body: some View {
        ColorPicker(selection: Binding(
            get: { draft ?? Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2]) },
            set: { new in
                draft = new
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                UIColor(new).getRed(&r, green: &g, blue: &b, alpha: &a)
                commit([Double(r), Double(g), Double(b)])
            }), supportsOpacity: false) { Text(verbatim: label) }
            .onChange(of: rgb) { _, _ in draft = nil }
    }
}

/// One of a brush's curves, on the widget the node editors draw theirs with,
/// and under it the presets Blender has for a brush's.
private struct BrushCurveRow: View {
    let curves: NodeTreeState.Curves
    /// The curve's new value, as Python.
    let write: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NodeCurveEditor(curves: curves, resets: false, edit: apply)
            HStack(spacing: 4) {
                ForEach(SculptBrushPanels.CurvePreset.allCases) { preset in
                    Button { write(preset.python) } label: {
                        BrushCurveShape(preset: preset)
                            .stroke(BTheme.text, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                            .frame(width: 20, height: 14)
                            .frame(maxWidth: .infinity).frame(height: 32)
                            .background(BTheme.field)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Translation.iface(preset.label))
                    .help(Translation.iface(preset.label))
                }
            }
        }
    }

    /// An edit of one point, sent as the whole curve it makes.
    private func apply(_ edit: NodeCurveEditor.Edit) {
        guard var points = curves.curves.first?.points, let first = points.first else { return }
        switch edit {
        case .move(let index, _, let x, let y):
            guard points.indices.contains(index) else { return }
            points[index].x = x
            points[index].y = y
        case .add(_, let x, let y):
            var point = first
            point.x = x
            point.y = y
            point.handle = "AUTO"
            points.append(point)
        case .remove(let index, _):
            guard points.indices.contains(index), points.count > 2 else { return }
            points.remove(at: index)
        case .handle(let index, _, let handle):
            guard points.indices.contains(index) else { return }
            points[index].handle = handle
        case .reset:
            return
        }
        write(SculptBrushPanels.python(points: points))
    }
}

/// The picture on a preset's button: the curve it makes, full at the brush's
/// middle on the left and nothing at its rim.
private struct BrushCurveShape: Shape {
    let preset: SculptBrushPanels.CurvePreset

    private func height(_ x: CGFloat) -> CGFloat {
        switch preset {
        case .smooth:   return 1 - x * x * (3 - 2 * x)
        case .round:    return (1 - x * x).squareRoot()
        case .root:     return (1 - x).squareRoot()
        case .sharp:    return (1 - x) * (1 - x)
        case .linear:   return 1 - x
        case .constant: return 1
        }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for i in 0...16 {
            let x = CGFloat(i) / 16
            let point = CGPoint(x: rect.minX + x * rect.width, y: rect.maxY - height(x) * rect.height)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// One number of the Brush panel: dragged or typed, written when let go.
private struct BrushSettingField: View {
    let label: String
    let value: Float
    let range: ClosedRange<Float>
    var whole = false
    var unit: NumberFieldUnit = .none
    let commit: (Float) -> Void
    @State private var draft: Float?

    var body: some View {
        BNumberField(label, value: Binding(get: { draft ?? value },
                                           set: { draft = min(max($0, range.lowerBound), range.upperBound) }),
                     step: whole ? 1 : unit == .meters ? 0.001 : 0.005, unit: unit,
                     commit: { new in
                         commit(whole ? new.rounded() : new)
                         draft = nil
                     })
    }
}

/// Blender's Sculpt Mode header menus: Sculpt, Mask and Face Sets, with the
/// rows of `VIEW3D_MT_sculpt`, `VIEW3D_MT_mask` and `VIEW3D_MT_face_sets`
/// (5.2.1) in Blender's order. A row is Blender's operator
/// (`_blenderkit_sculpt.menu`); the rows that are tools in Blender's toolbar
/// put that tool in hand. Left out: the rows that follow the pointer while
/// they run (Expand, Transform's Move, Rotate and Scale), the ones that work
/// on colour attributes, which this 3D View does not draw, and Extract.
struct SculptMenus: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var compact = false
    /// Puts a toolbar tool in hand.
    var choose: (ActiveTool) -> Void

    private var state: SculptState? { scene.sculptBlender }
    private var dyntopo: Bool { state?.dyntopo == true }

    var body: some View {
        HStack(spacing: 4) {
            sculptMenu
            maskMenu
            faceSetsMenu
        }
    }

    private func run(_ row: SculptBpy.MenuRow) {
        guard let bridge, !session.isRunning, !session.sculptStrokeOpen else { return }
        bridge.run(SculptBpy.menu(row.key), undo: row.undo)
        scene.sculptBlender = bridge.sculptState()
    }

    private func rows(_ rows: [SculptBpy.MenuRow], disabled: Bool = false) -> some View {
        ForEach(rows) { row in
            Button(Translation.iface(row.name)) { run(row) }.disabled(disabled)
        }
    }

    private func tools(_ tools: [ActiveTool]) -> some View {
        ForEach(tools, id: \.self) { item in
            Button(Translation.iface(item.label)) { choose(item) }
        }
    }

    private func title(_ text: String, count: Int? = nil) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: Translation.iface(text) + (count.map { " · \($0)" } ?? ""))
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.55)
        }
        .foregroundStyle(BTheme.text)
        .padding(.horizontal, compact ? 8 : 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var sculptMenu: some View {
        Menu {
            Menu(Translation.iface("Transform")) { rows([SculptBpy.toSphereRow], disabled: dyntopo) }
            Divider()
            rows(SculptBpy.sculptVisibilityRows)
            Menu(Translation.iface("Show/Hide")) {
                tools([.boxHide, .lassoHide, .lineHide, .polylineHide])
            }
            Divider()
            rows(SculptBpy.sculptFairRows, disabled: dyntopo)
            Button(Translation.iface("Line Project")) { choose(.lineProject) }
            Menu(Translation.iface("Trim/Add")) {
                tools([.boxTrim, .lassoTrim, .lineTrim, .polylineTrim])
            }
            Divider()
            rows(SculptBpy.sculptFilterRows, disabled: dyntopo)
            Divider()
            Menu(Translation.iface("Set Pivot")) { rows(SculptBpy.sculptPivotRows) }
            Divider()
            rows([SculptBpy.optimizeRow])
            Button {
                guard let bridge, !session.isRunning, !session.sculptStrokeOpen else { return }
                bridge.run(SculptBpy.dyntopo(!dyntopo), undo: SculptBpy.dyntopoUndo)
                scene.sculptBlender = bridge.sculptState()
            } label: {
                if dyntopo { Label(Translation.iface("Dynamic Topology"), systemImage: "checkmark") }
                else { Text(verbatim: Translation.iface("Dynamic Topology")) }
            }
            .disabled(state?.multires != nil)
        } label: { title("Sculpt") }
    }

    private var maskMenu: some View {
        Menu {
            rows(SculptBpy.maskFillRows)
            Divider()
            tools([.boxMask, .lassoMask, .lineMask, .polylineMask])
            Divider()
            rows(SculptBpy.maskFilterRows)
            Divider()
            rows(SculptBpy.maskSliceRows, disabled: dyntopo)
            Divider()
            rows(SculptBpy.maskFromRows)
            Divider()
            Menu(Translation.iface("Random Mask")) { rows(SculptBpy.maskRandomRows) }
        } label: { title("Mask", count: (state?.masked ?? 0) > 0 ? state?.masked : nil) }
    }

    private var faceSetsMenu: some View {
        Menu {
            // Blender's face set operators cancel under Dynamic Topology
            // without a word (sculpt_face_set.cc, "Dyntopo not supported"),
            // so they are not offered there, and the menu says why.
            if dyntopo { Text("Face Sets do not work under Dynamic Topology") }
            rows(SculptBpy.faceSetCreateRows, disabled: dyntopo)
            Divider()
            Menu(Translation.iface("Initialize Face Sets")) { rows(SculptBpy.faceSetInitRows, disabled: dyntopo) }
            Divider()
            rows(SculptBpy.faceSetEditRows, disabled: dyntopo)
            Divider()
            rows([SculptBpy.faceSetRandomizeRow], disabled: dyntopo)
        } label: { title("Face Sets", count: (state?.faceSets ?? 0) > 1 ? state?.faceSets : nil) }
    }
}

/// Whose Essentials brushes: a mesh's Sculpt Mode's or hair's. Both have a
/// Smooth and a Density, which are different brushes with different pictures.
/// The raw value is the folder they are in.
enum BrushSet: String {
    case mesh = "BrushPreviews", curves = "BrushPreviews/curves"
}

/// Blender's pictures of its Essentials sculpt brushes and the catalogs its
/// asset shelf files them under (`Resources/BrushPreviews`, taken from
/// Blender 5.2.1's essentials_brushes-mesh_sculpt.blend and
/// essentials_brushes-curve_sculpt.blend, CC0).
enum BrushPreviews {
    private struct Entry: Decodable { let catalog: String; let file: String }

    private static let entries: [BrushSet: [String: Entry]] = [.mesh: load(.mesh), .curves: load(.curves)]

    private static func load(_ set: BrushSet) -> [String: Entry] {
        guard let url = Bundle.main.url(forResource: "brushes", withExtension: "json", subdirectory: set.rawValue),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return table
    }
    private static var images: [String: UIImage] = [:]

    /// "General/Contrast", "Simulation", "Paint"; "" for a brush Blender's
    /// Essentials do not file.
    static func catalog(_ brush: String) -> String { entries[.mesh]?[brush]?.catalog ?? "" }

    @MainActor static func image(_ brush: String, in set: BrushSet = .mesh) -> UIImage? {
        let key = set.rawValue + "/" + brush
        if let cached = images[key] { return cached }
        guard let file = entries[set]?[brush]?.file,
              let url = Bundle.main.url(forResource: file, withExtension: "png", subdirectory: set.rawValue),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        images[key] = image
        return image
    }

    /// The brushes offered: all of Blender's Essentials.
    static func offered(_ brushes: [String]) -> [String] { brushes }

    /// Blender's shelf order: by catalog, then by name.
    static func shelfOrder(_ brushes: [String]) -> [String] {
        let order = ["General/Add & Subtract", "General/Contrast", "General/Transform", "General/Utilities",
                     "Paint", "Simulation", ""]
        return offered(brushes).sorted {
            let a = order.firstIndex(of: catalog($0)) ?? order.count, b = order.firstIndex(of: catalog($1)) ?? order.count
            return a != b ? a < b : $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }
}

struct BrushThumbnail: View {
    let name: String
    var set = BrushSet.mesh
    var side: CGFloat = 56

    var body: some View {
        Group {
            if let image = BrushPreviews.image(name, in: set) {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFill()
            } else {
                Image(systemName: "paintbrush.pointed").font(.system(size: side * 0.4))
                    .foregroundStyle(BTheme.textDim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(BTheme.field)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.14))
    }
}

/// Blender's asset shelf for Sculpt Mode: its Essentials brushes with their
/// pictures in a row along the bottom of the 3D View, under Blender's catalog
/// tabs (All, General, Paint, Simulation), the one in hand outlined. Picking one puts
/// the Brush tool in hand, as picking from Blender's shelf does. Blender shows
/// a brush's name when the pointer rests on it; a finger has no pointer, so
/// the name is under the picture.
struct SculptBrushShelf: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var picked: () -> Void

    @State private var brushes: [String] = []

    var body: some View {
        BrushShelf(set: .mesh, tabs: ["General", "Paint", "Simulation"],
                   brushes: BrushPreviews.shelfOrder(brushes).map { ($0, BrushPreviews.catalog($0)) },
                   inHand: scene.sculptBlender?.brush) { name in
            guard let bridge, !session.isRunning, !session.sculptStrokeOpen else { return }
            bridge.run(SculptBpy.activate(name))
            scene.sculptBlender = bridge.sculptState()
            picked()
        }
        .task { brushes = bridge?.sculptBrushes() ?? [] }
    }
}

/// A Sculpt Mode's asset shelf: the tabs, the search and the row of pictures.
struct BrushShelf: View {
    let set: BrushSet
    /// Blender's catalogs of these brushes, a tab each after All.
    let tabs: [String]
    /// The brushes in the shelf's order, each with the catalog it is filed in.
    let brushes: [(name: String, catalog: String)]
    let inHand: String?
    let pick: (String) -> Void

    @State private var tab = "All"
    @State private var search = ""

    private var shown: [String] {
        let filed = (tab == "All" ? brushes : brushes.filter { $0.catalog.hasPrefix(tab) }).map(\.name)
        let words = search.trimmingCharacters(in: .whitespaces)
        // Blender's shelf search: the brushes whose name holds the text.
        return words.isEmpty ? filed : filed.filter {
            $0.localizedCaseInsensitiveContains(words) || Translation.iface($0).localizedCaseInsensitiveContains(words)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                ForEach(["All"] + tabs, id: \.self) { name in
                    Button { tab = name } label: {
                        Text(verbatim: Translation.iface(name))
                            .font(BTheme.Font.ui(12, weight: tab == name ? .semibold : .regular))
                            .foregroundStyle(tab == name ? BTheme.text : BTheme.textDim)
                            .padding(.horizontal, 12).frame(height: 30)
                            .background(tab == name ? BTheme.header : Color.clear)
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == name ? .isSelected : [])
                }
                Spacer(minLength: 8)
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(BTheme.textDim)
                    TextField(Translation.iface("Search"), text: $search)
                        .font(BTheme.Font.ui(12)).foregroundStyle(BTheme.text)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(BTheme.textDim)
                        }
                        .buttonStyle(.plain).accessibilityLabel(Translation.iface("Clear"))
                    }
                }
                .padding(.horizontal, 8).frame(width: 170, height: 26)
                .background(BTheme.field).clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.trailing, 8)
            }
            .padding(.leading, 8)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 4) {
                        ForEach(shown, id: \.self) { name in
                            let active = inHand == name
                            Button { pick(name) } label: {
                                VStack(spacing: 2) {
                                    BrushThumbnail(name: name, set: set, side: 56)
                                        .background(RoundedRectangle(cornerRadius: 8)
                                            .fill(active ? BTheme.field : Color.clear))
                                        .overlay(RoundedRectangle(cornerRadius: 8)
                                            .stroke(active ? BTheme.select : Color.clear, lineWidth: 3))
                                    Text(verbatim: Translation.iface(name))
                                        .font(BTheme.Font.ui(9, weight: active ? .semibold : .regular))
                                        .foregroundStyle(active ? BTheme.text : BTheme.textDim)
                                        .lineLimit(1).minimumScaleFactor(0.7)
                                        .frame(width: 66)
                                }
                                .frame(width: 68, height: 76)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(name)
                            .accessibilityLabel(name)
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(height: 80)
                .background(BTheme.header)
                .onChange(of: inHand) { _, name in
                    if let name { withAnimation { proxy.scrollTo(name, anchor: .center) } }
                }
            }
        }
    }
}
