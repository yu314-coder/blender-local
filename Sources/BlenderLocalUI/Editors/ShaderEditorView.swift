import SwiftUI
import UniformTypeIdentifiers

/// Blender's Shader Editor for the active object's active material: its node
/// tree on a canvas, Blender's Add menu, links dragged between sockets, and
/// the active node's buttons and inputs beside it.
///
/// Docked under the 3D View as the Timeline is. The tree, the nodes' places,
/// the sockets and every change are Blender's (`_blenderkit_nodes`); the
/// canvas lays a node's rows out itself (`NodeLayout`), because a headless
/// Blender never measures them.
///
/// Touch: drag empty space to pan, pinch to zoom, tap a node to select it,
/// drag a node to move the selection, drag from a socket to link, drag a link
/// off its input to cut it.
struct ShaderEditorView: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    var close: () -> Void
    /// Opens a menu over the workspace, as the 3D View's open (Shift+A).
    var openMenu: (PopupMenuModel) -> Void = { _ in }
    /// The Geometry Node Editor: the active object's Geometry Nodes
    /// modifier's group in place of a material's tree.
    var geometry = false
    /// The node canvas's corner in the workspace's coordinates.
    @State private var canvasOrigin = CGPoint.zero

    @State private var state: NodeTreeState?
    @State private var tick = 0
    @State private var menus: [NodeAddMenu] = []
    /// Blender's `space.shader_type`: the object's material, or the world.
    @State private var worldShader = false
    @State private var menusFor: ShaderEditorBpy.Kind?
    /// What the editor shows (`space.tree_type` and `space.shader_type`).
    private var kind: ShaderEditorBpy.Kind { geometry ? .geometry : worldShader ? .world : .object }
    /// A group socket being renamed, and the name typed for it.
    @State private var renaming: NodeTreeState.Interface.Item?
    @State private var renamingGroup = false
    @State private var typedName = ""
    /// View point = canvas point × zoom + pan.
    @State private var pan = CGPoint.zero
    @State private var zoom: CGFloat = 1
    @State private var pinchStart: CGFloat?
    @State private var framed: String?
    @State private var gesture: Gesture?
    @State private var showsNode = true
    /// The active node's settings as a sheet, where the editor is too narrow
    /// for them beside the tree (an iPhone, a narrow split).
    @State private var showsSheet = false
    @State private var size = CGSize.zero

    /// What a drag on the canvas is doing, decided where it starts.
    private enum Gesture: Equatable {
        case pan(start: CGPoint)
        /// Nodes carried by `by` canvas units; `tapped` is the node under the
        /// finger, selected on a tap.
        case move(names: [String], tapped: String, by: CGSize)
        /// A link from an output, its loose end at `to` (canvas space).
        case wireOut(node: String, socket: Int, type: String, to: CGPoint)
        /// A link to an input, its loose end at `to`. `cut` is the link that
        /// was pulled off that input, removed if the drag ends on nothing.
        case wireIn(node: String, socket: Int, type: String, to: CGPoint)
        /// A number dragged on its node's field, as Blender's fields drag.
        case value(node: String, socket: Int, integer: Bool, from: Double, now: Double)
        /// A Color Ramp's stop dragged along its band (or its Pos field).
        case stop(node: String, index: Int, from: Double, now: Double, perPoint: Double)
        /// A curve widget's point dragged on its node: where it is now, in the curve's values.
        case curvePoint(node: String, curve: Int, index: Int, x: Double, y: Double, moved: Bool)
    }

    /// An input being edited in a popover at its row (view space).
    private struct RowEdit: Identifiable {
        var node: String
        var socket: Int
        var rect: CGRect
        /// A menu of the node's own instead: its place among them.
        var prop: Int?
        /// A menu drawn inside one of the node's panels, by its identifier.
        var panelProp: String?
        /// One of the node's own numbers, by its identifier.
        var number: String?
        var id: String { "\(node)#\(socket)#\(prop ?? -1)#\(panelProp ?? "")#\(number ?? "")" }
    }
    @State private var rowEdit: RowEdit?
    /// The panels opened on their nodes, by material, node and panel.
    @State private var openPanels: Set<String> = []
    /// Each Color Ramp's active stop, by its node's name.
    @State private var rampActive: [String: Int] = [:]
    /// The IES Texture node a light profile is being picked for.
    @State private var pickingIES: String?
    /// The curve each curve node shows on its body.
    @State private var curveChannel: [String: Int] = [:]
    /// The link a tap picked, to cut: Blender cuts one with a drawn line,
    /// which a finger has no key for.
    @State private var pickedLink: String?
    /// Search (the Add menu's, and a link dragged to empty space): the place
    /// and the link's loose end the chosen node takes.
    @State private var searching: NodeSearch?
    /// What a pointer is over, or a dragged link's end would plug into: a
    /// socket (canvas space) or a link, drawn lit so a cursor shows what a
    /// press there takes hold of.
    @State private var litSocket: CGPoint?
    @State private var litLink: String?
    /// The object's slots and the file's materials, for the header.
    @State private var slots: MaterialPanelState?

    private static func panelKey(_ material: String, _ node: String, _ panel: String) -> String {
        material + "\u{1}" + node + "\u{1}" + panel
    }

    /// The tree as read, with the panels this editor holds open.
    private var tree: NodeTreeState.Tree? {
        guard var tree = state?.tree else { return nil }
        guard !openPanels.isEmpty else { return tree }
        for i in tree.nodes.indices {
            let node = tree.nodes[i]
            let open = node.panelNames.filter { openPanels.contains(Self.panelKey(tree.material, node.name, $0)) }
            if !open.isEmpty { tree.nodes[i].open = open }
        }
        return tree
    }
    private var editing: Bool { state?.editing ?? false }
    private var usable: Bool { scene.mode == .object || scene.mode == .edit }
    /// Too narrow for the node's settings beside the tree.
    private var narrow: Bool { size.width <= 520 }

    var body: some View {
        // Each time it is drawn: the view is a value, and a closure kept from
        // its first appearance would hold the bridge it had then (none).
        let _ = (ShaderEditorPointer.openAdd = { openAddMenu() })
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                canvas
                if showsNode, let tree, let node = tree.inspector, !narrow {
                    BEditorDivider(.vertical)
                    nodePanel(node, material: tree.material)
                        .frame(width: min(300, size.width * 0.42))
                }
            }
        }
        .background(Color(red: 0.102, green: 0.102, blue: 0.102))
        .overlay(alignment: .top) { Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1) }
        .background(GeometryReader { geo in
            Color.clear.onAppear { size = geo.size }.onChange(of: geo.size) { _, s in size = s }
        })
        .background(KeyedRefresh(key: { refreshKey }, refresh: { read() }))
        .onDisappear { ShaderEditorPointer.openAdd = nil; ShaderEditorPointer.inside = false }
        .disabled(session.isRunning)
        .sheet(item: $searching) { target in nodeSearch(target) }
        .alert("Rename", isPresented: Binding(get: { renaming != nil || renamingGroup },
                                              set: { if !$0 { renaming = nil; renamingGroup = false } })) {
            TextField("Name", text: $typedName)
            Button("OK") {
                if let item = renaming, let group = state?.group {
                    send(ShaderEditorBpy.interfaceRename(item.index, to: typedName, group: group))
                } else if renamingGroup, let group = state?.group {
                    send(ShaderEditorBpy.geometryRename(group, to: typedName))
                }
                renaming = nil; renamingGroup = false
            }
            Button("Cancel", role: .cancel) { renaming = nil; renamingGroup = false }
        }
        .sheet(isPresented: $showsSheet) {
            Group {
                if let tree, let node = tree.inspector {
                    nodePanel(node, material: tree.material)
                } else {
                    BTheme.properties
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .preferredColorScheme(.dark)
        }
        #if DEBUG
        .task(id: state?.object != nil) { await runDebugOps() }
        #endif
    }

    // MARK: Blender

    private struct RefreshKey: Equatable {
        var revision: Int
        var running: Bool
        var object: String?
        var mode: InteractionMode
        var tick: Int
        var world: Bool
        var geometry: Bool
    }

    private var refreshKey: RefreshKey {
        RefreshKey(revision: session.backendRevision, running: session.isRunning, object: scene.active?.name,
                   mode: scene.mode, tick: tick, world: worldShader, geometry: geometry)
    }

    private func read() {
        guard let bridge, session.usesRealBlender, !session.isRunning else { return }
        guard let name = scene.active?.name ?? (worldShader ? "" : nil) else { state = nil; return }
        if menus.isEmpty || menusFor != kind,
           let text = bridge.capture(ShaderEditorBpy.addMenu(kind: kind)) {
            menus = NodeAddMenu.parse(text)
            menusFor = kind
        }
        guard let text = bridge.capture(ShaderEditorBpy.state(object: name, kind: kind)) else { return }
        let parsed = NodeTreeState.parse(text)
        if kind == .object, parsed?.takes != false, let listed = bridge.capture(MaterialBpy.state(object: name)) {
            let now = MaterialPanelState.parse(listed)
            if now != slots { slots = now }
        } else if slots != nil {
            slots = nil
        }
        guard parsed != state else { return }
        state = parsed
        // A material seen for the first time is framed, as a node editor
        // opens on its tree.
        if let tree = parsed?.tree, framed != tree.material {
            framed = tree.material
            open(tree)
        }
    }

    private func send(_ command: MaterialBpy.Command) {
        _ = bridge?.run(command.call, undo: command.undo, executing: command.executed)
        tick &+= 1
    }

    // MARK: header

    private var header: some View {
        HStack(spacing: narrow ? 6 : 14) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 12))
                .foregroundStyle(BTheme.textDim)
                .padding(.leading, 4)
                .accessibilityHidden(true)
            // The material's controls beside them leave the four names no
            // room until the editor is wide.
            HeaderMenus(folded: size.width <= 900) {
            Menu("View") {
                Button("Frame Selected") { if let tree { frameSelected(tree) } }
                Button("Frame All") { if let tree { frameAll(tree) } }
                Divider()
                Toggle("Sidebar", isOn: $showsNode)
            }
            Menu("Select") {
                Button("All") { if let tree { send(ShaderEditorBpy.select(tree.nodes.map(\.name), extend: false, material: tree.material)) } }
                Button("None") { if let tree { send(ShaderEditorBpy.select([], extend: false, material: tree.material)) } }
            }
            .disabled(tree == nil)
            Menu("Add") {
                Button { searching = NodeSearch() } label: {
                    Label("Search…", systemImage: "magnifyingglass")
                }
                Divider()
                ForEach(menus) { menu in addMenu(menu) }
            }
            .disabled(tree == nil || !usable || tree?.library == true)
            Menu("Node") {
                Button("Duplicate") { act { ShaderEditorBpy.duplicate($0, material: $1, editing: editing) } }
                Button("Delete", role: .destructive) { act { ShaderEditorBpy.delete($0, material: $1, editing: editing) } }
                Divider()
                Button("Toggle Node Mute") { act { ShaderEditorBpy.mute($0, material: $1, editing: editing) } }
                Button("Collapse") { act { ShaderEditorBpy.collapse($0, material: $1, editing: editing) } }
            }
            .disabled(tree?.selected.isEmpty != false || !usable)
            }
            Spacer(minLength: 8)
            // Whose material this is, and a way to another object's: an
            // import or a script can leave nothing active.
            if kind != .world {
                ActiveObjectMenu(scene: scene, bridge: bridge, narrow: size.width <= 900,
                                 prefers: geometry ? Self.geometryTypes : Self.materialTypes)
            }
            if geometry {
                geometryControls
            } else {
                shaderType
                if worldShader { worldControls } else { materialControls }
            }
            // The active node's settings: beside the tree, or a sheet where
            // the editor is narrow.
            Button { if narrow { showsSheet = true } else { showsNode.toggle() } } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: BTheme.Metric.touchButton, height: 26)
                    .background(RoundedRectangle(cornerRadius: 4)
                        .fill(showsNode && !narrow ? Color.white.opacity(0.14) : Color.clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(tree?.inspector == nil)
            .accessibilityLabel("Sidebar")
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: BTheme.Metric.touchButton, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .font(BTheme.Font.ui(13))
        .foregroundStyle(BTheme.text)
        .tint(BTheme.text)
        .padding(.horizontal, 6)
        .frame(height: BTheme.Metric.headerHeight)
        .background(BTheme.header)
    }

    /// Blender's node editor header, right of its menus: the active slot,
    /// then the material's data-block — browse, name, fake user, new, unlink.
    @ViewBuilder private var materialControls: some View {
        if let slots, let object = state?.object, state?.takes != false {
            if !slots.slots.isEmpty {
                Menu {
                    ForEach(Array(slots.slots.enumerated()), id: \.offset) { index, slot in
                        Button {
                            if index != slots.active {
                                send(MaterialBpy.setActiveSlot(index, object: object, editing: slots.editing))
                            }
                        } label: {
                            Label(slot.material ?? Translation.iface("Slot") + " \(index + 1)",
                                  systemImage: index == slots.active ? "checkmark" : "")
                        }
                    }
                } label: {
                    headerChip(narrow ? "\(slots.active + 1)" : Translation.iface("Slot") + " \(slots.active + 1)", icon: nil)
                }
                .fixedSize()
                .accessibilityLabel("Slot")
            }
            Menu {
                ForEach(slots.materials, id: \.name) { listed in
                    Button {
                        if listed.name != slots.material?.name {
                            send(MaterialBpy.browse(listed.name, object: object, editing: slots.editing))
                        }
                    } label: {
                        Label(listed.name, systemImage: listed.name == slots.material?.name ? "checkmark" : "")
                    }
                }
            } label: {
                headerChip(narrow ? (slots.material?.name ?? "") : "", icon: "circle.lefthalf.filled")
            }
            .disabled(slots.materials.isEmpty || !usable)
            .accessibilityLabel("Browse Material to be linked")
            if let material = slots.material {
                if !narrow {
                    MaterialNameField(name: material.name) { wanted in
                        send(MaterialBpy.rename(material.name, to: wanted, editing: slots.editing))
                    }
                    .frame(width: min(180, max(90, size.width * 0.16)))
                    headerIcon(material.fakeUser ? "shield.fill" : "shield", "Fake User") {
                        send(MaterialBpy.fakeUser(material.name, !material.fakeUser, editing: slots.editing))
                    }
                    headerIcon("plus.square.on.square", "New Material") { newMaterial() }
                    headerIcon("xmark", "Unlink Data-Block") {
                        send(MaterialBpy.unlink(object: object, editing: slots.editing))
                    }
                }
            } else {
                Button { newMaterial() } label: { headerChip(Translation.iface("New"), icon: "plus") }
                    .buttonStyle(.plain)
                    .disabled(!usable)
            }
        }
    }

    /// The Geometry Node Editor's header: which of the object's Geometry
    /// Nodes modifiers, its node group (browse, rename, New), and the group's
    /// own sockets.
    @ViewBuilder private var geometryControls: some View {
        if let state, let object = state.object, state.takes != false {
            if let modifiers = state.modifiers, modifiers.count > 1 {
                Menu {
                    ForEach(modifiers, id: \.self) { name in
                        Button { send(ShaderEditorBpy.geometryModifier(name, object: object)) } label: {
                            Label { Text(verbatim: name) } icon: { Image(systemName: name == state.modifier ? "checkmark" : "") }
                        }
                    }
                } label: { headerChip(narrow ? "" : (state.modifier ?? ""), icon: "wrench.adjustable") }
                .fixedSize()
                .accessibilityLabel("Modifier")
            }
            if let modifier = state.modifier {
                Menu {
                    ForEach(state.groups ?? [], id: \.self) { name in
                        Button { send(ShaderEditorBpy.geometryAssign(name, modifier: modifier, object: object)) } label: {
                            Label { Text(verbatim: name) } icon: { Image(systemName: name == state.group ? "checkmark" : "") }
                        }
                    }
                    if let group = state.group {
                        Divider()
                        Button("Rename") { typedName = group; renamingGroup = true }
                        Button("Unlink", role: .destructive) {
                            send(ShaderEditorBpy.geometryAssign("", modifier: modifier, object: object))
                        }
                    }
                } label: { headerChip(state.group ?? Translation.iface("Node Group"), icon: "point.3.connected.trianglepath.dotted") }
                .fixedSize()
                .accessibilityLabel("Node Group")
            }
            if let interface = state.interface, let group = state.group {
                groupSockets(interface, group: group)
            }
            Button { send(ShaderEditorBpy.geometryNew(object: object)) } label: {
                headerChip(narrow ? "" : Translation.iface("New"), icon: "plus")
            }
            .buttonStyle(.plain)
            .disabled(!usable)
            .accessibilityLabel("New")
        }
    }

    /// The sidebar's Group tab, as a menu: the group's inputs and outputs,
    /// each renamed, retyped or removed, and a new one added.
    private func groupSockets(_ interface: NodeTreeState.Interface, group: String) -> some View {
        Menu {
            ForEach(["INPUT", "OUTPUT"], id: \.self) { side in
                Section(Translation.iface(side == "INPUT" ? "Inputs" : "Outputs")) {
                    ForEach(interface.items.filter { $0.inOut == side }) { item in
                        Menu {
                            Button("Rename") { typedName = item.name; renaming = item }
                            Menu("Type") {
                                ForEach(interface.types, id: \.self) { type in
                                    Button {
                                        send(ShaderEditorBpy.interfaceType(item.index, to: type[0], group: group))
                                    } label: {
                                        Label(Translation.iface(type[1]), systemImage: type[0] == item.socket ? "checkmark" : "")
                                    }
                                }
                            }
                            Button("Remove", role: .destructive) { send(ShaderEditorBpy.interfaceRemove(item.index, group: group)) }
                        } label: { Text(verbatim: item.name) }
                    }
                    Menu(side == "INPUT" ? "New Input" : "New Output") {
                        ForEach(interface.types, id: \.self) { type in
                            Button(Translation.iface(type[1])) {
                                send(ShaderEditorBpy.interfaceAdd(group: group, output: side == "OUTPUT", socket: type[0],
                                                                  name: type[1] == "Geometry" ? "Geometry" : "Socket"))
                            }
                        }
                    }
                }
            }
        } label: { headerChip(narrow ? "" : Translation.iface("Group"), icon: "list.bullet.indent") }
        .fixedSize()
        .accessibilityLabel("Group Sockets")
    }

    /// Blender's Shader Type menu: Object or World.
    private var shaderType: some View {
        Menu {
            Button { worldShader = false } label: {
                Label(Translation.iface("Object"), systemImage: worldShader ? "" : "checkmark")
            }
            Button { worldShader = true } label: {
                Label(Translation.iface("World"), systemImage: worldShader ? "checkmark" : "")
            }
        } label: {
            headerChip(narrow ? "" : Translation.iface(worldShader ? "World" : "Object"),
                       icon: worldShader ? "globe" : "cube")
        }
        .fixedSize()
        .accessibilityLabel("Shader Type")
    }

    /// With the type set to World: the scene's world, or New where it has none.
    @ViewBuilder private var worldControls: some View {
        if let world = state?.world {
            HStack(spacing: 5) {
                Image(systemName: "globe").font(.system(size: 12))
                Text(verbatim: world).font(BTheme.Font.ui(12)).lineLimit(1)
            }
            .foregroundStyle(BTheme.text)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 4).fill(BTheme.widget))
        } else if state != nil {
            Button { send(ShaderEditorBpy.newWorld()) } label: { headerChip(Translation.iface("New"), icon: "plus") }
                .buttonStyle(.plain)
                .disabled(!usable)
        }
    }

    private func headerChip(_ text: String, icon: String?) -> some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 12)) }
            if !text.isEmpty { Text(verbatim: text).font(BTheme.Font.ui(12)).lineLimit(1) }
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(BTheme.textDim)
        }
        .foregroundStyle(BTheme.text)
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 4).fill(BTheme.widget))
        .contentShape(Rectangle())
    }

    private func headerIcon(_ icon: String, _ label: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: 4).fill(BTheme.widget))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!usable)
        .accessibilityLabel(label)
    }

    /// One of Blender's Add menus, its submenus inside it.
    private func addMenu(_ menu: NodeAddMenu) -> AnyView {
        AnyView(Menu(Translation.iface(menu.menu)) {
            ForEach(Array(menu.items.enumerated()), id: \.offset) { _, item in
                switch item {
                case .node(let idname, let label):
                    Button(Translation.iface(label)) { add(idname) }
                case .menu(let inner):
                    addMenu(inner)
                case .separator:
                    Divider()
                }
            }
        })
    }

    /// Every node of the Add menu, flat, with the menu it is in.
    private var searchable: [(idname: String, label: String, path: String)] {
        var found: [(String, String, String)] = []
        func walk(_ items: [NodeAddMenu.Item], _ path: String) {
            for item in items {
                switch item {
                case .node(let idname, let label): found.append((idname, Translation.iface(label), path))
                case .menu(let inner):
                    walk(inner.items, path.isEmpty ? Translation.iface(inner.menu) : path + " › " + Translation.iface(inner.menu))
                case .separator: break
                }
            }
        }
        for menu in menus { walk(menu.items, Translation.iface(menu.menu)) }
        return found.map { (idname: $0.0, label: $0.1, path: $0.2) }
    }

    private func nodeSearch(_ target: NodeSearch) -> some View {
        NodeSearchSheet(rows: searchable, text: target.text, cancel: { searching = nil }) { idname in
            searching = nil
            if let node = target.node, let socket = target.socket, let place = target.place {
                add(idname, at: place, wire: (node, socket, target.output))
            } else {
                add(idname)
            }
        }
    }

    /// Shift+A: Blender's Add menu (`NODE_MT_add`) at the pointer, the node
    /// added there. False when there is no tree to add to.
    private func openAddMenu() -> Bool {
        guard let tree, usable, tree.library != true, !menus.isEmpty, !session.isRunning else { return false }
        let middle = CGPoint(x: canvasWidth / 2, y: max(size.height - BTheme.Metric.headerHeight, 80) / 2)
        let local = ShaderEditorPointer.location ?? middle
        let place = canvasPoint(local)
        func rows(_ items: [NodeAddMenu.Item]) -> [PopupItem] {
            items.map { item in
                switch item {
                case .node(let idname, let label): return .action(label) { add(idname, at: place) }
                case .menu(let inner): return .submenu(inner.menu) { rows(inner.items) }
                case .separator: return .separator
                }
            }
        }
        let items = menus.map { menu in PopupItem.submenu(menu.menu) { rows(menu.items) } }
        openMenu(PopupMenuModel(name: "NODE_MT_add", title: "Add",
                                anchor: CGPoint(x: canvasOrigin.x + local.x, y: canvasOrigin.y + local.y), items: items))
        return true
    }

    private func add(_ idname: String, at place: CGPoint? = nil,
                     wire: (node: String, socket: Int, output: Bool)? = nil) {
        guard let tree else { return }
        // Into the link that is picked, as a node dropped on a link.
        if wire == nil, let link = tree.links.first(where: { $0.id == pickedLink }),
           let (a, b) = NodeLayout.ends(link, in: tree) {
            pickedLink = nil
            send(ShaderEditorBpy.add(idname, at: CGPoint(x: (a.x + b.x) / 2 - 70, y: min(a.y, b.y) - 40),
                                     material: tree.material, editing: editing, onLink: (link.tn, link.ts)))
            return
        }
        if let wire, let place {
            // Beside the loose end: right of an output, left of an input.
            let corner = CGPoint(x: wire.output ? place.x : place.x - 150, y: place.y - 40)
            send(ShaderEditorBpy.add(idname, at: corner, material: tree.material, editing: editing, wire: wire))
            return
        }
        // In the middle of what is on screen, as a node dropped from the menu.
        let centre = place
            ?? canvasPoint(CGPoint(x: canvasWidth / 2, y: max(size.height - BTheme.Metric.headerHeight, 80) / 2))
        var corner = CGPoint(x: centre.x - 70, y: centre.y - 40)
        // From the menu, clear of the nodes that are there; dropped at a
        // place, where it was dropped.
        if place == nil { corner = NodeLayout.freeCorner(near: corner, in: tree) }
        send(ShaderEditorBpy.add(idname, at: corner, material: tree.material, editing: editing))
    }

    private func newMaterial() {
        guard let name = state?.object else { return }
        send(MaterialBpy.newMaterial(object: name, editing: editing))
    }

    private func act(_ make: ([String], String) -> MaterialBpy.Command) {
        guard let tree, !tree.selected.isEmpty else { return }
        send(make(tree.selected, tree.material))
    }

    // MARK: the active node

    private func nodePanel(_ node: MaterialPanelState.Node, material: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BPanel("Node") {
                    Text(verbatim: node.label)
                        .font(BTheme.Font.ui(13, weight: .semibold))
                        .foregroundStyle(BTheme.title)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 2)
                    if let curves = tree?.node(node.name)?.curves {
                        NodeCurveEditor(curves: curves, node: node.name, material: material, editing: editing,
                                        send: send)
                    }
                    if node.items.isEmpty, tree?.node(node.name)?.curves == nil {
                        Text("This node has no settings")
                            .font(BTheme.Font.ui(12))
                            .foregroundStyle(BTheme.textDim)
                    } else {
                        NodeItemsView(items: node.items, node: node, material: material, editing: editing,
                                      scene: scene, send: send)
                    }
                }
            }
        }
        .background(BTheme.properties)
    }

    // MARK: canvas

    private var canvasWidth: CGFloat {
        (showsNode && tree?.inspector != nil && !narrow) ? size.width - min(300, size.width * 0.42) : size.width
    }

    private func viewPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * zoom + pan.x, y: p.y * zoom + pan.y) }
    private func canvasPoint(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - pan.x) / zoom, y: (p.y - pan.y) / zoom) }

    private func fit(_ box: CGRect) {
        let w = max(canvasWidth, 120), h = max(size.height - BTheme.Metric.headerHeight, 120)
        let padded = box.insetBy(dx: -40, dy: -40)
        zoom = min(max(min(w / padded.width, h / padded.height), 0.25), 1.2)
        pan = CGPoint(x: w / 2 - padded.midX * zoom, y: h / 2 - padded.midY * zoom)
    }

    private func frameAll(_ tree: NodeTreeState.Tree) {
        if let box = NodeLayout.bounds(tree) { fit(box) }
    }

    /// How a material's tree is first shown: at a size a finger can work at,
    /// its top in view, as Blender opens a tree at its own scale. A tree that
    /// fits larger than that is framed whole.
    private func open(_ tree: NodeTreeState.Tree) {
        guard let box = NodeLayout.bounds(tree) else { return }
        fit(box)
        guard zoom < 1 else { return }
        let w = max(canvasWidth, 120)
        zoom = 1
        let x = box.width + 80 <= w ? w / 2 - box.midX : 20 - box.minX
        // Under the breadcrumb.
        pan = CGPoint(x: x, y: 34 - box.minY)
    }

    private func frameSelected(_ tree: NodeTreeState.Tree) {
        let boxes = tree.nodes.filter { $0.select && !$0.isFrame }.map(NodeLayout.frame)
        if let box = boxes.reduce(nil as CGRect?, { $0?.union($1) ?? $1 }) { fit(box) } else { frameAll(tree) }
    }

    /// The tree with a move under way applied, so nodes and their links follow
    /// the finger before Blender hears of it.
    private var shown: NodeTreeState.Tree? {
        guard var tree else { return nil }
        if case .move(let names, _, let by) = gesture, by != .zero {
            for i in tree.nodes.indices where names.contains(tree.nodes[i].name) {
                tree.nodes[i].x += by.width
                tree.nodes[i].y -= by.height
            }
        }
        if case .value(let name, let socket, _, _, let now) = gesture,
           let n = tree.nodes.firstIndex(where: { $0.name == name }),
           let k = tree.nodes[n].ins.firstIndex(where: { $0.i == socket }) {
            tree.nodes[n].ins[k].value = .number(now)
        }
        if case .stop(let name, let index, _, let now, _) = gesture,
           let n = tree.nodes.firstIndex(where: { $0.name == name }),
           tree.nodes[n].ramp?.stops.indices.contains(index) == true {
            tree.nodes[n].ramp?.stops[index][0] = now
        }
        if case .curvePoint(let name, let curve, let index, let x, let y, _) = gesture,
           let n = tree.nodes.firstIndex(where: { $0.name == name }),
           tree.nodes[n].curves?.curves.indices.contains(curve) == true,
           tree.nodes[n].curves?.curves[curve].points.indices.contains(index) == true {
            tree.nodes[n].curves?.curves[curve].points[index].x = x
            tree.nodes[n].curves?.curves[curve].points[index].y = y
        }
        return tree
    }

    /// A ramp's active stop: the one last touched, the first otherwise.
    private func activeStop(_ node: NodeTreeState.Node) -> Int {
        min(max(rampActive[node.name] ?? 0, 0), max((node.ramp?.stops.count ?? 1) - 1, 0))
    }

    @ViewBuilder private var canvas: some View {
        if !session.usesRealBlender {
            message("The Shader Editor shows Blender's node tree: the simulator's stand-in has none")
        } else if let state, state.object != nil, state.takes == false {
            message(geometry ? "\(state.object ?? "") takes no Geometry Nodes modifier" : "\(state.object ?? "") takes no material")
        } else if let state, state.object != nil, state.tree == nil {
            // Blender's node editor header offers New here.
            VStack(spacing: 10) {
                Text(geometry ? (state.modifier == nil ? "The object has no Geometry Nodes modifier"
                                                       : "The modifier has no node group")
                     : worldShader ? "The scene has no world" : "The active material slot is empty")
                    .font(BTheme.Font.ui(13))
                    .foregroundStyle(BTheme.textDim)
                BButton("New", icon: "plus") {
                    if geometry { send(ShaderEditorBpy.geometryNew(object: state.object ?? "")) }
                    else if worldShader { send(ShaderEditorBpy.newWorld()) } else { newMaterial() }
                }
                    .frame(width: 120)
                    .disabled(!usable)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let tree = shown {
            ZStack(alignment: .topLeading) {
                Canvas { context, canvasSize in
                    NodeCanvas.grid(in: &context, size: canvasSize, zoom: zoom, pan: pan)
                    NodeCanvas.draw(tree, gesture: wire, in: &context, zoom: zoom, pan: pan, curveChannel: curveChannel, rampActive: rampActive,
                                    picked: pickedLink, litSocket: litSocket, litLink: litLink)
                }
                // Behind the canvas, so presses stay the canvas's. A mouse's wheel zooms about the pointer (up is in) and a trackpad's
                // two fingers move the view, as in Blender's node editor.
                .background(NodeScrollInput { by, at, wheel in
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-ptr-trace") { print("[bk-ptr] scroll wheel \(wheel) by \(by)"); fflush(stdout) }
                    #endif
                    guard gesture == nil else { return }
                    if wheel {
                        let old = zoom
                        let new = min(max(old * pow(1.0015, by.height), 0.2), 2.5)
                        pan = CGPoint(x: at.x - (at.x - pan.x) * new / old, y: at.y - (at.y - pan.y) * new / old)
                        zoom = new
                    } else {
                        pan = CGPoint(x: pan.x + by.width, y: pan.y + by.height)
                    }
                })
                .contentShape(Rectangle())
                .background(GeometryReader { geo in
                    let origin = geo.frame(in: .named(LayoutWorkspace.space)).origin
                    Color.clear.onAppear { canvasOrigin = origin }.onChange(of: origin) { _, o in canvasOrigin = o }
                })
                .onContinuousHover(coordinateSpace: .local) { phase in
                    if case .active(let at) = phase {
                        ShaderEditorPointer.inside = true
                        ShaderEditorPointer.location = at
                    } else {
                        ShaderEditorPointer.inside = false
                        ShaderEditorPointer.location = nil
                    }
                    guard gesture == nil, case .active(let at) = phase else {
                        if gesture == nil { litSocket = nil; litLink = nil }
                        return
                    }
                    let p = canvasPoint(at)
                    litSocket = usable && tree.library != true ? socketCentre(hit(p, in: tree)) : nil
                    litLink = litSocket == nil && hit(p, in: tree) == nil ? link(at: p, in: tree)?.id : nil
                }
                .gesture(drag(tree))
                .simultaneousGesture(pinch)
                .accessibilityLabel("Node tree of \(tree.shownName)")
                // A colour is picked on its node, as in Blender: each swatch
                // is the system's colour well.
                if usable, tree.library != true, zoom >= 0.35, gesture == nil || gesture == .pan(start: pan) {
                    ForEach(wells(tree)) { well in
                        NodeColourWell(linear: well.linear, label: well.socket.name) { srgb in
                            send(MaterialBpy.setInput(input(well.socket), srgb: srgb, node: well.node,
                                                      material: tree.material, editing: editing))
                        }
                        .scaleEffect(x: max(well.rect.width / 28, 1), y: max(well.rect.height / 28, 0.6))
                        .frame(width: well.rect.width, height: well.rect.height)
                        .position(x: well.rect.midX, y: well.rect.midY)
                        .id(well.id)
                    }
                    ForEach(tree.nodes.filter { $0.ramp != nil && !$0.hide }) { node in
                        rampControls(node, material: tree.material)
                    }
                }
                breadcrumb(tree)
            }
            .clipped()
            .overlay(alignment: .bottom) { selectionBar(tree) }
            .popover(item: $rowEdit, attachmentAnchor: .rect(.rect(rowEdit?.rect ?? .zero))) { edit in
                rowEditor(edit).presentationCompactAdaptation(.popover)
            }
            .fileImporter(isPresented: Binding(get: { pickingIES != nil }, set: { if !$0 { pickingIES = nil } }),
                          allowedContentTypes: [UTType(filenameExtension: "ies") ?? .data, .plainText, .data]) { result in
                guard let node = pickingIES, case .success(let url) = result else { return }
                pickingIES = nil
                // Blender reads a copy: the picked file is only open to the app for now.
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bk_ies", isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: copy)
                guard LibraryFiles.copy(LibraryFiles.resolve(url), to: copy) else { return }
                send(ShaderEditorBpy.iesOpen(copy.path, node: node, material: tree.material, editing: editing))
            }
        } else {
            if scene.active == nil, !worldShader {
                // Nothing is active: the object can be picked here, or
                // tapped in the 3D View.
                VStack(spacing: 10) {
                    Text("No active object")
                        .font(BTheme.Font.ui(13))
                        .foregroundStyle(BTheme.textDim)
                    ActiveObjectMenu(scene: scene, bridge: bridge, prefers: Self.materialTypes, prominent: true)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                message(scene.active == nil ? "No active object" : "Reading the node tree from Blender…")
            }
        }
    }

    /// What is selected, and what can be done with it, in reach: a node or a
    /// link added by mistake is one tap from gone.
    @ViewBuilder private func selectionBar(_ tree: NodeTreeState.Tree) -> some View {
        let link = tree.links.first { $0.id == pickedLink }
        if usable, tree.library != true, gesture == nil, link != nil || !tree.selected.isEmpty {
            HStack(spacing: 6) {
                if let link {
                    barButton("Cut Links", icon: "scissors", destructive: true) {
                        send(ShaderEditorBpy.unlink(to: link.tn, input: link.ts, material: tree.material, editing: editing))
                        pickedLink = nil
                    }
                    // Search, the chosen node put into this link.
                    barButton("Add", icon: "plus", destructive: false) { searching = NodeSearch() }
                } else {
                    barButton("Delete", icon: "trash", destructive: true) {
                        act { ShaderEditorBpy.delete($0, material: $1, editing: editing) }
                    }
                    barButton("Duplicate", icon: "plus.square.on.square", destructive: false) {
                        act { ShaderEditorBpy.duplicate($0, material: $1, editing: editing) }
                    }
                    barButton("Toggle Node Mute", icon: "speaker.slash", destructive: false) {
                        act { ShaderEditorBpy.mute($0, material: $1, editing: editing) }
                    }
                }
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color(white: 0.13).opacity(0.96)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(0.12), lineWidth: 1))
            .padding(.bottom, 10)
        } else if usable, tree.library != true, gesture == nil, !narrow {
            // What a touch does here, as the 3D View's line says for its own.
            HStack(spacing: 16) {
                ForEach(Array(Self.hints.enumerated()), id: \.offset) { _, hint in
                    HStack(spacing: 6) {
                        Text(LocalizedStringKey(hint.0))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(BTheme.textDim)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.18), lineWidth: 1))
                        Text(LocalizedStringKey(hint.1)).font(.system(size: 12)).foregroundStyle(BTheme.text)
                    }
                }
            }
            .lineLimit(1)
            .padding(.bottom, 8)
            .allowsHitTesting(false)
        }
    }

    private static let hints = [("Tap", "Select"), ("Drag a socket", "Link"), ("Drop on a link", "Insert"),
                                ("Tap a link", "Cut or Add")]

    private func barButton(_ label: LocalizedStringKey, icon: String, destructive: Bool,
                           _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                if !narrow { Text(label).font(BTheme.Font.ui(13)).lineLimit(1) }
            }
            .foregroundStyle(destructive ? Color(red: 1, green: 0.45, blue: 0.4) : BTheme.text)
            .padding(.horizontal, 12)
            .frame(minWidth: BTheme.Metric.touchButton, minHeight: 34)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// The link a canvas point is on, within a finger's reach.
    private func link(at p: CGPoint, in tree: NodeTreeState.Tree) -> NodeTreeState.Link? {
        let reach = 12 / Double(max(zoom, 0.4))
        var best: (Double, NodeTreeState.Link)?
        for link in tree.links {
            guard let (a, b) = NodeLayout.ends(link, in: tree) else { continue }
            let pull = max(abs(b.x - a.x) * 0.5, 30)
            let c1 = CGPoint(x: a.x + pull, y: a.y), c2 = CGPoint(x: b.x - pull, y: b.y)
            for k in 0...24 {
                let t = Double(k) / 24, u = 1 - t
                let x = u * u * u * a.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * b.x
                let y = u * u * u * a.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * b.y
                let d = hypot(x - p.x, y - p.y)
                if d <= reach, d < (best?.0 ?? .infinity) { best = (d, link) }
            }
        }
        return best?.1
    }

    /// Blender's path over the tree: the object, its data, the material.
    private func breadcrumb(_ tree: NodeTreeState.Tree) -> some View {
        HStack(spacing: 5) {
            ForEach(Array([state?.object, state?.data, tree.shownName].compactMap { $0 }.enumerated()), id: \.offset) { index, name in
                if index > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                }
                Text(verbatim: name).font(BTheme.Font.ui(11)).lineLimit(1)
            }
        }
        .foregroundStyle(BTheme.textDim)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A canvas box in view space.
    private func viewRect(_ box: CGRect) -> CGRect {
        let a = viewPoint(box.origin)
        return CGRect(x: a.x, y: a.y, width: box.width * zoom, height: box.height * zoom)
    }

    /// The controls of a Color Ramp's widget that are buttons and menus:
    /// laid over what the canvas draws of them.
    @ViewBuilder private func rampControls(_ node: NodeTreeState.Node, material: String) -> some View {
        if let ramp = node.ramp {
            let parts = NodeCanvas.rampParts(node)
            let active = activeStop(node)
            let hueMode = ramp.mode != "RGB"
            over(parts.add) {
                Button {
                    send(ShaderEditorBpy.rampAdd(active: active, node: node.name, material: material, editing: editing))
                    rampActive[node.name] = active > 0 || ramp.stops.count < 2 ? active : 1
                } label: { Color.clear }
                .accessibilityLabel("Add Color Stop")
            }
            over(parts.remove) {
                Button {
                    send(ShaderEditorBpy.rampRemove(active, node: node.name, material: material, editing: editing))
                    rampActive[node.name] = max(active - 1, 0)
                } label: { Color.clear }
                .disabled(ramp.stops.count < 2)
                .accessibilityLabel("Delete Color Stop")
            }
            over(parts.menu) {
                Menu {
                    Button("Flip Color Ramp") {
                        send(ShaderEditorBpy.rampFlip(node: node.name, material: material, editing: editing))
                        rampActive[node.name] = ramp.stops.count - 1 - active
                    }
                    Button("Distribute Stops from Left") {
                        send(ShaderEditorBpy.rampDistribute(evenly: false, node: node.name, material: material, editing: editing))
                    }
                    Button("Distribute Stops Evenly") {
                        send(ShaderEditorBpy.rampDistribute(evenly: true, node: node.name, material: material, editing: editing))
                    }
                    Button("Reset Color Ramp") {
                        send(ShaderEditorBpy.rampReset(node: node.name, material: material, editing: editing))
                        rampActive[node.name] = 0
                    }
                } label: { Color.clear }
                .accessibilityLabel("Tools")
            }
            over(parts.mode) {
                Menu {
                    ForEach(ramp.modes, id: \.self) { option in
                        if option.count == 2 {
                            Button(Translation.iface(option[1])) {
                                send(ShaderEditorBpy.rampProp("color_mode", to: option[0], label: "Color Mode", node: node.name,
                                                              material: material, editing: editing))
                            }
                        }
                    }
                } label: { Color.clear }
                .accessibilityLabel("Color Mode")
            }
            over(parts.interp) {
                Menu {
                    ForEach(hueMode ? ramp.hues : ramp.interps, id: \.self) { option in
                        if option.count == 2 {
                            Button(Translation.iface(option[1])) {
                                send(ShaderEditorBpy.rampProp(hueMode ? "hue_interpolation" : "interpolation", to: option[0],
                                                              label: "Interpolation", node: node.name, material: material,
                                                              editing: editing))
                            }
                        }
                    }
                } label: { Color.clear }
                .accessibilityLabel("Interpolation")
            }
            if ramp.stops.indices.contains(active), ramp.stops[active].count >= 4 {
                let rect = viewRect(parts.colour)
                NodeColourWell(linear: Array(ramp.stops[active][1...3]), label: "Color") { srgb in
                    send(ShaderEditorBpy.rampColour(active, srgb: srgb, node: node.name, material: material, editing: editing))
                }
                .scaleEffect(x: max(rect.width / 28, 1), y: max(rect.height / 28, 0.6))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .id("ramp#\(node.name)#\(active)")
            }
        }
    }

    private func over<Content: View>(_ box: CGRect, @ViewBuilder _ content: () -> Content) -> some View {
        let rect = viewRect(box)
        return content()
            .buttonStyle(.plain)
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .position(x: rect.midX, y: rect.midY)
    }

    /// The object types that take a material, listed first in the header's
    /// object menu.
    /// The object types a Geometry Nodes modifier goes on.
    private static let geometryTypes: Set<String> = ["MESH", "CURVE", "SURFACE", "FONT", "GREASEPENCIL", "VOLUME",
                                                     "POINTCLOUD", "CURVES", "LATTICE"]
    private static let materialTypes: Set<String> = ["MESH", "CURVE", "SURFACE", "FONT", "META", "GREASEPENCIL",
                                                     "VOLUME", "POINTCLOUD", "CURVES"]

    private func message(_ text: String) -> some View {
        Text(text)
            .font(BTheme.Font.ui(13))
            .foregroundStyle(BTheme.textDim)
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The loose link a drag is holding, for the canvas to draw.
    private var wire: NodeCanvas.Wire? {
        guard let tree else { return nil }
        switch gesture {
        case .wireOut(let node, let socket, let type, let to):
            guard let n = tree.node(node), let place = n.outs.firstIndex(where: { $0.i == socket }) else { return nil }
            return NodeCanvas.Wire(from: NodeLayout.output(n, at: place), to: to, type: type)
        case .wireIn(let node, let socket, let type, let to):
            guard let n = tree.node(node), let end = NodeLayout.inputEnd(n, socket: socket) else { return nil }
            return NodeCanvas.Wire(from: to, to: end, type: type)
        default:
            return nil
        }
    }

    // MARK: values on the node

    private struct Well: Identifiable {
        var node: String
        var socket: NodeTreeState.Socket
        var linear: [Double]
        var rect: CGRect
        var id: String { "\(node)#\(socket.i)" }
    }

    /// The colour swatches on screen, in view space.
    private func wells(_ tree: NodeTreeState.Tree) -> [Well] {
        var found: [Well] = []
        for node in tree.nodes where !node.isFrame && !node.hide {
            for entry in NodeLayout.inputRows(node) where entry.socket.type == "RGBA" && !entry.socket.linked {
                let socket = entry.socket
                guard let v = socket.value?.vector, v.count >= 3 else { continue }
                let c = NodeCanvas.swatchBox(node, row: entry.row)
                let a = viewPoint(c.origin)
                let rect = CGRect(x: a.x, y: a.y, width: c.width * zoom, height: c.height * zoom)
                guard rect.maxX > 0, rect.maxY > 0, rect.minX < canvasWidth, rect.minY < size.height else { continue }
                found.append(Well(node: node.name, socket: socket, linear: v, rect: rect))
            }
        }
        return found
    }

    /// A socket as the Material tab's rows take an input.
    private func input(_ s: NodeTreeState.Socket) -> MaterialPanelState.Input {
        MaterialPanelState.Input(id: s.id, index: s.i, label: s.shown, type: s.type, hideValue: false,
                                 inactive: false, link: nil, value: s.value, subtype: s.sub, min: s.min, max: s.max)
    }

    /// The unlinked input whose row is under a canvas point, and that row.
    private func freeRow(at p: CGPoint, of node: NodeTreeState.Node) -> (socket: NodeTreeState.Socket, rect: CGRect)? {
        guard !node.hide else { return nil }
        let k = row(at: p, of: node)
        guard let entry = NodeLayout.inputRows(node).first(where: { $0.row <= k && k < $0.row + $0.socket.span })
        else { return nil }
        guard !entry.socket.linked, entry.socket.value != nil else { return nil }
        return (entry.socket, NodeLayout.rowBox(node, entry.row, count: entry.socket.span))
    }

    /// The row of a node under a canvas point, counted from under its header.
    private func row(at p: CGPoint, of node: NodeTreeState.Node) -> Int {
        Int(floor((p.y - NodeLayout.frame(node).minY - NodeLayout.header) / NodeLayout.row))
    }

    /// The ramp stop a canvas point is on, within a finger's reach.
    private func stop(at p: CGPoint, of node: NodeTreeState.Node) -> Int? {
        guard let ramp = node.ramp else { return nil }
        let band = NodeCanvas.rampParts(node).band
        guard band.insetBy(dx: -12, dy: -3).contains(p) else { return nil }
        let reach = 14 / Double(max(zoom, 0.4))
        var best: (Double, Int)?
        for (index, stop) in ramp.stops.enumerated() where !stop.isEmpty {
            let d = abs(band.minX + stop[0] * band.width - p.x)
            if d <= reach, d < (best?.0 ?? .infinity) { best = (d, index) }
        }
        return best?.1
    }

    private func edit(_ socket: NodeTreeState.Socket, of node: String, row: CGRect) {
        let a = viewPoint(row.origin)
        rowEdit = RowEdit(node: node, socket: socket.i,
                          rect: CGRect(x: a.x, y: a.y, width: row.width * zoom, height: row.height * zoom))
    }

    /// One input's row as the Material tab draws it, to type or switch.
    @ViewBuilder private func rowEditor(_ edit: RowEdit) -> some View {
        if let id = edit.number, let tree, let inspector = tree.inspector, inspector.name == edit.node,
           let item = inspector.items.first(where: { if case .input(let i) = $0 { return i.id == id } else { return false } }) {
            VStack(alignment: .leading, spacing: 6) {
                NodeItemsView(items: [item], node: inspector, material: tree.material, editing: editing,
                              scene: scene, send: send)
            }
            .padding(12)
            .frame(width: 280)
            .background(BTheme.properties)
            .preferredColorScheme(.dark)
        } else if let id = edit.panelProp, let tree, let inspector = tree.inspector, inspector.name == edit.node {
            if let item = Self.prop(id, in: inspector.items) {
                VStack(alignment: .leading, spacing: 6) {
                    NodeItemsView(items: [item], node: inspector, material: tree.material, editing: editing,
                                  scene: scene, send: send)
                }
                .padding(12)
                .frame(width: 280)
                .background(BTheme.properties)
                .preferredColorScheme(.dark)
            }
        } else if let place = edit.prop, let tree, let inspector = tree.inspector, inspector.name == edit.node {
            let props = inspector.items.filter { if case .prop = $0 { return true } else { return false } }
            if props.indices.contains(place) {
                VStack(alignment: .leading, spacing: 6) {
                    NodeItemsView(items: [props[place]], node: inspector, material: tree.material, editing: editing,
                                  scene: scene, send: send)
                }
                .padding(12)
                .frame(width: 280)
                .background(BTheme.properties)
                .preferredColorScheme(.dark)
            }
        } else if let tree, let node = tree.node(edit.node), let socket = node.ins.first(where: { $0.i == edit.socket }) {
            VStack(alignment: .leading, spacing: 6) {
                NodeItemsView(items: [.input(input(socket))],
                              node: MaterialPanelState.Node(name: node.name, type: node.idname, label: node.label, items: []),
                              material: tree.material, editing: editing, scene: scene, send: send)
            }
            .padding(12)
            .frame(width: 280)
            .background(BTheme.properties)
            .preferredColorScheme(.dark)
        }
    }

    /// The menu with identifier `id` among a node's rows, panels searched.
    private static func prop(_ id: String, in items: [MaterialPanelState.Item]) -> MaterialPanelState.Item? {
        for item in items {
            if case .prop(let p) = item, p.id == id { return item }
            if case .panel(_, _, let inner) = item, let found = prop(id, in: inner) { return found }
        }
        return nil
    }

    // MARK: touches

    struct NodeSearch: Identifiable {
        let id = UUID()
        var place: CGPoint?
        var node: String?
        var socket: Int?
        var output = true
        var text = ""
    }

    private enum Hit {
        case output(NodeTreeState.Node, NodeTreeState.Socket)
        case input(NodeTreeState.Node, NodeTreeState.Socket)
        case node(NodeTreeState.Node)
    }

    /// What is under a canvas point: a socket within reach first, then the
    /// topmost node (the last drawn).
    private func hit(_ p: CGPoint, in tree: NodeTreeState.Tree) -> Hit? {
        let reach = NodeLayout.reach / Double(max(zoom, 0.4))
        var best: (Double, Hit)?
        for node in tree.nodes.reversed() where !node.isFrame && !node.hide {
            for (place, socket) in node.outs.enumerated() {
                let c = NodeLayout.output(node, at: place)
                let d = hypot(c.x - p.x, c.y - p.y)
                if d <= reach, d < (best?.0 ?? .infinity) { best = (d, .output(node, socket)) }
            }
            for entry in NodeLayout.inputRows(node) {
                let c = NodeLayout.dot(node, row: entry.row)
                let d = hypot(c.x - p.x, c.y - p.y)
                if d <= reach, d < (best?.0 ?? .infinity) { best = (d, .input(node, entry.socket)) }
            }
        }
        if let best { return best.1 }
        for node in tree.nodes.reversed() where !node.isFrame {
            if NodeLayout.frame(node).contains(p) { return .node(node) }
        }
        return nil
    }

    /// Where a hit socket is drawn (canvas space); nil for a node or nothing.
    private func socketCentre(_ hit: Hit?) -> CGPoint? {
        switch hit {
        case .output(let node, let socket):
            return node.outs.firstIndex { $0.i == socket.i }.map { NodeLayout.output(node, at: $0) }
        case .input(let node, let socket):
            return NodeLayout.inputEnd(node, socket: socket.i)
        default:
            return nil
        }
    }

    /// A drag's state at `value`. Run once more when the drag ends: the
    /// last change a pointer reports can lie past where it was released,
    /// which left a dragged node beyond the cursor.
    private func track(_ value: DragGesture.Value, in tree: NodeTreeState.Tree) {
        let here = canvasPoint(value.location)
        switch gesture {
        case .pan(let start):
            pan = CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height)
        case .move(let names, let tapped, _):
            gesture = .move(names: names, tapped: tapped,
                            by: CGSize(width: value.translation.width / zoom, height: value.translation.height / zoom))
        case .wireOut(let node, let socket, let type, _):
            gesture = .wireOut(node: node, socket: socket, type: type, to: here)
            // The input the end would plug into, lit.
            if case .input(let target, _) = hit(here, in: tree), target.name != node {
                litSocket = socketCentre(hit(here, in: tree))
            } else { litSocket = nil }
        case .wireIn(let node, let socket, let type, _):
            gesture = .wireIn(node: node, socket: socket, type: type, to: here)
            if case .output(let source, _) = hit(here, in: tree), source.name != node {
                litSocket = socketCentre(hit(here, in: tree))
            } else { litSocket = nil }
        case .value(let node, let socket, let integer, let from, _):
            // Across the field, as Blender's number fields drag.
            let by = Double(value.translation.width) * (integer ? 0.05 : 0.005)
            gesture = .value(node: node, socket: socket, integer: integer, from: from,
                             now: integer ? (from + by).rounded() : from + by)
        case .stop(let node, let index, let from, _, let perPoint):
            let now = min(max(from + Double(value.translation.width) * perPoint, 0), 1)
            gesture = .stop(node: node, index: index, from: from, now: now, perPoint: perPoint)
        case .curvePoint(let name, let curve, let index, _, _, _):
            guard let node = tree.node(name), let curves = node.curves else { break }
            let v = curves.value(at: here, in: NodeLayout.curveBox(node))
            gesture = .curvePoint(node: name, curve: curve, index: index, x: v.x, y: v.y, moved: true)
        case nil:
            break
        }
    }

    private func drag(_ tree: NodeTreeState.Tree) -> some SwiftUI.Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard pinchStart == nil else { return }
                if gesture == nil {
                    ShaderEditorPointer.inside = true
                    begin(at: value.startLocation, in: tree)
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-ptr-trace") { print("[bk-ptr] drag began at \(value.startLocation) zoom \(zoom) pan \(pan): \(String(describing: gesture).suffix(90))"); fflush(stdout) }
                    #endif
                }
                track(value, in: tree)
            }
            .onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height) > 6
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-ptr-trace") { print("[bk-ptr] drag ended at \(value.location) translation \(value.translation): \(String(describing: gesture).suffix(90))"); fflush(stdout) }
                #endif
                if gesture != nil { track(value, in: tree) }
                end(at: canvasPoint(value.location), moved: moved, in: tree)
                gesture = nil
                litSocket = nil
                litLink = nil
            }
    }

    private func begin(at location: CGPoint, in tree: NodeTreeState.Tree) {
        guard usable, tree.library != true else { gesture = .pan(start: pan); return }
        let p = canvasPoint(location)
        switch hit(p, in: tree) {
        case .output(let node, let socket):
            gesture = .wireOut(node: node.name, socket: socket.i, type: socket.type, to: p)
        case .input(let node, let socket):
            // A linked input gives up its link: the drag carries the end that
            // was plugged in here, from the output it comes from.
            if let link = tree.links.first(where: { $0.tn == node.name && $0.ts == socket.i }) {
                gesture = .wireOut(node: link.fn, socket: link.fs, type: link.type, to: p)
                cutting = (node.name, socket.i)
            } else {
                gesture = .wireIn(node: node.name, socket: socket.i, type: socket.type, to: p)
            }
        case .node(let node):
            // A curve widget's point, within a finger's reach of it.
            if let curves = node.curves, !node.hide, NodeLayout.curveBox(node).insetBy(dx: -8, dy: -8).contains(p) {
                let box = NodeLayout.curveBox(node)
                let shownCurve = min(curveChannel[node.name] ?? curves.first, curves.curves.count - 1)
                var best: (Int, CGFloat)?
                for (i, point) in curves.curves[shownCurve].points.enumerated() {
                    let at = curves.place(point.x, point.y, in: box)
                    let d = hypot(at.x - p.x, at.y - p.y)
                    if d < 14 / max(zoom, 0.2), d < (best?.1 ?? .infinity) { best = (i, d) }
                }
                if let best {
                    let point = curves.curves[shownCurve].points[best.0]
                    gesture = .curvePoint(node: node.name, curve: shownCurve, index: best.0, x: point.x, y: point.y,
                                          moved: false)
                    return
                }
            }
            // A Color Ramp's stop, by its marker on the band or by Pos.
            if let ramp = node.ramp, !node.hide {
                let parts = NodeCanvas.rampParts(node)
                if let index = stop(at: p, of: node) {
                    rampActive[node.name] = index
                    gesture = .stop(node: node.name, index: index, from: ramp.stops[index][0], now: ramp.stops[index][0],
                                    perPoint: 1 / max(parts.band.width * zoom, 1))
                    return
                }
                let active = activeStop(node)
                if parts.pos.contains(p), ramp.stops.indices.contains(active) {
                    gesture = .stop(node: node.name, index: active, from: ramp.stops[active][0], now: ramp.stops[active][0],
                                    perPoint: 0.002)
                    return
                }
            }
            if let row = freeRow(at: p, of: node), row.socket.type == "VALUE" || row.socket.type == "INT",
               let number = row.socket.value?.number {
                gesture = .value(node: node.name, socket: row.socket.i, integer: row.socket.type == "INT",
                                 from: number, now: number)
                return
            }
            let names = node.select ? tree.selected : [node.name]
            gesture = .move(names: names, tapped: node.name, by: .zero)
        case nil:
            gesture = .pan(start: pan)
        }
    }

    /// The input a drag pulled its link off, cut if the drag lands nowhere.
    @State private var cutting: (node: String, socket: Int)?

    private func end(at p: CGPoint, moved: Bool, in tree: NodeTreeState.Tree) {
        defer { cutting = nil }
        let material = tree.material
        switch gesture {
        case .pan:
            if !moved {
                if let found = link(at: p, in: tree) {
                    pickedLink = pickedLink == found.id ? nil : found.id
                    if !tree.selected.isEmpty { send(ShaderEditorBpy.select([], extend: false, material: material)) }
                } else {
                    pickedLink = nil
                    if !tree.selected.isEmpty { send(ShaderEditorBpy.select([], extend: false, material: material)) }
                }
            }
        case .move(let names, let tapped, let by):
            pickedLink = nil
            if !moved {
                guard let node = tree.node(tapped) else { return }
                let box = NodeLayout.frame(node)
                // The header's arrow folds the node, as Blender's does.
                if p.y <= box.minY + NodeLayout.header, p.x <= box.minX + 30 {
                    send(ShaderEditorBpy.collapse([tapped], material: material, editing: editing))
                    return
                }
                send(ShaderEditorBpy.select([tapped], extend: false, material: material))
                // A tap on a value's row edits it there; on a checkbox,
                // switches it; on a menu, opens it; on a panel's row, opens
                // or closes the panel; on the header, only selects.
                guard !node.hide, p.y > box.minY + NodeLayout.header else { return }
                let k = row(at: p, of: node)
                let buttons = node.shownButtons
                if let curves = node.curves, let channel = NodeLayout.curveChannels(node).first(where: { $0.box.contains(p) }) {
                    // The curve widget's channel buttons.
                    _ = curves
                    curveChannel[node.name] = channel.curve
                } else if let curves = node.curves, NodeLayout.curveBox(node).contains(p) {
                    // A tap on the curve's ground: a point there, as Ctrl-click adds one in Blender.
                    let v = curves.value(at: p, in: NodeLayout.curveBox(node))
                    let shownCurve = min(curveChannel[node.name] ?? curves.first, curves.curves.count - 1)
                    send(ShaderEditorBpy.curveAdd(curve: shownCurve, x: v.x, y: v.y, node: node.name, material: material,
                                                  editing: editing))
                } else if let row = freeRow(at: p, of: node) {
                    if row.socket.type == "BOOLEAN", let on = row.socket.value?.bool {
                        send(MaterialBpy.setInput(input(row.socket), bool: !on, node: node.name, material: material,
                                                  editing: editing))
                    } else if row.socket.type != "RGBA" {
                        edit(row.socket, of: node.name, row: row.rect)
                    }
                } else if buttons.indices.contains(k - node.outs.count) {
                    let button = buttons[k - node.outs.count]
                    if button.kind == "bool" {
                        send(ShaderEditorBpy.setBool(button, to: button.on != true, node: node.name, material: material,
                                                     editing: editing))
                    } else if button.kind == "number" {
                        rowEdit = RowEdit(node: node.name, socket: -1, rect: viewRect(NodeLayout.rowBox(node, k)),
                                          number: button.id)
                    } else if button.kind == "file" {
                        pickingIES = node.name
                    } else {
                        let place = buttons.prefix(k - node.outs.count)
                            .filter { $0.kind != "bool" && $0.kind != "number" && $0.kind != "file" }.count
                        rowEdit = RowEdit(node: node.name, socket: -1, rect: viewRect(NodeLayout.rowBox(node, k)), prop: place)
                    }
                } else if let header = NodeLayout.panelHeaders(node).first(where: { $0.row == k }) {
                    let key = Self.panelKey(material, node.name, header.name)
                    if openPanels.contains(key) { openPanels.remove(key) } else { openPanels.insert(key) }
                } else if let header = NodeLayout.panelHeaders(node).first(where: { $0.row + 1 == k }),
                          node.isOpen(header.name), let button = node.panelProps?[header.name] {
                    rowEdit = RowEdit(node: node.name, socket: -1, rect: viewRect(NodeLayout.rowBox(node, k)),
                                      panelProp: button.id)
                } else if let ramp = node.ramp, NodeCanvas.rampParts(node).index.contains(p) {
                    // The stop's number: its left half steps back, its right on.
                    let parts = NodeCanvas.rampParts(node)
                    let step = p.x < parts.index.midX ? -1 : 1
                    rampActive[node.name] = min(max(activeStop(node) + step, 0), ramp.stops.count - 1)
                } else if node.ramp == nil, k >= node.outs.count {
                    if narrow { showsSheet = true } else { showsNode = true }
                }
                return
            }
            if tree.node(tapped)?.select != true {
                send(ShaderEditorBpy.select([tapped], extend: false, material: material))
            }
            // From where Blender has each node: the tree a drag is handed is
            // the one drawn, which already carries the move, and adding the
            // move to that put a node twice as far as it was dragged.
            let held = self.tree ?? tree
            let places = names.compactMap { name -> (name: String, corner: CGPoint)? in
                guard let node = held.node(name) else { return nil }
                return (name, CGPoint(x: node.x + by.width, y: -node.y + by.height))
            }
            send(ShaderEditorBpy.move(places, material: material, editing: editing))
            // One node with no links, dropped on a link: put into it, as in Blender.
            if names.count == 1, let node = tree.node(tapped),
               !held.links.contains(where: { $0.fn == tapped || $0.tn == tapped }) {
                let box = NodeLayout.frame(node)
                var found: NodeTreeState.Link?
                search: for j in 0...6 {
                    for i in 0...6 {
                        let q = CGPoint(x: box.minX + box.width * Double(i) / 6, y: box.minY + box.height * Double(j) / 6)
                        if let link = link(at: q, in: held) { found = link; break search }
                    }
                }
                if let found {
                    send(ShaderEditorBpy.insertOnLink(tapped, to: found.tn, input: found.ts, material: material,
                                                      editing: editing))
                }
            }
        case .wireOut(let node, let socket, _, _):
            if case .input(let target, let input) = hit(p, in: tree), target.name != node {
                if let cutting, cutting.node == target.name, cutting.socket == input.i { return }
                if let cutting {
                    send(ShaderEditorBpy.unlink(to: cutting.node, input: cutting.socket, material: material, editing: editing))
                }
                send(ShaderEditorBpy.link(from: node, output: socket, to: target.name, input: input.i,
                                          material: material, editing: editing))
            } else if let cutting {
                send(ShaderEditorBpy.unlink(to: cutting.node, input: cutting.socket, material: material, editing: editing))
            } else if moved, hit(p, in: tree) == nil, usable, tree.library != true {
                // A link dragged to empty space: Blender's search, the chosen node linked.
                searching = NodeSearch(place: p, node: node, socket: socket, output: true)
            }
        case .wireIn(let node, let socket, _, _):
            if case .output(let source, let output) = hit(p, in: tree), source.name != node {
                send(ShaderEditorBpy.link(from: source.name, output: output.i, to: node, input: socket,
                                          material: material, editing: editing))
            } else if moved, cutting == nil, hit(p, in: tree) == nil, usable, tree.library != true {
                searching = NodeSearch(place: p, node: node, socket: socket, output: false)
            }
        case .value(let name, let socket, _, let from, let now):
            guard let node = tree.node(name), let s = node.ins.first(where: { $0.i == socket }) else { return }
            if !moved {
                if !node.select { send(ShaderEditorBpy.select([name], extend: false, material: material)) }
                if let row = freeRow(at: p, of: node) { edit(s, of: name, row: row.rect) }
            } else if now != from {
                send(MaterialBpy.setInput(input(s), number: now, node: name, material: material, editing: editing))
            }
        case .curvePoint(let name, let curve, let index, let x, let y, let dragged):
            guard let node = tree.node(name) else { return }
            if !node.select { send(ShaderEditorBpy.select([name], extend: false, material: material)) }
            guard dragged else { return }
            send(ShaderEditorBpy.curveMove(index, curve: curve, x: x, y: y, node: name, material: material,
                                           editing: editing))
        case .stop(let name, let index, let from, let now, _):
            guard let node = tree.node(name), let ramp = node.ramp else { return }
            if !node.select { send(ShaderEditorBpy.select([name], extend: false, material: material)) }
            guard moved, now != from else { return }
            send(ShaderEditorBpy.rampMove(index, to: now, node: name, material: material, editing: editing))
            // Where the stop sits once the band is sorted again.
            let before = ramp.stops.enumerated().filter { other in
                other.offset != index && (other.element[0] < now || (other.element[0] == now && other.offset < index))
            }.count
            rampActive[name] = before
        case nil:
            break
        }
    }

    private var pinch: some SwiftUI.Gesture {
        MagnificationGesture()
            .onChanged { scale in
                if pinchStart == nil { pinchStart = zoom; gesture = nil }
                let old = zoom
                let new = min(max((pinchStart ?? 1) * scale, 0.2), 2.5)
                // About the middle of the canvas, which stays put.
                let c = CGPoint(x: canvasWidth / 2, y: max(size.height - BTheme.Metric.headerHeight, 80) / 2)
                pan = CGPoint(x: c.x - (c.x - pan.x) * new / old, y: c.y - (c.y - pan.y) * new / old)
                zoom = new
            }
            .onEnded { _ in pinchStart = nil }
    }

    #if DEBUG
    /// `-node-ops a,b,…`: the editor's tools through the commands they send,
    /// once the tree is read, each followed by what the editor then reads.
    /// Tokens: `add:<idname>`, `select:<node>`, `link:<from>;<out>;<to>;<in>`,
    /// `unlink:<to>;<in>`, `move:<node>;<x>;<y>`, `duplicate`, `mute`,
    /// `collapse`, `delete`, `frame`.
    private func runDebugOps() async {
        guard let list = ShaderEditorDebug.pending, state?.object != nil else { return }
        ShaderEditorDebug.pending = nil
        for token in list.split(separator: ",").map(String.init) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if token == "new" { newMaterial(); try? await Task.sleep(nanoseconds: 500_000_000); read(); continue }
            guard let tree else { print("[bk-nodes] \(token): no tree"); continue }
            let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
            let arguments = parts.count > 1 ? parts[1].split(separator: ";").map(String.init) : []
            switch parts[0] {
            case "add": add(arguments.first ?? "")
            case "select": send(ShaderEditorBpy.select(arguments, extend: false, material: tree.material))
            case "link" where arguments.count == 4:
                send(ShaderEditorBpy.link(from: arguments[0], output: Int(arguments[1]) ?? 0, to: arguments[2],
                                          input: Int(arguments[3]) ?? 0, material: tree.material, editing: editing))
            case "unlink" where arguments.count == 2:
                send(ShaderEditorBpy.unlink(to: arguments[0], input: Int(arguments[1]) ?? 0, material: tree.material,
                                            editing: editing))
            case "move" where arguments.count == 3:
                send(ShaderEditorBpy.move([(arguments[0], CGPoint(x: Double(arguments[1]) ?? 0, y: Double(arguments[2]) ?? 0))],
                                          material: tree.material, editing: editing))
            // `wire:<idname>;<node>;<output>`: a link dragged from an output to empty space, that node chosen.
            case "wire" where arguments.count == 3:
                add(arguments[0], at: CGPoint(x: 400, y: 200), wire: (arguments[1], Int(arguments[2]) ?? 0, true))
            // `search:<text>`: the Add menu's Search, with that typed.
            case "search":
                searching = NodeSearch(text: arguments.first ?? "")
            // `drop:<node>;<to>;<input>`: a node dropped on the link into that input.
            case "drop" where arguments.count == 3:
                send(ShaderEditorBpy.insertOnLink(arguments[0], to: arguments[1], input: Int(arguments[2]) ?? 0,
                                                  material: tree.material, editing: editing))
            case "duplicate": act { ShaderEditorBpy.duplicate($0, material: $1, editing: editing) }
            case "mute": act { ShaderEditorBpy.mute($0, material: $1, editing: editing) }
            case "collapse": act { ShaderEditorBpy.collapse($0, material: $1, editing: editing) }
            case "delete": act { ShaderEditorBpy.delete($0, material: $1, editing: editing) }
            case "frame": frameAll(tree)
            // `picklink:<index>`: a link picked as a tap on it picks it; `cut`: the bar's Cut Links.
            case "picklink":
                let index = Int(arguments.first ?? "") ?? 0
                pickedLink = tree.links.indices.contains(index) ? tree.links[index].id : nil
            case "cut":
                if let link = tree.links.first(where: { $0.id == pickedLink }) {
                    send(ShaderEditorBpy.unlink(to: link.tn, input: link.ts, material: tree.material, editing: editing))
                    pickedLink = nil
                }
            // `open:<node>;<panel>`: a panel opened on its node.
            case "open" where arguments.count == 2:
                openPanels.insert(Self.panelKey(tree.material, arguments[0], arguments[1]))
            // `bool:<node>;<id>`: a node's checkbox switched.
            case "bool" where arguments.count == 2:
                if let button = tree.node(arguments[0])?.shownButtons.first(where: { $0.id == arguments[1] }) {
                    send(ShaderEditorBpy.setBool(button, to: button.on != true, node: arguments[0], material: tree.material,
                                                 editing: editing))
                }
            // `ies:<node>;<path>`: what the file picker sends once a file is picked.
            case "ies" where arguments.count >= 2:
                send(ShaderEditorBpy.iesOpen(arguments[1], node: arguments[0], material: tree.material, editing: editing))
            // `curve:<node>;add|move|remove|handle|reset;<curve>;…`: the curve widget's edits.
            case "curve" where arguments.count >= 3:
                guard let node = tree.node(arguments[0]), let c = Int(arguments[2]) else { break }
                func n(_ k: Int) -> Double { arguments.count > k ? Double(arguments[k]) ?? 0 : 0 }
                let m = tree.material
                switch arguments[1] {
                case "add": send(ShaderEditorBpy.curveAdd(curve: c, x: n(3), y: n(4), node: node.name, material: m, editing: editing))
                case "move": send(ShaderEditorBpy.curveMove(Int(n(3)), curve: c, x: n(4), y: n(5), node: node.name, material: m, editing: editing))
                case "remove": send(ShaderEditorBpy.curveRemove(Int(n(3)), curve: c, node: node.name, material: m, editing: editing))
                case "handle": send(ShaderEditorBpy.curveHandle(Int(n(3)), curve: c, to: arguments.count > 4 ? arguments[4] : "VECTOR", node: node.name, material: m, editing: editing))
                case "reset": send(ShaderEditorBpy.curveReset(curve: c, node: node.name, material: m, editing: editing))
                default: break
                }
                read()
                if let now = self.tree?.node(arguments[0])?.curves, now.curves.indices.contains(c) {
                    let k = now.curves[c]
                    print("[bk] node-ops curve \(c): " + k.points.map { String(format: "(%.2f %.2f %@)", $0.x, $0.y, $0.handle) }.joined(separator: " ")
                          + String(format: "; mid %.3f", k.samples[k.samples.count / 2]))
                }
            // `ramp:<node>;add|remove|flip|move;<position>`: the Color Ramp's tools on its active stop.
            case "ramp" where arguments.count >= 2:
                guard let node = tree.node(arguments[0]) else { break }
                let active = activeStop(node)
                switch arguments[1] {
                case "add": send(ShaderEditorBpy.rampAdd(active: active, node: node.name, material: tree.material, editing: editing))
                case "remove": send(ShaderEditorBpy.rampRemove(active, node: node.name, material: tree.material, editing: editing))
                case "flip": send(ShaderEditorBpy.rampFlip(node: node.name, material: tree.material, editing: editing))
                case "left", "even": send(ShaderEditorBpy.rampDistribute(evenly: arguments[1] == "even", node: node.name,
                                                                         material: tree.material, editing: editing))
                case "reset": send(ShaderEditorBpy.rampReset(node: node.name, material: tree.material, editing: editing))
                case "move": send(ShaderEditorBpy.rampMove(active, to: Double(arguments.count > 2 ? arguments[2] : "") ?? 0.5,
                                                           node: node.name, material: tree.material, editing: editing))
                case "active": rampActive[node.name] = Int(arguments.count > 2 ? arguments[2] : "") ?? 0
                default: break
                }
            // `world` / `object`: the header's Shader Type.
            case "world": worldShader = true; tick &+= 1
            case "object": worldShader = false; tick &+= 1
            // `slot:<index>`: the header's Slot menu.
            case "slot":
                if let object = state?.object, let index = Int(arguments.first ?? "") {
                    send(MaterialBpy.setActiveSlot(index, object: object, editing: editing))
                }
            default: print("[bk-nodes] \(token): unknown")
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            read()
            if let now = self.tree {
                let links = now.links.map { "\($0.fn).\($0.fs)>\($0.tn).\($0.ts)\($0.valid ? "" : "!")" }
                print("[bk-nodes] \(token): nodes \(now.nodes.map(\.name)) links \(links) "
                      + "selected \(now.selected) active \(now.active ?? "-")")
                let ramps = now.nodes.compactMap { n in n.ramp.map { "\(n.name) \($0.stops.map { $0.first ?? -1 })" } }
                let checks = now.nodes.flatMap { n in n.shownButtons.filter { $0.kind == "bool" }.map { "\(n.name).\($0.id)=\($0.on == true)" } }
                print("[bk-nodes] \(token): rows \(now.nodes.map { "\($0.name):\(NodeLayout.rows($0))" }) ramps \(ramps) "
                      + "checks \(checks) slot \(slots?.active ?? -1) of \(slots?.slots.count ?? 0)")
            }
        }
        print("[bk-nodes] done")
    }
    #endif
}

