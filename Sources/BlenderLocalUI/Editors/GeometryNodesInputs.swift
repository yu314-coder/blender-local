import SwiftUI

/// A Geometry Nodes modifier's panel in the Modifiers tab, as Blender draws it
/// (`GeometryNodesPanel`): the Node Group row where the modifier shows one, the
/// group's inputs with their panels inside each other, what its nodes warn of,
/// and Output Attributes.
///
/// Blender holds all of it, the triangle of each panel too. A control sends
/// one of `GeometryNodesPanelBpy`'s commands and the panel is read again, so a
/// change the vertex budget refuses shows the old value and the reason. A
/// number is sent when the finger lifts and never while it moves: one input
/// can have every hair made again.
struct GeometryNodesInputs: View {
    var object: String
    var modifier: String
    var session: BpySession
    var bridge: BpyBridge?

    @State private var panel: GeometryNodesPanel?
    @State private var message = ""
    /// Counts the changes refused. The rows are made anew after one, so a
    /// switch or a text field that already shows the change goes back to what
    /// Blender holds.
    @State private var refusals = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let panel {
                VStack(alignment: .leading, spacing: 4) { rows(panel) }.id(refusals)
            }
            if !message.isEmpty { note(message) }
        }
        .disabled(session.isRunning)
        .background(KeyedRefresh(key: { refreshKey }, refresh: { read() }))
        #if DEBUG
        .task(id: panel != nil) { await runDebugOps() }
        #endif
    }

    @ViewBuilder private func rows(_ panel: GeometryNodesPanel) -> some View {
        let rows = NodesPanelRows(object: object, modifier: modifier, panel: panel, latest: { self.panel }, send: send)
        if panel.selector == true {
            NodesDataBlockRow(label: "Node Group", names: panel.groups ?? [], picked: panel.group ?? "") { name in
                send(ShaderEditorBpy.geometryAssign(name, modifier: modifier, object: object))
            }
        }
        NodesItems(items: panel.items, rows: rows)
        if panel.group != nil, panel.items.isEmpty {
            note("The group has no inputs. Its nodes are edited in the Geometry Nodes tab.")
        }
        if let warnings = panel.warnings { NodesWarnings(warnings: warnings, rows: rows) }
        if let outputs = panel.outputs { NodesOutputs(outputs: outputs, rows: rows) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(BTheme.Font.ui(12)).foregroundStyle(BTheme.textDim)
            .fixedSize(horizontal: false, vertical: true)
    }

    private struct RefreshKey: Equatable {
        var object: String, modifier: String, revision: Int, running: Bool
    }

    private var refreshKey: RefreshKey {
        RefreshKey(object: object, modifier: modifier, revision: session.backendRevision, running: session.isRunning)
    }

    private func read() {
        guard let bridge, !session.isRunning,
              let text = bridge.capture(GeometryNodesPanelBpy.state(object: object, modifier: modifier)),
              let read = GeometryNodesPanel.read(text), read != panel else { return }
        panel = read
    }

    private func send(_ command: MaterialBpy.Command) {
        guard let bridge, !session.isRunning else { return }
        let outcome = bridge.run(command.call, undo: command.undo, executing: command.executed)
        message = outcome.succeeded ? "" : (outcome.error ?? "")
        if !outcome.succeeded { refusals += 1 }
        read()
    }
}

/// What the rows draw from, and how they send a change.
private struct NodesPanelRows {
    let object: String
    let modifier: String
    let panel: GeometryNodesPanel
    /// The panel as Blender last gave it, which may be newer than the one
    /// drawn: a text field ends its edit on Return, and once more as the
    /// keyboard leaves it.
    let latest: () -> GeometryNodesPanel?
    let send: (MaterialBpy.Command) -> Void

    private func now(_ input: GeometryNodesPanel.Input) -> GeometryNodesPanel.Input? {
        latest()?.inputs.first { $0.id == input.id }
    }

    func set(_ input: GeometryNodesPanel.Input, _ python: String) {
        send(GeometryNodesPanelBpy.setValue(input.id, label: input.label, value: python, modifier: modifier, object: object))
    }

