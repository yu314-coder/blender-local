import SwiftUI
import UniformTypeIdentifiers

/// A menu entry Blender has that Blender Local does not implement.
///
/// Shown in place, disabled, so the menus have Blender's real shape and it is
/// obvious what exists versus what this app does. Hiding them would make the
/// menus look arbitrarily short; enabling them would be a lie.
struct BUnavailable: View {
    var title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).disabled(true)
    }
}

/// Blender's File menu (`TOPBAR_MT_file`).
/// One row of File ▸ Export, for its dialog.
struct ExportChoice: Identifiable {
    let op: String, ext: String, label: String
    var id: String { ext }
    /// "glTF 2.0" from "glTF 2.0 (.glb/.gltf)".
    var title: String { label.components(separatedBy: " (").first ?? label }
    /// The option's name in that exporter's own panel (Blender 5.2).
    var selectedOnlyLabel: String {
        switch op {
        case "wm.usd_export": return "Selection Only"
        case "wm.obj_export", "wm.ply_export", "wm.stl_export": return "Selected Only"
        default: return "Selected Objects"
        }
    }
}

/// The export dialog: what Blender's file browser asks before an export.
/// The folder is asked next, by the Files picker.
struct ExportDialog: View {
    let choice: ExportChoice
    @State var name: String
    @State private var ending = ""
    @State private var selectedOnly = false
    @FocusState private var naming: Bool
    @Environment(\.dismiss) private var dismiss
    let export: (_ name: String, _ ending: String, _ selectedOnly: Bool) -> Void

    private var shownEnding: String { ending.isEmpty ? (choice.ext == "usd" ? "usdc" : choice.ext) : ending }

