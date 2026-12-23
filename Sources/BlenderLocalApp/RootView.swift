import SwiftUI
import FileProvider

/// The application shell: Blender's topbar, the current workspace, and the
/// status bar. The scene and the interpreter session are owned here so both
/// workspaces act on the same state — switching tabs never loses work.
struct RootView: View {
    @State private var scene = BKScene()
    @State private var session = BpySession(runtime: RootView.makeRuntime())
    @State private var camera = ViewportCamera()
    @State private var undo = UndoStack()
    /// Every interface action goes through here as Python. See BpyBridge:
    /// bpy owns the scene, and BKScene is the display cache it fills.
    @State private var bridge: BpyBridge?
    /// False until Blender and the recovery file are loaded (`finishLaunch`).
    @State private var launched = false
    @State private var launchBegun = false
    @State private var frames: FrameCounter?
    /// Keeps the scene on disk as the work happens. See `Autosave` for why the
    /// scene-phase hook on its own was not enough.
    @State private var autosave = Autosave(url: SceneDocument.autosaveURL)
    @State private var catalogue = OperatorCatalogue()
    @State private var showSearch = false
    @State private var showStatusBar = false
    #if DEBUG
    /// `-data-api-browse <path>`: the Data API browser opened on a bpy path,
    /// 4 s in, in a sheet as wide as the editors' dock — for a look at it
    /// without a tap.
    @State private var debugBrowsePath: String?
    #endif
    @State private var workspace: Workspace = RootView.initialWorkspace
    @Environment(\.scenePhase) private var scenePhase

    /// Debug builds accept `-workspace Scripting` so a given tab can be brought
    /// up directly for screenshot verification, which the simulator's
    /// command-line tooling cannot do by tapping.
    static var initialWorkspace: Workspace {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-workspace"), i + 1 < args.count,
           let ws = Workspace(rawValue: args[i + 1]) {
            return ws
        }
        #endif
        return .layout
    }

    /// Debug builds accept `-eval64 <base64>` and run it once at launch, which
    /// is how the interpreter gets exercised end-to-end from the command line.
    /// Base64 so newlines and quotes survive the argument list intact.
    private func runLaunchScriptIfRequested() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let source = ScriptDocument.launchSource else { return }
        // The editor shows it too, in memory (`ScriptDocument.restored`); the
        // reader's draft on disk is never written with it.