/// Scrolling over the node tree: a view that takes scroll events only, so
/// touches and clicks still reach the canvas under it. `wheel` is a mouse's
/// stepped wheel; otherwise a trackpad's two fingers, in points.
struct NodeScrollInput: UIViewRepresentable {
    var onScroll: (_ by: CGSize, _ at: CGPoint, _ wheel: Bool) -> Void

    func makeUIView(context: Context) -> Catcher { Catcher() }
    func updateUIView(_ view: Catcher, context: Context) { view.onScroll = onScroll }

    /// The recognisers sit on the window, not on this view: over the canvas
    /// the view would take its presses, and behind it no scroll arrives. They
    /// begin only for a scroll over this view's own rectangle.
    final class Catcher: UIView, UIGestureRecognizerDelegate {
        var onScroll: ((CGSize, CGPoint, Bool) -> Void)?
        private var last = CGPoint.zero
        private var recognisers: [UIPanGestureRecognizer] = []
        private weak var host: UIWindow?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            recognisers.forEach { host?.removeGestureRecognizer($0) }
            recognisers = []
            host = window
            guard let window else { return }
            for (mask, action) in [(UIScrollTypeMask.discrete, #selector(onWheel(_:))),
                                   (UIScrollTypeMask.continuous, #selector(onTrackpad(_:)))] {
                let scroll = UIPanGestureRecognizer(target: self, action: action)
                scroll.allowedScrollTypesMask = mask
                scroll.allowedTouchTypes = []
                scroll.maximumNumberOfTouches = 0
                scroll.cancelsTouchesInView = false
                scroll.delegate = self
                window.addGestureRecognizer(scroll)
                recognisers.append(scroll)
            }
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            g.numberOfTouches == 0 && bounds.contains(g.location(in: self)) && !isHidden
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        private func moved(_ g: UIPanGestureRecognizer) -> CGSize? {
            let now = g.translation(in: self)
            defer { last = now }
            switch g.state {
            case .began: return CGSize(width: now.x, height: now.y)
            case .changed: return CGSize(width: now.x - last.x, height: now.y - last.y)
            default: return nil
            }
        }

        @objc private func onWheel(_ g: UIPanGestureRecognizer) {
            if let by = moved(g) { onScroll?(by, g.location(in: self), true) }
        }

        @objc private func onTrackpad(_ g: UIPanGestureRecognizer) {
            if let by = moved(g) { onScroll?(by, g.location(in: self), false) }
        }
    }
}

#if DEBUG
enum ShaderEditorDebug {
    nonisolated(unsafe) static var pending: String? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-node-ops"), a.indices.contains(i + 1) else { return nil }
        return a[i + 1]
    }()
}
#endif

/// The node tree drawn: Blender's grid, links under the nodes, each node a
/// header in its category's colour over its rows.
enum NodeCanvas {
    struct Wire: Equatable {
        var from: CGPoint
        var to: CGPoint
        var type: String
    }