    func set(_ input: GeometryNodesPanel.Input, text: String) {
        guard now(input)?.value?.text != text else { return }
        set(input, Bpy.quote(text))
    }

    func set(_ input: GeometryNodesPanel.Input, layer: String) {
        guard now(input)?.value?.text != layer else { return }
        send(GeometryNodesPanelBpy.setLayer(input.id, to: layer, modifier: modifier, object: object))
    }

    func set(_ input: GeometryNodesPanel.Input, attribute name: String) {
        guard now(input)?.attribute != name else { return }
        send(GeometryNodesPanelBpy.setAttribute(input.id, to: name, modifier: modifier, object: object))
    }

    func set(_ output: GeometryNodesPanel.Outputs.Output, attribute name: String) {
        guard latest()?.outputs?.items.first(where: { $0.id == output.id })?.attribute != name else { return }
        send(GeometryNodesPanelBpy.setAttribute(output.id, to: name, output: true, modifier: modifier, object: object))
    }

    func toggleAttribute(_ input: GeometryNodesPanel.Input) {
        send(GeometryNodesPanelBpy.toggleAttribute(input.id, modifier: modifier, object: object))
    }

    func set(_ panel: String, open: Bool) {
        send(GeometryNodesPanelBpy.setOpen(panel, open, modifier: modifier, object: object))
    }

    func open(_ input: GeometryNodesPanel.Input, image path: String?, _ refusal: String?) {
        if let path {
            send(GeometryNodesPanelBpy.openImage(input.id, path: path, modifier: modifier, object: object))
        } else {
            send(MaterialBpy.openImageRefused(refusal ?? "Open Image: the picture could not be read."))
        }
    }
}

/// The rows of one level of the interface, with the panels among them.
private struct NodesItems: View {
    let items: [GeometryNodesPanel.Item]
    let rows: NodesPanelRows

    var body: some View {
        ForEach(items) { item in
            switch item {
            case .input(let input):
                NodesInputRow(input: input, rows: rows)
                    // Blender greys what changes nothing now, and still edits it.
                    .opacity(input.used ? 1 : 0.5)
            case .panel(let panel):
                NodesPanelView(title: Translation.iface(panel.label), open: panel.open, used: panel.used,
                               toggle: panel.toggle, setToggle: { on in
                                   guard let toggle = panel.toggle else { return }
                                   rows.send(GeometryNodesPanelBpy.setValue(toggle.id, label: toggle.label,
                                                                            value: on ? "True" : "False",
                                                                            modifier: rows.modifier, object: rows.object))
                               }, setOpen: { rows.set(panel.id, open: $0) }) {
                    NodesItems(items: panel.items, rows: rows)
                }
            }
        }
    }
}

/// A panel inside the modifier's, with the triangle Blender keeps for it and
/// the checkbox its header may have.
private struct NodesPanelView<Content: View>: View {
    /// In the app's language.
    let title: String
    let open: Bool
    var used = true
    var toggle: GeometryNodesPanel.Panel.Toggle? = nil
    var setToggle: (Bool) -> Void = { _ in }
    let setOpen: (Bool) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Button { setOpen(!open) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 12)
                        Text(verbatim: title).font(BTheme.Font.ui(13)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(BTheme.text)
                    .frame(height: BTheme.Metric.touchField)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityValue(open ? "Open" : "Closed")
                if let toggle {
                    Toggle("", isOn: Binding(get: { toggle.on }, set: { if $0 != toggle.on { setToggle($0) } }))
                        .labelsHidden()
                        .scaleEffect(0.8)
                        .accessibilityLabel(toggle.label)
                }
            }
            .opacity(used ? 1 : 0.5)
            if open {
                VStack(alignment: .leading, spacing: 4) { content }
                    .padding(.leading, 10)
            }
        }
    }
}

/// One of the group's inputs: a control for its type, or the attribute it
/// reads, and the button between the two where the group takes a field.
private struct NodesInputRow: View {
    let input: GeometryNodesPanel.Input
    let rows: NodesPanelRows

