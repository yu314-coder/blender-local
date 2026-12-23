import SwiftUI

/// What `_blenderkit_physics.state` says of the active object: the tab's
/// buttons and the panels of the simulations it has.
struct PhysicsState: Decodable {
    struct Kind: Decodable, Identifiable {
        let id: String
        let label: String
        let on: Bool
        let offered: Bool
    }
    struct PanelButton: Decodable, Identifiable {
        let id: String
        let label: String
    }
    struct Panel: Decodable, Identifiable {
        let id: String
        let title: String
        let path: String
        let sub: Bool
        let rows: [BlenderRNAInfo.Property]
        let buttons: [PanelButton]
        let kind: String?
        let note: String?
    }
    let object: String
    let kinds: [Kind]
    let panels: [Panel]

    static func read(_ object: String, bridge: BpyBridge?) -> PhysicsState? {
        guard let text = bridge?.capture(
            "import _blenderkit_physics as _bk_ph; import json; print(json.dumps(_bk_ph.state(\(Bpy.quote(object)))))"),
              let line = text.split(separator: "\n").last,
              let data = String(line).data(using: .utf8) else {
            #if DEBUG
            print("[bk] physics state: nothing read"); fflush(stdout)
            #endif
            return nil
        }
        do {
            return try JSONDecoder().decode(PhysicsState.self, from: data)
        } catch {
            #if DEBUG
            print("[bk] physics state unreadable: \(error)"); fflush(stdout)
            #endif
            return nil
        }
    }
}