    private static func colour(_ rgb: (Double, Double, Double), _ alpha: Double = 1) -> Color {
        Color(red: rgb.0, green: rgb.1, blue: rgb.2).opacity(alpha)
    }

    /// Blender's node editor background: dots on its grid, sparser as the
    /// view pulls back.
    static func grid(in context: inout GraphicsContext, size: CGSize, zoom: CGFloat, pan: CGPoint) {
        var step: CGFloat = 20 * zoom
        while step < 14 { step *= 5 }
        guard step.isFinite, step > 0, size.width > 0, size.height > 0 else { return }
        var dots = Path()
        var x = pan.x.truncatingRemainder(dividingBy: step)
        if x < 0 { x += step }
        let top: CGFloat = {
            let y = pan.y.truncatingRemainder(dividingBy: step)
            return y < 0 ? y + step : y
        }()
        while x < size.width {
            var y = top
            while y < size.height {
                dots.addRect(CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                y += step
            }
            x += step
        }
        context.fill(dots, with: .color(Color(white: 0.26)))
    }

    static func draw(_ tree: NodeTreeState.Tree, gesture wire: Wire?, in context: inout GraphicsContext,
                     zoom: CGFloat, pan: CGPoint, curveChannel: [String: Int] = [:], rampActive: [String: Int] = [:],
                     picked: String? = nil,
                     litSocket: CGPoint? = nil, litLink: String? = nil) {
        var c = context
        c.translateBy(x: pan.x, y: pan.y)
        c.scaleBy(x: zoom, y: zoom)
        for node in tree.nodes where node.isFrame { frame(node, in: &c) }
        for link in tree.links {
            guard let (a, b) = NodeLayout.ends(link, in: tree) else { continue }
            let rgb = link.valid ? NodeLayout.socketRGB(link.type) : (0.9, 0.2, 0.2)
            if link.id == litLink, link.id != picked {
                var path = Path()
                let reach = max(abs(b.x - a.x) * 0.5, 30)
                path.move(to: a)
                path.addCurve(to: b, control1: CGPoint(x: a.x + reach, y: a.y), control2: CGPoint(x: b.x - reach, y: b.y))
                c.stroke(path, with: .color(.white.opacity(0.45)), lineWidth: 7)
            }
            if link.id == picked {
                var path = Path()
                let reach = max(abs(b.x - a.x) * 0.5, 30)
                path.move(to: a)
                path.addCurve(to: b, control1: CGPoint(x: a.x + reach, y: a.y), control2: CGPoint(x: b.x - reach, y: b.y))
                c.stroke(path, with: .color(.white), lineWidth: 7)
            }
            curve(from: a, to: b, colour: colour(rgb, link.muted ? 0.35 : 1), in: &c)
        }
        for node in tree.nodes where !node.isFrame {
            draw(node, active: node.name == tree.active, stop: rampActive[node.name] ?? 0,
                 channel: curveChannel[node.name], in: &c)
        }
        if let wire {
            curve(from: wire.from, to: wire.to, colour: colour(NodeLayout.socketRGB(wire.type)), in: &c)
        }
        if let litSocket {
            let r = NodeLayout.socket + 4
            c.stroke(Path(ellipseIn: CGRect(x: litSocket.x - r, y: litSocket.y - r, width: r * 2, height: r * 2)),
                     with: .color(.white), lineWidth: 2)
        }
    }

    private static func curve(from a: CGPoint, to b: CGPoint, colour: Color, in c: inout GraphicsContext) {
        var path = Path()
        let reach = max(abs(b.x - a.x) * 0.5, 30)
        path.move(to: a)
        path.addCurve(to: b, control1: CGPoint(x: a.x + reach, y: a.y), control2: CGPoint(x: b.x - reach, y: b.y))
        c.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 4.5)
        c.stroke(path, with: .color(colour), lineWidth: 2.5)
    }

