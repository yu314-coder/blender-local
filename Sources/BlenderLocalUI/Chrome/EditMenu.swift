import SwiftUI

/// Blender's Edit menu (`TOPBAR_MT_edit`), between File and Render in the top
/// bar. A bar too narrow for a third menu (an iPhone held upright) has the
/// same rows as File ▸ Edit. What a row opens is presented by the top bar
/// (`EditMenuSheets`): a menu inside a menu cannot present anything.
struct EditMenuRows: View {
    var scene: BKScene
    var session: BpySession
    var undo: UndoStack
    var bridge: BpyBridge?
    @Binding var showSearch: Bool
    @Binding var showPreferences: Bool
    @Binding var renaming: Bool
    @Binding var batchRenaming: Bool
    /// The Adjust Last Operation panel over the 3D View, open or folded.
    @AppStorage("bl_redo_expanded") private var redoExpanded = false

    private var held: Bool { session.isRunning || session.gestureHold != nil }

    var body: some View {
        Button("Undo") { session.performUndo() }
            .disabled(held || (session.usesRealBlender ? !session.backendCanUndo : !undo.canUndo))
        Button("Redo") { session.performRedo() }
            .disabled(held || (session.usesRealBlender ? !session.backendCanRedo : !undo.canRedo))
        // Blender's own history, the newest step first, the one the scene
        // stands at marked.
        Menu("Undo History") {
            let history = session.backendHistory
            ForEach(Array(history.labels.enumerated().reversed()), id: \.offset) { index, label in
                Button { session.jumpInHistory(to: index) } label: {
                    if index == history.index { Label(label, systemImage: "checkmark") } else { Text(verbatim: Translation.iface(label)) }
                }
                .disabled(index == history.index)
            }
        }
        .disabled(held || !session.usesRealBlender || session.backendHistory.labels.count < 2)

        Divider()
        Button("Adjust Last Operation…") { redoExpanded = true }
            .disabled(held || bridge?.repeatable == nil)
        Button("Repeat Last") { if let op = bridge?.repeatable { bridge?.perform(op) } }
            .disabled(held || bridge?.repeatable == nil)

        Divider()
        Button("Operator Search…") { showSearch = true }

        Divider()
        Button("Rename Active Item…") { renaming = true }
            .disabled(held || scene.active == nil)
        Button("Batch Rename…") { batchRenaming = true }
            .disabled(held || !session.usesRealBlender || bridge == nil)

        Divider()
        Button("Preferences…") { showPreferences = true }
    }
}