/// Blender's Physics tab (Properties ▸ Physics): a button for each simulation
/// the active object can have — Force Field, Collision, Cloth, Dynamic Paint,
/// Soft Body, Fluid, Rigid Body, Rigid Body Constraint — and, under them, the
/// panels of the ones it has, each row Blender's own setting by its name.
///
/// Everything shown is read from Blender (`_blenderkit_physics.state`) after
/// every command; a row writes through `_blenderkit_sync.set_property`, as
/// the Data API's rows do, and shows what comes back. A simulation runs as
/// the frame advances: play the animation from its first frame, or Bake.
struct PhysicsPanel: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var object: BKObject

    @State private var state: PhysicsState?
    @State private var message = ""

    private let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(state?.kinds.filter(\.offered) ?? []) { kind in
                    Button { toggle(kind) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: kind.on ? "xmark" : Self.icon(kind.id)).font(.system(size: 11))
                            Text(Translation.iface(kind.label)).font(BTheme.Font.ui(12)).lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(BTheme.text)
                        .padding(.horizontal, 9)
                        .frame(height: BTheme.Metric.rowHeight)
                        .frame(maxWidth: .infinity)
                        .background(kind.on ? BTheme.select.opacity(0.55) : BTheme.widget)
                        .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(kind.on ? "Remove \(kind.label)" : kind.label)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .disabled(session.isRunning || bridge == nil)

            if !message.isEmpty {
                Text(message).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
            ForEach(state?.panels ?? []) { panel in
                BPanel(Translation.iface(panel.title), open: !panel.sub) {
                    if let note = panel.note {
                        Text(note).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.textDim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(panel.rows) { row in
                        DataAPIRow(property: row, json: row.value, commit: { json in set(panel, row, json) },
                                   dataPath: panel.path, showsIdentifier: false)
                    }
                    ForEach(panel.buttons) { button in
                        Button { press(button) } label: {
                            Text(Translation.iface(button.label)).font(BTheme.Font.ui(12))
                                .foregroundStyle(BTheme.text)
                                .frame(maxWidth: .infinity)
                                .frame(height: BTheme.Metric.rowHeight)
                                .background(BTheme.widget)
                                .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 10)
                        .disabled(session.isRunning)
                    }
                }
                .padding(.leading, panel.sub ? 10 : 0)
            }
            if let state, state.panels.contains(where: { $0.kind != "FORCE_FIELD" && $0.kind != "COLLISION" }) {
                Text("A simulation runs as the frames advance: play the animation from its first frame.")
                    .font(BTheme.Font.ui(11)).foregroundStyle(BTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.top, 2)
            }
        }
        // Keyed on the bridge too: it arrives after the editor first appears.
        .task(id: "\(object.name)|\(bridge == nil)") { await read() }
        // Blender's values again whenever the history moves: an Undo, a script.
        .task(id: session.backendRevision) { await read() }
    }

    /// Reads once Blender is free: a script still running (the one that just
    /// moved the history) holds it, and a read then answers nothing.
    private func read() async {
        for _ in 0..<40 {
            if !session.isRunning { break }
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
        }
        refresh()
    }

    private static func icon(_ kind: String) -> String {
        switch kind {
        case "FORCE_FIELD": return "wind"
        case "COLLISION": return "square.split.diagonal"
        case "CLOTH": return "tshirt"
        case "DYNAMIC_PAINT": return "paintbrush"
        case "SOFT_BODY": return "circle.dotted"
        case "FLUID": return "drop"
        case "RIGID_BODY": return "cube"
        default: return "link"
        }
    }

    private func refresh() {
        state = PhysicsState.read(object.name, bridge: bridge)
        #if DEBUG
        let wanted = ProcessInfo.processInfo.arguments.firstIndex(of: "-physics-object")
            .map { ProcessInfo.processInfo.arguments[$0 + 1] }
        if state != nil, !Self.checked, wanted == nil || wanted == object.name {
            Self.checked = true; checkIfRequested()
        }
        #endif
    }

    #if DEBUG
    private static var checked = false

    /// `-physics-ops toggle:CLOTH,set:cloth.physical:mass:2,press:bake:CLOTH`:
    /// the tab's own buttons and rows, one after another, each followed by
    /// what the tab then shows.
    private func checkIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-physics-ops"), i + 1 < args.count else { return }
        var steps = args[i + 1].split(separator: ",").map(String.init)
        func next() {
            guard !steps.isEmpty else { return }
            guard !session.isRunning else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { next() }; return }
            let step = steps.removeFirst()
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            let rest = parts.count > 1 ? parts[1] : ""
            var said = "no such thing"
            switch parts[0] {
            case "toggle":
                if let kind = state?.kinds.first(where: { $0.id == rest }) { toggle(kind); said = "pressed" }
            case "press":
                if let button = state?.panels.flatMap(\.buttons).first(where: { $0.id == rest }) { press(button); said = "pressed" }
            case "set":
                let f = rest.split(separator: ":", maxSplits: 2).map(String.init)
                if f.count == 3, let panel = state?.panels.first(where: { $0.id == f[0] }),
                   let row = panel.rows.first(where: { $0.id == f[1] }) { set(panel, row, f[2]); said = "written" }
            default: break
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                let on = state?.kinds.filter(\.on).map(\.id).joined(separator: " ") ?? "-"
                var panels = ""
                for p in state?.panels ?? [] {
                    var rows = ""
                    for r in p.rows { rows += r.id + "=" + r.value + " " }
                    var buttons = ""
                    for b in p.buttons { buttons += "<" + b.label + ">" }
                    panels += p.id + "[" + String(rows.prefix(120)) + "]" + buttons + " "
                }
                print("[bk] physics-ops \(step) -> \(said); message '\(message)'; on: \(on); \(panels.prefix(700))")
                fflush(stdout)
                next()
            }
        }
        next()
    }
    #endif

    private func run(_ python: String, undo: String) {
        guard let bridge, !session.isRunning else { return }
        let outcome = bridge.run("import _blenderkit_physics as _bk_ph\n" + python, undo: undo)
        message = outcome.succeeded ? "" : (outcome.error ?? "Blender is not available")
        refresh()
    }

    /// A button of the tab: Blender's `object.modifier_add`, `forcefield_toggle`
    /// or `rigidbody.object_add`, and their removal.
    private func toggle(_ kind: PhysicsState.Kind) {
        run("_bk_ph.toggle(\(Bpy.quote(object.name)), \(Bpy.quote(kind.id)))",
            undo: kind.on ? "Remove \(kind.label)" : "Add \(kind.label)")
    }

    private func press(_ button: PhysicsState.PanelButton) {
        run("_bk_ph.button(\(Bpy.quote(object.name)), \(Bpy.quote(button.id)))", undo: button.label)
    }

    private func set(_ panel: PhysicsState.Panel, _ row: BlenderRNAInfo.Property, _ json: String) {
        guard let bridge, !session.isRunning, RNAJSON.decode(json) != nil || json == "null" else { return }
        let outcome = bridge.run(BlenderDataBrowser.setCommand(path: panel.path, property: row.id, json: json),
                                 undo: row.name)
        message = outcome.succeeded ? "" : (outcome.error ?? "Blender is not available")
        refresh()
    }
}