    private static func frame(_ node: NodeTreeState.Node, in c: inout GraphicsContext) {
        let box = CGRect(x: node.x, y: -node.y, width: node.width, height: 60)
        c.fill(Path(roundedRect: box, cornerRadius: 6), with: .color(Color(white: 0.06).opacity(0.8)))
        c.draw(Text(verbatim: node.label).font(.system(size: 12)).foregroundColor(BTheme.textDim),
               at: CGPoint(x: box.midX, y: box.minY + 12))
    }

    private static func text(_ string: String, size: CGFloat = 12, dim: Bool = false) -> Text {
        Text(verbatim: string).font(.system(size: size)).foregroundColor(dim ? BTheme.textDim : BTheme.text)
    }

    private static func number(_ v: Double) -> String { String(format: "%.3f", v) }

    private static func summary(_ value: MaterialPanelState.Value, type: String) -> String? {
        switch value {
        case .number(let d): return type == "INT" ? String(Int(d)) : number(d)
        case .bool(let b): return b ? "✓" : "–"
        case .text(let s): return s
        case .vector: return nil
        }
    }

    /// Where a colour input's swatch is drawn, and its colour well sits.
    static func swatchBox(_ node: NodeTreeState.Node, row: Int) -> CGRect {
        let box = NodeLayout.rowBox(node, row)
        return CGRect(x: box.maxX - 58, y: box.midY - 9, width: 48, height: 18)
    }