    var body: some View {
        if let attribute = input.attribute {
            VStack(alignment: .leading, spacing: 2) {
                heading
                NodesAttributeField(name: attribute, label: input.label, offered: rows.panel.attributes ?? []) {
                    rows.set(input, attribute: $0)
                }
            }
        } else if let vector = input.value?.vector, !input.isColour {
            VStack(alignment: .leading, spacing: 2) {
                heading
                ForEach(Array(vector.prefix(4).enumerated()), id: \.offset) { axis, component in
                    NodesNumberField(input: input, label: ["X", "Y", "Z", "W"][axis], value: component) { sent in
                        var next = vector
                        next[axis] = sent
                        rows.set(input, list(next))
                    }
                }
            }
        } else {
            HStack(spacing: 4) {
                control
                if input.field == true { attributeButton }
            }
            if input.list == "Image" {
                ImageOpenRow { rows.open(input, image: $0, $1) }
            }
        }
    }

    /// The name over a row that needs its whole width, with its button.
    private var heading: some View {
        HStack(spacing: 4) {
            Text(input.label).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim).lineLimit(1)
            Spacer(minLength: 4)
            if input.field == true { attributeButton }
        }
        .frame(minHeight: BTheme.Metric.touchField)
    }

    @ViewBuilder private var control: some View {
        let text = input.value?.text ?? ""
        switch input.type {
        case .number, .whole:
            if let colour = input.value?.vector {
                colourRow(colour)
            } else {
                NodesNumberField(input: input, label: input.label, value: input.value?.number ?? 0) { sent in
                    rows.set(input, input.type == .whole ? "\(Int(sent.rounded()))" : MaterialBpy.f(sent))
                }
            }
        case .flag:
            SettingToggle(label: input.label, on: input.value?.bool ?? false) { rows.set(input, $0 ? "True" : "False") }
        case .menu:
            let choices = (input.options ?? []).compactMap { $0.count > 1 ? RenderSettings.Choice($0[0], $0[1]) : nil }
            if input.expanded == true {
                SettingSegments(label: input.label, choices: choices, selected: text) { rows.set(input, Bpy.quote($0)) }
            } else {
                SettingMenu(label: input.label, choices: choices, selected: text) { rows.set(input, Bpy.quote($0)) }
            }
        case .text:
            NodesTextRow(label: input.label, text: text) { rows.set(input, text: $0) }
        case .dataBlock:
            NodesDataBlockRow(label: input.label, names: rows.panel.lists?[input.list ?? ""] ?? [], picked: text) {
                rows.set(input, Bpy.quote($0))
            }
        case .layer:
            NodesTextRow(label: input.label, text: text, offered: (rows.panel.layers ?? []).map { [$0] }) {
                rows.set(input, layer: $0)
            }
        }
    }

    private func colourRow(_ linear: [Double]) -> some View {
        let c = (linear + [0, 0, 0, 1].suffix(max(0, 4 - linear.count))).map(Float.init)
        return HStack(spacing: 6) {
            Text(input.label).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim)
            Spacer(minLength: 4)
            MaterialColorField(label: input.label, linear: SIMD4(c[0], c[1], c[2], c[3]), opacity: true,
                               showsLabel: false, preview: { _ in }, commit: { picked in
                let l = ColorSpace.linear(SIMD3(picked.x, picked.y, picked.z))
                rows.set(input, list([Double(l.x), Double(l.y), Double(l.z), Double(picked.w)]))
            })
            .frame(maxWidth: 120)
        }
        .frame(minHeight: BTheme.Metric.touchField)
    }

    private func list(_ values: [Double]) -> String {
        "[" + values.map { input.type == .whole ? "\(Int($0.rounded()))" : MaterialBpy.f($0) }.joined(separator: ", ") + "]"
    }

    /// Blender's button at the row's end.
    private var attributeButton: some View {
        let on = input.attribute != nil
        return Button { rows.toggleAttribute(input) } label: {
            Image(systemName: "tablecells")
                .font(.system(size: 13))
                .foregroundStyle(on ? Color.white : BTheme.textDim)
                .frame(width: BTheme.Metric.touchField, height: BTheme.Metric.touchField)
                .background(on ? BTheme.select : BTheme.widget)
                .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("Input Attribute Toggle")
        .accessibilityValue(on ? "On" : "Off")
    }
}

