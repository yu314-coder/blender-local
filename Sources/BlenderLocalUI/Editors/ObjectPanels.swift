import SwiftUI

/// What `_blenderkit_objpanels.state` says of the active object.
struct ObjectPanelsState: Decodable {
    struct Member: Decodable, Identifiable {
        let kind: String, name: String
        let include: Bool
        var id: String { kind + "/" + name }
    }
    struct Linking: Decodable, Identifiable {
        let id: String, title: String
        let collection: String?
        let members: [Member]
    }
    let panels: [PhysicsState.Panel]
    let linking: [Linking]
    /// Viewport Display, for the kinds whose rows the app draws.
    let display: PhysicsState.Panel?
    let collections: [String]
}

/// Object Properties ▸ Motion Paths, Light Linking, Shadow Linking and
/// Viewport Display, each row Blender's own setting, read back after every
/// command.
struct ObjectPanels: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var object: BKObject

    @State private var state: ObjectPanelsState?
    @State private var message = ""

    /// The words `_blenderkit_objpanels` answers with, listed for the
    /// translations: scripts/l10n/extract.py reads this folder, not Python.
    static let words = [
        "Paths Type", "Around Frame", "In Range", "Calculation Range", "All Keys", "Selected Keys", "Scene Frame Range",
        "Manual Range", "Frame Range Before", "After", "Frame Range Start", "End", "Step", "Bake to active Camera",
        "Update Path", "Clear Object Paths", "Calculate...", "Update All Paths", "Nothing to show yet...",
        "Display", "Frame Numbers", "Keyframes", "Keyframe Numbers", "Path", "Lines", "Thickness", "Custom Colors", "Before",
        "Light Linking", "Shadow Linking", "Cached Range %@ to %@", "In Front", "Color",
    ]

    /// `-object-panels linking`: only the two linking panels.
    private static let linkingOnly = ProcessInfo.processInfo.arguments.contains("linking")

    /// `-object-panels` was given: the panels open, for a screenshot.
    private static let open: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-object-panels")
        #else
        return false
        #endif
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !message.isEmpty {
                Text(message).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.error)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.vertical, 4)
            }
            if let state {
                BPanel("Motion Paths", open: Self.open && !Self.linkingOnly) {
                    ForEach(state.panels) { panel in
                        if panel.sub {
                            Text(Translation.iface(panel.title)).font(BTheme.Font.ui(13, weight: .medium))
                                .foregroundStyle(BTheme.text).padding(.top, 6)
                        }
                        ForEach(panel.rows) { row in
                            DataAPIRow(property: row, json: row.value, commit: { set(panel, row, $0) },
                                       dataPath: panel.path, showsIdentifier: false)
                        }
                        if let note = panel.note {
                            Text(Translation.iface(note)).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.textDim)
                        }
                        ForEach(panel.buttons) { button in
                            wide(Translation.iface(button.label)) {
                                run("button(\(Bpy.quote(object.name)), \(Bpy.quote(button.id)))",
                                    undo: Self.undoNames[button.id] ?? button.label)
                            }
                        }
                    }
                }
                ForEach(state.linking) { side in
                    BPanel(side.title, open: Self.open) { linking(side, state) }
                }
                if let display = state.display {
                    BPanel("Viewport Display", open: Self.open) {
                        ForEach(display.rows) { row in
                            DataAPIRow(property: row, json: row.value, commit: { set(display, row, $0) },
                                       dataPath: display.path, showsIdentifier: false)
                        }
                    }
                }
            }
        }
        .task(id: "\(object.name)|\(bridge == nil)|\(session.backendRevision)") { await read() }
    }

    /// The operators' own names, which Blender's history shows.
    private static let undoNames = ["calculate": "Calculate Object Motion Paths", "update": "Update Object Paths",
                                    "clear": "Clear Object Paths", "update_all": "Update All Object Paths"]

    @ViewBuilder
    private func linking(_ side: ObjectPanelsState.Linking, _ state: ObjectPanelsState) -> some View {
        let head = "\(Bpy.quote(object.name)), \(Bpy.quote(side.id))"
        HStack {
            Menu {
                Button("New") { run("link_new(\(head))", undo: "New Light Linking Collection") }
                if side.collection != nil {
                    Button("Unlink") { run("link_collection(\(head), None)", undo: side.title) }
                }
                Divider()
                ForEach(state.collections, id: \.self) { name in
                    Button { run("link_collection(\(head), \(Bpy.quote(name)))", undo: side.title) } label: { Text(verbatim: name) }
                }
            } label: {
                SettingValueLabel(name: side.collection ?? Translation.iface("None"))
            }
            Spacer(minLength: 0)
            // The app's own: Blender adds what is selected beside the active
            // object, and a list is quicker than selecting them by touch.
            Menu {
                let there = Set(side.members.filter { $0.kind == "object" }.map(\.name))
                ForEach(scene.objects.filter { $0.id != object.id && !there.contains($0.name)
                                               && !["LIGHT", "CAMERA", "EMPTY", "ARMATURE"].contains($0.blenderType) }) { other in
                    Button { run("link_add(\(head), [\(Bpy.quote(other.name))])", undo: Self.linkName(side.id)) } label: {
                        Text(verbatim: other.name)
                    }
                }
            } label: {
                Image(systemName: "plus").foregroundStyle(BTheme.text).frame(width: 44, height: BTheme.Metric.touchField)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Add")
        }
        .disabled(session.isRunning)
        ForEach(side.members) { member in
            HStack(spacing: 4) {
                Button {
                    run("link_state(\(head), \(Bpy.quote(member.kind)), \(Bpy.quote(member.name)), \(member.include ? "False" : "True"))",
                        undo: "Link State")
                } label: {
                    Image(systemName: member.include ? "checkmark.square.fill" : "square")
                        .foregroundStyle(BTheme.text).frame(width: 36, height: BTheme.Metric.touchField).contentShape(Rectangle())
                }
                .accessibilityLabel(member.include ? "Include" : "Exclude")
                Image(systemName: member.kind == "object" ? "cube" : "square.stack.3d.up").foregroundStyle(BTheme.textDim)
                Text(verbatim: member.name).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.text).lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    run("link_remove(\(head), \(Bpy.quote(member.kind)), \(Bpy.quote(member.name)))",
                        undo: "Remove From Light Linking Collection")
                } label: {
                    Image(systemName: "minus").foregroundStyle(BTheme.textDim)
                        .frame(width: 44, height: BTheme.Metric.touchField).contentShape(Rectangle())
                }
                .accessibilityLabel("Remove")
            }
            .buttonStyle(.plain)
            .disabled(session.isRunning)
        }
    }

    private static func linkName(_ side: String) -> String {
        side == "light" ? "Link Receivers to Emitter" : "Link Blockers to Emitter"
    }

    private func wide(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.text)
                .frame(maxWidth: .infinity).frame(height: BTheme.Metric.rowHeight)
                .background(BTheme.widget)
                .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
        }
        .buttonStyle(.plain)
        .disabled(session.isRunning)
    }

    private func run(_ call: String, undo: String) {
        guard let bridge, !session.isRunning else { return }
        let outcome = bridge.run("import _blenderkit_objpanels as _bk_op\n_bk_op." + call, undo: undo)
        message = outcome.succeeded ? "" : (outcome.error ?? "")
        refresh()
    }

    private func set(_ panel: PhysicsState.Panel, _ row: BlenderRNAInfo.Property, _ json: String) {
        guard let bridge, !session.isRunning, RNAJSON.decode(json) != nil || json == "null" else { return }
        let outcome = bridge.run(BlenderDataBrowser.setCommand(path: panel.path, property: row.id, json: json), undo: row.name)
        message = outcome.succeeded ? "" : (outcome.error ?? "")
        refresh()
    }

    private func read() async {
        for _ in 0..<40 {
            if !session.isRunning { break }
            try? await Task.sleep(nanoseconds: 150_000_000)
            if Task.isCancelled { return }
        }
        refresh()
    }

    private func refresh() {
        guard session.usesRealBlender else { return }
        state = LibraryFiles.decode(ObjectPanelsState.self, from: bridge?.capture(
            "import _blenderkit_objpanels as _bk_op, json; print(json.dumps(_bk_op.state(\(Bpy.quote(object.name)))))"))
    }
}