        // Wait for the first frame before running.
        //
        // Pressing Run happens in an app that is already on screen; running at
        // launch happens in one that has not drawn yet. The difference matters
        // for anything that redraws *during* a run — live console output could
        // not be photographed at all here, because there was no laid-out UI to
        // redraw. A short delay makes the hook a fair stand-in for the button.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            runLaunchScript(source, args: args)
        }
        #endif
    }

    /// Debug builds accept `-add <kind>` and `-adjust <key>=<value>` so the
    /// redo panel can be photographed from the command line.
    ///
    /// It goes through `perform` and `readjust` — the same two calls the Add
    /// menu and the panel's own sliders make. A hook that built the panel's
    /// state directly would photograph the panel without testing anything that
    /// puts it there, which is the failure mode the last three of these
    /// harnesses had.
    private func runLaunchOperatorIfRequested() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        // `-template <id>` / `-app-template <name>`: File ▸ New ▸ Templates or
        // Blender's application template, through the call the menu makes.
        if let t = args.firstIndex(of: "-template"), t + 1 < args.count,
           let starter = StarterTemplate.all.first(where: { $0.id == args[t + 1] }), let url = starter.url {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let outcome = bridge?.run(Bpy.starterScene(script: url))
                NotificationCenter.default.post(name: StarterTemplate.didLoad, object: nil)
                print("[bk] template \(starter.id): succeeded=\(outcome?.succeeded ?? false) "
                      + "objects=\(scene.objects.count) error=\(outcome?.error ?? "none")")
                fflush(stdout)
            }
            return
        }
        if let t = args.firstIndex(of: "-app-template"), t + 1 < args.count {
            let name = args[t + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let outcome = bridge?.run(Bpy.newScene(appTemplate: name))
                NotificationCenter.default.post(name: StarterTemplate.didLoad, object: nil)
                print("[bk] app-template \(name): succeeded=\(outcome?.succeeded ?? false) "
                      + "objects=\(scene.objects.count) error=\(outcome?.error ?? "none")")
                fflush(stdout)
            }
            return
        }
        // `-mesh <name>` performs a mesh operator through the same call the
        // menu makes, which is the only way to exercise that path without a
        // menu to tap.
        if let m = args.firstIndex(of: "-mesh"), m + 1 < args.count,
           let op = LastOperator.Mesh(rawValue: args[m + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let before = scene.active?.mesh.vertices.count ?? 0
                let outcome = bridge?.perform(LastOperator.mesh(op, spinningAround: scene.active?.location, symmetry: scene.active?.symmetry))
                let after = scene.active?.mesh.vertices.count ?? 0
                print("[bk] \(op.rawValue): succeeded=\(outcome?.succeeded ?? false) "
                      + "verts \(before) -> \(after) "
                      + "adjustable=\(bridge?.adjustable?.name ?? "no") "
                      + "error=\(outcome?.error ?? "none")")
                fflush(stdout)
            }
            return
        }
        // `-export <ext|all>` runs File ▸ Export's exporters the way the menu
        // runs them — on the main thread, where Blender has the window its
        // exporters poll for. A script thread does not, which is why the same
        // call from the console answers "context is incorrect".
        #if DEBUG
        // `-blend-roundtrip`: File ▸ Save As's call writes the scene to a
        // .blend, a cube is added, and File ▸ Open's call reads the file
        // back: the scene must be the saved one again.
        if args.contains("-blend-roundtrip") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("roundtrip.blend")
                try? FileManager.default.removeItem(at: url)
                let saved = scene.objects.map(\.name).sorted()
                session.saveDocument(url, scene: scene)
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                print("[bk] blend save: \(size ?? 0) bytes, \(saved.count) objects")
                _ = bridge?.run("import bpy; bpy.ops.mesh.primitive_cube_add(location=(5, 5, 5))", undo: "Add Cube")
                print("[bk] blend: after adding a cube \(scene.objects.count) objects")
                session.openDocument(url, scene: scene)
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    let now = scene.objects.map(\.name).sorted()
                    print("[bk] blend open: \(now == saved ? "read back, the saved \(now.count) objects" : "FAILED \(now) against \(saved)")")
                    fflush(stdout)
                }
            }
        }
        #endif
        if let e = args.firstIndex(of: "-export"), e + 1 < args.count {
            let want = args[e + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let usdKinds = BpySession.usdEndings.filter { $0 != "usd" }
                    .map { (ext: $0, op: "wm.usd_export", label: "USD ." + $0) }
                for exporter in BpySession.exporters + usdKinds where want == "all" || want == exporter.ext {
                    let url = session.exportModel(exporter.op, ext: exporter.ext,
                                                  name: "hook-" + exporter.ext)
                    let size = url.flatMap {
                        try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int
                    } ?? 0
                    print("[bk] export \(exporter.ext): "
                          + (url == nil ? "FAILED" : "wrote \(size ?? 0) bytes"))
                    // `-export-sheet files|share`: the sheet File ▸ Export
                    // then puts up, and what was on screen a second later.
                    if let s = args.firstIndex(of: "-export-sheet"), s + 1 < args.count, let url {
                        if args[s + 1] == "share" { SystemFileSheets.share(url) }
                        else if args[s + 1] == "preview" { SystemFileSheets.preview(url) }
                        else { SystemFileSheets.export(url) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            print("[bk] export sheet \(args[s + 1]): presented \(SystemFileSheets.lastPresented)")
                            fflush(stdout)
                        }
                    }
                    // And straight back in, through the call File ▸ Import's
                    // row makes: a format that writes but cannot be read is
                    // only half a feature.
                    guard let url, let op = BpySession.importers[exporter.ext] else { continue }
                    let before = scene.objects.count
                    let outcome = bridge?.run(BpySession.importPython(op, from: url.path),
                                              undo: BpySession.importUndo(op))
                    print("[bk] import \(exporter.ext): "
                          + (outcome?.succeeded == true && scene.objects.count > before
                             ? "read back, \(before) -> \(scene.objects.count) objects"
                             : "FAILED " + (outcome?.error ?? "nothing arrived")))
                }
                fflush(stdout)
            }
            return
        }
        guard let i = args.firstIndex(of: "-add"), i + 1 < args.count,
              let kind = PrimitiveKind(rawValue: args[i + 1]) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let op = LastOperator.add(kind, at: scene.cursor)
            let outcome = bridge?.perform(op)
            // The failure is worth printing in full. When bpy cannot be
            // imported every operator fails with a NameError and the interface
            // simply does nothing, which from the outside is indistinguishable
            // from the feature under test being broken.
            if outcome?.succeeded == true {
                print("[bk] add: \(op.python)")
            } else {
                print("[bk] add FAILED: \(outcome?.error ?? "no bridge") — \(op.python)")
            }
            camera.frameAll(scene.objects)
            for (j, arg) in args.enumerated() where arg == "-adjust" && j + 1 < args.count {
                let parts = args[j + 1].split(separator: "=", maxSplits: 1)
                guard parts.count == 2, let value = Double(parts[1]),
                      var op = bridge?.adjustable else { continue }
                op[String(parts[0])] = value
                if let updated = bridge?.readjust(op) {
                    print("[bk] adjusted: \(updated.python)")
                } else {
                    print("[bk] adjustment REJECTED: \(op.python)")
                }
            }
            print("[bk] scene: " + scene.objects
                .map { "\($0.name) \($0.mesh.vertices.count)v" }.joined(separator: ", "))
            // `-undo <n>` and then `-redo <n>`: the undo history end to end,
            // through the calls the top bar's buttons make, saying what each
            // step left on screen. With `-undo-checkpoints`, the fallback's.
            for (flag, step) in [("-undo", { session.performUndo() }), ("-redo", { session.performRedo() })] {
                guard let k = args.firstIndex(of: flag), k + 1 < args.count,
                      let count = Int(args[k + 1]) else { continue }
                for _ in 0..<count {
                    step()
                    print("[bk] \(flag.dropFirst()): " + scene.objects
                        .map { "\($0.name) \($0.mesh.vertices.count)v" }.joined(separator: ", ")
                        + " · undo \(session.backendCanUndo) redo \(session.backendCanRedo)"
                        + " · \(session.backendHistory.mode)")
                }
            }
            fflush(stdout)
        }
        #endif
    }

    /// Debug builds accept `-modifier-dump` and `-modifier-steps <steps>`: the
    /// Modifiers panel, driven from the command line on the active object.
    ///
    /// `-modifier-dump` prints the stack as the panel holds it — what the
    /// mirror brought back from Blender — once the scene is up. `-modifier-steps`
    /// then runs each comma-separated step and prints the stack after it: a
    /// step `Name:action` is one of the controls every row has
    /// (`viewport`, `render`, `up`, `down`, `apply`, `remove`, or a Multires
    /// operation — `subdivide`, `unsubdivide`, `deleteHigher`, `applyBase`),
    /// sent through `ModifierRowAction`, which is what the row's buttons call;
    /// a step `Name:key=value;key=value` is a settings edit by Blender's
    /// property names, sent through `Bpy.modifierEdit`, which is what the
    /// row's fields call; a step `+kind` (a `ModifierKind` raw value, e.g.
    /// `+weightedNormal`) is Add Modifier, through `Bpy.addModifier(_:on:)`
    /// as the Add Modifier menu sends it. A hook with its own Python would
    /// test nothing a button sends.
    ///
    /// `@select=Name` makes that object alone selected and active, as a tap.
    /// Two steps set the object up as other controls would: `@mode=SCULPT`
    /// (any mode) is F3's Run on `object.mode_set` (`BlenderOperatorForm`),
    /// and `@hide=1` / `@hide=0` is the Object tab's Visibility ▸ Show In ▸ Viewports
    /// switch (`Bpy.setDisabledInViewports`) — the path round 3's review took
    /// to an object Blender will not take out of Sculpt Mode. Each step also
    /// prints the banner the interface would show.
    ///
    /// It waits for a `-eval64` script to finish first: `bridge.run` refuses
    /// while a script runs ("A script is running."), so a step sent during
    /// one would report a failure the panel never has.
    private func runModifierStepsIfRequested() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        let steps = args.firstIndex(of: "-modifier-steps")
            .flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        guard steps != nil || args.contains("-modifier-dump") else { return }
        func describe(_ m: Modifier) -> String {
            // The budget checks that ride in front of a level are no setting.
            let settings = Bpy.modifierSettings(m).map { line -> String in
                guard let dot = line.range(of: "].") else { return line }
                return line[dot.upperBound...].replacingOccurrences(of: " = ", with: "=")
            }
            var extra: [String] = []
            if m.kind == .multires { extra.append("total_levels=\(m.totalLevels)") }
            if m.kind == .correctiveSmooth { extra.append("rest_source=\(m.restSource)") }
            // A declared row's read-only facts (round 4, group 8).
            for field in m.kind.fields where field.isReadOnly {
                if let v = m.values[field.key] { extra.append("\(field.key)=\(v)") }
            }
            if m.kind.takesVertexGroup && !m.vertexGroup.isEmpty { extra.append("vertex_group=\(m.vertexGroup)") }
            return "\(m.name) [\(m.blenderType) \"\(m.typeLabel)\" \(m.kind.rawValue)] "
                + "viewport=\(m.showInViewport ? 1 : 0) render=\(m.showInRender ? 1 : 0)"
                + ((settings + extra).isEmpty ? "" : " " + (settings + extra).joined(separator: " "))
        }
        func dump(_ label: String) {
            guard let obj = scene.active else { print("[bk] modifiers \(label): no active object"); return }
            print("[bk] modifiers \(label) on \(obj.name), \(obj.mesh.vertices.count) verts, "
                  + "\(obj.modifiers.count) rows, \(scene.mode) mode:")
            for (i, m) in obj.modifiers.enumerated() { print("[bk]   \(i) \(describe(m))") }
            print("[bk]   \(BudgetProbe.report(bridge))")
        }
        func whenIdle(_ body: @escaping () -> Void) {
            guard !session.isRunning else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { whenIdle(body) }
                return
            }
            body()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { whenIdle {
            // What the Lattice row's picker and the Boolean and Shrinkwrap
            // pickers choose from: each object by the type the mirror gave it.
            print("[bk] objects: " + scene.objects.map { "\($0.name):\($0.blenderType)" }
                .joined(separator: " "))
            dump("at launch")
            func banner() -> String {
                bridge?.report.map { "\($0.operation): \($0.message)" } ?? "none"
            }
            for step in (steps ?? "").split(separator: ",") {
                if step.hasPrefix("@mode="), let obj = scene.active {
                    let mode = String(step.dropFirst("@mode=".count))
                    let path = "object.mode_set"
                    // Undo named as F3 names it: the operator's own label.
                    let outcome = bridge?.run(BlenderOperatorForm.command(path: path, json: "{\"mode\":\"\(mode)\"}"),
                                              undo: "Set Object Mode")
                    print("[bk] step \(step): F3 \(path) on \(obj.name) "
                          + (outcome?.succeeded == true ? "succeeded" : "FAILED \(outcome?.error ?? "no bridge")")
                          + "; now \(scene.mode.bpyMode); banner: \(banner())")
                    continue
                }
                if step.hasPrefix("@select=") {
                    // A tap on an object: it alone selected and active.
                    let name = String(step.dropFirst("@select=".count))
                    let outcome = bridge?.run(Bpy.objectSelection([name], active: name), undo: nil)
                    print("[bk] step \(step): " + (outcome?.succeeded == true ? "active \(scene.active?.name ?? "none")"
                                                   : "FAILED \(outcome?.error ?? "no bridge")"))
                    continue
                }
                if step.hasPrefix("@hide="), let obj = scene.active {
                    let outcome = bridge?.run(Bpy.setDisabledInViewports(obj.name, step.hasSuffix("1")),
                                              undo: "Viewports")
                    print("[bk] step \(step): Visibility ▸ Show In ▸ Viewports on \(obj.name) "
                          + (outcome?.succeeded == true ? "succeeded" : "FAILED \(outcome?.error ?? "no bridge")")
                          + "; disabled \(obj.disabledInViewports); banner: \(banner())")
                    continue
                }
                if step.hasPrefix("+") {
                    // `+kind` (a ModifierKind raw value) or `+TYPE` (any row of
                    // Blender's Add Modifier on this object, by its type or an
                    // Essentials row by name): what the menu's row sends
                    // (`Bpy.addModifierRow`, the vertex budget's price first).
                    let name = String(step.dropFirst())
                    let rows = scene.active.map { ModifierCatalog.rows(for: $0.blenderType) } ?? []
                    let type = ModifierKind(rawValue: name).map(\.bpyType) ?? name
                    guard let obj = scene.active, let row = rows.first(where: { $0.type == type }) else {
                        print("[bk] step \(step): no active object, or not a row Add Modifier offers on it")
                        continue
                    }
                    let started = Date()
                    let outcome = bridge?.run(Bpy.addModifierRow(row, on: obj.mesh), undo: UndoStep.addModifier)
                    print("[bk] step \(step) (\(Int(Date().timeIntervalSince(started) * 1000)) ms): Add Modifier ▸ \(row.label) "
                          + (outcome?.succeeded == true ? "succeeded" : "FAILED \(outcome?.error ?? "no bridge")")
                          + (outcome?.succeeded == true ? "" : "; banner: \(banner())"))
                    dump("after \(step)")
                    continue
                }
                guard let colon = step.firstIndex(of: ":"), let obj = scene.active else { continue }
                let name = String(step[step.startIndex..<colon])
                let rest = step[step.index(after: colon)...]
                guard let modifier = obj.modifiers.first(where: { $0.name == name }) else {
                    print("[bk] step \(step): no modifier \(name) in the panel")
                    continue
                }
                let command: (lines: [String], undo: String)?
                if rest.contains("=") {
                    var changed = modifier
                    changed.read(Modifier.fields(rest))
                    command = (Bpy.modifierEdit(from: modifier, to: changed), "Edit Modifier")
                } else if let action = ModifierRowAction(hookName: String(rest)) {
                    command = action.command(for: modifier, in: obj.modifiers)
                } else {
                    print("[bk] step \(step): unknown action")
                    continue
                }
                guard let command, !command.lines.isEmpty else {
                    print("[bk] step \(step): the row sends nothing")
                    continue
                }
                let started = Date()
                let outcome = bridge?.run(command.lines, undo: command.undo)
                print("[bk] step \(step) (\(Int(Date().timeIntervalSince(started) * 1000)) ms): \(command.undo) "
                      + (outcome?.succeeded == true ? "succeeded" : "FAILED \(outcome?.error ?? "no bridge")")
                      + " — " + command.lines.joined(separator: " / ").replacingOccurrences(of: "\n", with: " ⏎ ")
                      + (outcome?.succeeded == true ? "" : "; banner: \(banner())"))
                dump("after \(step)")
            }
            print("[bk] modifier steps done")
            fflush(stdout)
        } }
        #endif
    }

    /// Debug builds accept `-opsearch <path>` (arguments as JSON in
    /// `-opsearch-args`), `-uv-row <UVOperator>` and `-dump-state`, each run
    /// once a `-eval64` script has finished.
    ///
    /// `-opsearch` reads the operator's form (`BlenderOperatorForm.infoCall`)
    /// and presses its Run (`BlenderOperatorForm.command`, through
    /// `bridge.run`, as the button does); `-uv-row` runs a UV menu row as the
    /// menu does (`Bpy.uv`). Each prints the outcome and the report the banner
    /// would show. `-dump-state` prints the mirrored tool switches and what the
    /// UV Editor would draw for the active object, before and after.
    private func runProbesIfRequested() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        }
        let opsearch = value("-opsearch"), uvRow = value("-uv-row")
        // `-data-api '[["path", "property", "json"], ...]'`: the Data API
        // row's edits, each the string its field sends
        // (`BlenderDataBrowser.setCommand`), with the budget's count and
        // Blender's after each (`BudgetProbe`).
        let dataAPI = value("-data-api").flatMap { text -> [[String]]? in
            (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [[String]]
        }
        guard opsearch != nil || uvRow != nil || dataAPI != nil || args.contains("-dump-state") else { return }
        func whenIdle(_ body: @escaping () -> Void) {
            guard !session.isRunning else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { whenIdle(body) }
                return
            }
            body()
        }
        func dump(_ label: String) {
            let t = scene.tools
            print("[bk] state \(label): \(scene.mode.bpyMode) mode; automerge \(t.autoMerge) split \(t.autoMergeSplit), "
                  + "affect only parents \(t.affectOnlyParents) origins \(t.affectOnlyOrigins)")
            guard let obj = scene.active else { print("[bk] state \(label): no active object"); return }
            let map = obj.uvLayout ?? obj.mesh
            let lines = map.uvEditorLines()
            print("[bk] state \(label): \(obj.name) drawn with \(obj.mesh.vertices.count) verts, "
                  + "\(obj.mesh.indices.count) corners, UVs \(obj.mesh.hasUVs); the UV Editor draws "
                  + (obj.uvLayout == nil ? "the drawn mesh's map" : "the map before the modifiers")
                  + " '\(map.uvMapName)', \(map.indices.count) corners, \(lines.edges.count + lines.seams.count) polygon sides")
        }
        func said(_ outcome: BpyBridge.Outcome?) -> String {
            (outcome?.succeeded == true ? "succeeded" : "FAILED: \(outcome?.error ?? "no bridge")")
                + "; banner: \(bridge?.report.map { "\($0.operation): \($0.message)" } ?? "none")"
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { whenIdle {
            dump("before")
            if let path = opsearch {
                let json = value("-opsearch-args") ?? "{}"
                if let info = BlenderRNAInfo.read(BlenderOperatorForm.infoCall(path: path), bridge: bridge) {
                    print("[bk] opsearch form for \(path): available \(info.available), runs in "
                          + "\(info.mode ?? "the mode Blender is in") (now \(info.currentMode ?? "?")), "
                          + "refused: \(info.refused ?? "no")")
                } else {
                    print("[bk] opsearch form for \(path): could not be read")
                }
                let outcome = bridge?.run(BlenderOperatorForm.command(path: path, json: json), undo: path)
                // The active object's Multires levels as Blender holds them
                // (viewport, sculpt, total), for the Sculpt Mode budgets.
                let levels = bridge?.capture("""
                    _bk_a = bpy.context.view_layer.objects.active
                    print([(_bk_m.name, _bk_m.levels, _bk_m.sculpt_levels, _bk_m.total_levels)
                           for _bk_m in (_bk_a.modifiers if _bk_a is not None else []) if _bk_m.type == 'MULTIRES'])
                    """)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
                print("[bk] opsearch Run \(path) \(json): \(said(outcome)); now in \(scene.mode.bpyMode) mode; "
                      + "Multires levels in Blender \(levels)")
            }
            for edit in dataAPI ?? [] where edit.count == 3 {
                // The object the path is on (`bpy.data.objects["Name"]…`), else the active one.
                let owner = edit[0].range(of: #"bpy\.data\.objects\["([^"]*)"\]"#, options: .regularExpression)
                    .map { String(edit[0][$0].dropFirst("bpy.data.objects[\"".count).dropLast(2)) }
                print("[bk] data api before \(edit[0]).\(edit[1]) = \(edit[2]): \(BudgetProbe.report(bridge, object: owner))")
                bridge?.dismissReport(bridge?.report?.id ?? -1)
                let outcome = bridge?.run(BlenderDataBrowser.setCommand(path: edit[0], property: edit[1], json: edit[2]),
                                          undo: edit[1])
                print("[bk] data api \(edit[0]).\(edit[1]) = \(edit[2]): \(said(outcome)); "
                      + BudgetProbe.report(bridge, object: owner))
            }
            if let name = uvRow {
                if let op = UVOperator(rawValue: name) {
                    let outcome = bridge?.run(Bpy.uv(op), undo: op.label)
                    print("[bk] uv row \(op.label): \(said(outcome)); now in \(scene.mode.bpyMode) mode")
                } else {
                    print("[bk] uv row \(name): no such row")
                }
            }
            dump("after")
            print("[bk] probes done")
            fflush(stdout)
        } }
        #endif
    }

    /// Debug builds accept `-image3d <path>`: Add ▸ Image to 3D Model on that
    /// picture, through the same prepare and create the sheet calls, printing
    /// where the shape came from and what was built. `-image3d-mode relief`
    /// makes a relief instead of full 3D; `-image3d-whole` turns the cut-out
    /// off; `-image3d-detail low|medium|high`.
    private func runImageToModelIfRequested() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-image3d"), i + 1 < args.count else { return }
        let url = URL(fileURLWithPath: args[i + 1])
        let cutOut = !args.contains("-image3d-whole")
        let relief = args.firstIndex(of: "-image3d-mode").map { $0 + 1 < args.count && args[$0 + 1] == "relief" } ?? false
        let detail = args.firstIndex(of: "-image3d-detail").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "medium"
        let faces = ["low": 20_000, "medium": 50_000, "high": 100_000][detail] ?? 50_000
        let cells = ["low": 48, "medium": 96, "high": 160][detail] ?? 96
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            Task { @MainActor in
                defer { fflush(stdout) }
                guard let bridge else { print("[bk] image3d FAILED: no bridge"); return }
                let started = Date()
                do {
                    let prepared = try await ImageToModelImport.prepare(
                        data: try Data(contentsOf: url), fileName: url.lastPathComponent)
                    let made: ImageToModelImport.Made
                    if relief {
                        made = try await ImageToModelImport.createRelief(
                            prepared, cutOut: cutOut, options: .init(detail: cells),
                            bridge: bridge, session: session, scene: scene)
                    } else {
                        made = try await ImageToModelImport.createFull(
                            prepared, cutOut: cutOut, resolution: detail == "low" ? 128 : 256, faces: faces,
                            textureSize: detail == "high" ? 2048 : 1024, seed: 42,
                            bridge: bridge, session: session, scene: scene) { stage in
                                print("[bk] image3d stage: \(stage)"); fflush(stdout)
                            }
                    }
                    let mesh = scene.active?.mesh
                    print("[bk] image3d: mode=\(relief ? "relief" : "full") object=\(made.name) source=\(made.source) "
                          + "image=\(prepared.image.width)x\(prepared.image.height) "
                          + "verts=\(mesh?.vertices.count ?? 0) tris=\((mesh?.indices.count ?? 0) / 3) "
                          + String(format: "total=%.1fs ", Date().timeIntervalSince(started)) + "(\(made.detail))")
                } catch {
                    print("[bk] image3d FAILED: \(error.localizedDescription)")
                }
            }
        }
        #endif
    }

    private func runLaunchScript(_ source: String, args: [String]) {
        let before = session.console.count
        // The same entry point the Run button uses, so the launch path
        // exercises what a user actually presses rather than a second route
        // with its own echoing and error handling.
        session.runScript(source, scene: scene)
        // Frame the result, as pressing Run does. Without this the launch path
        // exercises the interpreter but not what the user actually sees.
        if camera.framesPoorly(scene.objects) {
            camera.frameAll(scene.objects)
        }

        // `-render` renders once at launch, which is how the Rendering
        // workspace gets exercised from the command line.
        if args.contains("-render"),
           let bytes = OfflineRenderer.render(scene: scene, camera: camera,
                                              width: 1280, height: 720) {
            let image = TextureImage(width: 1280, height: 720, name: "Render Result")
            image.replace(with: bytes)
            scene.renderResult = image
            scene.renderVersion &+= 1
            print("[bk] rendered 1280x720")
        }
        // Echo to stdout as well, so `devicectl process launch --console`
        // shows the result — the in-app console is not the process's stdout.
        //
        // After the run finishes, not straight away: a script now runs on its
        // own thread and `runScript` returns immediately, so printing here
        // showed the header and nothing else. That looked exactly like a
        // deadlock, and I spent a while sampling the process for one before
        // noticing the app's own console had the whole output.
        func echoWhenDone() {
            guard !session.isRunning else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: echoWhenDone)
                return
            }
            for line in session.console.dropFirst(before) {
                print("[bk] \(line.text)")
            }
            fflush(stdout)
        }
        echoWhenDone()
    }

    /// Real CPython, embedded from the copy staged into the app bundle. If it
    /// cannot start, the console falls back to the command subset and says so
    /// rather than appearing to work.
    static func makeRuntime() -> BpyRuntime {
        #if DEBUG
        // `-stub` forces the command subset. The simulator's Python is staged
        // without its standard library, so `import bpy` fails there and every
        // operator NameErrors — which makes the whole interface unexercisable
        // on the one machine that can be photographed from a script. The subset
        // does not need Python at all.
        if ProcessInfo.processInfo.arguments.contains("-stub") {
            return StubBpyRuntime(fallbackReason: "-stub was passed on the command line")
        }
        #endif
        do {
            LaunchTrace.mark("starting Python")
            defer { LaunchTrace.mark("Python started") }
            return try EmbeddedBpyRuntime()
        } catch {
            return StubBpyRuntime(fallbackReason: "\(error)")
        }
    }

    /// Starts the launch's second half once the app is active, which is when
    /// the system takes its launch screen away for the app's first frame; a
    /// moment later, so that frame is on screen before the main thread is
    /// held: counted in the display's own frames, since no time after the
    /// view appears is right for every device (50 ms and 150 ms were too
    /// soon as a Mac's iPad app: the window came up only once Blender had
    /// loaded).
    private func finishLaunchOnceShown() {
        guard scenePhase == .active, !launchBegun, frames == nil else { return }
        LaunchTrace.mark("active")
        var wanted = 3
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-launch-frames"), i + 1 < args.count, let n = Int(args[i + 1]) { wanted = n }
        #endif
        frames = FrameCounter(wanted) {
            frames = nil
            beginFinishingLaunch()
        }
    }

    private func beginFinishingLaunch() {
        guard !launchBegun else { return }
        launchBegun = true
        finishLaunch()
    }

    /// The launch's second half, after the first frame: Blender, the scene
    /// the app was closed with, and the Debug launch hooks.
    private func finishLaunch() {
        // Restore whatever was on screen when the app was last closed,
        // then bind undo so the first operator is undoable.
        LaunchTrace.mark("first frame shown; loading Blender")
        #if DEBUG
        // `-launch-hold <seconds>`: the main thread held that long first, as a
        // slow load would, so the cover can be photographed.
        let launchArgs = ProcessInfo.processInfo.arguments
        if let i = launchArgs.firstIndex(of: "-launch-hold"), i + 1 < launchArgs.count,
           let seconds = Double(launchArgs[i + 1]) {
            Thread.sleep(forTimeInterval: seconds)
        }
        #endif
        if !session.usesRealBlender { try? SceneDocument.read(SceneDocument.autosaveURL, into: scene) }
        session.bind(scene: scene, undo: undo)
        // From here on the scene keeps itself on disk as it changes, rather
        // than only when the app is put away.
        session.autosave = autosave
        bridge = BpyBridge(session: session, scene: scene, undo: undo)
        if session.usesRealBlender {
            let recovery = SceneDocument.documentsURL.appendingPathComponent("autosave.blend")
            if FileManager.default.fileExists(atPath: recovery.path) {
                // Read recovery before the first checkpoint replaces it:
                // as saved while it is as the app wrote it, else priced as
                // a script's load (a script can write it, `RecoveryRecord`).
                let call = "bpy.ops.wm.open_mainfile(filepath=\(Bpy.quote(recovery.path)), load_ui=False)"
                let load = RecoveryRecord.verdict(recovery.path) == .changed
                    ? Bpy.changedRecovery(call)
                    : Bpy.appLoad(call)
            LaunchTrace.mark("importing bpy and loading the recovery file")
                let output = session.evaluate(load, scene: scene)
                // A refusal of a changed recovery file (`Bpy.changedRecovery`)
                // is said where the top bar shows what the last run did, not
                // only in the console.
                if let last = output.last(where: { $0.kind == .error })?.text {
                    let said = last.hasPrefix("RuntimeError: ") ? String(last.dropFirst("RuntimeError: ".count)) : last
                    session.lastRun = .init(lines: 0, duration: 0, error: "Recovery: \(said)",
                                            objectsBefore: scene.objects.count, objectsAfter: scene.objects.count)
                    #if DEBUG
                    print("[bk-recovery] said: \(said)")
                    fflush(stdout)
                    #endif
                }
            }
        }
        LaunchTrace.mark("recovery file loaded")
        DispatchQueue.main.async { LaunchTrace.mark("main thread free") }
        runLaunchScriptIfRequested()
        runLaunchOperatorIfRequested()
        runImageToModelIfRequested()
        runModifierStepsIfRequested()
        runProbesIfRequested()
        #if DEBUG
        // `-timeline` opens the docked Timeline at launch. It is shown from
        // the More menu, which the simulator's command line cannot tap.
        if ProcessInfo.processInfo.arguments.contains("-timeline") {
            scene.animation.showsTimeline = true
        }
        FocusLog.startIfRequested()
        // `-ui-audit <tag>`: every labelled element's frame, 7 s in, after
        // `-panel` and `-object-ops` have done their part
        // (`AccessibilityDump.audit`).
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-ui-audit"), i + 1 < args.count {
            let tag = args[i + 1]
            // SwiftUI builds its accessibility tree only once something
            // asks for it; in a simulator nothing does, and the walk finds
            // no elements. Automation mode is what a UI test turns on.
            if let ax = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW),
               let sym = dlsym(ax, "_AXSSetAutomationEnabled") {
                unsafeBitCast(sym, to: (@convention(c) (Int32) -> Void).self)(1)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) { AccessibilityDump.audit(tag) }
        }
        #endif
                launched = true
    }

    var body: some View {
        VStack(spacing: 0) {
            TopBar(workspace: $workspace, scene: scene, session: session,
                   undo: undo, showStatusBar: $showStatusBar, renderCamera: camera,
                   catalogue: catalogue, bridge: bridge, showSearch: $showSearch)

            switch workspace {
            case .layout, .shading, .animation, .uvEditing, .geometryNodes:
                // One view for the four tabs, so its camera, tool and panels stay.
                LayoutWorkspace(scene: scene, session: session, undo: undo, bridge: bridge, camera: $camera,
                                searchOpen: showSearch, shadingTab: workspace == .shading,
                                geometryTab: workspace == .geometryNodes,
                                animationTab: workspace == .animation,
                                uvTab: workspace == .uvEditing,
                                leaveShading: { workspace = .layout })
            case .scripting:
                ScriptingWorkspace(scene: scene, session: session, bridge: bridge,
                                   camera: $camera, catalogue: catalogue)
                    .staysDark()
            case .rendering:
                RenderingWorkspace(scene: scene, session: session, bridge: bridge, camera: $camera)
            case .compositing:
                CompositingWorkspace(scene: scene, session: session)
                    .staysDark()
            case .modeling, .sculpting, .texturePaint:
                // Blender's Modeling and Sculpting workspaces are the Layout
                // arrangement in a different mode and without the timeline.
                LayoutWorkspace(scene: scene, session: session, undo: undo, bridge: bridge,
                                camera: $camera, timeline: false, searchOpen: showSearch)
            default:
                // The other nine tabs are disabled in the topbar, so this is
                // unreachable; Layout is the safe landing if it is ever hit.
                LayoutWorkspace(scene: scene, session: session, undo: undo, bridge: bridge, camera: $camera,
                                searchOpen: showSearch)
            }

            if showStatusBar {
                StatusBar(scene: scene, workspace: workspace, session: session)
            }
        }
        .background(BTheme.topbar)
        // The help tour, over the top bar and the workspace, whose parts it
        // points at; first launch opens it (HelpTour.opensAtLaunch).
        .helpTourOverlay()
        .onAppear {
            if HelpTour.opensAtLaunch {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    workspace = .layout
                    HelpTour.shared.start()
                }
            } else if HelpTour.whatsNewOpensAtLaunch {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    workspace = .layout
                    HelpTour.shared.startWhatsNew()
                }
            }
            #if DEBUG
            // `-help-tour <card>`: the tour open at that card, 3 s in, to be
            // photographed (a card's number counts from 0).
            let args = ProcessInfo.processInfo.arguments
            // `-window-size <w>x<h>`: on a Mac (Designed for iPad), the window
            // held at that size in points, for App Store screenshots. A Mac
            // draws an iPad app at 77%, so 1775x1330 is a 1366x1024 window,
            // which captures at 2732x2048 (the 12.9-inch iPad's size). The
            // window only resizes in a build that allows every orientation
            // and not UIRequiresFullScreen, so build with
            // INFOPLIST_KEY_UIRequiresFullScreen=NO and all four
            // INFOPLIST_KEY_UISupportedInterfaceOrientations.
            if let i = args.firstIndex(of: "-window-size"), i + 1 < args.count {
                let n = args[i + 1].split(separator: "x").compactMap { Double($0) }
                if n.count == 2 {
                    let size = CGSize(width: n[0], height: n[1])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                            scene.sizeRestrictions?.minimumSize = size
                            scene.sizeRestrictions?.maximumSize = size
                            scene.requestGeometryUpdate(.Mac(systemFrame: CGRect(origin: .zero, size: size))) { error in
                                print("[bk] window-size: \(error)")
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                print("[bk] window-size \(scene.coordinateSpace.bounds.size)")
                            }
                        }
                    }
                }
            }
            // `-whats-new <card>`: What's New open at that card, the same.
            if let i = args.firstIndex(of: "-whats-new"), i + 1 < args.count, let card = Int(args[i + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    workspace = .layout
                    HelpTour.shared.startWhatsNew(at: card)
                }
            }
            if let i = args.firstIndex(of: "-help-tour"), i + 1 < args.count {
                if let card = Int(args[i + 1]) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        workspace = .layout
                        HelpTour.shared.start(at: card)
                    }
                } else if args[i + 1] == "walk" {
                    // `-help-tour walk`: every card in turn, 3 s each, each
                    // announced, then the tour closed — a run to photograph
                    // card by card.
                    func show(_ card: Int) {
                        HelpTour.shared.start(at: card)
                        print("[bk] help-tour card \(card)")
                        fflush(stdout)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            if card + 1 < 19 { show(card + 1) } else {
                                HelpTour.shared.step = nil
                                print("[bk] help-tour walked")
                                fflush(stdout)
                            }
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                        workspace = .layout
                        show(0)
                    }
                }
            }
            #endif
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        #if DEBUG
        .modifier(DebugFrame())
        #endif
        // ⌘1 and ⌘2 for the tabs, ⇧⌘P for the operator search — the commands
        // that exist whichever tab is showing.
        .focusedSceneValue(\.appKeys, AppKeyActions(
            workspace: workspace,
            searchVisible: showSearch,
            showWorkspace: { workspace = $0 },
            searchOperators: { showSearch = true }))
        .overlay {
            if showSearch {
                ZStack {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                        .onTapGesture { showSearch = false }
                    OperatorSearch(catalogue: catalogue, bridge: bridge,
                                   isPresented: $showSearch)
                }
            }
        }
        #if DEBUG
        .sheet(isPresented: Binding(get: { debugBrowsePath != nil }, set: { if !$0 { debugBrowsePath = nil } })) {
            NavigationStack {
                BlenderDataBrowser(bridge: bridge, startPath: debugBrowsePath ?? "bpy.context.object",
                                   revision: session.backendRevision)
            }
            .frame(width: 340)
        }
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-data-api-browse"), i + 1 < args.count {
                let path = args[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { debugBrowsePath = path }
            }
            // `-data-api-shot <name>`: the window as the app draws it, sheet
            // included, 9 s in, to <tmp>/<name>.png — a picture of the
            // browser that needs no screen recording.
            if let i = args.firstIndex(of: "-data-api-shot"), i + 1 < args.count {
                let name = args[i + 1]
                DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                    let windows = UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
                    guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return }
                    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".png")
                    try? image.pngData()?.write(to: url)
                    print("[bk] data-api-shot " + url.path)
                    fflush(stdout)
                }
            }
        }
        #endif
        // Blender's engine loads once the interface is on screen: its
        // import and the recovery file's read hold the main thread (about a
        // second on an M4), and held before the first frame they kept the
        // launch screen up for all of it. The interface shows first, under a
        // cover that says what it is waiting for and takes the touches.
        .overlay { if !launched { LaunchCover() } }
        .onAppear {
            LaunchTrace.mark("interface built")
            // The scene the app was closed with is about to replace this one:
            // nothing of the startup scene is shown under the cover meanwhile.
            if session.usesRealBlender,
               FileManager.default.fileExists(atPath: SceneDocument.documentsURL.appendingPathComponent("autosave.blend").path) {
                scene.objects = []
                scene.selection = []
                scene.activeID = nil
            }
            finishLaunchOnceShown()
            // A launch that never becomes active still gets Blender.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { beginFinishingLaunch() }
        }
        .onChange(of: scenePhase) { _, _ in finishLaunchOnceShown() }
        .onChange(of: workspace) { _, ws in
            // Blender's workspaces each carry an object_mode and switch into it.
            switch ws {
            case .sculpting:            if scene.active != nil { scene.setMode(.sculpt) }
            case .texturePaint: if scene.active != nil { scene.setMode(.texturePaint) }
            case .animation, .rendering,
                 .compositing, .geometryNodes:
                scene.setMode(.object)
            case .layout, .modeling, .scripting, .shading, .uvEditing:
                // The merged 3D View keeps whatever mode you were in. Forcing
                // object mode here would undo a mode switch every time the tab
                // regained focus. Scripting keeps it too: Blender is still in
                // that mode, and saying otherwise here left the interface and
                // Blender disagreeing until the next command. A script that
                // needs object mode is put there when it runs.
                break
            default: break
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Going away is the one moment worth not waiting two seconds for.
            guard phase != .active else { return }
            if session.usesRealBlender { session.flushBackendAutosave() }
            else { autosave.flush(scene) }
            // Files, if it is showing the folder, lists it again.
            if AppGroup.isAvailable {
                NSFileProviderManager.default.signalEnumerator(for: .rootContainer) { _ in }
                NSFileProviderManager.default.signalEnumerator(for: .workingSet) { _ in }
            }
        }
    }
}

