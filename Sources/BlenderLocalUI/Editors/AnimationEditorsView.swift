import SwiftUI

/// Blender's Dope Sheet and Graph Editor, docked under the 3D View as the
/// Timeline is: the channels of what the Timeline lists down the left, their
/// keys — as diamonds on rows, or as curves with their handles — on the
/// right, and the scrubbing strip along the top.
///
/// The channels, the keys, the curves' shapes and every change are Blender's
/// (`_blenderkit_fcurves`): a curve is drawn from `FCurve.evaluate`, and an
/// edit is Blender's own operator under the editor it belongs to. A Grease
/// Pencil object's layers are rows of the Dope Sheet too, their drawings the
/// keys.
///
/// Touch: drag the strip to scrub, drag empty space to pan, pinch to zoom,
/// tap a key or a handle to select it, drag one to move the selection, tap
/// empty space to deselect. The header's Extend Selection button is Shift.
struct AnimationEditorsView: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?
    @Binding var kind: AnimationEditorKind
    /// The dock's playback driver and its Timeline controller, when the dock
    /// shows this editor: the footer's transport and the Marker menu are
    /// theirs. Without them the editor scrubs with a driver of its own.
    var dockDriver: TimelineDriver? = nil
    var controller: TimelineController? = nil
    /// Asks before deleting keyframes, as Blender's Alt I does.
    var confirmDelete: () -> Void = {}
    var close: () -> Void

    @State private var state: AnimationEditorState?
    @State private var menus: AnimationEditorMenus?
    @State private var tick = 0
    @State private var window = AnimationEditorWindow()
    @State private var size = CGSize.zero
    @State private var gesture: Gesture?
    @State private var pinchStart: AnimationEditorWindow?
    @State private var framed = false
    @State private var extend = false
    /// Key ▸ Duplicate waits for the drag that places the copies.
    @State private var duplicating = false
    /// Its own keys once touched, as Blender's go to the editor in use.
    @State private var keyboard = AnimationEditorKeyboard()
    /// Where the channel list was scrolled to when a drag of it began.
    @State private var listScroll: Double?
    /// `use_only_selected_keyframe_handles`: off in Blender, where every
    /// Bézier key shows its handles.
    @State private var selectedHandlesOnly = false
    @State private var ownDriver = TimelineDriver()
    private var driver: TimelineDriver { dockDriver ?? ownDriver }
    /// Which rows of the channel list are folded, and the channel filter.
    @State private var folds = AnimationEditorFolds()
    @State private var filter = ""

    static let scrubHeight: CGFloat = 22
    /// The markers' strip along the bottom, there while the scene has any.
    static let markerHeight: CGFloat = 22
    private var markerStrip: CGFloat { scene.animation.markers.isEmpty ? 0 : Self.markerHeight }
    /// Blender's Dope Sheet carries the playback controls in its footer; here
    /// while the Timeline, which has them too, is not on screen.
    /// The tab has no Timeline under it, so the playback controls stay with
    /// either editor there.
    private var showsFooter: Bool { tab || (kind == .dopeSheet && !scene.animation.showsTimeline) }
    /// The Animation tab's editor: Blender's Animation workspace.
    var tab = false
    private var rowHeight: CGFloat { AnimationEditorRow.height }
    private var listWidth: CGFloat { UIDevice.current.userInterfaceIdiom == .phone ? 132 : 200 }

    /// A frame of a row that stands for several channels; nil, every one.
    private struct Column: Equatable {
        var frame: Double
        var channels: [String]?
    }

    private struct Hit: Equatable {
        var curve: String
        var index: Int
        /// 0 the key, 1 its left handle, 2 its right.
        var part: Int
    }

    private enum Gesture: Equatable {
        case scrub
        /// Down on a key of the Dope Sheet: a tap, a drag of it, or — going up
        /// or down — a drag of the rows.
        case pressed(hit: Hit?, column: Column?, from: AnimationEditorWindow)
        case pan(from: AnimationEditorWindow)
        /// The selection carried by `frames` and `value`; `hit` is what the
        /// finger went down on.
        case keys(hit: Hit, frames: Double, value: Double)
        /// A column of the summary, or of a row that stands for some
        /// channels: a data-block's, a group's.
        case column(frame: Double, channels: [String]?, frames: Double)
        /// A marker of the strip along the bottom, carried by whole frames.
        case marker(index: Int, frames: Int)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !session.usesRealBlender {
                message("The \(kind.title) shows Blender's F-Curves: the simulator's stand-in has none")
            } else if let state, !state.blocks.isEmpty {
                let shown = shownState(state)
                HStack(spacing: 0) {
                    channelList(shown)
                        .frame(width: listWidth)
                    BEditorDivider(.vertical)
                    canvas(shown)
                }
            } else if let state {
                if kind == .graph, state.drawn == true {
                    // Only a Grease Pencil object's drawings are keyed.
                    VStack(spacing: 10) {
                        Text("Drawings have no curves: their keyframes are in the Dope Sheet")
                            .font(BTheme.Font.ui(13))
                            .foregroundStyle(BTheme.textDim)
                            .multilineTextAlignment(.center)
                        BButton(Translation.iface(AnimationEditorKind.dopeSheet.title),
                                icon: "square.grid.3x3.topleft.filled") { show(.dopeSheet) }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if scene.animation.onlySelectedKeys, scene.mode == .object {
                    VStack(spacing: 10) {
                        Text(scene.animation.onlySelectedKeysHint)
                            .font(BTheme.Font.ui(13))
                            .foregroundStyle(BTheme.textDim)
                        ActiveObjectMenu(scene: scene, bridge: bridge, prominent: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    message(scene.animation.onlySelectedKeysHint)
                }
            } else {
                message("Reading the keys from Blender…")
            }
            if showsFooter {
                TimelineFooter(scene: scene, driver: driver, confirmDelete: confirmDelete)
            }
        }
        .background(TimelineColours.back)
        .overlay(alignment: .top) { Rectangle().fill(Color.black.opacity(0.5)).frame(height: 1) }
        .background(KeyedRefresh(key: { refreshKey }, refresh: { read() }))
        .disabled(session.isRunning)
        .onAppear { if dockDriver == nil { ownDriver.bind(scene: scene, session: session, bridge: bridge) } }
        #if DEBUG
        .task(id: state != nil) { await runDebugOps() }
        #endif
    }

    // MARK: Blender

    private struct RefreshKey: Equatable {
        var revision: Int
        var running: Bool
        var object: String?
        var kind: AnimationEditorKind
        var tick: Int
        var width: CGFloat
    }

    private var refreshKey: RefreshKey {
        RefreshKey(revision: session.backendRevision, running: session.isRunning, object: scene.active?.name,
                   kind: kind, tick: tick, width: size.width)
    }

    private func read() {
        guard let bridge, session.usesRealBlender, !session.isRunning else { return }
        if menus == nil, let text = bridge.capture(AnimationEditorsBpy.menus) {
            menus = AnimationEditorMenus.parse(text)
        }
        let source: String
        if kind == .graph {
            // Three screens of curve, so a pan has something to show before
            // the next reading.
            let span = Double(size.width) / window.perFrame
            let first = window.frame0 - span, last = window.frame0 + 2 * span
            source = AnimationEditorsBpy.graph(first: first, last: last,
                                               samples: size.width > 40 ? Int(size.width * 1.5) : 0)
        } else {
            source = AnimationEditorsBpy.dopeSheet
        }
        guard let text = bridge.capture(source), let parsed = AnimationEditorState.parse(text) else { return }
        if parsed != state { state = parsed }
        if !framed, size.width > 40, parsed.extent(selectedOnly: false) != nil {
            framed = true
            frame(parsed, selectedOnly: false)
        }
    }

    private func show(_ other: AnimationEditorKind) {
        kind = other
        framed = false
        tick &+= 1
    }

    private func send(_ command: MaterialBpy.Command) {
        // What the search leaves out of the list, Blender's operators leave
        // alone.
        let command = AnimationEditorsBpy.searching(filter, command)
        _ = bridge?.run(command.call, undo: command.undo, executing: command.executed)
        tick &+= 1
    }

    private func frame(_ state: AnimationEditorState, selectedOnly: Bool) {
        guard let extent = state.extent(selectedOnly: selectedOnly) else { return }
        let height = max(size.height - Self.scrubHeight - markerStrip, 60)
        var next = window
        next.fit(frames: extent.frames, values: extent.values, size: CGSize(width: size.width, height: height))
        next.scroll = 0
        window = next
        tick &+= 1
    }

    // MARK: header

    /// An iPhone held upright, or a narrow window: the menus fold under one
    /// button (`HeaderMenus`).
    private var narrow: Bool { size.width > 0 && size.width <= 520 }

    private var header: some View {
        HStack(spacing: narrow ? 8 : 14) {
            Menu {
                ForEach(AnimationEditorKind.allCases) { other in
                    Button(Translation.iface(other.title)) { show(other) }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: kind == .graph ? "point.topleft.down.to.point.bottomright.curvepath" : "square.grid.3x3.topleft.filled")
                        .font(.system(size: 12))
                    if !narrow { Text(Translation.iface(kind.title)).lineLimit(1) }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
                .padding(.leading, 4)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .fixedSize()
            .accessibilityLabel(Translation.iface(kind.title))
            HeaderMenus(folded: narrow) {
            Menu("View") {
                Button("Frame Selected") { if let state { frame(state, selectedOnly: true) } }
                Button("Frame All") { if let state { frame(state, selectedOnly: false) } }
                Divider()
                Toggle("Only Show Selected", isOn: Binding(
                    get: { state?.only_selected ?? true },
                    set: { send(AnimationEditorsBpy.setOnlySelected($0)) }))
                if kind == .graph {
                    Toggle("Only Selected Keyframes Handles", isOn: $selectedHandlesOnly)
                }
            }
            Menu("Select") {
                Button("All") { send(AnimationEditorsBpy.selectAll("SELECT", kind: kind)) }
                Button("None") { send(AnimationEditorsBpy.selectAll("DESELECT", kind: kind)) }
                Button("Invert") { send(AnimationEditorsBpy.selectAll("INVERT", kind: kind)) }
            }
            .disabled(state?.blocks.isEmpty != false)
            if let controller { markerMenu(controller) }
            Menu("Channel") {
                choices("Extrapolation Mode", menus?.extrapolation) { AnimationEditorsBpy.extrapolation($0, kind: kind) }
                Divider()
                Button("Expand Channels") { fold(all: true) }
                Button("Collapse Channels") { fold(all: false) }
                Divider()
                Button("Delete Channels", role: .destructive) { send(AnimationEditorsBpy.deleteChannels()) }
                    .disabled(state?.hasSelectedChannel != true)
            }
            .disabled(state?.blocks.isEmpty != false)
            keyMenu
            }
            Spacer(minLength: 8)
            // The editors show the selected objects' keys: the object can be
            // picked here when an import or a script left none selected.
            ActiveObjectMenu(scene: scene, bridge: bridge, narrow: size.width <= 760)
            if duplicating {
                Text("Drag to place the copies")
                    .font(BTheme.Font.ui(12))
                    .foregroundStyle(TimelineColours.keySelected)
                    .lineLimit(1)
            }
            // What is selected can be deleted from here: the keys, or with
            // none selected the selected markers.
            if state?.hasSelection == true {
                deleteButton(kind == .graph ? "Delete" : "Delete Keyframes") { send(AnimationEditorsBpy.delete(kind: kind)) }
            } else if let controller, scene.animation.markers.contains(where: \.selected) {
                deleteButton("Delete Marker") { controller.askDeleteMarkers() }
            }
            // Blender's header toggle: `dopesheet.show_only_selected`.
            Button { send(AnimationEditorsBpy.setOnlySelected(!(state?.only_selected ?? true))) } label: {
                Image(systemName: "cursorarrow")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: BTheme.Metric.touchButton, height: 26)
                    .background(RoundedRectangle(cornerRadius: 4)
                        .fill(state?.only_selected ?? true ? TimelineColours.toggleOn : Color.clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Only Show Selected")
            .accessibilityAddTraits(state?.only_selected ?? true ? .isSelected : [])
            Button { extend.toggle() } label: {
                Image(systemName: "shift")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: BTheme.Metric.touchButton, height: 26)
                    .background(RoundedRectangle(cornerRadius: 4).fill(extend ? TimelineColours.toggleOn : Color.clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Extend Selection")
            .accessibilityAddTraits(extend ? .isSelected : [])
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

    private func deleteButton(_ label: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) {
            HStack(spacing: 5) {
                Image(systemName: "trash").font(.system(size: 12, weight: .semibold))
                if UIDevice.current.userInterfaceIdiom != .phone {
                    Text(label).font(BTheme.Font.ui(12)).lineLimit(1)
                }
            }
            .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.4))
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Blender's Marker menu (DOPESHEET_MT_marker), the rows that need no
    /// pointer: a marker is moved by dragging it along its strip.
    private func markerMenu(_ controller: TimelineController) -> some View {
        let any = scene.animation.markers.contains(where: \.selected)
        return Menu("Marker") {
            Button("Add Marker") { controller.perform(.markerAdd) }
            Button("Rename Marker") { controller.beginRename() }.disabled(!any)
            Button("Delete Marker", role: .destructive) { controller.askDeleteMarkers() }.disabled(!any)
            Divider()
            Menu("Select") {
                Button("All") { controller.perform(.markerSelectAll("SELECT")) }
                Button("None") { controller.perform(.markerSelectAll("DESELECT")) }
                Button("Invert") { controller.perform(.markerSelectAll("INVERT")) }
                Divider()
                Button("Before Current Frame") { controller.perform(.markerSelectLeftRight("LEFT")) }
                Button("After Current Frame") { controller.perform(.markerSelectLeftRight("RIGHT")) }
            }
            Divider()
            Button("Bind Camera to Markers") { controller.perform(.markerCameraBind) }
            Divider()
            Button("Jump to Next Marker") { controller.interface("marker.jump_next") }
            Button("Jump to Previous Marker") { controller.interface("marker.jump_previous") }
            Divider()
            Toggle("Lock Markers", isOn: Binding(get: { scene.animation.lockMarkers },
                                                 set: { controller.perform(.lockMarkers($0)) }))
        }
    }

    /// Channel ▸ Expand Channels and Collapse Channels (`anim.channels_expand`
    /// and `channels_collapse` with All): every fold of the list.
    private func fold(all open: Bool) {
        guard let state else { return }
        folds.summary = false
        folds.blocks = open ? [] : Set(state.blocks.map(\.id))
        folds.actions = open ? Set(state.blocks.map(\.id)) : []
        for block in state.blocks {
            for group in block.groups where (kind == .graph ? group.expanded_graph : group.expanded) != open {
                if let curve = block.curves.first(where: { $0.group == group.name }) {
                    send(AnimationEditorsBpy.setGroupExpanded(curve.key, open, kind: kind))
                }
            }
            for folder in block.drawings.compactMap(\.folder) where folder.expanded != open {
                send(AnimationEditorsBpy.setFolderExpanded(block.name, folder.name, open))
            }
        }
    }

    /// Blender's Key menu, the Graph Editor's or the Dope Sheet's
    /// (GRAPH_MT_key, DOPESHEET_MT_key), as much of each as there is here.
    private var keyMenu: some View {
        let graph = kind == .graph
        return Menu("Key") {
            choices("Snap", graph ? menus?.snap_graph : menus?.snap_action) { AnimationEditorsBpy.snap($0, kind: kind) }
            choices("Mirror", graph ? menus?.mirror_graph : menus?.mirror_action) { AnimationEditorsBpy.mirror($0, kind: kind) }
            Divider()
            choices(graph ? "Insert" : "Insert Keyframes", graph ? menus?.insert_graph : menus?.insert_action) {
                AnimationEditorsBpy.insert($0, kind: kind)
            }
            Button("Duplicate") { duplicating = true }
                .disabled(state?.hasSelection != true)
            Button(graph ? "Delete" : "Delete Keyframes", role: .destructive) { send(AnimationEditorsBpy.delete(kind: kind)) }
                .disabled(state?.hasSelection != true)
            Divider()
            if !graph {
                choices("Keyframe Type", menus?.key_type) { AnimationEditorsBpy.keyframeType($0) }
            }
            choices("Handle Type", menus?.handle) { AnimationEditorsBpy.handleType($0, kind: kind) }
            choices("Interpolation Mode", menus?.interpolation) { AnimationEditorsBpy.interpolation($0, kind: kind) }
            choices(graph ? "Easing Type" : "Easing Mode", menus?.easing) { AnimationEditorsBpy.easing($0, kind: kind) }
            if !graph {
                Divider()
                Button("Clean Keyframes") { send(AnimationEditorsBpy.clean(kind: kind)) }
            }
        }
        .disabled(state?.blocks.isEmpty != false)
    }

    /// One of Blender's enum menus: the operator's own choices by its names.
    private func choices(_ title: String, _ items: [[String]]?,
                         _ make: @escaping (String) -> MaterialBpy.Command) -> some View {
        Menu(Translation.iface(title)) {
            ForEach(items ?? [], id: \.self) { item in
                if item.count == 2 {
                    Button(Translation.iface(item[1])) { send(make(item[0])) }
                }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(BTheme.Font.ui(13))
            .foregroundStyle(BTheme.textDim)
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: channels

    /// What is listed: the data-blocks the channel filter leaves.
    private func shownState(_ state: AnimationEditorState) -> AnimationEditorState {
        guard !filter.trimmingCharacters(in: .whitespaces).isEmpty else { return state }
        var shown = state
        shown.blocks = AnimationEditorRow.filtered(state, by: filter)
        return shown
    }

    private func rows(_ state: AnimationEditorState) -> [AnimationEditorRow] {
        AnimationEditorRow.rows(of: state, kind: kind, folds: folds, filter: filter)
    }

    private func channelList(_ state: AnimationEditorState) -> some View {
        let rows = rows(state)
        return VStack(spacing: 0) {
            // Blender's channel filter, beside the scrubbing strip.
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(BTheme.textDim)
                TextField("Search", text: $filter)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(BTheme.Font.ui(11))
                    .foregroundStyle(BTheme.text)
                if !filter.isEmpty {
                    Button { filter = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(BTheme.textDim)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            .padding(.horizontal, 6)
            .frame(height: Self.scrubHeight)
            .background(TimelineColours.scrubBack)
            GeometryReader { area in
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        channelRow(row).frame(height: rowHeight - 1).padding(.bottom, 1)
                    }
                }
                .offset(y: -held(rows.count).scroll)
                .frame(width: area.size.width, height: area.size.height, alignment: .top)
                .contentShape(Rectangle())
                // The rows' own taps and toggles stay: this begins past them.
                .simultaneousGesture(DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        let from = listScroll ?? held(rows.count).scroll
                        listScroll = from
                        window.scroll = min(max(from - Double(value.translation.height), 0), most(rows.count))
                    }
                    .onEnded { _ in listScroll = nil })
            }
            .clipped()
        }
        .background(Color(hex: 0x1C1C1C))
    }

    /// The fold arrow at the head of a row that has rows under it.
    private func arrow(open: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(BTheme.text)
                .frame(width: 22, height: rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(open ? "Collapse" : "Expand")
    }

    /// Blender's icon for an object's type, as near as the system's set has.
    static func icon(objectType: String) -> String {
        switch objectType {
        case "MESH": return "arrowtriangle.down"
        case "CAMERA": return "video"
        case "LIGHT": return "lightbulb"
        case "CURVE", "CURVES": return "scribble"
        case "ARMATURE": return "figure.stand"
        case "EMPTY": return "plus"
        case "FONT": return "textformat"
        case "GREASEPENCIL": return "pencil.tip"
        case "": return "circle.grid.2x2"
        default: return "cube"
        }
    }

    @ViewBuilder private func channelRow(_ row: AnimationEditorRow) -> some View {
        switch row {
        case .summary(let open):
            HStack(spacing: 0) {
                arrow(open: open) { folds.summary.toggle() }
                rowLabel(Translation.iface("Summary"), colour: BTheme.text)
            }
            .background(Color(hex: 0x4C2626))
        case .block(let block, let open, let depth, _):
            HStack(spacing: 0) {
                arrow(open: open) { toggleFold(of: block) }
                Button {
                    if block.kind == "OBJECT" {
                        send(AnimationEditorsBpy.clickBlock(block.name, extend: extend))
                    } else if !block.drawings.isEmpty {
                        // `click_select_channel_grease_pencil_datablock`.
                        toggleFold(of: block)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: Self.icon(objectType: block.drawings.isEmpty ? block.type : "GREASEPENCIL"))
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 16)
                        rowLabel(block.name, colour: block.active ? Color(hex: 0xFFAA40) : (block.select ? .white : BTheme.text))
                    }
                    .foregroundStyle(BTheme.text)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, CGFloat(depth) * indent)
            // `channels` and, under an object, `channels_sub` of the theme.
            .background(Color(hex: depth > 0 ? 0x0E2B4C : block.select ? 0x184D7F : 0x16365C))
        case .action(let block, let open, let depth):
            HStack(spacing: 0) {
                arrow(open: open) {
                    if folds.actions.contains(block.id) { folds.actions.remove(block.id) } else { folds.actions.insert(block.id) }
                }
                Image(systemName: "diamond.lefthalf.filled")
                    .font(.system(size: 10))
                    .foregroundStyle(BTheme.text)
                    .frame(width: 18)
                rowLabel(block.action, colour: BTheme.text)
            }
            .padding(.leading, CGFloat(depth) * indent)
            .background(Color(hex: 0x0E2B4C))
        case .group(_, let group, let open, let depth, let curves):
            HStack(spacing: 0) {
                arrow(open: open) {
                    if let first = curves.first { send(AnimationEditorsBpy.setGroupExpanded(first.key, !open, kind: kind)) }
                }
                Button {
                    if let first = curves.first { send(AnimationEditorsBpy.clickGroup(first.key, extend: extend)) }
                } label: {
                    rowLabel(Translation.iface(group.name), colour: group.select ? .white : BTheme.text)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, CGFloat(depth) * indent)
            // `channel_group` and `active_channels_group` of the default theme.
            .background(Color(hex: group.select ? 0x5F7F58 : 0x3F5239))
            .contextMenu {
                if let first = curves.first {
                    Button("Delete Channels", role: .destructive) {
                        send(AnimationEditorsBpy.deleteChannel(first.key, group: true))
                    }
                }
            }
        case .folder(let block, let folder, let open, let depth, _):
            // The whole row folds it, as in Blender
            // (`click_select_channel_grease_pencil_layer_group`).
            let toggle = { send(AnimationEditorsBpy.setFolderExpanded(block.name, folder.name, !open)) }
            HStack(spacing: 0) {
                arrow(open: open, toggle: toggle)
                Button(action: toggle) {
                    HStack(spacing: 5) {
                        Image(systemName: "folder").font(.system(size: 10)).foregroundStyle(BTheme.text)
                        rowLabel(folder.name, colour: folder.select ? .white : BTheme.text)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                visibleAndLock(hide: folder.hide, lock: folder.lock) { setting, on in
                    send(AnimationEditorsBpy.setFolder(block.name, folder.name, setting, on))
                }
            }
            .padding(.leading, CGFloat(depth) * indent)
            .background(Color(hex: folder.select ? 0x5F7F58 : 0x3F5239))
        case .curve(let curve, let depth):
            HStack(spacing: 0) {
                Button { send(AnimationEditorsBpy.clickChannel(curve.key, extend: extend)) } label: {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Self.colour(curve))
                            .frame(width: 4, height: 14)
                            .opacity(kind == .graph ? 1 : 0.55)
                        Text(verbatim: Self.name(curve))
                            .font(BTheme.Font.ui(12))
                            .foregroundStyle(curve.valid ? (curve.select ? Color.white : BTheme.text) : Color.red)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 12 + CGFloat(depth) * indent)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(curve.active ? .isSelected : [])
                visibleAndLock(hide: kind == .graph || curve.layer ? curve.hide : nil, lock: curve.lock) { setting, on in
                    send(AnimationEditorsBpy.setChannel(curve.key, setting, on))
                }
            }
            .background(curve.select ? Color.white.opacity(0.10) : Color(hex: 0x282828))
            .contextMenu {
                Button("Delete Channels", role: .destructive) {
                    send(AnimationEditorsBpy.deleteChannel(curve.key, group: false))
                }
            }
        }
    }

    private func toggleFold(of block: AnimationEditorState.Block) {
        if folds.blocks.contains(block.id) { folds.blocks.remove(block.id) } else { folds.blocks.insert(block.id) }
    }

    /// How far a row is set in for each row it is under.
    private var indent: CGFloat { UIDevice.current.userInterfaceIdiom == .phone ? 7 : 10 }

    /// A row's eye, when it has one, and its lock.
    @ViewBuilder private func visibleAndLock(hide: Bool?, lock: Bool,
                                             set: @escaping (String, Bool) -> Void) -> some View {
        if let hide {
            rowToggle(hide ? "eye.slash" : "eye", on: !hide, label: "Hide") { set("hide", !hide) }
        }
        rowToggle(lock ? "lock.fill" : "lock.open", on: lock, label: "Lock") { set("lock", !lock) }
    }

    private func rowLabel(_ text: String, colour: Color) -> some View {
        Text(verbatim: text)
            .font(BTheme.Font.ui(12))
            .foregroundStyle(colour)
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func rowToggle(_ icon: String, on: Bool, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(on ? BTheme.text : BTheme.textDim)
                .frame(width: 26, height: rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Blender's name for an F-Curve's channel: "X Location", and the struct
    /// after it when the property is not the data-block's own. A layer's is
    /// the name it was given.
    static func name(_ curve: AnimationEditorState.Curve) -> String {
        guard curve.valid, !curve.layer else { return curve.label }
        var text = Translation.iface(curve.label)
        if !curve.axis.isEmpty { text = curve.axis + " " + text }
        if !curve.struct.isEmpty { text += " (" + curve.struct + ")" }
        return text
    }

    static func colour(_ curve: AnimationEditorState.Curve) -> Color {
        guard curve.colour.count >= 3 else { return .white }
        return Color(red: curve.colour[0], green: curve.colour[1], blue: curve.colour[2])
    }

    // MARK: canvas

    private func canvas(_ state: AnimationEditorState) -> some View {
        let rows = rows(state)
        let moved = movedBy
        let window = held(rows.count)
        return GeometryReader { geo in
            Canvas { context, canvasSize in
                AnimationEditorCanvas(state: state, rows: rows, kind: kind, window: window, moved: moved,
                                      frameCurrent: scene.frameCurrent, start: scene.frameStart, end: scene.frameEnd,
                                      fps: scene.animation.fps, handleCodes: menus?.codes.handle ?? [:],
                                      bezier: menus?.codes.interpolation["BEZIER"] ?? 2,
                                      selectedHandlesOnly: selectedHandlesOnly,
                                      markers: scene.animation.markers, markerMove: markerMove)
                    .draw(in: &context, size: canvasSize)
            }
            .contentShape(Rectangle())
            .background(AnimationEditorKeys(keyboard: keyboard, run: key))
            .gesture(drag(state, rows: rows))
            .onHover { inside in
                if inside {
                    if !TextEntryFocus.shared.isEditing { keyboard.take() }
                } else {
                    keyboard.giveBack()
                }
            }
            .simultaneousGesture(pinch)
            .clipped()
            .onAppear { size = geo.size; tick &+= 1 }
            .onChange(of: geo.size) { _, s in size = s }
            .accessibilityLabel(Text(Translation.iface(kind.title)))
        }
    }

    /// What a drag in progress carries the selection by.
    private var movedBy: AnimationEditorCanvas.Moved? {
        switch gesture {
        // The copies are the selection's, whatever the finger is on.
        case .keys(_, let frames, let value) where duplicating:
            return .init(curve: nil, index: -1, part: 0, frames: frames, value: value, withSelection: true)
        case .column(_, _, let frames) where duplicating:
            return .init(curve: nil, index: -1, part: 0, frames: frames, value: 0, withSelection: true)
        case .keys(let hit, let frames, let value):
            // As Blender's side decides it (`drag`): what was not selected is
            // selected alone, and so is a handle of a selected key.
            var with = false
            if let curve = state?.curves.first(where: { $0.key == hit.curve }), curve.keys.indices.contains(hit.index) {
                let key = curve.keys[hit.index]
                with = hit.part == 0 ? key.selected : !key.selected && key.selection & (hit.part == 1 ? 2 : 4) != 0
            }
            return .init(curve: hit.curve, index: hit.index, part: hit.part, frames: frames, value: value,
                         withSelection: with)
        case .column(let frame, let channels, let frames):
            let with = state?.curves.contains { curve in
                channels?.contains(curve.key) != false
                    && curve.keys.contains { abs($0.frame - frame) < 0.5 && $0.anySelected }
            } ?? false
            return .init(curve: nil, index: 0, part: 0, frames: frames, value: 0, column: frame, channels: channels,
                         withSelection: with)
        default:
            return nil
        }
    }

    /// The marker a drag in progress carries, and by how many frames.
    private var markerMove: AnimationEditorCanvas.MarkerMove? {
        if case .marker(let index, let frames) = gesture { return .init(index: index, frames: frames) }
        return nil
    }

    private var graphHeight: CGFloat { max(size.height - Self.scrubHeight - markerStrip, 60) }

    /// How far the rows can be scrolled. The Graph Editor's list runs down
    /// past the markers' strip.
    private func most(_ rows: Int) -> Double {
        let shown = kind == .graph ? max(size.height - Self.scrubHeight, 60) : graphHeight
        return max(0, Double(rows) * Double(rowHeight) - Double(shown))
    }

    /// The view with its scroll held to the rows there are: folding, a search
    /// or another object can leave fewer (`view2d_curRect_clamp_y`).
    private func held(_ rows: Int) -> AnimationEditorWindow {
        var held = window
        held.scroll = min(max(held.scroll, 0), most(rows))
        return held
    }

    private func point(_ frame: Double, _ value: Double) -> CGPoint {
        CGPoint(x: window.x(frame), y: Double(Self.scrubHeight) + window.y(value, height: Double(graphHeight)))
    }

    /// The marker of the strip nearest a touch, within a fingertip.
    private func marker(near x: CGFloat) -> Int? {
        let markers = scene.animation.markers
        guard let near = markers.indices.min(by: { abs(window.x(Double(markers[$0].frame)) - x) < abs(window.x(Double(markers[$1].frame)) - x) }),
              abs(window.x(Double(markers[near].frame)) - x) < 18 else { return nil }
        return near
    }

    /// The channels a row's keys stand for when they are not all there are:
    /// a click there takes those alone (`actkeys_mselect_single`).
    /// `state` is what is listed, `all` how many channels there are without
    /// the search.
    private static func channels(of row: AnimationEditorRow, in state: AnimationEditorState, all: Int) -> [String]? {
        var under = row.curves.map(\.key)
        if case .summary = row { under = state.curves.map(\.key) }
        return under.count == all ? nil : under
    }

    /// What is under a touch: a key or a handle of a channel, or the frame of
    /// a column and the channels it is of.
    private func hit(_ p: CGPoint, in state: AnimationEditorState,
                     rows: [AnimationEditorRow]) -> (Hit?, Column?) {
        let reach: CGFloat = 20
        if kind == .graph {
            var best: (Hit, CGFloat)?
            func consider(_ candidate: Hit, _ at: CGPoint, bias: CGFloat) {
                let d = hypot(at.x - p.x, at.y - p.y) + bias
                if d < reach, d < (best?.1 ?? .infinity) { best = (candidate, d) }
            }
            let bezier = menus?.codes.interpolation["BEZIER"] ?? 2
            for curve in state.curves where !curve.hide && !curve.lock {
                for (i, key) in curve.keys.enumerated() {
                    consider(Hit(curve: curve.key, index: i, part: 0), point(key.frame, key.value * curve.scale), bias: 0)
                    // The handles Blender draws: a Bézier segment's ends.
                    guard !selectedHandlesOnly || key.anySelected else { continue }
                    let before = i > 0 ? curve.keys[i - 1].interpolation : key.interpolation
                    if before == bezier {
                        consider(Hit(curve: curve.key, index: i, part: 1), point(key.left.x, key.left.y * curve.scale), bias: -2)
                    }
                    if key.interpolation == bezier {
                        consider(Hit(curve: curve.key, index: i, part: 2), point(key.right.x, key.right.y * curve.scale), bias: -2)
                    }
                }
            }
            return (best?.0, nil)
        }
        let index = Int(floor((p.y - Self.scrubHeight + held(rows.count).scroll) / rowHeight))
        guard rows.indices.contains(index) else { return (nil, nil) }
        let all = (self.state ?? state).curves.count
        switch rows[index] {
        case .curve(let curve, _):
            let near = curve.keys.enumerated().min { abs(window.x($0.1.frame) - p.x) < abs(window.x($1.1.frame) - p.x) }
            if let near, abs(window.x(near.1.frame) - p.x) < 16 {
                return (Hit(curve: curve.key, index: near.0, part: 0), nil)
            }
        case .summary, .block, .action, .group, .folder:
            var curves = rows[index].curves
            if case .summary = rows[index] { curves = state.curves }
            return (nil, column(near: p.x, in: curves).map {
                Column(frame: $0, channels: Self.channels(of: rows[index], in: state, all: all))
            })
        }
        return (nil, nil)
    }

    private func column(near x: CGFloat, in curves: [AnimationEditorState.Curve]) -> Double? {
        let frames = curves.flatMap { $0.keys.map(\.frame) }
        guard let near = frames.min(by: { abs(window.x($0) - x) < abs(window.x($1) - x) }),
              abs(window.x(near) - x) < 16 else { return nil }
        return near
    }

    private func drag(_ state: AnimationEditorState, rows: [AnimationEditorRow]) -> some SwiftUI.Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if gesture == nil {
                    keyboard.take()
                    if value.startLocation.y < Self.scrubHeight {
                        gesture = .scrub
                    } else if markerStrip > 0, value.startLocation.y > size.height - markerStrip,
                              let index = marker(near: value.startLocation.x) {
                        gesture = .marker(index: index, frames: 0)
                    } else {
                        let (key, column) = hit(value.startLocation, in: state, rows: rows)
                        if kind == .dopeSheet, key != nil || column != nil {
                            gesture = .pressed(hit: key, column: column, from: held(rows.count))
                        } else if let key {
                            gesture = .keys(hit: key, frames: 0, value: 0)
                        } else {
                            gesture = .pan(from: held(rows.count))
                        }
                    }
                }
                let dx = Double(value.translation.width), dy = Double(value.translation.height)
                if case .pressed(let hit, let column, let from) = gesture, hypot(dx, dy) > 6 {
                    if abs(dy) > abs(dx) {
                        gesture = .pan(from: from)
                    } else if let hit {
                        gesture = .keys(hit: hit, frames: 0, value: 0)
                    } else if let column {
                        gesture = .column(frame: column.frame, channels: column.channels, frames: 0)
                    }
                }
                switch gesture {
                case .scrub:
                    driver.scrub(to: Int(window.frame(atX: Double(value.location.x)).rounded()))
                case .pan(let from):
                    var next = from
                    next.frame0 = from.frame0 - dx / from.perFrame
                    if kind == .graph {
                        next.centre = from.centre + dy / from.perUnit
                    } else {
                        next.scroll = min(max(from.scroll - dy, 0), most(rows.count))
                    }
                    window = next
                case .keys(let hit, _, _):
                    let frames = dx / window.perFrame
                    gesture = kind == .graph
                        ? .keys(hit: hit, frames: frames, value: -dy / window.perUnit)
                        : .keys(hit: hit, frames: frames.rounded(), value: 0)
                case .column(let frame, let channels, _):
                    gesture = .column(frame: frame, channels: channels, frames: (dx / window.perFrame).rounded())
                case .marker(let index, _):
                    gesture = .marker(index: index, frames: Int((dx / window.perFrame).rounded()))
                case .pressed, nil:
                    break
                }
            }
            .onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height) > 6
                let ended = gesture
                gesture = nil
                switch ended {
                case .scrub, nil:
                    break
                case .pressed(let hit, let column, _):
                    if let hit {
                        send(AnimationEditorsBpy.clickKey(hit.curve, index: hit.index, part: 0, extend: extend, kind: kind))
                    } else if let column {
                        send(AnimationEditorsBpy.clickColumn(frame: column.frame, extend: extend, channels: column.channels))
                    }
                case .pan:
                    if moved {
                        tick &+= 1
                    } else if state.hasSelection {
                        send(AnimationEditorsBpy.clickNothing(kind: kind))
                    }
                case .keys(let hit, let frames, let value):
                    if !moved {
                        send(AnimationEditorsBpy.clickKey(hit.curve, index: hit.index, part: hit.part, extend: extend,
                                                         kind: kind))
                    } else if duplicating {
                        duplicating = false
                        send(AnimationEditorsBpy.duplicateMove(frames: frames, value: value, kind: kind))
                    } else if frames != 0 || value != 0 {
                        send(AnimationEditorsBpy.drag(hit.curve, index: hit.index, part: hit.part, frames: frames,
                                                     value: value, kind: kind))
                    }
                case .marker(let index, let frames):
                    // A tap selects it (Shift adds); a drag takes it along,
                    // selected first, with the others selected.
                    guard let controller, scene.animation.markers.indices.contains(index) else { break }
                    if scene.animation.lockMarkers {
                        session.note("Markers are locked")
                    } else if !moved {
                        _ = controller.editor.selectMarker(index: index, extend: extend)
                    } else if frames != 0 {
                        if !scene.animation.markers[index].selected {
                            _ = controller.editor.selectMarker(index: index, extend: false)
                        }
                        _ = controller.editor.moveMarkers(by: frames, duplicate: false)
                    }
                    tick &+= 1
                case .column(let frame, let channels, let frames):
                    if duplicating {
                        duplicating = false
                        send(AnimationEditorsBpy.duplicateMove(frames: frames, value: 0, kind: kind))
                    } else if frames != 0 {
                        send(AnimationEditorsBpy.dragColumn(frame: frame, channels: channels, frames: frames))
                    }
                }
            }
    }

    /// A key pressed while the editor has the keyboard. With nothing selected
    /// Blender's side says so; none of them reaches the 3D View's object.
    private func key(_ token: String) {
        guard session.usesRealBlender, !session.isRunning, let state, !state.blocks.isEmpty else { return }
        switch token {
        case "all": send(AnimationEditorsBpy.selectAll("SELECT", kind: kind))
        case "none": send(AnimationEditorsBpy.selectAll("DESELECT", kind: kind))
        case "invert": send(AnimationEditorsBpy.selectAll("INVERT", kind: kind))
        case "delete": send(AnimationEditorsBpy.delete(kind: kind))
        case "duplicate": if state.hasSelection { duplicating = true }
        case "insert": send(AnimationEditorsBpy.insert("ALL", kind: kind))
        case "view.all": frame(state, selectedOnly: false)
        case "cancel": duplicating = false
        default: break
        }
    }

    private var pinch: some SwiftUI.Gesture {
        MagnificationGesture()
            .onChanged { scale in
                let from = pinchStart ?? window
                if pinchStart == nil { pinchStart = window }
                let factor = min(max(Double(scale), 0.05), 20)
                var next = from
                next.perFrame = min(max(from.perFrame * factor, 0.2), 200)
                // The frame in the middle stays in the middle.
                let middle = Double(size.width) / 2
                next.frame0 = from.frame(atX: middle) - middle / next.perFrame
                if kind == .graph { next.perUnit = min(max(from.perUnit * factor, 0.001), 100_000) }
                window = next
            }
            .onEnded { _ in
                pinchStart = nil
                tick &+= 1
            }
    }

    #if DEBUG
    /// `-curve-ops a,b,…`: the editors' tools through the commands they send,
    /// each followed by what the editor then reads. Tokens: `mode:graph` or
    /// `mode:dopesheet`, `key:<curve>;<key>[;<part>]`, `extend`, `column:<frame>`,
    /// `drag:<curve>;<key>;<part>;<frames>;<value>`, `move:<frames>;<value>`,
    /// `dup:<frames>;<value>`, `interp:<id>`, `handle:<id>`, `extrap:<id>`,
    /// `type:<id>`, `all`, `none`, `delete`, `hide:<curve>`, `lock:<curve>`,
    /// `frame`, `scrub:<frame>`, `row:<row>;<frame>` (a key of a row that
    /// stands for others), `channel:<curve>`, `fold:folder`, `eye:folder`.
    /// Curves are counted down the list from 0, a data-block's layers after
    /// its F-Curves.
    private func runDebugOps() async {
        guard let list = AnimationEditorsDebug.pending, state != nil else { return }
        AnimationEditorsDebug.pending = nil
        for token in list.split(separator: ",").map(String.init) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let state else { print("[bk-curves] \(token): nothing read"); continue }
            let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
            let a = parts.count > 1 ? parts[1].split(separator: ";").map(String.init) : []
            let curves = state.curves
            func curve(_ i: Int) -> String? { a.indices.contains(i) ? Int(a[i]).flatMap { curves.indices.contains($0) ? curves[$0].key : nil } : nil }
            func number(_ i: Int) -> Double { a.indices.contains(i) ? Double(a[i]) ?? 0 : 0 }
            switch parts[0] {
            case "mode": show(a.first == "graph" ? .graph : .dopeSheet)
            case "extend": extend.toggle()
            case "key": if let c = curve(0) { send(AnimationEditorsBpy.clickKey(c, index: Int(number(1)), part: Int(number(2)), extend: extend, kind: kind)) }
            case "column": send(AnimationEditorsBpy.clickColumn(frame: number(0), extend: extend))
            case "row":
                let listed = rows(shownState(state))
                if listed.indices.contains(Int(number(0))) {
                    send(AnimationEditorsBpy.clickColumn(frame: number(1), extend: extend,
                                                         channels: Self.channels(of: listed[Int(number(0))], in: shownState(state),
                                                                                 all: state.curves.count)))
                }
            case "dragcolumn": send(AnimationEditorsBpy.dragColumn(frame: number(0), channels: nil, frames: number(1)))
            case "press": key(a.first ?? "")
            case "channel": if let c = curve(0) { send(AnimationEditorsBpy.clickChannel(c, extend: extend)) }
            case "eye":
                if let b = state.blocks.first(where: { !$0.drawings.isEmpty }), let g = b.drawings.compactMap(\.folder).first {
                    send(AnimationEditorsBpy.setFolder(b.name, g.name, "hide", !g.hide))
                }
            case "drag": if let c = curve(0) { send(AnimationEditorsBpy.drag(c, index: Int(number(1)), part: Int(number(2)), frames: number(3), value: number(4), kind: kind)) }
            case "move": send(AnimationEditorsBpy.move(frames: number(0), value: number(1), kind: kind))
            case "dup": send(AnimationEditorsBpy.duplicateMove(frames: number(0), value: number(1), kind: kind))
            case "interp": send(AnimationEditorsBpy.interpolation(a.first ?? "", kind: kind))
            case "handle": send(AnimationEditorsBpy.handleType(a.first ?? "", kind: kind))
            case "extrap": send(AnimationEditorsBpy.extrapolation(a.first ?? "", kind: kind))
            case "type": send(AnimationEditorsBpy.keyframeType(a.first ?? ""))
            case "all": send(AnimationEditorsBpy.selectAll("SELECT", kind: kind))
            case "none": send(AnimationEditorsBpy.selectAll("DESELECT", kind: kind))
            case "delete": send(AnimationEditorsBpy.delete(kind: kind))
            case "deletechannels": send(AnimationEditorsBpy.deleteChannels())
            case "deletechannel": if let c = curve(0) { send(AnimationEditorsBpy.deleteChannel(c, group: a.count > 1)) }
            case "hide": if let c = curve(0), let now = curves.first(where: { $0.key == c }) { send(AnimationEditorsBpy.setChannel(c, "hide", !now.hide)) }
            case "lock": if let c = curve(0), let now = curves.first(where: { $0.key == c }) { send(AnimationEditorsBpy.setChannel(c, "lock", !now.lock)) }
            case "frame": frame(state, selectedOnly: false)
            case "scrub": driver.scrub(to: Int(number(0)))
            case "fold":
                switch a.first {
                case "summary": folds.summary.toggle()
                case "block": if let b = state.blocks.first { if folds.blocks.contains(b.id) { folds.blocks.remove(b.id) } else { folds.blocks.insert(b.id) } }
                case "action": if let b = state.blocks.first { if folds.actions.contains(b.id) { folds.actions.remove(b.id) } else { folds.actions.insert(b.id) } }
                case "group":
                    if let b = state.blocks.first, let g = b.groups.first, let c = b.curves.first(where: { $0.group == g.name }) {
                        send(AnimationEditorsBpy.setGroupExpanded(c.key, !(kind == .graph ? g.expanded_graph : g.expanded), kind: kind))
                    }
                case "folder":
                    if let b = state.blocks.first(where: { !$0.drawings.isEmpty }), let g = b.drawings.compactMap(\.folder).first {
                        send(AnimationEditorsBpy.setFolderExpanded(b.name, g.name, !g.expanded))
                    }
                case "all": fold(all: true)
                case "none": fold(all: false)
                default: break
                }
            case "filter": filter = a.first ?? ""
            case "block": send(AnimationEditorsBpy.clickBlock(a.first ?? "", extend: extend))
            case "group": if let c = curve(0) { send(AnimationEditorsBpy.clickGroup(c, extend: extend)) }
            case "marker": if let controller { _ = controller.editor.selectMarker(index: Int(number(0)), extend: extend) }
            case "markermove":
                if let controller {
                    _ = controller.editor.selectMarker(index: Int(number(0)), extend: false)
                    _ = controller.editor.moveMarkers(by: Int(number(1)), duplicate: false)
                }
            case "addmarker": controller?.perform(.markerAdd)
            default: print("[bk-curves] \(token): unknown")
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
            read()
            if let now = self.state {
                let text = now.curves.enumerated().map { i, c in
                    "\(i)\(c.select ? "*" : "")\(c.active ? "+" : "")\(c.hide ? "h" : "")\(c.lock ? "l" : "") \(Self.name(c)): "
                        + c.keys.map { String(format: "%g=%.3g%@", $0.frame, $0.value, $0.selection == 0 ? "" : "s\($0.selection)") }.joined(separator: " ")
                }
                print("[bk-curves] \(token) [\(kind.rawValue), frame \(scene.frameCurrent), sampled \(now.sampled)]: "
                      + text.joined(separator: " | "))
                let listed = rows(shownState(now)).map { row -> String in
                    switch row {
                    case .summary(let open): return "Summary\(open ? "v" : ">")"
                    case .block(let b, let open, let d, _): return "\(d).\(b.name)\(open ? "v" : ">")\(b.select ? "*" : "")"
                    case .action(let b, let open, let d): return "\(d).\(b.action)\(open ? "v" : ">")"
                    case .group(_, let g, let open, let d, _): return "\(d).\(g.name)\(open ? "v" : ">")\(g.select ? "*" : "")"
                    case .folder(_, let g, let open, let d, _): return "\(d).[\(g.name)]\(open ? "v" : ">")\(g.hide ? "h" : "")"
                    case .curve(let c, let d): return "\(d).\(Self.name(c))"
                    }
                }
                let marks = scene.animation.markers.map { "\($0.name)@\($0.frame)\($0.selected ? "*" : "")" }
                print("[bk-curves] \(token) rows: \(listed.joined(separator: ", ")); markers: \(marks.joined(separator: " "))")
            }
        }
        print("[bk-curves] done")
    }
    #endif
}

#if DEBUG
enum AnimationEditorsDebug {
    nonisolated(unsafe) static var pending: String? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-curve-ops"), a.indices.contains(i + 1) else { return nil }
        return a[i + 1]
    }()

    /// `-anim-editor graph` or `-anim-editor dopesheet`: open on launch.
    static var launchKind: AnimationEditorKind? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-anim-editor"), a.indices.contains(i + 1) else { return nil }
        return a[i + 1] == "graph" ? .graph : .dopeSheet
    }
}
#endif

private extension SceneAnimation {
    /// Why the editors list nothing.
    var onlySelectedKeysHint: String {
        onlySelectedKeys ? String(localized: "No animated object is selected")
                         : String(localized: "Nothing in the scene has keyframes")
    }
}

/// The keys drawn: Blender's grid, the scrubbing strip, then the Dope
/// Sheet's rows of keys or the Graph Editor's curves, keys and handles, and
/// the markers' strip along the bottom.
struct AnimationEditorCanvas {
    struct Moved: Equatable {
        var curve: String?
        var index: Int
        var part: Int
        var frames: Double
        var value: Double
        var column: Double?
        /// The channels a column's keys are of; nil, every one.
        var channels: [String]?
        /// What is selected goes along with what was grabbed.
        var withSelection = false
    }

    struct MarkerMove: Equatable {
        var index: Int
        var frames: Int
    }

    var state: AnimationEditorState
    var rows: [AnimationEditorRow]
    var kind: AnimationEditorKind
    var window: AnimationEditorWindow
    var moved: Moved?
    var frameCurrent: Int
    var start: Int
    var end: Int
    var fps: Double
    var handleCodes: [String: Int]
    /// `Keyframe.interpolation`'s number for BEZIER.
    var bezier: Int = 2
    var selectedHandlesOnly = false
    var markers: [TimelineMarker] = []
    var markerMove: MarkerMove?

    private var scrub: CGFloat { AnimationEditorsView.scrubHeight }
    private var strip: CGFloat { markers.isEmpty ? 0 : AnimationEditorsView.markerHeight }

    func draw(in c: inout GraphicsContext, size: CGSize) {
        let full = CGRect(origin: .zero, size: size)
        c.fill(Path(full), with: .color(TimelineColours.back))
        let body = CGRect(x: 0, y: scrub, width: size.width, height: max(size.height - scrub - strip, 0))

        if kind == .dopeSheet { drawRowBands(&c, body) }

        // Frame lines, as the scrubbing strip numbers them.
        let step = AnimationEditorWindow.step(perUnit: window.perFrame, minimum: 64)
        let first = (window.frame0 / step).rounded(.down) * step
        var lines: [Double] = []
        var f = first
        while window.x(f) < size.width + 1 {
            lines.append(f)
            f += step
        }
        for f in lines {
            let x = window.x(f).rounded()
            c.fill(Path(CGRect(x: x - 0.5, y: scrub, width: 1, height: body.height)), with: .color(TimelineColours.grid))
        }
        if kind == .graph { drawValueGrid(&c, body) }

        // ANIM_draw_framerange.
        let xs = window.x(Double(start)), xe = window.x(Double(end))
        c.fill(Path(CGRect(x: 0, y: scrub, width: max(xs, 0), height: body.height)), with: .color(TimelineColours.outsideRange))
        c.fill(Path(CGRect(x: xe, y: scrub, width: max(size.width - xe, 0), height: body.height)),
               with: .color(TimelineColours.outsideRange))

        var clipped = c
        clipped.clip(to: Path(body))
        if kind == .graph { drawCurves(&clipped, body) } else { drawKeys(&clipped, body) }

        if strip > 0 { drawMarkers(&c, size: size, body: body) }

        // The scrubbing strip, its numbers and the playhead (time_scrub_ui.cc).
        c.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: scrub)), with: .color(TimelineColours.scrubBack))
        for f in lines {
            c.draw(Text(verbatim: Self.number(f)).font(.system(size: 10)).foregroundColor(TimelineColours.scrubText),
                   at: CGPoint(x: window.x(f), y: scrub / 2))
        }
        let px = window.x(Double(frameCurrent)).rounded()
        c.fill(Path(CGRect(x: px - 1, y: 0, width: 2, height: size.height)), with: .color(TimelineColours.playhead))
        let label = Text(verbatim: "\(frameCurrent)").font(.system(size: 11, weight: .semibold))
            .foregroundColor(TimelineColours.playheadText)
        let width = max(c.resolve(label).measure(in: CGSize(width: 200, height: 40)).width + 10, 24)
        c.fill(Path(roundedRect: CGRect(x: px - width / 2, y: 2, width: width, height: scrub - 4), cornerRadius: 4),
               with: .color(TimelineColours.playhead))
        c.draw(label, at: CGPoint(x: px, y: scrub / 2))
    }

    static func number(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%g", v)
    }

    // MARK: markers

    /// The markers' strip (anim_markers.cc): a dashed line up the editor, a
    /// triangle and the name on the strip.
    private func drawMarkers(_ c: inout GraphicsContext, size: CGSize, body: CGRect) {
        let top = size.height - strip
        c.fill(Path(CGRect(x: 0, y: top, width: size.width, height: strip)), with: .color(Color(hex: 0x1C1C1C)))
        for (i, marker) in markers.enumerated() {
            let carried = markerMove.map { $0.index == i || marker.selected } ?? false
            let frame = marker.frame + (carried ? (markerMove?.frames ?? 0) : 0)
            let x = window.x(Double(frame)).rounded()
            guard x > -120, x < size.width + 12 else { continue }
            let colour = TimelineColours.marker(selected: marker.selected)
            var line = Path()
            line.move(to: CGPoint(x: x, y: body.minY))
            line.addLine(to: CGPoint(x: x, y: top + 5))
            c.stroke(line, with: .color(colour), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var tri = Path()
            tri.move(to: CGPoint(x: x, y: top + 5))
            tri.addLine(to: CGPoint(x: x + 5.5, y: top + 14))
            tri.addLine(to: CGPoint(x: x - 5.5, y: top + 14))
            tri.closeSubpath()
            if marker.selected { c.fill(tri, with: .color(colour)) } else { c.stroke(tri, with: .color(colour), lineWidth: 1.2) }
            let name = marker.shownName
            if !name.isEmpty {
                c.draw(Text(verbatim: name).font(.system(size: 10)).foregroundColor(colour),
                       at: CGPoint(x: x + 9, y: top + strip / 2 - 1), anchor: .leading)
            }
        }
    }

    // MARK: the Dope Sheet

    private func rowY(_ index: Int) -> CGFloat {
        scrub + CGFloat(index) * AnimationEditorRow.height - CGFloat(window.scroll)
    }

    private func drawRowBands(_ c: inout GraphicsContext, _ body: CGRect) {
        var clipped = c
        clipped.clip(to: Path(body))
        for (i, row) in rows.enumerated() {
            let band = CGRect(x: 0, y: rowY(i), width: body.width, height: AnimationEditorRow.height - 1)
            guard band.maxY > body.minY, band.minY < body.maxY else { continue }
            // What Blender 5.2.1 paints behind each kind of row's keys.
            let shade: Color
            switch row {
            case .summary: shade = Color(hex: 0x3B2B2B)
            case .block(let block, _, let depth, _):
                shade = Color(hex: depth > 0 ? 0x1E2D3E : block.select ? 0x293744 : 0x26313C)
            case .action: shade = Color(hex: 0x1E2D3E)
            case .group(_, let group, _, _, _): shade = Color(hex: group.select ? 0x34422F : 0x2C362A)
            case .folder(_, let folder, _, _, _): shade = Color(hex: folder.select ? 0x34422F : 0x2C362A)
            case .curve(let curve, _): shade = Color.white.opacity(curve.select ? 0.06 : 0.025)
            }
            clipped.fill(Path(band), with: .color(shade))
        }
    }

    /// How a key's handles show in the Dope Sheet, least to most free
    /// (`eKeyframeHandleDrawOpts`): a column takes the freest of its keys.
    enum HandleShape: Int, Comparable {
        case autoClamped = 1, auto, vector, aligned, free
        static func < (a: HandleShape, b: HandleShape) -> Bool { a.rawValue < b.rawValue }
    }

    /// `bezt_handle_type` (keyframes_keylist.cc). A drawing, which has no
    /// handles (-1), is a diamond.
    private func shape(_ key: AnimationEditorState.Key) -> HandleShape {
        guard key.leftType >= 0 else { return .free }
        func name(_ code: Int) -> String { handleCodes.first { $0.value == code }?.key ?? "AUTO_CLAMPED" }
        let l = name(key.leftType), r = name(key.rightType)
        if l == "AUTO_CLAMPED" && r == "AUTO_CLAMPED" { return .autoClamped }
        let automatic: Set<String> = ["AUTO", "AUTO_CLAMPED"]
        if automatic.contains(l) && automatic.contains(r) { return .auto }
        if l == "VECTOR" && r == "VECTOR" { return .vector }
        if l == "FREE" || r == "FREE" { return .free }
        return .aligned
    }

    private struct Mark {
        var frame: Double
        var selected: Bool
        var type: KeyframeType
        var shape: HandleShape
        /// A drawing, shown held until the next key of the row.
        var held = false
    }

    /// One row's keys as columns: selected if any key on the frame is.
    private func merged(_ curves: [AnimationEditorState.Curve]) -> [Mark] {
        var byFrame: [Double: Mark] = [:]
        for curve in curves {
            for (index, key) in curve.keys.enumerated() {
                let frame = shifted(key, in: curve, index: index).0
                if var known = byFrame[frame] {
                    known.selected = known.selected || key.selected
                    if key.keyType == .keyframe { known.type = .keyframe }
                    known.shape = max(known.shape, shape(key))
                    byFrame[frame] = known
                } else {
                    byFrame[frame] = Mark(frame: frame, selected: key.selected, type: key.keyType, shape: shape(key),
                                          held: curve.layer)
                }
            }
        }
        return byFrame.values.sorted { $0.frame < $1.frame }
    }

    /// Where a key is while a drag carries the selection.
    private func shifted(_ key: AnimationEditorState.Key, in curve: AnimationEditorState.Curve,
                         index: Int) -> (Double, Double) {
        // Blender's operators pass over a locked channel.
        guard let moved, !curve.held else { return (key.frame, key.value) }
        let grabbed: Bool
        if let column = moved.column {
            grabbed = abs(key.frame - column) < 0.5 && moved.channels?.contains(curve.key) != false
        } else {
            grabbed = moved.curve == curve.key && moved.index == index
        }
        let carried = grabbed || (moved.withSelection && key.selected)
        return carried ? (key.frame + moved.frames, key.value) : (key.frame, key.value)
    }

    /// The stretches a row holds still over: both ends keyed on every curve
    /// of the row, with the same value (`ActKeyBlockInfo`'s static hold).
    private func holds(_ curves: [AnimationEditorState.Curve]) -> [(Double, Double, Bool)] {
        guard moved == nil, let first = curves.first, curves.count <= 64,
              !curves.contains(where: \.layer) else { return [] }
        var found: [(Double, Double, Bool)] = []
        for (a, b) in zip(first.keys, first.keys.dropFirst()) {
            var still = true, selected = true
            for curve in curves {
                guard let i = curve.keys.firstIndex(where: { abs($0.frame - a.frame) < 1e-4 }),
                      curve.keys.indices.contains(i + 1), abs(curve.keys[i + 1].frame - b.frame) < 1e-4,
                      abs(curve.keys[i + 1].value - curve.keys[i].value) < 1e-5 else { still = false; break }
                selected = selected && curve.keys[i].selected && curve.keys[i + 1].selected
            }
            if still { found.append((a.frame, b.frame, selected)) }
        }
        return found
    }

    /// One key as `draw_keyframe_shape` draws it: a circle for automatic
    /// handles (a dot in it unless clamped), a square for vector ones, a
    /// diamond for free ones, and a diamond with its sides cut for aligned.
    private func keyPath(_ shape: HandleShape, x: CGFloat, y: CGFloat, r: CGFloat) -> Path {
        switch shape {
        case .autoClamped, .auto:
            let q = r * 0.86
            return Path(ellipseIn: CGRect(x: x - q, y: y - q, width: q * 2, height: q * 2))
        case .vector:
            let q = r * 0.78
            return Path(CGRect(x: x - q, y: y - q, width: q * 2, height: q * 2))
        case .aligned:
            let cut = r * 0.62
            var path = Path()
            path.move(to: CGPoint(x: x, y: y - r))
            path.addLine(to: CGPoint(x: x + cut, y: y - (r - cut)))
            path.addLine(to: CGPoint(x: x + cut, y: y + (r - cut)))
            path.addLine(to: CGPoint(x: x, y: y + r))
            path.addLine(to: CGPoint(x: x - cut, y: y + (r - cut)))
            path.addLine(to: CGPoint(x: x - cut, y: y - (r - cut)))
            path.closeSubpath()
            return path
        case .free:
            var path = Path()
            path.move(to: CGPoint(x: x, y: y - r))
            path.addLine(to: CGPoint(x: x + r, y: y))
            path.addLine(to: CGPoint(x: x, y: y + r))
            path.addLine(to: CGPoint(x: x - r, y: y))
            path.closeSubpath()
            return path
        }
    }

    private func drawKeys(_ c: inout GraphicsContext, _ body: CGRect) {
        for (i, row) in rows.enumerated() {
            let y = rowY(i) + AnimationEditorRow.height / 2
            guard y > body.minY - 12, y < body.maxY + 12 else { continue }
            let curves: [AnimationEditorState.Curve]
            if case .summary = row { curves = state.curves } else { curves = row.curves }
            let keys: [Mark]
            if case .curve(let curve, _) = row {
                keys = curve.keys.enumerated().map { index, key in
                    Mark(frame: shifted(key, in: curve, index: index).0, selected: key.selected, type: key.keyType,
                         shape: shape(key), held: curve.layer)
                }
            } else {
                keys = merged(curves)
            }
            drawHeldDrawings(&c, body, keys, y: y)
            for (from, to, selected) in holds(curves) {
                let a = window.x(from), b = window.x(to)
                guard b > 0, a < body.width else { continue }
                c.fill(Path(CGRect(x: a, y: y - 2.5, width: b - a, height: 5)),
                       with: .color(selected ? TimelineColours.keySelected.opacity(0.35) : Color.white.opacity(0.16)))
            }
            for pass in [false, true] {
                for key in keys where key.selected == pass {
                    let r: CGFloat = 5.5 * key.type.size
                    let x = window.x(key.frame)
                    guard x > -r, x < body.width + r else { continue }
                    let path = keyPath(key.shape, x: x, y: y, r: r)
                    c.fill(path, with: .color(TimelineColours.key(key.type, selected: key.selected)))
                    c.stroke(path, with: .color(TimelineColours.keyBorder), lineWidth: 1)
                    if key.shape == .auto {
                        c.fill(Path(ellipseIn: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4)),
                               with: .color(TimelineColours.keyBorder))
                    }
                }
            }
        }
    }

    /// A drawing stays until the next one: a bar from its key to just short of
    /// the next, rounded at the end (`draw_keylist_block_gpencil`).
    private func drawHeldDrawings(_ c: inout GraphicsContext, _ body: CGRect, _ keys: [Mark], y: CGFloat) {
        let keys = keys.sorted { $0.frame < $1.frame }
        for (key, next) in zip(keys, keys.dropFirst()) where key.held {
            // `screenspace_margin`, by the size the next key is drawn at.
            let a = window.x(key.frame), b = max(window.x(next.frame) - 8 * next.type.size, a)
            guard b > a, b > 0, a < body.width else { continue }
            let bar = CGRect(x: a, y: y - 3.4, width: b - a, height: 6.8)
            c.fill(Path(roundedRect: bar, cornerRadii: RectangleCornerRadii(bottomTrailing: 3.4, topTrailing: 3.4)),
                   with: .color(key.selected ? TimelineColours.keySelected.opacity(0.35) : Color.white.opacity(0.16)))
        }
    }

    // MARK: the Graph Editor

    /// A point of a curve: frames across, the curve's shown value up.
    private func point(_ frame: Double, _ value: Double, _ body: CGRect) -> CGPoint {
        CGPoint(x: window.x(frame), y: Double(body.minY) + window.y(value, height: Double(body.height)))
    }

    private func drawValueGrid(_ c: inout GraphicsContext, _ body: CGRect) {
        let step = AnimationEditorWindow.step(perUnit: window.perUnit, minimum: 44)
        let top = window.value(atY: 0, height: Double(body.height))
        let bottom = window.value(atY: Double(body.height), height: Double(body.height))
        var v = (bottom / step).rounded(.down) * step
        var guardCount = 0
        while v <= top, guardCount < 200 {
            let y = (Double(body.minY) + window.y(v, height: Double(body.height))).rounded()
            if y > Double(body.minY) + 2 {
                c.fill(Path(CGRect(x: 0, y: y - 0.5, width: body.width, height: 1)),
                       with: .color(abs(v) < step / 1000 ? Color.black.opacity(0.6) : TimelineColours.grid))
                c.draw(Text(verbatim: String(format: "%g", (v / step).rounded() * step)).font(.system(size: 10))
                    .foregroundColor(BTheme.text.opacity(0.85)), at: CGPoint(x: 8, y: y), anchor: .leading)
            }
            v += step
            guardCount += 1
        }
    }

    /// `graph_editor.handle_*` and `handle_sel_*` of the default theme.
    private func handleColour(_ type: Int, selected: Bool) -> Color {
        let name = handleCodes.first { $0.value == type }?.key ?? "FREE"
        switch name {
        case "AUTO": return Color(hex: selected ? 0xF0FF40 : 0x909000)
        case "VECTOR": return Color(hex: selected ? 0x40C030 : 0x409030)
        case "ALIGNED": return Color(hex: selected ? 0xF090A0 : 0x803060)
        case "AUTO_CLAMPED": return Color(hex: selected ? 0xF0AF90 : 0x994030)
        default: return Color(hex: selected ? 0x606060 : 0x000000)
        }
    }

    private func drawCurves(_ c: inout GraphicsContext, _ body: CGRect) {
        let shown = state.curves.filter { !$0.hide }
        // The curves, unselected under selected.
        if let first = state.first, let last = state.last, state.sampled > 1 {
            let stride = (last - first) / Double(state.sampled - 1)
            for pass in [false, true] {
                for curve in shown where curve.select == pass {
                    guard let samples = curve.samples, samples.count > 1 else { continue }
                    var path = Path()
                    for (i, value) in samples.enumerated() {
                        let p = point(first + stride * Double(i), value * curve.scale, body)
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    let colour = AnimationEditorsView.colour(curve).opacity(curve.mute ? 0.3 : (curve.select ? 1 : 0.75))
                    c.stroke(path, with: .color(colour), lineWidth: curve.select ? 2 : 1.25)
                }
            }
        }
        // The handles of every Bézier segment (`draw_fcurve_handles`) — or of
        // the selected keys alone — then every key over them.
        let orange = Color(hex: 0xFF8500)
        for curve in shown {
            for (i, key) in curve.keys.enumerated() where !selectedHandlesOnly || key.anySelected {
                let centre = moved(key, curve, i, part: 0, body)
                let before = i > 0 ? curve.keys[i - 1].interpolation : key.interpolation
                for (part, handle, type, drawn) in [(1, key.left, key.leftType, before == bezier),
                                                    (2, key.right, key.rightType, key.interpolation == bezier)] where drawn {
                    let selected = key.selection & (part == 1 ? 2 : 4) != 0
                    let end = moved(key, curve, i, part: part, body, at: handle)
                    var line = Path()
                    line.move(to: centre)
                    line.addLine(to: end)
                    c.stroke(line, with: .color(handleColour(type, selected: selected)), lineWidth: 1.25)
                    let dot = Path(ellipseIn: CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7))
                    c.fill(dot, with: .color(TimelineColours.back))
                    c.stroke(dot, with: .color(selected ? orange : Color.white), lineWidth: 1.5)
                }
            }
            for (i, key) in curve.keys.enumerated() {
                let p = moved(key, curve, i, part: 0, body)
                guard p.x > -6, p.x < body.width + 6 else { continue }
                let dot = Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7))
                // `graph_editor.vertex` and `vertex_select` as 5.2.1 draws them.
                c.fill(dot, with: .color(key.selected ? orange : Color.white))
                c.stroke(dot, with: .color(Color.black.opacity(0.7)), lineWidth: 0.75)
            }
        }
    }

    /// A key's or a handle's place on screen, with the drag in progress: a
    /// selected key takes its handles along; a handle dragged goes alone.
    private func moved(_ key: AnimationEditorState.Key, _ curve: AnimationEditorState.Curve, _ index: Int, part: Int,
                       _ body: CGRect, at handle: CGPoint? = nil) -> CGPoint {
        let scale = curve.scale
        let base = handle.map { ($0.x, $0.y * scale) } ?? (key.frame, key.value * scale)
        guard let moved, moved.column == nil else { return point(base.0, base.1, body) }
        let grabbed = moved.curve == curve.key && moved.index == index
        let carried: Bool
        if curve.held {
            carried = false
        } else if !moved.withSelection {
            // Not selected yet, or a handle of a selected key: it goes alone.
            carried = grabbed && (moved.part == 0 || part == moved.part)
        } else if moved.part == 0 {
            let whole = key.selected || grabbed
            carried = whole || (part == 1 && key.selection & 2 != 0) || (part == 2 && key.selection & 4 != 0)
        } else {
            carried = (part == 0 && key.selected) || (part == 1 && key.selection & 2 != 0)
                || (part == 2 && key.selection & 4 != 0) || (part != 0 && key.selected)
        }
        return carried ? point(base.0 + moved.frames, base.1 + moved.value, body) : point(base.0, base.1, body)
    }
}