    /// The Color Ramp's widget, part by part, in canvas space: what the
    /// canvas draws and where its controls sit.
    struct RampParts {
        var add: CGRect, remove: CGRect, menu: CGRect, mode: CGRect, interp: CGRect
        var band: CGRect, index: CGRect, pos: CGRect, colour: CGRect
    }

    private static func curveTint(_ label: String) -> Color {
        switch label {
        case "R", "X": return Color(red: 0.95, green: 0.35, blue: 0.35)
        case "G", "Y": return Color(red: 0.45, green: 0.85, blue: 0.4)
        case "B", "Z": return Color(red: 0.4, green: 0.6, blue: 1.0)
        default: return Color(white: 0.92)
        }
    }

    /// A curve node's widget on its body: the channel buttons, then the
    /// shown curve over its grid with its points.
    private static func curveWidget(_ curves: NodeTreeState.Curves, of node: NodeTreeState.Node, shown: Int,
                                    in c: inout GraphicsContext) {
        for channel in NodeLayout.curveChannels(node) {
            let label = curves.labels[channel.curve]
            c.fill(Path(roundedRect: channel.box, cornerRadius: 3),
                   with: .color(channel.curve == shown ? Color(red: 0.28, green: 0.45, blue: 0.70) : widget))
            c.draw(text(label, size: 11.5), at: CGPoint(x: channel.box.midX, y: channel.box.midY))
        }
        let box = NodeLayout.curveBox(node)
        c.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(Color(white: 0.10)))
        var grid = Path()
        for k in 1..<4 {
            let t = CGFloat(k) / 4
            grid.move(to: CGPoint(x: box.minX + t * box.width, y: box.minY))
            grid.addLine(to: CGPoint(x: box.minX + t * box.width, y: box.maxY))
            grid.move(to: CGPoint(x: box.minX, y: box.minY + t * box.height))
            grid.addLine(to: CGPoint(x: box.maxX, y: box.minY + t * box.height))
        }
        c.stroke(grid, with: .color(Color.white.opacity(0.08)), lineWidth: 0.6)
        let curve = curves.curves[shown]
        let lo = curves.clip.count == 4 ? curves.clip[0] : 0, hi = curves.clip.count == 4 ? curves.clip[2] : 1
        if curve.samples.count > 1 {
            var line = Path()
            for (i, y) in curve.samples.enumerated() {
                let x = lo + (hi - lo) * Double(i) / Double(curve.samples.count - 1)
                let at = curves.place(x, y, in: box)
                if i == 0 { line.move(to: at) } else { line.addLine(to: at) }
            }
            var inner = c
            inner.clip(to: Path(box))
            inner.stroke(line, with: .color(curveTint(curves.labels.indices.contains(shown) ? curves.labels[shown] : "")),
                         lineWidth: 1.2)
        }
        for point in curve.points {
            let at = curves.place(point.x, point.y, in: box)
            let dot = CGRect(x: at.x - 3, y: at.y - 3, width: 6, height: 6)
            c.fill(Path(ellipseIn: dot), with: .color(.black))
            c.stroke(Path(ellipseIn: dot), with: .color(.white), lineWidth: 1)
        }
    }