/// What the Edit menu's rows open: the rename field and Batch Rename.
struct EditMenuSheets: ViewModifier {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    @Binding var renaming: Bool
    @Binding var batchRenaming: Bool
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: renaming) { _, now in if now { name = scene.active?.name ?? "" } }
            .alert("Rename Active Object", isPresented: $renaming) {
                TextField("Name", text: $name).autocorrectionDisabled()
                Button("Rename") {
                    if let old = scene.active?.name, !name.isEmpty, name != old {
                        bridge?.run(Bpy.rename(old, to: name), undo: "Rename")
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $batchRenaming) { BatchRenameSheet(session: session, bridge: bridge) }
            #if DEBUG
            // `-edit-menu batch|rename|jump:<step>|repeat`: a row, 6 s after launch.
            .task(id: bridge == nil) {
                let args = ProcessInfo.processInfo.arguments
                guard bridge != nil, let i = args.firstIndex(of: "-edit-menu"), i + 1 < args.count else { return }
                try? await Task.sleep(nanoseconds: 9_000_000_000)
                for step in args[i + 1].split(separator: ",").map(String.init) {
                    switch step {
                    case "batch": batchRenaming = true
                    case "rename": renaming = true
                    case "repeat": if let op = bridge?.repeatable { bridge?.perform(op) }
                    default:
                        if step.hasPrefix("jump:"), let n = Int(step.dropFirst(5)) { session.jumpInHistory(to: n) }
                    }
                    let h = session.backendHistory
                    print("[bk] edit-menu \(step): \(h.labels) at \(h.index); \(scene.objects.map(\.name))"); fflush(stdout)
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            #endif
    }
}

/// Blender's Batch Rename (`wm.batch_rename`): what to rename, and the steps
/// each name goes through. The rules are Blender's (`_blenderkit_rename`).
struct BatchRenameSheet: View {
    var session: BpySession
    var bridge: BpyBridge?
    @Environment(\.dismiss) private var dismiss

    struct Step: Identifiable, Equatable {
        let id = UUID()
        var type = "REPLACE"
        var find = "", replace = ""
        var matchCase = false, regexFind = false, regexReplace = false
        var method = "NEW", name = ""
        var characters: Set<String> = [], part: Set<String> = []
        var letters = "UPPER"

        var row: [String: Any] {
            switch type {
            case "SET": return ["type": type, "set_name": name, "set_method": method]
            case "STRIP": return ["type": type, "strip_chars": characters.sorted(), "strip_part": part.sorted()]
            case "CASE": return ["type": type, "case_method": letters]
            default: return ["type": type, "replace_src": find, "replace_dst": replace, "replace_match_case": matchCase,
                             "use_replace_regex_src": regexFind, "use_replace_regex_dst": regexReplace]
            }
        }
    }

    struct Preview: Decodable, Equatable {
        var count = 0, label = "", changing = 0
        var names: [[String]] = []
        var error = ""
    }

    static let types: [(String, String)] = [
        ("OBJECT", "Objects"), ("COLLECTION", "Collections"), ("MATERIAL", "Materials"), ("MESH", "Meshes"),
        ("CURVE", "Curves"), ("META", "Metaballs"), ("VOLUME", "Volumes"), ("GREASEPENCIL", "Grease Pencils"),
        ("ARMATURE", "Armatures"), ("LATTICE", "Lattices"), ("LIGHT", "Lights"), ("LIGHT_PROBE", "Light Probes"),
        ("CAMERA", "Cameras"), ("SPEAKER", "Speakers"), ("BONE", "Bones"), ("ACTION_CLIP", "Action Clips"),
        ("SCENE", "Scenes"), ("BRUSH", "Brushes"),
    ]

    @State private var type = "OBJECT"
    @State private var source = "SELECT"
    @State private var steps = [Step()]
    @State private var preview = Preview()
    @State private var problem = ""

    /// The call's arguments, and what the preview is read again for.
    private var arguments: String {
        "\(Bpy.quote(type)), \(Bpy.quote(source)), json.loads(\(Bpy.quote(LibraryFiles.json(steps.map(\.row)))))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Source", selection: $source) {
                        Text("Selected").tag("SELECT")
                        Text("All").tag("ALL")
                    }
                    .pickerStyle(.segmented)
                    Picker("Type", selection: $type) {
                        ForEach(Self.types, id: \.0) { Text($0.1).tag($0.0) }
                    }
                }
                ForEach($steps) { $step in
                    Section { fields($step) }
                }
                Section {
                    Button("Add") { steps.append(Step()) }
                }
                Section {
                    if !problem.isEmpty || !preview.error.isEmpty {
                        Text(verbatim: problem.isEmpty ? preview.error : problem).foregroundStyle(BTheme.error)
                    }
                    ForEach(preview.names, id: \.self) { pair in
                        if pair.count == 2 {
                            HStack {
                                Text(verbatim: pair[0]).foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: pair[1])
                            }
                        }
                    }
                } header: {
                    Text(verbatim: "\(preview.changing) / \(preview.count) \(Translation.iface(preview.label))")
                }
            }
            .navigationTitle("Batch Rename")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Rename") { run() }.disabled(preview.changing == 0 || session.isRunning)
                }
            }
        }
        .presentationBackground(BTheme.properties)
        .task {
            if let kind = bridge?.capture("import _blenderkit_rename as _bk_r; print(_bk_r.default_type())"),
               Self.types.contains(where: { $0.0 == kind }) { type = kind }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-batch-demo") {
                source = "ALL"; steps = [Step()]; steps[0].type = "SET"; steps[0].method = "PREFIX"; steps[0].name = "set_"
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if ProcessInfo.processInfo.arguments.contains("-batch-run") { run() }
            }
            #endif
        }
        // A pause in the typing, then Blender is asked.
        .task(id: arguments) {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            problem = ""
            preview = LibraryFiles.decode(Preview.self, from: bridge?.capture(
                "import _blenderkit_rename as _bk_r, json; print(json.dumps(_bk_r.preview(\(arguments))))")) ?? Preview()
        }
    }

    @ViewBuilder
    private func fields(_ step: Binding<Step>) -> some View {
        Picker("Type", selection: step.type) {
            Text("Find/Replace").tag("REPLACE")
            Text("Set Name").tag("SET")
            Text("Strip Characters").tag("STRIP")
            Text("Change Case").tag("CASE")
        }
        switch step.wrappedValue.type {
        case "SET":
            Picker("Method", selection: step.method) {
                Text("New").tag("NEW")
                Text("Prefix").tag("PREFIX")
                Text("Suffix").tag("SUFFIX")
            }
            .pickerStyle(.segmented)
            plain("Name", step.name)
        case "STRIP":
            flag("Spaces", "SPACE", step.characters)
            flag("Digits", "DIGIT", step.characters)
            flag("Punctuation", "PUNCT", step.characters)
            flag("Start", "START", step.part)
            flag("End", "END", step.part)
        case "CASE":
            Picker("Convert To", selection: step.letters) {
                Text("Upper Case").tag("UPPER")
                Text("Lower Case").tag("LOWER")
                Text("Title Case").tag("TITLE")
            }
        default:
            plain("Find", step.find)
            Toggle("Regular Expression Find", isOn: step.regexFind)
            plain("Replace", step.replace)
            if step.wrappedValue.regexFind {
                Toggle("Regular Expression Replace", isOn: step.regexReplace)
            }
            Toggle("Case Sensitive", isOn: step.matchCase)
        }
        if steps.count > 1 {
            Button("Remove", role: .destructive) { steps.removeAll { $0.id == step.wrappedValue.id } }
        }
    }

    private func plain(_ label: String, _ text: Binding<String>) -> some View {
        TextField(label, text: text).autocorrectionDisabled().textInputAutocapitalization(.never)
    }

    private func flag(_ label: String, _ id: String, _ set: Binding<Set<String>>) -> some View {
        Toggle(label, isOn: Binding(get: { set.wrappedValue.contains(id) },
                                    set: { if $0 { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) } }))
    }

    private func run() {
        guard let bridge else { return }
        let outcome = bridge.run("import _blenderkit_rename as _bk_r, json\n_bk_r.run(\(arguments))", undo: "Batch Rename")
        if outcome.succeeded { dismiss() } else { problem = outcome.error ?? "" }
    }
}