#if DEBUG
/// `-ui-frame <width>x<height>`: the whole interface laid out in a frame of
/// that size inside the window, for the walkthrough's landscape and narrow
/// cases on a simulator that cannot be rotated from the command line.
private struct DebugFrame: ViewModifier {
    func body(content: Content) -> some View {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-ui-frame"), i + 1 < args.count {
            let parts = args[i + 1].split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 {
                content.frame(width: parts[0], height: parts[1]).border(Color.red, width: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                content
            }
        } else {
            content
        }
    }
}
#endif

/// What covers the interface while Blender's engine loads at launch.
private struct LaunchCover: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(BTheme.text)
                Text("Loading Blender…").font(BTheme.Font.ui(13)).foregroundStyle(BTheme.text)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(BTheme.menuBack, in: RoundedRectangle(cornerRadius: 8))
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .accessibilityLabel("Loading Blender")
    }
}

/// Calls `done` on the main thread once the display has shown `count` frames.
@MainActor
private final class FrameCounter: NSObject {
    private var left: Int
    private var link: CADisplayLink?
    private let done: () -> Void

    init(_ count: Int, done: @escaping () -> Void) {
        left = count
        self.done = done
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() {
        LaunchTrace.mark("frame")
        left -= 1
        guard left <= 0 else { return }
        link?.invalidate()
        link = nil
        done()
    }
}