    static func rampParts(_ node: NodeTreeState.Node) -> RampParts {
        let first = NodeLayout.rampRow(node)
        let top = NodeLayout.rowBox(node, first).insetBy(dx: 10, dy: 2)
        let small: CGFloat = 24
        let rest = top.width - small * 3 - 6
        let half = (rest - 3) / 2
        let third = NodeLayout.rowBox(node, first + 2).insetBy(dx: 10, dy: 2)
        return RampParts(
            add: CGRect(x: top.minX, y: top.minY, width: small - 1, height: top.height),
            remove: CGRect(x: top.minX + small, y: top.minY, width: small - 1, height: top.height),
            menu: CGRect(x: top.minX + small * 2, y: top.minY, width: small - 1, height: top.height),
            mode: CGRect(x: top.minX + small * 3 + 6, y: top.minY, width: half, height: top.height),
            interp: CGRect(x: top.maxX - half, y: top.minY, width: half, height: top.height),
            band: NodeLayout.rowBox(node, first + 1).insetBy(dx: 12, dy: 1),
            index: CGRect(x: third.minX, y: third.minY, width: 58, height: third.height),
            pos: CGRect(x: third.minX + 61, y: third.minY, width: third.width - 61, height: third.height),
            colour: NodeLayout.rowBox(node, first + 3).insetBy(dx: 10, dy: 3))
    }

