import SwiftUI

/// Blender's tool settings for hair's Sculpt Mode, the row under the header:
/// the brush, its Size and Strength, what else its type has
/// (`CurvesSculptTools.settings`), and at the right end Mirror X, Y and Z and
/// Surface Collision, which Blender keeps on the hair itself. Where the window
/// is too narrow for it the row scrolls, as the header above it does.
///
/// Every value shown is Blender's, read back (`BpyBridge.curvesSculptState`)
/// whenever the history moves; each control writes through `bridge.run`.
struct CurvesSculptHeader: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var tool: ActiveTool

    /// Numbers while they are dragged, by property; Blender's once written.
    @State private var drafts: [String: Float] = [:]
    /// The popover that is open, by its label, and Blender's panels for it.
    @State private var popover: String?
    @State private var panels: SculptBrushPanels?
    @State private var contentWidth: CGFloat = 0
    @State private var scrolledToEnd = false

    private var state: CurvesSculptState? { scene.curvesSculpt }

    var body: some View {
        GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if tool.curvesTool != nil {
                        brushPicker
                        ForEach(settings, id: \.offset) { control($0.element) }
                    } else {
                        // An Annotate tool strokes with no brush: Blender's
                        // row has none of the brush's settings then.
                        toolName
                    }
                    Spacer(minLength: 8)
                    mirrorControl
                    collisionControl
                }
                .padding(.horizontal, 8)
                .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
            }
            .modifier(ScrolledToEnd(atEnd: $scrolledToEnd))
            .overlay(alignment: .trailing) {
                if contentWidth > geo.size.width + 1, !scrolledToEnd { scrollHint }
            }
        }
        .frame(height: 44)
        .buttonStyle(.plain)
        .font(BTheme.Font.ui(12))
        .foregroundStyle(BTheme.text)
        .disabled(session.isRunning)
        // Blender's values, again whenever the history moves: a stroke, an
        // Undo, a script, a setting written here.
        .task(id: session.backendRevision) { refresh() }
        #if DEBUG
        .task { await openLaunchPopover() }
        #endif
    }

    private var settings: [(offset: Int, element: CurvesSculptTools.Setting)] {
        Array(CurvesSculptTools.settings(for: state?.brushType).enumerated())
    }

    private func refresh() {
        // Nil while Blender is busy: what is shown stays until it answers.
        guard let next = bridge?.curvesSculptState() else { return }
        if next != scene.curvesSculpt { scene.curvesSculpt = next }
        if popover != nil { readPanels() }
    }

    private func readPanels() {
        if let text = bridge?.capture(CurvesSculptBpy.panelsQuery) { panels = SculptBrushPanels.parse(text) }
    }

    private func run(_ python: String, undo: String? = nil) {
        // Not while a stroke is down (BpySession.sculptStrokeOpen). The bridge
        // refuses it too, in words; here nothing is sent at all.
        guard let bridge, !session.isRunning, session.gestureHold == nil else { return }
        bridge.run(python, undo: undo)
        refresh()
    }

    private var scrollHint: some View {
        ZStack(alignment: .trailing) {
            LinearGradient(colors: [BTheme.header.opacity(0), BTheme.header], startPoint: .leading, endPoint: .trailing)
                .frame(width: 44)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(BTheme.textDim)
                .padding(.trailing, 4)
        }
        .allowsHitTesting(false)
    }

    // MARK: the brush

    /// The brush in hand, with Blender's picture of it, and under it the brushes
    /// of the shelf along the bottom of the view.
    private var brushPicker: some View {
        Menu {
            let brushes = state?.shelf ?? []
            if brushes.isEmpty { Text("Blender's Essentials brushes are not in this build") }
            ForEach(CurvesSculptTools.catalogs, id: \.self) { catalog in
                Section(Translation.iface(catalog)) {
                    ForEach(brushes.filter { $0.catalog == catalog }, id: \.name) { brush in
                        Button { run(CurvesSculptBpy.activate(brush.name)) } label: {
                            if state?.brush == brush.name {
                                Label(Translation.iface(brush.name), systemImage: "checkmark")
                            } else {
                                Text(verbatim: Translation.iface(brush.name))
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                BrushThumbnail(name: state?.brush ?? "", set: .curves, side: 30)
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

    private var toolName: some View {
        Label { Text(verbatim: Translation.iface(tool.label)) } icon: {
            ToolIcon(blender: tool.blenderIcon, symbol: tool.icon, side: 22)
        }
        .font(BTheme.Font.ui(12, weight: .semibold))
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private func control(_ setting: CurvesSculptTools.Setting) -> some View {
        switch setting {
        case .size:
            if let size = state?.size {
                number(setting, Float(size), step: 1, unit: .pixels, in: 1...10_000, width: 118) {
                    CurvesSculptBpy.setSize(Int($0.rounded()))
                }
            }
        case .strength:
            if let strength = state?.strength {
                number(setting, strength, step: 0.005, in: 0...1, width: 132) { CurvesSculptBpy.setStrength($0) }
            }
        case .count:
            value(setting, step: 0.1, unit: .count, in: 1...100_000, width: 118)
        case .countMax:
            value(setting, step: 1, unit: .count, in: 0...100_000, width: 150)
        case .distanceMin:
            value(setting, step: 0.001, unit: .meters, in: 0...1_000, width: 176)
        case .direction:
            let ways = (state?.directions ?? []).filter { $0.count == 2 }.map { CurvesSculptTools.Choice($0[0], $0[1]) }
            if ways.count > 1 { choice(setting, ways, symbols: ["plus", "minus"]) }
        case .falloffShape:
            choice(setting, CurvesSculptTools.falloffShapes)
        case .densityMode:
            choice(setting, CurvesSculptTools.densityModes, symbols: ["a.circle", "plus", "minus"])
        case .frontFaces:
            let on = option(setting.property)
            Button { write(option: setting.property, !on) } label: {
                Label(Translation.iface(setting.label ?? ""), systemImage: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? Color.white : BTheme.text)
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(on ? BTheme.select : BTheme.field)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
            }
            .accessibilityAddTraits(on ? .isSelected : [])
        case .popover(let item):
            popoverButton(item)
        }
    }

    // MARK: numbers and choices

    /// One of the brush's numbers Blender keeps under the setting's property.
    @ViewBuilder
    private func value(_ setting: CurvesSculptTools.Setting, step: Float, unit: NumberFieldUnit,
                       in range: ClosedRange<Float>, width: CGFloat) -> some View {
        if let key = setting.property, let held = state?.values?[key] {
            number(setting, held, step: step, unit: unit, in: range, width: width) { CurvesSculptBpy.setValue(key, $0) }
        }
    }

    /// A number, with its pressure button where Blender has one beside it.
    private func number(_ setting: CurvesSculptTools.Setting, _ held: Float, step: Float, unit: NumberFieldUnit = .none,
                        in range: ClosedRange<Float>, width: CGFloat,
                        python: @escaping (Float) -> String) -> some View {
        let live = state.map { CurvesSculptTools.isLive(setting, in: $0) } ?? false
        return HStack(spacing: 2) {
            BNumberField(setting.label ?? "", value: draft(setting.property ?? "", held, range), step: step, unit: unit,
                         commit: { value in
                             run(python(value))
                             drafts[setting.property ?? ""] = nil
                         })
                .frame(width: width)
            if let key = CurvesSculptTools.pressure(of: setting) {
                let on = option(key)
                picture("pencil.tip", key == "use_pressure_size" ? "Size Pressure" : "Strength Pressure", on: on) {
                    write(option: key, !on)
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .disabled(!live)
        .opacity(live ? 1 : 0.45)
    }

    private func draft(_ key: String, _ held: Float, _ range: ClosedRange<Float>) -> Binding<Float> {
        Binding(get: { drafts[key] ?? held },
                set: { drafts[key] = min(max($0, range.lowerBound), range.upperBound) })
    }

    private func option(_ key: String?) -> Bool { key.flatMap { state?.options?[$0] } ?? false }

    private func write(option key: String?, _ on: Bool) {
        if let key { run(CurvesSculptBpy.setOption(key, on)) }
    }

    /// One of a few choices, side by side: pictures where Blender draws
    /// pictures alone, else its words.
    private func choice(_ setting: CurvesSculptTools.Setting, _ items: [CurvesSculptTools.Choice],
                        symbols: [String] = []) -> some View {
        let key = setting.property ?? ""
        let chosen = state?.choices?[key]
        return HStack(spacing: 1) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let on = item.id == chosen
                let pick = { if !on { run(CurvesSculptBpy.setChoice(key, item.id)) } }
                if symbols.indices.contains(index) {
                    picture(symbols[index], item.name, on: on, action: pick)
                } else {
                    Button(action: pick) {
                        Text(verbatim: Translation.iface(item.name)).lineLimit(1)
                            .foregroundStyle(on ? Color.white : BTheme.text)
                            .padding(.horizontal, 10).frame(height: 32)
                            .background(on ? BTheme.select : BTheme.field)
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    /// A button with a picture and no word, lit while it is on; Blender's name
    /// for it is under a pointer and in VoiceOver.
    private func picture(_ symbol: String, _ name: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 34, height: 32)
                .foregroundStyle(on ? Color.white : BTheme.text)
                .background(on ? BTheme.select : BTheme.field)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Translation.iface(name))
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(Translation.iface(name))
    }

    // MARK: the popovers

    /// One of the brush's popovers, with the panels Blender's own code draws
    /// for the brush in hand.
    private func popoverButton(_ item: CurvesSculptBpy.Popover) -> some View {
        Button {
            readPanels()
            popover = item.label
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: Translation.iface(item.label)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.55)
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(BTheme.field)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .popover(isPresented: Binding(get: { popover == item.label }, set: { if !$0 { popover = nil } })) {
            ScrollView {
                SculptBrushPanelsView(panels: (panels?.panels ?? []).filter { item.panels.contains($0.key) },
                                      titled: false) { row, value in
                    guard let owner = row.owner, let name = row.name else { return }
                    run(CurvesSculptBpy.setPanelValue(owner: owner, name: name, value: value))
                }
                .padding(14)
            }
            .frame(width: 320)
            .frame(maxHeight: 460)
        }
    }

    // MARK: what is on the hair itself

    private var mirrorControl: some View {
        let mirror = state?.mirror ?? []
        return HStack(spacing: 1) {
            Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                .font(.system(size: 12))
                .foregroundStyle(mirror.contains(true) ? BTheme.active : BTheme.textDim)
                .padding(.horizontal, 6)
                .accessibilityHidden(true)
            ForEach(Array(["X", "Y", "Z"].enumerated()), id: \.offset) { index, axis in
                let on = mirror.indices.contains(index) && mirror[index]
                Button { run(CurvesSculptBpy.setMirror(axis, !on), undo: axis) } label: {
                    Text(axis)
                        .foregroundStyle(on ? Color.white : BTheme.text)
                        .frame(width: 32, height: 32)
                        .background(on ? BTheme.select : Color.clear)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Mirror \(axis)")
                .accessibilityValue(on ? "On" : "Off")
            }
        }
        .background(BTheme.field)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var collisionControl: some View {
        let on = state?.collision == true
        return HStack(spacing: 2) {
            picture("atom", "Use Sculpt Collision", on: on) {
                run(CurvesSculptBpy.setCollision(!on), undo: "Use Sculpt Collision")
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            if let distance = state?.collisionDistance {
                BNumberField("Collision distance", value: draft("surface_collision_distance", distance, 0...1_000),
                             step: 0.0005, unit: .meters,
                             commit: { value in
                                 run(CurvesSculptBpy.setCollisionDistance(value), undo: "Collision distance")
                                 drafts["surface_collision_distance"] = nil
                             })
                    .frame(width: 206)
                    .disabled(!on)
                    .opacity(on ? 1 : 0.45)
            }
        }
    }

    #if DEBUG
    /// `-curves-panel "Curve Shape"`: that popover, open once the brush in
    /// hand has it.
    private func openLaunchPopover() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-curves-panel"), i + 1 < args.count else { return }
        for _ in 0..<240 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard CurvesSculptBpy.popovers(for: state?.brushType).contains(where: { $0.label == args[i + 1] }),
                  session.gestureHold == nil, !session.isRunning else { continue }
            readPanels()
            popover = args[i + 1]
            return
        }
    }
    #endif
}

/// The 3D View's header in hair's Sculpt Mode, after the mode menu: what a
/// selection is made of, then the Select and Curves menus
/// (`VIEW3D_MT_select_sculpt_curves`, `VIEW3D_MT_sculpt_curves`, 5.2.1).
struct CurvesSculptMenus: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var compact = false

    private var state: CurvesSculptState? { scene.curvesSculpt }

    var body: some View {
        HStack(spacing: 4) {
            domainButtons
            menu("Select", CurvesSculptBpy.Row.select)
            menu("Curves", CurvesSculptBpy.Row.curves)
        }
    }

    private var domainButtons: some View {
        HStack(spacing: 1) {
            ForEach(CurvesSculptTools.domains) { item in
                let on = state?.domain == item.id
                Button { Self.setDomain(item.id, scene: scene, session: session, bridge: bridge) } label: {
                    Image(systemName: item.id == "POINT" ? "point.topleft.down.curvedto.point.bottomright.up"
                                                         : "scribble.variable")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(on ? Color.white : BTheme.text)
                        .frame(width: 38, height: 36)
                        .background(on ? BTheme.select : BTheme.field)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Translation.iface(item.name))
                .accessibilityAddTraits(on ? .isSelected : [])
                .help(Translation.iface(item.name))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func menu(_ title: String, _ sections: [[CurvesSculptBpy.Row]]) -> some View {
        Menu {
            ForEach(sections.indices, id: \.self) { section in
                if section > 0 { Divider() }
                ForEach(sections[section], id: \.self) { row in
                    Button(Translation.iface(row.label)) {
                        Self.run(row, scene: scene, session: session, bridge: bridge)
                    }
                    .disabled(Self.refusal(of: row, scene) != nil)
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: Translation.iface(title))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).opacity(0.55)
            }
            .foregroundStyle(BTheme.text)
            .padding(.horizontal, compact ? 8 : 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    /// A row of the two menus, from the menu or its key. Select Random,
    /// Endpoints and Grow Selection leave their settings in Adjust Last
    /// Operation.
    static func run(_ row: CurvesSculptBpy.Row, scene: BKScene, session: BpySession, bridge: BpyBridge?) {
        guard let bridge, !session.isRunning else { return }
        if let held = session.gestureHold {
            bridge.showReport(row.label, held)
            return
        }
        if let refusal = refusal(of: row, scene) {
            bridge.showReport(row.label, refusal)
            return
        }
        var distance = 0.1
        if row == .grow, let answer = bridge.capture(CurvesSculptTools.growDistanceQuery)?.split(separator: "\n").last,
           let step = Double(answer.trimmingCharacters(in: .whitespaces)), step > 0 {
            distance = step
        }
        if let op = LastOperator.curvesSculpt(row, distance: distance) {
            bridge.perform(op)
        } else {
            bridge.run(row.python, undo: row.undo)
        }
        if let next = bridge.curvesSculptState() { scene.curvesSculpt = next }
    }

    private static func refusal(of row: CurvesSculptBpy.Row, _ scene: BKScene) -> String? {
        CurvesSculptTools.refusal(of: row, in: scene.curvesSculpt, on: scene.active?.name ?? "",
                                  strands: scene.active?.hairInfo?.strands)
    }

    /// 1 and 2, and the two buttons: a selection of control points or of whole
    /// curves (`curves.set_selection_domain`).
    static func setDomain(_ identifier: String, scene: BKScene, session: BpySession, bridge: BpyBridge?) {
        guard let bridge, !session.isRunning, session.gestureHold == nil,
              scene.curvesSculpt?.domain != identifier else { return }
        bridge.run(CurvesSculptBpy.setDomain(identifier), undo: "Set Select Mode")
        if let next = bridge.curvesSculptState() { scene.curvesSculpt = next }
    }
}

/// Blender's asset shelf for hair's Sculpt Mode: its Essentials hair brushes
/// under All, Deform, Density and General.
struct CurvesSculptBrushShelf: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    /// The tool Blender has in hand with the brush that was picked.
    var picked: (ActiveTool) -> Void

    var body: some View {
        BrushShelf(set: .curves, tabs: CurvesSculptTools.catalogs, brushes: scene.curvesSculpt?.shelf ?? [],
                   inHand: scene.curvesSculpt?.brush) { name in
            guard let bridge, !session.isRunning, session.gestureHold == nil else { return }
            bridge.run(CurvesSculptBpy.activate(name))
            guard let next = bridge.curvesSculptState() else { return }
            scene.curvesSculpt = next
            picked(next.activeTool ?? .curvesBrush)
        }
    }
}

/// What the brush in hand cannot do without and this hair has not got, said
/// over the 3D View before a stroke that would change nothing.
struct CurvesSculptNotice: View {
    let text: String
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            Text(text).font(BTheme.Font.ui(12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Translation.iface("Close"))
        }
        .padding(12)
        .frame(maxWidth: 440)
        .background(BTheme.header.opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(BTheme.outline, lineWidth: 1))
    }
}