/// What `_blenderkit_bake.state` says: the Bake panel's subpanels, and the
/// image a bake to Image Textures would write.
struct BakeState: Decodable {
    let engine: String
    let panels: [PhysicsState.Panel]
    let object: String?
    let image: String?
    let size: [Int]?
    let images: Bool?
    let material: String?
}

/// Blender's Render Properties ▸ Bake (Cycles): Bake Type, Influence,
/// Selected to Active, Output and Margin, each row Blender's own setting, and
/// the Bake button (`object.bake`). The image baked to is the active
/// material's active Image Texture node's, as in Blender; New Image makes
/// one, on a node of its own, for a material that has none.
struct BakePanel: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?

    @State private var state: BakeState?
    @State private var message = ""
    @State private var baking = false

    /// `-bake-ops` was given: the panel opens, and is drawn first.
    static let checking: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-bake-ops")
        #else
        return false
        #endif
    }()

    var body: some View {
        BPanel("Bake", open: Self.checking) {
            ForEach(state?.panels ?? []) { panel in
                // A subpanel's name, unless its one row already says it.
                if panel.sub, !(panel.rows.count == 1 && panel.rows[0].name == panel.title) {
                    SubHeading(panel.title)
                }
                ForEach(panel.rows) { row in
                    DataAPIRow(property: row, json: row.value, commit: { json in set(panel, row, json) },
                               dataPath: panel.path, showsIdentifier: false)
                }
                if panel.id == "bake.output", state?.images == true { target }
                ForEach(panel.buttons) { button in
                    Button { bake() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "camera.aperture").font(.system(size: 12))
                            Text(baking ? Translation.iface("Baking…") : Translation.iface(button.label))
                                .font(BTheme.Font.ui(13))
                        }
                        .foregroundStyle(BTheme.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: BTheme.Metric.rowHeight)
                        .background(BTheme.widget)
                        .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                    .disabled(session.isRunning || baking)
                }
            }
            if !message.isEmpty {
                Text(message).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.textDim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
        }
        .task(id: "\(session.backendRevision)|\(session.isRunning)|\(scene.active?.name ?? "")") { read() }
    }

    /// The image a bake writes, or a way to one.
    @ViewBuilder private var target: some View {
        HStack(spacing: 6) {
            Text(Translation.iface("Image")).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim)
                .frame(width: 110, alignment: .trailing)
            if let image = state?.image {
                Text(verbatim: image + (state?.size.map { "  \($0[0]) × \($0[1])" } ?? ""))
                    .font(BTheme.Font.ui(13)).foregroundStyle(BTheme.text).lineLimit(1)
                Spacer(minLength: 0)
            } else {
                Text(state?.material == nil ? "No material" : "None").font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim)
                Spacer(minLength: 0)
            }
            Menu {
                ForEach([512, 1024, 2048, 4096], id: \.self) { side in
                    Button("\(side) × \(side)") { newImage(side) }
                }
            } label: {
                Text(Translation.iface("New Image")).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.text)
                    .padding(.horizontal, 8)
                    .frame(height: BTheme.Metric.rowHeight)
                    .background(BTheme.widget)
                    .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
            }
            .disabled(state?.material == nil || session.isRunning)
        }
        .padding(.horizontal, 10)
    }

    private func read() {
        guard let bridge, !session.isRunning,
              let text = bridge.capture("import _blenderkit_bake as _bk_bake; import json; print(json.dumps(_bk_bake.state()))"),
              let line = text.split(separator: "\n").last, let data = String(line).data(using: .utf8) else { return }
        do {
            state = try JSONDecoder().decode(BakeState.self, from: data)
        } catch {
            #if DEBUG
            print("[bk] bake state unreadable: \(error)"); fflush(stdout)
            #endif
        }
        #if DEBUG
        if state != nil, !Self.checked { Self.checked = true; checkIfRequested() }
        #endif
    }

    private func set(_ panel: PhysicsState.Panel, _ row: BlenderRNAInfo.Property, _ json: String) {
        guard let bridge, !session.isRunning, RNAJSON.decode(json) != nil || json == "null" else { return }
        let outcome = bridge.run(BlenderDataBrowser.setCommand(path: panel.path, property: row.id, json: json),
                                 undo: row.name)
        message = outcome.succeeded ? "" : (outcome.error ?? "Blender is not available")
        read()
    }

    private func newImage(_ side: Int) {
        guard let bridge, !session.isRunning else { return }
        let outcome = bridge.run("bpy.data.images.new(\(Bpy.quote((state?.object ?? "") + " Bake")), \(side), \(side))",
                                 undo: "New Image",
                                 executing: "import _blenderkit_bake as _bk_bake\n_bk_bake.new_image(\(side), \(side))")
        message = outcome.succeeded ? "" : (outcome.error ?? "Blender is not available")
        read()
    }

    /// The Bake button. Blender bakes inside the call, so the button says so
    /// first and the bake starts once that has been drawn.
    private func bake() {
        guard let bridge, !session.isRunning, !baking else { return }
        baking = true
        message = ""
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let outcome = bridge.run("bpy.ops.object.bake()", undo: "Bake",
                                     executing: "import _blenderkit_bake as _bk_bake\nprint('[bk] baked', _bk_bake.bake())")
            baking = false
            message = outcome.succeeded ? Translation.iface("Baked.") : (outcome.error ?? "Blender is not available")
            read()
        }
    }

    #if DEBUG
    private static var checked = false

    /// `-bake-ops new:256,set:bake.type:bake_type:"EMIT",bake`: the panel's
    /// own buttons and rows, one after another, each followed by what it says.
    private func checkIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-bake-ops"), i + 1 < args.count else { return }
        var steps = args[i + 1].split(separator: ",").map(String.init)
        func next() {
            guard !steps.isEmpty else { return }
            guard !session.isRunning, !baking else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { next() }; return }
            let step = steps.removeFirst()
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            let rest = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "pixels":
                // What the image holds: its mean colour, and whether it is packed.
                print("[bk] bake-ops pixels: " + (bridge?.capture(
                    "import bpy\nfor im in bpy.data.images:\n    if im.size[0] and im.name.endswith('Bake'):\n        px = im.pixels[:]; n = len(px)//4\n        print(im.name, tuple(im.size), [round(sum(px[i::4])/n, 3) for i in range(4)], im.packed_file is not None)") ?? "nothing"))
            case "new": newImage(Int(rest) ?? 256)
            case "bake": bake()
            case "set":
                let f = rest.split(separator: ":", maxSplits: 2).map(String.init)
                if f.count == 3, let panel = state?.panels.first(where: { $0.id == f[0] }),
                   let row = panel.rows.first(where: { $0.id == f[1] }) { set(panel, row, f[2]) }
            default: break
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                print("[bk] bake-ops \(step): image \(state?.image ?? "-") panels \(state?.panels.map(\.id) ?? []) said \(message)")
                fflush(stdout)
                next()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { next() }
    }
    #endif
}