    private static let widget = Color(white: 0.33)
    private static let menuField = Color(white: 0.16)
    private static let blue = Color(red: 0.278, green: 0.447, blue: 0.702)

    private static func chevron(at p: CGPoint, down: Bool, dim: Bool = true, in c: inout GraphicsContext) {
        var path = Path()
        if down {
            path.move(to: CGPoint(x: p.x - 3.5, y: p.y - 1.8))
            path.addLine(to: CGPoint(x: p.x, y: p.y + 1.8))
            path.addLine(to: CGPoint(x: p.x + 3.5, y: p.y - 1.8))
        } else {
            path.move(to: CGPoint(x: p.x - 1.8, y: p.y - 3.5))
            path.addLine(to: CGPoint(x: p.x + 1.8, y: p.y))
            path.addLine(to: CGPoint(x: p.x - 1.8, y: p.y + 3.5))
        }
        c.stroke(path, with: .color(dim ? BTheme.textDim : BTheme.text),
                 style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
    }

    /// A menu button, as Blender draws one: its value, an arrow at its end.
    private static func dropdown(_ label: String, in field: CGRect, in c: inout GraphicsContext) {
        c.fill(Path(roundedRect: field, cornerRadius: 3), with: .color(menuField))
        var inner = c
        inner.clip(to: Path(CGRect(x: field.minX, y: field.minY, width: field.width - 16, height: field.height)))
        inner.draw(text(label, size: 11.5), at: CGPoint(x: field.minX + 6, y: field.midY), anchor: .leading)
        chevron(at: CGPoint(x: field.maxX - 9, y: field.midY), down: true, in: &c)
    }

    private static func checkbox(at p: CGPoint, on: Bool, in c: inout GraphicsContext) {
        let box = Path(roundedRect: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14), cornerRadius: 3)
        c.fill(box, with: .color(on ? blue : widget))
        guard on else { return }
        var tick = Path()
        tick.move(to: CGPoint(x: p.x - 3.5, y: p.y + 0.2))
        tick.addLine(to: CGPoint(x: p.x - 1, y: p.y + 2.8))
        tick.addLine(to: CGPoint(x: p.x + 3.6, y: p.y - 2.8))
        c.stroke(tick, with: .color(.white), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
    }

    private static func srgb(_ linear: [Double], alpha: Double = 1) -> Color {
        guard linear.count >= 3 else { return .black }
        let s = ColorSpace.srgb(SIMD3(Float(linear[0]), Float(linear[1]), Float(linear[2])))
        return Color(red: Double(s.x), green: Double(s.y), blue: Double(s.z)).opacity(alpha)
    }

    private static func ramp(_ ramp: NodeTreeState.Ramp, of node: NodeTreeState.Node, active: Int,
                             in c: inout GraphicsContext) {
        let parts = rampParts(node)
        // + − and the tools menu, joined as Blender joins them.
        for (box, sign) in [(parts.add, "+"), (parts.remove, "−")] {
            c.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(widget))
            c.draw(text(sign, size: 14), at: CGPoint(x: box.midX, y: box.midY - 0.5))
        }
        c.fill(Path(roundedRect: parts.menu, cornerRadius: 3), with: .color(widget))
        chevron(at: CGPoint(x: parts.menu.midX, y: parts.menu.midY), down: true, dim: false, in: &c)
        dropdown(Translation.iface(ramp.modeName), in: parts.mode, in: &c)
        dropdown(Translation.iface(ramp.mode == "RGB" ? ramp.interpName : ramp.hueName), in: parts.interp, in: &c)
        // The band, over a checker where it is see-through.
        let band = parts.band
        let shape = Path(roundedRect: band, cornerRadius: 3)
        var inner = c
        inner.clip(to: shape)
        inner.fill(Path(band), with: .color(Color(white: 0.45)))
        var squares = Path()
        let side = band.height / 2
        var column = 0
        var x = band.minX
        while x < band.maxX {
            squares.addRect(CGRect(x: x, y: band.minY + (column % 2 == 0 ? 0 : side), width: side, height: side))
            x += side
            column += 1
        }
        inner.fill(squares, with: .color(Color(white: 0.3)))
        let slices = 64
        for k in 0..<slices {
            let value = ramp.colour(at: (Double(k) + 0.5) / Double(slices))
            inner.fill(Path(CGRect(x: band.minX + band.width * Double(k) / Double(slices), y: band.minY,
                                   width: band.width / Double(slices) + 0.5, height: band.height)),
                       with: .color(srgb(value, alpha: value.count > 3 ? value[3] : 1)))
        }
        c.stroke(shape, with: .color(.black.opacity(0.7)), lineWidth: 1)
        // Each stop: a line down the band and a handle under it, the active
        // one white.
        let chosen = min(max(active, 0), max(ramp.stops.count - 1, 0))
        for (index, stop) in ramp.stops.enumerated() where !stop.isEmpty {
            let x = band.minX + min(max(stop[0], 0), 1) * band.width
            var line = Path()
            line.move(to: CGPoint(x: x, y: band.minY))
            line.addLine(to: CGPoint(x: x, y: band.maxY))
            c.stroke(line, with: .color(.black), lineWidth: 2.5)
            c.stroke(line, with: .color(index == chosen ? .white : Color(white: 0.75)),
                     style: StrokeStyle(lineWidth: 1, dash: index == chosen ? [] : [2, 2]))
            let handle = Path(CGRect(x: x - 4, y: band.maxY - 9, width: 8, height: 8))
            c.fill(handle, with: .color(index == chosen ? .white : .black))
            c.stroke(handle, with: .color(index == chosen ? .black : Color(white: 0.8)), lineWidth: 1)
        }
        // The active stop: its number, its position, its colour.
        c.fill(Path(roundedRect: parts.index, cornerRadius: 3), with: .color(widget))
        var left = Path()
        left.move(to: CGPoint(x: parts.index.minX + 9.8, y: parts.index.midY - 3.5))
        left.addLine(to: CGPoint(x: parts.index.minX + 6.2, y: parts.index.midY))
        left.addLine(to: CGPoint(x: parts.index.minX + 9.8, y: parts.index.midY + 3.5))
        c.stroke(left, with: .color(BTheme.textDim), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        c.draw(text(String(chosen), size: 11.5), at: CGPoint(x: parts.index.midX, y: parts.index.midY))
        chevron(at: CGPoint(x: parts.index.maxX - 8, y: parts.index.midY), down: false, in: &c)
        c.fill(Path(roundedRect: parts.pos, cornerRadius: 3), with: .color(widget))
        c.draw(text(Translation.iface("Pos"), size: 11.5), at: CGPoint(x: parts.pos.minX + 6, y: parts.pos.midY), anchor: .leading)
        if ramp.stops.indices.contains(chosen), let position = ramp.stops[chosen].first {
            c.draw(text(number(position), size: 11.5), at: CGPoint(x: parts.pos.maxX - 6, y: parts.pos.midY), anchor: .trailing)
            let well = Path(roundedRect: parts.colour, cornerRadius: 3)
            c.fill(well, with: .color(srgb(Array(ramp.stops[chosen].dropFirst()))))
            c.stroke(well, with: .color(.black.opacity(0.6)), lineWidth: 1)
        }
    }

    private static func swatch(_ rgba: [Double], at box: CGRect, in c: inout GraphicsContext) {
        guard rgba.count >= 3 else { return }
        let s = ColorSpace.srgb(SIMD3(Float(rgba[0]), Float(rgba[1]), Float(rgba[2])))
        let path = Path(roundedRect: box, cornerRadius: 3)
        c.fill(path, with: .color(Color(red: Double(s.x), green: Double(s.y), blue: Double(s.z))))
        c.stroke(path, with: .color(.black.opacity(0.6)), lineWidth: 1)
    }

    private static func dot(_ centre: CGPoint, type: String, linked: Bool, in c: inout GraphicsContext) {
        let r = NodeLayout.socket
        let path = Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r, width: r * 2, height: r * 2))
        c.fill(path, with: .color(colour(NodeLayout.socketRGB(type))))
        c.stroke(path, with: .color(.black.opacity(0.8)), lineWidth: 1)
        _ = linked
    }

    /// One input's row: its name, and its value as Blender draws it — a
    /// field for a number (a slider for a Factor), a swatch for a colour, a
    /// checkbox for a switch.
    private static func input(_ socket: NodeTreeState.Socket, of node: NodeTreeState.Node, row: Int,
                              in c: inout GraphicsContext) {
        let box = NodeLayout.rowBox(node, row)
        let y = box.midY
        let label = Translation.iface(socket.shown)
        let field = (socket.type == "VALUE" || socket.type == "INT") && !socket.linked && socket.value?.number != nil
        if field {
            let shape = Path(roundedRect: CGRect(x: box.minX + 9, y: y - 10, width: box.width - 18, height: 20), cornerRadius: 4)
            c.fill(shape, with: .color(widget))
            if let fill = socket.fill, fill > 0 {
                var inner = c
                inner.clip(to: shape)
                inner.fill(Path(CGRect(x: box.minX + 9, y: y - 10, width: (box.width - 18) * fill, height: 20)),
                           with: .color(blue))
            }
        }
        if !socket.linked, let held = socket.value?.text,
           ["MENU", "STRING", "OBJECT", "COLLECTION", "MATERIAL", "IMAGE"].contains(socket.type) {
            // A menu, a name or a data-block: one field holding it, as
            // Blender draws these (the socket's name where it is empty).
            let shape = Path(roundedRect: CGRect(x: box.minX + 9, y: y - 10, width: box.width - 18, height: 20), cornerRadius: 4)
            c.fill(shape, with: .color(widget))
            var inner = c
            inner.clip(to: shape)
            inner.draw(text(held.isEmpty ? label : (socket.type == "MENU" ? Translation.iface(held) : held),
                            size: 11.5, dim: held.isEmpty),
                       at: CGPoint(x: box.minX + 15, y: y), anchor: .leading)
            dot(NodeLayout.dot(node, row: row), type: socket.type, linked: socket.linked, in: &c)
            return
        }
        if socket.type == "BOOLEAN", !socket.linked, let on = socket.value?.bool {
            checkbox(at: CGPoint(x: box.minX + 19, y: y), on: on, in: &c)
            c.draw(text(label), at: CGPoint(x: box.minX + 32, y: y), anchor: .leading)
        } else {
            c.draw(text(label), at: CGPoint(x: box.minX + (field ? 15 : 12), y: y), anchor: .leading)
            if let fields = socket.fields {
                // An unlinked vector's three numbers, stacked under its name.
                let degrees = socket.sub == "EULER"
                for (k, v) in fields.enumerated() {
                    let line = NodeLayout.rowBox(node, row + 1 + k)
                    let part = CGRect(x: line.minX + 9, y: line.minY + 1, width: line.width - 18, height: line.height - 2)
                    c.fill(Path(roundedRect: part, cornerRadius: k == 0 || k == 2 ? 4 : 0), with: .color(widget))
                    c.draw(text(["X", "Y", "Z"][k], size: 11.5, dim: true), at: CGPoint(x: part.minX + 7, y: part.midY),
                           anchor: .leading)
                    let shown = degrees ? String(format: "%.1f°", v * 180 / .pi)
                        : socket.sub == "TRANSLATION" ? number(v) + " m" : number(v)
                    c.draw(text(shown, size: 11.5), at: CGPoint(x: part.maxX - 7, y: part.midY), anchor: .trailing)
                }
            } else if let value = socket.value {
                if socket.type == "RGBA", let v = value.vector {
                    swatch(v, at: swatchBox(node, row: row), in: &c)
                } else if let s = summary(value, type: socket.type) {
                    c.draw(text(s, size: 11.5, dim: !field), at: CGPoint(x: box.maxX - (field ? 15 : 10), y: y), anchor: .trailing)
                }
            }
        }
        dot(NodeLayout.dot(node, row: row), type: socket.type, linked: socket.linked, in: &c)
    }

    private static func draw(_ node: NodeTreeState.Node, active: Bool, stop: Int, channel: Int? = nil,
                             in c: inout GraphicsContext) {
        let box = NodeLayout.frame(node)
        let body = Path(roundedRect: box, cornerRadius: 5)
        c.fill(body, with: .color(Color(white: 0.19).opacity(node.mute ? 0.55 : 0.97)))
        // The header, clipped to the node's rounded top, with the arrow
        // that folds the node.
        var head = c
        head.clip(to: body)
        head.fill(Path(CGRect(x: box.minX, y: box.minY, width: box.width, height: NodeLayout.header)),
                  with: .color(colour(NodeLayout.headerRGB(node.tag), node.mute ? 0.5 : 1)))
        chevron(at: CGPoint(x: box.minX + 13, y: box.minY + NodeLayout.header / 2), down: !node.hide, dim: false, in: &c)
        head.draw(text(Translation.iface(node.label), size: 12.5),
                  at: CGPoint(x: box.minX + 24, y: box.minY + NodeLayout.header / 2), anchor: .leading)
        let outline: Color = node.select ? (active ? .white : Color(red: 0.9294, green: 0.3412, blue: 0))
                                         : .black.opacity(0.8)
        c.stroke(body, with: .color(node.mute && !node.select ? Color(red: 0.7, green: 0.2, blue: 0.2) : outline),
                 lineWidth: node.select ? 1.6 : 1)
        if node.hide {
            if !node.outs.isEmpty { dot(CGPoint(x: box.maxX, y: box.midY), type: node.outs[0].type, linked: true, in: &c) }
            if !node.ins.isEmpty { dot(CGPoint(x: box.minX, y: box.midY), type: node.ins[0].type, linked: true, in: &c) }
            return
        }
        var row = 0
        func middle() -> CGFloat { box.minY + NodeLayout.header + (CGFloat(row) + 0.5) * NodeLayout.row }
        for (place, socket) in node.outs.enumerated() {
            c.draw(text(Translation.iface(socket.name)), at: CGPoint(x: box.maxX - 12, y: middle()), anchor: .trailing)
            dot(NodeLayout.output(node, at: place), type: socket.type, linked: socket.linked, in: &c)
            row += 1
        }
        for button in node.shownButtons {
            let field = CGRect(x: box.minX + 10, y: middle() - 9, width: box.width - 20, height: 18)
            if button.kind == "bool" {
                checkbox(at: CGPoint(x: field.minX + 8, y: field.midY), on: button.on == true, in: &c)
                c.draw(text(Translation.iface(button.label)), at: CGPoint(x: field.minX + 21, y: field.midY), anchor: .leading)
            } else if button.kind == "number" {
                c.fill(Path(roundedRect: field, cornerRadius: 3), with: .color(widget))
                c.draw(text(Translation.iface(button.label), size: 11.5), at: CGPoint(x: field.minX + 6, y: field.midY),
                       anchor: .leading)
                c.draw(text(button.shown ?? "", size: 11.5), at: CGPoint(x: field.maxX - 6, y: field.midY),
                       anchor: .trailing)
            } else {
                dropdown(button.kind == "image" || button.kind == "file" ? button.label : Translation.iface(button.label),
                         in: field, in: &c)
            }
            row += 1
        }
        if let holds = node.holds {
            let field = CGRect(x: box.minX + 10, y: middle() - 9, width: box.width - 20, height: 18)
            if let v = holds.vector {
                swatch(v, at: field, in: &c)
            } else if let d = holds.number {
                c.fill(Path(roundedRect: field, cornerRadius: 3), with: .color(widget))
                c.draw(text(number(d), size: 11.5), at: CGPoint(x: field.midX, y: field.midY))
            }
            row += 1
        }
        if let band = node.ramp { ramp(band, of: node, active: stop, in: &c) }
        if let curves = node.curves, !curves.curves.isEmpty {
            curveWidget(curves, of: node, shown: min(channel ?? curves.first, curves.curves.count - 1), in: &c)
        }
        for entry in NodeLayout.inputRows(node) { input(entry.socket, of: node, row: entry.row, in: &c) }
        // A panel's row opens and closes it, as on Blender's node; closed, a
        // link into it ends at its row.
        for header in NodeLayout.panelHeaders(node) {
            let line = NodeLayout.rowBox(node, header.row)
            let open = node.isOpen(header.name)
            c.fill(Path(CGRect(x: line.minX + 1, y: line.minY + 1, width: line.width - 2, height: line.height - 2)),
                   with: .color(Color(white: 0.15).opacity(0.9)))
            chevron(at: CGPoint(x: line.minX + 14, y: line.midY), down: open, in: &c)
            c.draw(text(Translation.iface(header.name)), at: CGPoint(x: line.minX + 25, y: line.midY), anchor: .leading)
            if open, let button = node.panelProps?[header.name] {
                let under = NodeLayout.rowBox(node, header.row + 1)
                dropdown(Translation.iface(button.label),
                         in: CGRect(x: under.minX + 10, y: under.midY - 9, width: under.width - 20, height: 18), in: &c)
            }
            if !open, node.ins.contains(where: { $0.panel == header.name && $0.linked }) {
                dot(CGPoint(x: line.minX, y: line.midY), type: "VALUE", linked: true, in: &c)
            }
        }
    }
}