/// A number held in Blender: a draft while a finger is on it, sent once when
/// it lifts. A drag stays in the input's soft range, and only the hard one
/// holds a typed number, as in Blender.
private struct NodesNumberField: View {
    let input: GeometryNodesPanel.Input
    let label: String
    let value: Double
    let commit: (Double) -> Void
    @State private var draft: Double?

    var body: some View {
        BNumberField(label, value: Binding(get: { Float(draft ?? value) },
                                           set: { draft = input.dragged(Double($0), from: value) }),
                     step: Float(input.step(from: value)), unit: input.unit(of: draft ?? value),
                     slider: input.slider.map { Float($0.lowerBound)...Float($0.upperBound) }) { number in
            let sent = input.typed(Double(number))
            draft = nil
            if abs(sent - value) > 1e-9 { commit(sent) }
        }
    }
}

/// A name typed or picked: a field, and a menu of the names there are, each
/// with what it is.
private struct NodesAttributeField: View {
    let name: String
    let label: String
    /// The name, then what a line under it says: an attribute's domain and type.
    let offered: [[String]]
    let commit: (String) -> Void

    var body: some View {
        HStack(spacing: 2) {
            SocketTextField(text: name, commit: commit)
                .accessibilityLabel(label)
            if !offered.isEmpty {
                Menu {
                    ForEach(offered, id: \.self) { attribute in
                        Button { commit(attribute[0]) } label: {
                            Text(verbatim: attribute[0])
                            if attribute.count > 1 {
                                Text(verbatim: attribute.dropFirst().map(Translation.iface).joined(separator: ", "))
                            }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(BTheme.textDim)
                        .frame(width: BTheme.Metric.touchField, height: BTheme.Metric.touchField)
                        .background(BTheme.widget)
                        .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(label)
            }
        }
    }
}

/// A string or a layer's name, after its label.
private struct NodesTextRow: View {
    let label: String
    let text: String
    var offered: [[String]] = []
    let commit: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim).lineLimit(1)
                .frame(maxWidth: 110, alignment: .leading)
            NodesAttributeField(name: text, label: label, offered: offered, commit: commit)
        }
        .frame(minHeight: BTheme.Metric.touchField)
    }
}

/// A data-block picked from the file's: Blender's search field, as a menu.
private struct NodesDataBlockRow: View {
    let label: String
    let names: [String]
    /// "" for none.
    let picked: String
    let set: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim)
            Spacer(minLength: 4)
            Menu {
                choice("", Translation.iface("None"))
                ForEach(names, id: \.self) { choice($0, $0) }
            } label: {
                SettingValueLabel(name: picked.isEmpty ? Translation.iface("None") : picked)
            }
            .menuStyle(BlenderMenuStyle())
            .accessibilityLabel(label)
        }
        .frame(minHeight: BTheme.Metric.touchField)
    }

    private func choice(_ name: String, _ title: String) -> some View {
        Button { if name != picked { set(name) } } label: {
            if name == picked {
                Label { Text(verbatim: title) } icon: { Image(systemName: "checkmark") }
            } else {
                Text(verbatim: title)
            }
        }
    }
}

/// "Errors (1), Warnings (2)": what the group's nodes say about the last time
/// they ran.
private struct NodesWarnings: View {
    let warnings: GeometryNodesPanel.Warnings
    let rows: NodesPanelRows

    private var title: String {
        warnings.counts.map { "\(Translation.iface($0.name)) (\($0.count))" }.joined(separator: ", ")
    }