    var body: some View {
        NavigationStack {
            Form {
                Section("File Name") {
                    HStack(spacing: 2) {
                        TextField("untitled", text: $name)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .focused($naming)
                        Text("." + shownEnding).foregroundStyle(.secondary)
                    }
                }
                if choice.ext == "usd" {
                    // Blender's exporter writes the kind of USD file the name
                    // ends in. .usdz is the one zipped file Quick Look opens.
                    Section("File Type") {
                        Picker("File Type", selection: Binding(get: { shownEnding }, set: { ending = $0 })) {
                            ForEach(BpySession.usdEndings, id: \.self) { Text("." + $0).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                Section("Include") {
                    Toggle(choice.selectedOnlyLabel, isOn: $selectedOnly)
                }
                Section {
                    Button("Export " + choice.title) { export(name, shownEnding, selectedOnly) }
                        .frame(maxWidth: .infinity)
                } footer: {
                    Text("Next, choose where to save the file.")
                }
            }
            .navigationTitle("Export " + choice.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        // Solid: the 3D View showing through the dialog made it hard to read.
        .presentationBackground(Color(white: 0.11))
        #if DEBUG
        // `-export-dialog-focus`: the name field takes the keyboard 2 s after
        // the dialog shows, as a tap on it does.
        .onAppear {
            guard ProcessInfo.processInfo.arguments.contains("-export-dialog-focus") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { naming = true }
        }
        #endif
    }
}

struct FileMenu: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    @Binding var savedFiles: [URL]
    @State private var choosingFile = false
    /// The Import row picked: Blender's importer for that format, which the
    /// chosen file is held to. Nil for Open.
    @State private var importing: (label: String, op: String, exts: [String], undo: String)?
    @State private var namingSave = false
    @State private var exportDialog: ExportChoice?
    @State private var exportName = "untitled"
    @State private var exportSelectedOnly = false
    @State private var saveName = "Scene"
    @State private var lastSavedURL: URL?
    /// Why a chosen file was not read, shown over the screen: the console,
    /// where `session.note` writes, is out of sight in Layout and on an
    /// iPhone, so a refused file looked like nothing had happened (a 1.2
    /// user's report, November 27).
    @State private var fileProblem: String?
    /// A file sent to the app before Blender could read it.
    @State private var arrivedEarly: URL?
    /// Preferences (`PreferencesSheet`), which the top bar presents: its gear
    /// opens the same sheet.
    @Binding var showPreferences: Bool

    var body: some View {
        Menu {
            Menu("New") {
                Button("General") { newScene() }
                Button("2D Animation") { newScene(appTemplate: "2D_Animation") }
                BUnavailable("Sculpting")
                Button("Storyboarding") { newScene(appTemplate: "Storyboarding") }
                BUnavailable("VFX")
                BUnavailable("Video Editing")
                Divider()
                // Starter scenes of the app's own (StarterTemplate), built
                // with bpy on the iPad: nothing is downloaded.
                Menu("Templates") {
                    ForEach(StarterTemplate.all) { t in
                        Button { newScene(starter: t) } label: { Label(t.title, systemImage: t.symbol) }
                    }
                }
            }
            Button("Open…") { importing = nil; choosingFile = true }
                .disabled(session.isRunning)
            Menu("Open Recent") {
                if savedFiles.isEmpty {
                    Text("No recent files").disabled(true)
                } else {
                    ForEach(savedFiles, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) {
                            session.openDocument(url, scene: scene)
                        }
                    }
                }
            }
            Button("Revert") {
                let url = session.usesRealBlender
                    ? SceneDocument.documentsURL.appendingPathComponent("autosave.blend")
                    : SceneDocument.autosaveURL
                session.openDocument(url, scene: scene)
            }
            BUnavailable("Recover")

            Divider()
            Button("Save") { save() }
            Button("Save As…") { namingSave = true }
            // The system sheets from UIKit: a ShareLink in a menu has nothing
            // to hang its popover from on an iPad (SystemFileSheets.swift).
            if let lastSavedURL {
                Button("Share Saved File…") { SystemFileSheets.share(lastSavedURL) }
                Button("Save a Copy to Files…") { SystemFileSheets.export(lastSavedURL) }
            }

            Divider()
            BUnavailable("Link…")
            BUnavailable("Append…")
            BUnavailable("Data Previews")

            Divider()
            // Blender's Import menu, one row per format the app's importers
            // read, under that menu's labels and in its order.
            Menu("Import") {
                ForEach(BpySession.importFormats, id: \.op) { format in
                    Button(format.label) { importing = format; choosingFile = true }
                }
            }
            .disabled(!session.usesRealBlender || session.isRunning)
            Menu("Export") {
                ForEach(BpySession.exporters, id: \.ext) { exporter in
                    // Each row opens the export dialog, as Blender's opens
                    // its file browser: the name, the kind of USD file, what
                    // to write, then the button that exports.
                    Button(exporter.label) {
                        exportName = lastSavedURL.map { $0.deletingPathExtension().lastPathComponent } ?? "untitled"
                        exportDialog = ExportChoice(op: exporter.op, ext: exporter.ext, label: exporter.label)
                    }
                }
            }.disabled(!session.usesRealBlender || session.isRunning)
            // The scene as a .usdz in Quick Look: in the room on Apple
            // Vision Pro, in AR on an iPad or iPhone. The app's own row;
            // Blender has none.
            Button(SystemFileSheets.spatialPreviewTitle) { viewInSpace() }
                .disabled(!session.usesRealBlender || session.isRunning)

            Divider()
            Menu("External Data") {
                BUnavailable("Automatically Pack Resources")
                Button("Pack Resources") { session.submit("bpy.ops.file.pack_all()", scene: scene) }
                    .disabled(!session.usesRealBlender)
                BUnavailable("Unpack Resources")
                Button("Make Paths Relative") { session.submit("bpy.ops.file.make_paths_relative()", scene: scene) }
                    .disabled(!session.usesRealBlender)
                BUnavailable("Make Paths Absolute")
                BUnavailable("Report Missing Files")
                BUnavailable("Find Missing Files…")
            }
            Menu("Clean Up") {
                BUnavailable("Purge Unused Data…")
                BUnavailable("Manage Unused Data…")
            }

            Divider()
            Menu("Defaults") {
                BUnavailable("Save Startup File")
                Button("Load Factory Settings") { newScene() }
            }

            Divider()
            // Blender keeps Preferences… in its Edit menu, which this top bar
            // does not have.
            Button("Preferences…") { showPreferences = true }
        } label: {
            // The title's own size was the only place to tap: 20 × 14 points,
            // the one way to Save and Open. A finger's 44 now.
            Text("File")
                .padding(.horizontal, 10)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .menuStyle(BlenderMenuStyle())
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let url): receive(url, as: importing)
            case .failure(let error): problem("Open failed: \(error.localizedDescription)")
            }
        }
        // A file sent to the app from Files or another app's share sheet.
        // Opened from Files while the app is not running, the file arrives
        // before Blender has loaded: it is kept and read once Blender is up
        // and the scene the app was closed with is back.
        .onOpenURL { url in
            guard url.isFileURL else { return }
            if bridge == nil || session.isRunning { arrivedEarly = url } else { receive(url, as: nil) }
        }
        .onChange(of: bridge == nil || session.isRunning) { _, busy in
            guard !busy, let url = arrivedEarly else { return }
            arrivedEarly = nil
            DispatchQueue.main.async { receive(url, as: nil) }
        }
        .alert("File", isPresented: Binding(get: { fileProblem != nil }, set: { if !$0 { fileProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(fileProblem ?? "") }
        .alert("Save As", isPresented: $namingSave) {
            TextField("Name", text: $saveName)
            Button("Save") { save(named: saveName) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Save a new copy in the app's Documents folder.") }
        .sheet(item: $exportDialog) { choice in
            ExportDialog(choice: choice, name: exportName) { name, ending, selectedOnly in
                exportName = name
                exportSelectedOnly = selectedOnly
                exportDialog = nil
                // After the dialog has gone: the Files picker cannot come
                // up over a sheet on its way out.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { exportModel(choice.op, ext: ending) }
            }
        }
        #if DEBUG
        // `-export-dialog glb`: the export dialog for that format, for a
        // screenshot.
        .onAppear {
            let args = CommandLine.arguments
            guard let i = args.firstIndex(of: "-export-dialog"), i + 1 < args.count,
                  let e = BpySession.exporters.first(where: { $0.ext == args[i + 1] }) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                exportDialog = ExportChoice(op: e.op, ext: e.ext, label: e.label)
            }
        }
        #endif
    }

    private func problem(_ text: String) {
        session.note(text)
        fileProblem = text
    }

    /// A file chosen in the picker or sent to the app. From an Import row it
    /// is held to that row's format. From Open… (or from outside) a .blend is
    /// opened, and a model file is imported by the importer for its format:
    /// Open… answered a .glb or .obj with a line in the console only.
    private func receive(_ url: URL, as format: (label: String, op: String, exts: [String], undo: String)?) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard !session.isRunning else { problem("A script is running. Try again when it has finished."); return }
        let ext = url.pathExtension.lowercased()
        if let format { importModel(url, as: format); return }
        if ext == "blend" || !session.usesRealBlender { session.openDocument(url, scene: scene); return }
        if let known = BpySession.importFormats.first(where: { $0.exts.contains(ext) }) {
            importModel(url, as: known); return
        }
        let read = BpySession.importFormats.flatMap(\.exts).map { "." + $0 }.joined(separator: ", ")
        problem("\(url.lastPathComponent) is not a file Blender Local reads. It opens .blend files and imports \(read).")
    }

    /// Import runs where the menus run, not on the script thread.
    ///
    /// Blender's own importers — `wm.obj_import` and the rest — poll for a
    /// window, and a script thread has none: sent through `submit`, six of the
    /// seven formats answered "context is incorrect" and nothing arrived. Only
    /// glTF worked, because its importer is a Python add-on that does not ask.
    ///
    /// The row's importer reads the file, and only a file of its format: a
    /// .glb picked from Wavefront (.obj) is refused in words rather than read
    /// by another importer than the row names.
    private func importModel(_ url: URL, as format: (label: String, op: String, exts: [String], undo: String)) {
        let ext = url.pathExtension.lowercased()
        guard format.exts.contains(ext) else {
            problem("\(format.label) reads " + format.exts.map { "." + $0 }.joined(separator: " and ")
                    + " files, and \(url.lastPathComponent) is not one."); return
        }
        guard let bridge else { problem("Import needs Blender."); return }
        let before = scene.objects.count
        // The step is named after the importer, as Blender's undo history
        // names an import (`Import Wavefront OBJ`, ...).
        let outcome = bridge.run(BpySession.importPython(format.op, from: url.path), undo: format.undo,
                                 working: "Importing " + format.label,
                                 inBackground: BpySession.importerRunsOffMainThread(format.op))
        if outcome.succeeded, scene.objects.count > before {
            session.note("Imported \(url.lastPathComponent).")
        } else {
            problem("Import failed: " + (outcome.error ?? "nothing arrived."))
        }
    }

    /// Writes the scene to a temporary .usdz with Blender's USD exporter and
    /// opens it in Quick Look.
    private func viewInSpace() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("view-in-space", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stem = lastSavedURL.map { $0.deletingPathExtension().lastPathComponent } ?? "Scene"
        guard let url = session.exportModel("wm.usd_export", ext: "usdz", name: stem, in: folder) else {
            session.note("\(SystemFileSheets.spatialPreviewTitle) could not write the scene as USDZ. See the console for the Blender error.")
            return
        }
        SystemFileSheets.preview(url)
    }

    private func exportModel(_ op: String, ext: String) {
        // No folders in a name, and Blender's "untitled" for an empty one.
        let typed = exportName.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let stem = typed.isEmpty ? "untitled" : typed
        guard let url = session.exportModel(op, ext: ext, name: stem, selectedOnly: exportSelectedOnly) else {
            // VRM's usual refusal is a scene with no VRM data to write.
            session.note(op == BpySession.vrmExport
                ? "VRM export failed. It writes a model that was imported from a .vrm file: import one, edit it, then export. See the console for the error."
                : "Export failed. See the console for the Blender error."); return
        }
        lastSavedURL = url
        // Where to put it, asked at once, as Blender's export asks for a path.
        SystemFileSheets.export(url)
        session.note("Exported \(url.lastPathComponent). Choose where to save it; it is also kept in the app's folder in Files.")
    }

    /// File > New: Blender's startup scene, in the app's own screen.
    ///
    /// `read_homefile` has to run on the main thread. Loading a file takes
    /// Blender's screen down first — `ED_screen_exit` for every window, whatever
    /// `load_ui` says — and that reads the window from the context, which
    /// Blender gives out on the main thread only. From a script on the script
    /// thread it read NULL, and the app crashed in
    /// `WM_event_modal_handler_region_replace` (reports
    /// BlenderLocal-2026-09-22-100656 and -100743). File > New was never on that
    /// thread: `session.submit`, which it used before, evaluates on its caller,
    /// and `bridge.run` does too. A script that loads a file is moved to the
    /// main thread by `ScriptThread.needsMainThread`, and refused off it by
    /// `_blenderkit_context.guard_file_reads`.
    ///
    /// `load_ui=False` keeps the app's screen rather than the startup file's,
    /// as File > Open does: Knife Project, sculpting and hiding borrow that
    /// screen's 3D View, and a file's own screen may have none. Measured in
    /// desktop Blender 5.2.1 with the app's context (undo stack, gpu.init, a
    /// view override): it resets to Cube, Light and Camera, leaves Edit Mode,
    /// keeps the screen, and an undo push and a view override both work
    /// straight after, twice in a row.
    ///
    /// No undo label: loading a file ends Blender's undo history, and
    /// `_blenderkit_undo` saves the scene being replaced first (its load_pre
    /// handler), so the step before New can still be returned to.
    private func newScene() {
        guard let bridge, !session.isRunning else { return }
        // Priced as a script's load: the startup file is one the app never
        // writes and a script can (`Bpy.pricedLoad`).
        bridge.run(Bpy.newScene)
    }

    private func newScene(appTemplate: String) {
        guard let bridge, !session.isRunning else { return }
        bridge.run(Bpy.newScene(appTemplate: appTemplate))
        NotificationCenter.default.post(name: StarterTemplate.didLoad, object: nil)
    }

    private func newScene(starter: StarterTemplate) {
        guard let bridge, !session.isRunning, let url = starter.url else { return }
        bridge.run(Bpy.starterScene(script: url))
        NotificationCenter.default.post(name: StarterTemplate.didLoad, object: nil)
    }

    /// Blender prompts for a path; without a document browser this picks the
    /// next free numbered name in Documents.
    private func save(named name: String? = nil) {
        guard !session.isRunning else { return }
        let ext = session.usesRealBlender ? "blend" : SceneDocument.fileExtension
        let existing = Set(SceneDocument.listSaved().map(\.lastPathComponent))
        let base = (name ?? "Scene").components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_" )).inverted).joined()
        let safeName = base.isEmpty ? "Scene" : base
        var candidate = safeName + "." + ext
        var n = 2
        while existing.contains(candidate) { candidate = "\(safeName) \(n).\(ext)"; n += 1 }
        let url = SceneDocument.documentsURL.appendingPathComponent(candidate)
        session.saveDocument(url, scene: scene)
        savedFiles = SceneDocument.listSaved()
        if FileManager.default.fileExists(atPath: url.path) { lastSavedURL = url }
    }
}

/// Blender's Edit menu (`TOPBAR_MT_edit`).
struct EditMenu: View {
    var scene: BKScene
    var session: BpySession
    var undo: UndoStack

    var body: some View {
        Menu("Edit") {
            Button(undo.undoName.map { "Undo \($0)" } ?? "Undo") { session.performUndo() }
                .disabled(session.isRunning || session.gestureHold != nil
                          || (session.usesRealBlender ? !session.backendCanUndo : !undo.canUndo))
            Button(undo.redoName.map { "Redo \($0)" } ?? "Redo") { session.performRedo() }
                .disabled(session.isRunning || session.gestureHold != nil
                          || (session.usesRealBlender ? !session.backendCanRedo : !undo.canRedo))
            BUnavailable("Undo History")

            Divider()
            BUnavailable("Adjust Last Operation…")
            BUnavailable("Repeat Last")
            BUnavailable("Repeat History…")

            Divider()
            BUnavailable("Menu Search…")
            BUnavailable("Operator Search…")

            Divider()
            BUnavailable("Rename Active Item…")
            BUnavailable("Batch Rename…")

            Divider()
            BUnavailable("Lock Object Modes")

            Divider()
            BUnavailable("Preferences…")
        }
        .menuStyle(BlenderMenuStyle())
    }
}

/// Blender's Render menu (`TOPBAR_MT_render`, 5.2.1): Render Image, Render
/// Animation, View Render and View Animation, each opening the Render panel
/// for its row (`RenderPanelAction`), as F12, Ctrl+F12, F11 and Ctrl+F11 do.
/// It was drawn nowhere until November 9, with Render Image its only row.
struct RenderMenu: View {
    var session: BpySession

    var body: some View {
        Menu {
            Button { RenderPanelAction.renderImage.post() } label: {
                Label("Render Image", systemImage: "camera.aperture")
            }
            .disabled(session.isRunning)
            Button { RenderPanelAction.renderAnimation.post() } label: {
                Label("Render Animation", systemImage: "film")
            }
            .disabled(session.isRunning || !session.usesRealBlender)
            Divider()
            BUnavailable("Render Audio…")
            Divider()
            Button("View Render") { RenderPanelAction.viewRender.post() }
            Button("View Animation") { RenderPanelAction.viewAnimation.post() }
                .disabled(!session.usesRealBlender)
        } label: {
            Text("Render")
                .padding(.horizontal, 10)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .menuStyle(BlenderMenuStyle())
    }
}

/// Blender's Window menu (`TOPBAR_MT_window`).
struct WindowMenu: View {
    @Binding var showStatusBar: Bool
    @Binding var workspace: Workspace

    var body: some View {
        Menu("Window") {
            // Blender's own documentation says the Python API should be
            // called from the main thread. Exactly one thread ever touches it
            // here, which is a different thing — but Blender's GPU code does
            // assert which thread it is on, so a script that renders is the
            // case that might disagree. Turning this off puts scripts back on
            // the main thread, at the cost of the interface freezing while
            // they run.
            Toggle("Run Scripts Off the Main Thread", isOn: Binding(
                get: { BpySession.runsOffMainThread },
                set: { BpySession.runsOffMainThread = $0 }))
            BUnavailable("New Window")
            BUnavailable("New Main Window")
            Divider()
            BUnavailable("Toggle Window Fullscreen")
            Divider()
            Button("Next Workspace") { cycle(1) }
            Button("Previous Workspace") { cycle(-1) }
            Divider()
            Toggle("Show Status Bar", isOn: $showStatusBar)
            Divider()
            BUnavailable("Save Screenshot…")
            BUnavailable("Toggle System Console")
        }
        .menuStyle(BlenderMenuStyle())
    }

    private func cycle(_ step: Int) {
        let all = Workspace.allCases
        guard let i = all.firstIndex(of: workspace) else { return }
        workspace = all[(i + step + all.count) % all.count]
    }
}

/// Blender's Help menu (`TOPBAR_MT_help`). Blender's entries open its web
/// pages, which Blender Local does not, so they are listed and disabled.
/// Report a Bug is the exception: it opens this app's GitHub issues, and Send
/// Feedback (the app's own) emails the developer (Feedback.swift).
struct HelpMenu: View {
    var session: BpySession

    var body: some View {
        Menu("Help") {
            BUnavailable("Manual")
            BUnavailable("Support")
            BUnavailable("User Communities")
            BUnavailable("Developer Community")
            BUnavailable("Python API Reference")
            Divider()
            FeedbackMenuItems()
            Divider()
            Button("Save System Info") {
                session.submit(
                    "import sys, platform\n"
                    + "print('Python', sys.version)\n"
                    + "print('Platform', platform.platform())\n"
                    + "import bpy; print('bpy', getattr(bpy.app, 'version_string', 'shim'))",
                    scene: BKScene(startupFile: false))
            }
            Divider()
            Text("Blender's help pages are on the web; Blender Local works offline")
                .disabled(true)
        }
        .menuStyle(BlenderMenuStyle())
    }
}


/// File ▸ New ▸ Templates: starter scenes, each a bpy script in the bundle's
/// python/templates (Resources/python/templates in the repository).
struct StarterTemplate: Identifiable {
    let id: String        // the script's file name, without .py
    let title: String
    let symbol: String

    /// Posted after a template loads: the 3D View looks through its camera,
    /// so the scene opens framed the way it was made.
    static let didLoad = Notification.Name("BlenderLocal.starterTemplateDidLoad")

    var url: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("python/templates/\(id).py")
    }

    static let all: [StarterTemplate] = [
        StarterTemplate(id: "Classroom", title: "Classroom", symbol: "graduationcap"),
        StarterTemplate(id: "Studio_Showcase", title: "Studio Showcase", symbol: "camera.aperture"),
        StarterTemplate(id: "Bouncing_Ball", title: "Bouncing Ball (Animation)", symbol: "circle.circle"),
        StarterTemplate(id: "Low_Poly_Landscape", title: "Low-Poly Landscape", symbol: "mountain.2"),
        StarterTemplate(id: "Product_Turntable", title: "Product Turntable (Animation)", symbol: "arrow.triangle.2.circlepath"),
    ]
}
