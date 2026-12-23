import SwiftUI

/// Blender's Object Data panels for a Curves (hair) object
/// (`properties_data_curves.py`): the data-block, Attributes (the list, + with
/// its menu, −, Convert Attribute) and Surface (the mesh it grows on and the
/// UV map that holds it there).
///
/// Everything shown is Blender's, read again after every step; every control
/// is one `HairDataBpy` command, one undo step by Blender's name. What Blender
/// or `_blenderkit_hairdata` refuses, the bridge says in its banner.
struct HairDataPanels: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var object: BKObject

    private enum Form: Hashable { case add, convert }

    @State private var state: HairDataState?
    @State private var form: Form?
    @State private var draft = AttributeForm.Draft()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let state {
                dataBlock(state).padding(.horizontal, 14).padding(.vertical, 6)
                attributesPanel(state).id("hair-attributes")
                surfacePanel(state).id("hair-surface")
            } else {
                note("Reading the hair from Blender…").padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
        .background(KeyedRefresh(key: { refreshKey }, refresh: { read() }))
        #if DEBUG
        .task(id: state != nil) { await runDebugOps() }
        #endif
    }

    private struct RefreshKey: Equatable {
        var revision: Int, running: Bool, object: String, mode: InteractionMode
    }

    private var refreshKey: RefreshKey {
        RefreshKey(revision: session.backendRevision, running: session.isRunning, object: object.name, mode: scene.mode)
    }

    private func bpy(_ state: HairDataState) -> HairDataBpy { HairDataBpy(object: object.name, data: state.data) }

    // MARK: The data-block

    /// Its template_ID: browse, the name, the user count and Fake User.
    private func dataBlock(_ state: HairDataState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                picker(state.blocks, selected: state.data, label: HairDataBpy.browse) { send(bpy(state).browse($0)) } face: {
                    HStack(spacing: 3) {
                        Image(systemName: "comb").font(.system(size: 13))
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(BTheme.text)
                    .frame(width: 50, height: BTheme.Metric.touchField)
                    .background(BTheme.widget)
                    .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                }
                MaterialNameField(name: state.data) { send(bpy(state).renameData(to: $0)) }
                    .disabled(state.linked)
                if state.users > 1 {
                    Button { send(bpy(state).makeSingleUser) } label: {
                        Text("\(state.users)").font(BTheme.Font.mono(13)).foregroundStyle(BTheme.text)
                            .frame(minWidth: BTheme.Metric.touchButton, minHeight: BTheme.Metric.touchField)
                            .background(BTheme.widget)
                            .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(state.users) users: Make Single User")
                }
                iconButton(state.fake ? "shield.fill" : "shield", HairDataBpy.fakeUser, enabled: !state.linked) {
                    send(bpy(state).setFakeUser(!state.fake))
                }
                .accessibilityValue(state.fake ? "On" : "Off")
            }
            if let info = object.hairInfo {
                note("\(info.strands) curves, \(info.points) points")
                if info.shown < info.strands {
                    note("The 3D View draws \(info.shown) of them. A render draws them all.")
                }
            }
        }
        .disabled(session.isRunning)
    }

    // MARK: Attributes

    private func attributesPanel(_ state: HairDataState) -> some View {
        BPanel("Attributes") {
            VStack(spacing: 2) {
                ForEach(state.attributes) { attributeRow($0, state) }
            }
            HStack(spacing: 4) {
                addMenu(state)
                iconButton("minus", HairDataBpy.removeAttribute, enabled: state.activeAttribute.map { !$0.required } ?? false) {
                    if let name = state.active { send(bpy(state).remove(name)) }
                }
                Menu {
                    Button(HairDataBpy.convertAttribute) {
                        guard let active = state.activeAttribute else { return }
                        draft = AttributeForm.Draft(name: active.name, domain: active.domain, type: active.type)
                        form = .convert
                    }
                    .disabled(state.activeAttribute.map { $0.required || $0.type == "STRING" } ?? true)
                } label: {
                    icon("chevron.down", size: 11)
                }
                .accessibilityLabel("Attribute Specials")
                .popover(isPresented: shows(.convert)) {
                    // A String has no numbers: nothing is converted to one.
                    AttributeForm(title: "Convert Attribute Domain", confirm: "Convert", named: false, draft: $draft,
                                  domains: state.domains, types: state.types.filter { $0.identifier != "STRING" }) {
                        form = nil
                        send(bpy(state).convert(draft.name, domain: draft.domain, type: draft.type))
                    }
                }
                Spacer(minLength: 0)
            }
            if let active = state.activeAttribute, !active.required {
                row(HairDataBpy.name) { MaterialNameField(name: active.name) { send(bpy(state).rename(active.name, to: $0)) } }
            }
        }
        .disabled(state.linked || session.isRunning)
    }

    private func attributeRow(_ attribute: HairDataState.Attribute, _ state: HairDataState) -> some View {
        let active = attribute.name == state.active
        let domain = Self.name(attribute.domain, state.domains), type = Self.name(attribute.type, state.types)
        return Button {
            if !active { send(bpy(state).activate(attribute.name)) }
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: attribute.name).font(BTheme.Font.ui(13)).foregroundStyle(active ? Color.white : BTheme.text)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(verbatim: "\(domain)  \(type)").font(BTheme.Font.ui(11))
                    .foregroundStyle(active ? Color.white.opacity(0.8) : BTheme.textDim)
                    .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
            }
            .padding(.horizontal, 8)
            .frame(height: BTheme.Metric.touchField)
            .background(active ? BTheme.select : BTheme.field)
            .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(attribute.name), \(domain), \(type)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Blender's Add Attribute menu: the two hair is most often given, greyed
    /// once it has them, then one of any kind.
    private func addMenu(_ state: HairDataState) -> some View {
        Menu {
            ForEach(HairDataBpy.offered, id: \.name) { offer in
                Button { send(bpy(state).add(offer.name, type: offer.type)) } label: { Text(verbatim: offer.name) }
                    .disabled(state.attributes.contains { $0.name == offer.name })
            }
            Divider()
            Button("Custom...") {
                draft = AttributeForm.Draft()
                form = .add
            }
        } label: {
            icon("plus", size: 14)
        }
        .accessibilityLabel(HairDataBpy.addAttribute)
        .popover(isPresented: shows(.add)) {
            AttributeForm(title: HairDataBpy.addAttribute, confirm: "Add", named: true, draft: $draft,
                          domains: state.domains, types: state.types) {
                form = nil
                send(bpy(state).add(draft.name, domain: draft.domain, type: draft.type))
            }
        }
    }

    private func shows(_ which: Form) -> Binding<Bool> {
        Binding(get: { form == which }, set: { if !$0, form == which { form = nil } })
    }

    private static func name(_ identifier: String, _ choices: [RenderSettings.Choice]) -> String {
        Translation.iface(choices.first { $0.identifier == identifier }?.name ?? identifier)
    }

    // MARK: Surface

    private func surfacePanel(_ state: HairDataState) -> some View {
        BPanel(HairDataBpy.surface) {
            row(HairDataBpy.surface) {
                picker(state.meshes, selected: state.surface, label: HairDataBpy.surface,
                       none: { send(bpy(state).setSurface(nil)) }) { send(bpy(state).setSurface($0)) } face: {
                    SettingValueLabel(name: state.surface ?? Translation.iface("None"))
                }
            }
            row(HairDataBpy.uvMap) {
                picker(state.uvMaps, selected: state.uvMap, label: HairDataBpy.uvMap) { send(bpy(state).setUVMap($0)) } face: {
                    SettingValueLabel(name: state.uvMap.isEmpty ? Translation.iface("None") : state.uvMap)
                }
            }
            .disabled(state.surface == nil)
            .opacity(state.surface == nil ? 0.45 : 1)
            if let surface = state.surface, !state.uvMaps.contains(state.uvMap) {
                note(state.uvMaps.isEmpty
                     ? "\(surface) has no UV map, and hair needs one to hold on to the mesh: unwrap it in Edit Mode first."
                     : "Pick a UV Map of \(surface): hair needs one to hold on to the mesh.")
            }
        }
        .disabled(state.linked || session.isRunning)
    }

    // MARK: Pieces

    /// A menu of the file's data by name, the one in use ticked; `none` adds
    /// Blender's empty choice.
    private func picker(_ names: [String], selected: String?, label: String, none: (() -> Void)? = nil,
                        pick: @escaping (String) -> Void, @ViewBuilder face: () -> some View) -> some View {
        Menu {
            if let none {
                Button("None") { if selected != nil { none() } }
                Divider()
            }
            ForEach(names, id: \.self) { name in
                Button { if name != selected { pick(name) } } label: {
                    if name == selected {
                        Label { Text(verbatim: name) } icon: { Image(systemName: "checkmark") }
                    } else {
                        Text(verbatim: name)
                    }
                }
            }
        } label: {
            face()
        }
        .accessibilityLabel(label)
    }

    private func row(_ label: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(label).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim)
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: BTheme.Metric.touchField)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.textDim)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func icon(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .medium)).foregroundStyle(BTheme.text)
            .frame(width: 44, height: BTheme.Metric.touchField)
            .background(BTheme.widget, in: RoundedRectangle(cornerRadius: BTheme.Metric.corner))
            .contentShape(Rectangle())
    }

    private func iconButton(_ name: String, _ label: String, enabled: Bool = true,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(name, size: 14).opacity(enabled ? 1 : 0.45) }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .accessibilityLabel(label)
    }

    @discardableResult
    private func send(_ command: BlenderCommand) -> BpyBridge.Outcome? {
        guard let bridge, !session.isRunning else { return nil }
        let outcome = bridge.run(command)
        read()
        return outcome
    }

    private func read() {
        guard session.usesRealBlender, !session.isRunning, object.isHairCurves,
              let read = LibraryFiles.decode(HairDataState.self, from: bridge?.capture(HairDataBpy.read(object.name)))
        else { return }
        if read != state { state = read }
    }

    #if DEBUG
    private static var ran = false

    /// `-hair-data-ops "add:Length;CURVE;FLOAT,rename:Strand,convert:POINT;INT,
    /// remove,surface:Ball,uv:UVMap,custom?"`: the tab's own commands in order,
    /// each followed by what the tab then reads (`[bk-hair]`). Also
    /// `active:<name>`, `surface` (None), `name:<data-block>`,
    /// `browse:<data-block>`, `single`, `fake`, `undo`; `custom?` and
    /// `convert?` open the two forms and leave them open for a screenshot.
    private func runDebugOps() async {
        let args = ProcessInfo.processInfo.arguments
        guard state != nil, !Self.ran, let i = args.firstIndex(of: "-hair-data-ops"), i + 1 < args.count else { return }
        Self.ran = true
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        for op in args[i + 1].split(separator: ",").map(String.init) {
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
            read()
            guard let s = state else { return }
            let parts = op.split(separator: ":", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : "", fields = value.split(separator: ";").map(String.init)
            let active = s.active ?? ""
            var command: BlenderCommand?
            switch parts[0] {
            case "add" where fields.count == 3: command = bpy(s).add(fields[0], domain: fields[1], type: fields[2])
            case "convert" where fields.count == 2: command = bpy(s).convert(active, domain: fields[0], type: fields[1])
            case "remove": command = bpy(s).remove(active)
            case "active": command = bpy(s).activate(value)
            case "rename": command = bpy(s).rename(active, to: value)
            case "surface": command = bpy(s).setSurface(value.isEmpty ? nil : value)
            case "uv": command = bpy(s).setUVMap(value)
            case "name": command = bpy(s).renameData(to: value)
            case "browse": command = bpy(s).browse(value)
            case "single": command = bpy(s).makeSingleUser
            case "fake": command = bpy(s).setFakeUser(!s.fake)
            case "undo": session.performUndo()
            case "custom?": draft = AttributeForm.Draft(); form = .add
            case "convert?":
                if let a = s.activeAttribute {
                    draft = AttributeForm.Draft(name: a.name, domain: a.domain, type: a.type)
                    form = .convert
                }
            default: break
            }
            let outcome = command.flatMap { send($0) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            read()
            print("[bk-hair] \(op): " + (outcome.map { $0.succeeded ? "done" : "refused: \($0.error ?? "?")" } ?? "-")
                  + (state.map { now in
                      " · \(now.data), \(now.users) users\(now.fake ? ", fake" : "") · Surface \(now.surface ?? "None"),"
                          + " UV Map '\(now.uvMap)' of \(now.uvMaps) · "
                          + now.attributes.map { "\($0.name)=\($0.domain)/\($0.type)" }.joined(separator: " ")
                          + ", active \(now.active ?? "none")"
                  } ?? "")
                  + (object.hairInfo.map { " · \($0.strands) curves, \($0.points) points, \($0.shown) drawn" } ?? " · no hair"))
            fflush(stdout)
        }
        print("[bk-hair] finished")
        fflush(stdout)
    }
    #endif
}

/// Blender's two dialogs about an attribute: Add Attribute (its Name, Domain
/// and Data Type) and Convert Attribute Domain (the last two).
struct AttributeForm: View {
    struct Draft: Equatable {
        var name = "Attribute", domain = "POINT", type = "FLOAT"
    }
    let title: String, confirm: String
    let named: Bool
    @Binding var draft: Draft
    let domains: [RenderSettings.Choice], types: [RenderSettings.Choice]
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(BTheme.Font.ui(14, weight: .semibold)).foregroundStyle(BTheme.text)
            if named {
                HStack(spacing: 8) {
                    Text("Name").font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim)
                    TextField("", text: $draft.name)
                        .textFieldStyle(.plain).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.text)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .submitLabel(.done).onSubmit { if ready { done() } }
                        .padding(.horizontal, 8).frame(height: BTheme.Metric.touchField)
                        .background(BTheme.field, in: RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                        .accessibilityLabel("Name")
                }
            }
            SettingMenu(label: "Domain", choices: domains, selected: draft.domain) { draft.domain = $0 }
            SettingMenu(label: "Data Type", choices: types, selected: draft.type) { draft.type = $0 }
            BButton(confirm, action: done).disabled(!ready)
        }
        .padding(14)
        .frame(width: 280)
        .presentationCompactAdaptation(.popover)
    }

    private var ready: Bool { !named || !draft.name.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Render Properties ▸ Curves (`RENDER_PT_eevee_hair`, and Cycles' own with
/// its Viewport Display): how a render draws hair, and by Shape and Additional
/// Subdivision how the 3D View does.
struct HairCurvesRenderPanel: View {
    var session: BpySession
    var engine: String
    var bridge: BpyBridge?
    /// The Render tab's own write: one property, one undo step.
    var write: (_ python: String, _ undo: String) -> Void

    @State private var shown: HairRenderState?

    /// `-render-curves`: open, for a screenshot. Blender has it closed.
    private static let open: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-render-curves")
        #else
        return false
        #endif
    }()

    var body: some View {
        BPanel("Curves", open: Self.open) {
            VStack(alignment: .leading, spacing: 4) {
                if engine == "CYCLES", let cycles = shown?.cycles {
                    SettingMenu(label: "Shape", choices: HairRenderState.cyclesShapes, selected: cycles.shape) {
                        set("cycles_curves.shape", choice: $0, undo: HairRenderState.cyclesShapeUndo)
                    }
                    if cycles.shape == "RIBBONS" {
                        SettingNumber(label: "Curve Subdivisions", value: Double(cycles.subdivisions), step: 0.1, unit: .count) {
                            set("cycles_curves.subdivisions", int: Int(min(max($0, 0), 24)),
                                undo: HairRenderState.cyclesSubdivisionUndo)
                        }
                    }
                    SubHeading("Viewport Display")
                }
                if let shown {
                    SettingSegments(label: "Shape", choices: HairRenderState.shapes, selected: shown.shape) {
                        set("render.hair_type", choice: $0, undo: HairRenderState.shapeUndo)
                    }
                    SettingNumber(label: "Additional Subdivision", value: Double(shown.subdivision), step: 0.05, unit: .count) {
                        set("render.hair_subdiv", int: Int(min(max($0, 0), 3)), undo: HairRenderState.subdivisionUndo)
                    }
                }
            }
            .background(KeyedRefresh(key: { [session.backendRevision, session.isRunning ? 1 : 0] }, refresh: { read() }))
        }
        .id("render-curves")
    }

    private func set(_ path: String, choice: String, undo: String) {
        write(RenderSettingsBpy.set(path, choice: choice), undo)
        read()
    }

    private func set(_ path: String, int value: Int, undo: String) {
        write(RenderSettingsBpy.set(path, int: value), undo)
        read()
    }

    private func read() {
        guard session.usesRealBlender, !session.isRunning,
              let read = LibraryFiles.decode(HairRenderState.self, from: bridge?.capture(HairRenderState.read)) else { return }
        if read != shown { shown = read }
    }
}