    var body: some View {
        NodesPanelView(title: title, open: warnings.open,
                       setOpen: { rows.set(GeometryNodesPanelBpy.warningsPanel, open: $0) }) {
            ForEach(Array(warnings.items.enumerated()), id: \.offset) { _, warning in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: icon(warning.first)).font(.system(size: 11)).foregroundStyle(colour(warning.first))
                    Text(warning.last ?? "").font(BTheme.Font.ui(12)).foregroundStyle(BTheme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func icon(_ kind: String?) -> String {
        switch kind {
        case "ERROR": return "xmark.octagon.fill"
        case "WARNING": return "exclamationmark.triangle.fill"
        default: return "info.circle.fill"
        }
    }

    private func colour(_ kind: String?) -> Color {
        switch kind {
        case "ERROR": return BTheme.error
        case "WARNING": return BTheme.active
        default: return BTheme.textDim
        }
    }
}

/// Output Attributes: the attribute each output of the group is kept as, for
/// what comes after the modifier.
private struct NodesOutputs: View {
    let outputs: GeometryNodesPanel.Outputs
    let rows: NodesPanelRows

    var body: some View {
        NodesPanelView(title: Translation.iface("Output Attributes"), open: outputs.open,
                       setOpen: { rows.set(GeometryNodesPanelBpy.outputsPanel, open: $0) }) {
            ForEach(outputs.items) { output in
                VStack(alignment: .leading, spacing: 2) {
                    Text(output.label).font(BTheme.Font.ui(13)).foregroundStyle(BTheme.textDim).lineLimit(1)
                    NodesAttributeField(name: output.attribute, label: output.label,
                                        offered: rows.panel.attributes ?? []) {
                        rows.set(output, attribute: $0)
                    }
                }
            }
        }
    }
}

#if DEBUG
private enum NodesPanelDebug {
    @MainActor static var ran: Set<String> = []
}

extension GeometryNodesInputs {
    /// `-nodes-panel-ops "Modifier:step;step;…"`: the panel's rows used
    /// through the commands they send, once the modifier called `Modifier` is
    /// drawn. A step is `Row=value` (a number, true or false, a choice's or a
    /// data-block's name, a text), `Row@` (the button at the row's end),
    /// `Row@name` (the attribute it reads), `Panel+` or `Panel-` (its
    /// triangle). A row is called by its label, or `Panel/Label` where two
    /// share one; a panel's own checkbox by the panel's. Each step prints what
    /// Blender answered, the banner's words and the row as it is read again;
    /// the whole panel is printed before the first and after the last.
    fileprivate func runDebugOps() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard panel != nil, let i = arguments.firstIndex(of: "-nodes-panel-ops"), i + 1 < arguments.count,
              arguments[i + 1].hasPrefix(modifier + ":"), NodesPanelDebug.ran.insert(modifier).inserted else { return }
        // After a `-eval64` script, which starts a second after launch.
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        read()
        print("[bk] nodes-panel \(modifier):\n" + (panel.map { describe($0.items, "  ") } ?? "  gone"))
        for step in arguments[i + 1].dropFirst(modifier.count + 1).split(separator: ";").map(String.init) {
            guard let command = command(for: step) else {
                print("[bk] nodes-panel \(step): no such row or value")
                continue
            }
            let start = Date()
            send(command)
            print("[bk] nodes-panel \(step): \(message.isEmpty ? "done" : "refused: \(message)") — step "
                  + "\(command.undo ?? "none"), \(Int(Date().timeIntervalSince(start) * 1000)) ms; it reads "
                  + (panel.flatMap { find(step, in: $0.items, [])?.reads } ?? "nothing"))
            fflush(stdout)
            try? await Task.sleep(nanoseconds: 300_000_000)
            while session.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        print("[bk] nodes-panel \(modifier) finished:\n" + (panel.map { describe($0.items, "  ") } ?? "  gone"))
        fflush(stdout)
    }

    private enum Row {
        case input(GeometryNodesPanel.Input), panel(GeometryNodesPanel.Panel)

        var reads: String {
            switch self {
            case .input(let input): return GeometryNodesInputs.shown(input)
            case .panel(let panel):
                return (panel.open ? "open" : "closed") + (panel.toggle.map { $0.on ? ", on" : ", off" } ?? "")
            }
        }
    }

    private static func shown(_ input: GeometryNodesPanel.Input) -> String {
        if let attribute = input.attribute { return "attribute \"\(attribute)\"" }
        switch input.value {
        case .number(let v): return input.unit(of: v).format(Float(v))
        case .bool(let on): return on ? "on" : "off"
        case .text(let text): return "\"\(text)\""
        case .vector(let v): return v.map { input.unit(of: $0).format(Float($0)) }.joined(separator: ", ")
        case nil: return "no value"
        }
    }

    private func describe(_ items: [GeometryNodesPanel.Item], _ indent: String) -> String {
        items.map { item -> String in
            switch item {
            case .input(let input):
                return indent + input.label + ": " + Self.shown(input) + (input.used ? "" : " (greyed)")
            case .panel(let panel):
                let inside = panel.items.isEmpty ? "" : "\n" + describe(panel.items, indent + "  ")
                return indent + "[" + panel.label + "] " + Row.panel(panel).reads + (panel.used ? "" : " (greyed)") + inside
            }
        }.joined(separator: "\n")
    }

    private func name(of step: String) -> String {
        String(step.prefix { $0 != "=" && $0 != "@" }).trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
    }

    private func find(_ step: String, in items: [GeometryNodesPanel.Item], _ path: [String]) -> Row? {
        let wanted = name(of: step)
        for item in items {
            switch item {
            case .input(let input):
                if input.label == wanted || (path + [input.label]).joined(separator: "/") == wanted { return .input(input) }
            case .panel(let panel):
                if panel.label == wanted, !step.contains("@") { return .panel(panel) }
                if let found = find(step, in: panel.items, path + [panel.label]) { return found }
            }
        }
        return nil
    }

    private func command(for step: String) -> MaterialBpy.Command? {
        guard let panel, let row = find(step, in: panel.items, []) else { return nil }
        let value = step.firstIndex(of: "=").map { String(step[step.index(after: $0)...]) }
        switch row {
        case .panel(let inner):
            if let value, let toggle = inner.toggle {
                return GeometryNodesPanelBpy.setValue(toggle.id, label: toggle.label, value: value == "true" ? "True" : "False",
                                                      modifier: modifier, object: object)
            }
            guard step.hasSuffix("+") || step.hasSuffix("-") else { return nil }
            return GeometryNodesPanelBpy.setOpen(inner.id, step.hasSuffix("+"), modifier: modifier, object: object)
        case .input(let input):
            if let at = step.firstIndex(of: "@") {
                let name = String(step[step.index(after: at)...])
                return name.isEmpty
                    ? GeometryNodesPanelBpy.toggleAttribute(input.id, modifier: modifier, object: object)
                    : GeometryNodesPanelBpy.setAttribute(input.id, to: name, modifier: modifier, object: object)
            }
            guard let value else { return nil }
            let python: String
            switch input.type {
            case .whole, .number:
                if let vector = input.value?.vector {
                    let parts = value.split(separator: " ").compactMap { Double($0) }
                    guard parts.count == vector.count else { return nil }
                    python = "[" + parts.map(MaterialBpy.f).joined(separator: ", ") + "]"
                } else {
                    guard let number = Double(value).map(input.typed) else { return nil }
                    python = input.type == .whole ? "\(Int(number.rounded()))" : MaterialBpy.f(number)
                }
            case .flag: python = value == "true" ? "True" : "False"
            case .menu:
                guard let choice = input.options?.first(where: { $0.last == value }) else { return nil }
                python = Bpy.quote(choice[0])
            case .text, .dataBlock: python = Bpy.quote(value)
            case .layer: return GeometryNodesPanelBpy.setLayer(input.id, to: value, modifier: modifier, object: object)
            }
            return GeometryNodesPanelBpy.setValue(input.id, label: input.label, value: python, modifier: modifier,
                                                  object: object)
        }
    }
}
#endif