/// The system's colour well over a node's swatch: what is picked is written
/// once the picker rests, one undo step a colour.
private struct NodeColourWell: View {
    let linear: [Double]
    let label: String
    let commit: (SIMD3<Float>) -> Void
    @State private var draft: Color?
    @State private var pending: Task<Void, Never>?

    private var held: Color {
        let s = ColorSpace.srgb(SIMD3(Float(linear[0]), Float(linear[1]), Float(linear[2])))
        return Color(.sRGB, red: Double(s.x), green: Double(s.y), blue: Double(s.z), opacity: 1)
    }

    var body: some View {
        ColorPickerButton(color: draft ?? held, onPick: { picked in
            draft = picked
            pending?.cancel()
            pending = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                finish()
            }
        }) { Color.clear.frame(width: 28, height: 28) }
        .accessibilityLabel(label)
        .onDisappear { finish() }
    }

    private func finish() {
        pending?.cancel()
        pending = nil
        guard let picked = draft else { return }
        draft = nil
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        UIColor(picked).getRed(&r, green: &g, blue: &b, alpha: &a)
        commit(SIMD3(Float(min(max(r, 0), 1)), Float(min(max(g, 0), 1)), Float(min(max(b, 0), 1))))
    }
}

/// Whether the pointer is over the Shader Editor's nodes, or a finger was
/// last down there rather than in the 3D View, and where the pointer is in
/// the node canvas: a key that both editors take (Shift+A) goes to the one
/// under the pointer, as in Blender. Not observed: nothing draws from it.
@MainActor enum ShaderEditorPointer {
    static var inside = false
    static var location: CGPoint?
    /// The open editor's Add menu; false when it has nothing to add to.
    static var openAdd: (() -> Bool)?
}


/// The Add menu's Search: every node of the menu, narrowed as it is typed.
private struct NodeSearchSheet: View {
    let rows: [(idname: String, label: String, path: String)]
    @State var text: String
    let cancel: () -> Void
    let pick: (String) -> Void

    private var found: [(idname: String, label: String, path: String)] {
        let words = text.lowercased().split(separator: " ")
        guard !words.isEmpty else { return rows }
        // A node whose own name has the words comes before one whose menu has them.
        let named = rows.filter { row in words.allSatisfy { row.label.lowercased().contains($0) } }
        let filed = rows.filter { row in
            !words.allSatisfy { row.label.lowercased().contains($0) }
                && words.allSatisfy { (row.label + " " + row.path).lowercased().contains($0) }
        }
        return named + filed
    }

    var body: some View {
        NavigationStack {
            List(Array(found.enumerated()), id: \.offset) { _, row in
                Button { pick(row.idname) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.label).foregroundStyle(BTheme.text)
                        Text(row.path).font(.caption).foregroundStyle(BTheme.textDim)
                    }
                }
            }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
            .navigationTitle("Add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        }
    }
}