/// File ▸ Clean Up: the data-blocks nothing uses. Purge Unused Data's three
/// switches and Delete, over the list Manage Unused Data shows, where each can
/// be deleted or kept (Fake User).
struct UnusedDataSheet: View {
    var session: BpySession
    var bridge: BpyBridge?
    @Environment(\.dismiss) private var dismiss

    struct Block: Decodable, Identifiable, Equatable {
        let kind: String, type: String, name: String
        let linked: Bool
        var id: String { "\(kind)/\(name)/\(linked)" }
    }
    struct State_: Decodable { let total: Int; let unused: [Block] }

    @State private var state: State_?
    // Blender's defaults for `outliner.orphans_purge`.
    @State private var local = true
    @State private var linked = true
    @State private var recursive = false
    @State private var message = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Local Data-blocks", isOn: $local)
                    Toggle("Linked Data-blocks", isOn: $linked)
                    Toggle("Recursive Delete", isOn: $recursive)
                    Button("Purge Unused Data", role: .destructive) { purge() }
                        .disabled(session.isRunning || (state?.unused.isEmpty ?? true) || !(local || linked))
                } footer: {
                    if !message.isEmpty { Text(message) }
                }
                Section("Unused Data") {
                    if let state {
                        if state.unused.isEmpty { Text("Nothing in this file is unused.").foregroundStyle(.secondary) }
                        ForEach(state.unused) { block in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(verbatim: block.name)
                                    Text(Translation.iface(block.type)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !block.linked {
                                    Button("Fake User", systemImage: "shield") { one("keep_unused", block, undo: "Toggle Fake User") }
                                        .help("Saves this data-block even if it has no users")
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        one("delete_unused", block, undo: "Delete Data-Block")
                                    }
                                }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        }
                    } else {
                        ProgressView()
                    }
                }
            }
            .navigationTitle("Unused Data")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationBackground(BTheme.properties)
        .task {
            read()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-purge-run") {
                try? await Task.sleep(nanoseconds: 1_500_000_000); purge()
                print("[bk] purge: \(message); left \(state?.unused.map(\.name) ?? [])"); fflush(stdout)
            }
            #endif
        }
    }

    private func read() {
        state = LibraryFiles.decode(State_.self, from: bridge?.capture(
            "import _blenderkit_files as _bk_f, json; print(json.dumps(_bk_f.unused_state()))"))
    }

    private func purge() {
        guard let bridge else { return }
        func py(_ b: Bool) -> String { b ? "True" : "False" }
        let before = state?.total ?? 0
        let outcome = bridge.run("import _blenderkit_files as _bk_f\n_bk_f.purge(\(py(local)), \(py(linked)), \(py(recursive)))",
                                 undo: "Purge All")
        read()
        message = outcome.succeeded ? "Deleted \(max(before - (state?.total ?? before), 0)) data-block(s)" : (outcome.error ?? "")
    }

    private func one(_ function: String, _ block: Block, undo: String) {
        let outcome = bridge?.run("import _blenderkit_files as _bk_f\n_bk_f.\(function)(\(Bpy.quote(block.kind)), \(Bpy.quote(block.name)))",
                                  undo: undo)
        message = outcome?.error ?? ""
        read()
    }
}
