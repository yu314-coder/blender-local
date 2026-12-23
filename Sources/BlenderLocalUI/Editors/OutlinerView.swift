import SwiftUI

/// Blender's Outliner: the scene tree, with the restriction columns down its
/// right edge.
///
/// Blender shows more than a list of names. Each object expands to the data it
/// owns — its mesh, its modifier stack, its material — and each row carries the
/// toggles that decide whether it is visible, renderable and selectable. Those
/// columns are the reason the Outliner is worth opening at all, so they are
/// here rather than only the names.
struct OutlinerView: View {
    var scene: BKScene
    var session: BpySession
    var bridge: BpyBridge?

    @State private var expanded: Set<UUID> = []
    @State private var search = ""
    @State private var display: DisplayMode = .viewLayer
    @State private var renaming: UUID?
    @State private var draftName = ""
    /// Collections folded by their triangle, by uid. Blender's start open.
    /// Folded collection rows and the one being renamed, by the instance's
    /// key (`CollectionTree.Entry.id`): a collection linked into two parents
    /// is two rows, each folded and renamed by itself.
    @State private var collapsed: Set<String> = []
    @State private var renamingCollection: String?
    @State private var draftCollectionName = ""
    @FocusState private var collectionNameFocused: Bool

    /// What is being dragged, from the moment its row lifts, and the row it
    /// is over: an object's or a collection's.
    @State private var dragged: OutlinerDrag?
    @State private var over: String?

    /// Blender's Display Mode dropdown. Only the two that mean something for a
    /// scene this size are live.
    enum DisplayMode: String, CaseIterable, Identifiable {
        // Blender's display modes, by their names in 5.2.1
        // (`SpaceOutliner.display_mode`): Scenes, and Unused Data — which
        // was Orphan Data before 4.2.
        case viewLayer = "View Layer"
        case scene = "Scenes"
        case blenderFile = "Blender File"
        case orphanData = "Unused Data"

        var id: String { rawValue }
        var isImplemented: Bool { self == .viewLayer || self == .scene }
        var icon: String {
            switch self {
            case .viewLayer:   return "square.3.layers.3d"
            case .scene:       return "photo"
            case .blenderFile: return "doc"
            case .orphanData:  return "trash"
            }
        }
    }

    /// The tree Blender's View Layer shows: the Scene Collection, its
    /// collections as Blender holds them (`BKScene.collections`, read back
    /// every pass), each object under every collection it is in, and with
    /// Object Children on each child under its parent (`outlinerTree`). It
    /// used to be one hard-coded row called "Collection" over every object,
    /// whatever collections the scene had. Children stay listed under a
    /// parent whose data is folded, where Blender hides them: here the
    /// object's triangle folds its own data, and a hierarchy that vanished
    /// behind it would read as objects that had gone.
    private var rows: [OutlinerTreeRow] { scene.outlinerTree(matching: search, collapsed: collapsed) }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchRow
            tree
        }
        .background(BTheme.outliner)
        #if DEBUG
        .task(id: bridge == nil) { await dropIfRequested() }
        #endif
    }

    private var header: some View {
        BHeader(background: BTheme.headerOutliner) {
            Menu {
                ForEach(DisplayMode.allCases) { m in
                    Button {
                        if m.isImplemented { display = m }
                    } label: {
                        Label(m.rawValue, systemImage: display == m ? "checkmark" : m.icon)
                    }
                    .disabled(!m.isImplemented)
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: display.icon).font(.system(size: 13))
                    Image(systemName: "chevron.down").font(.system(size: 9))
                }
                .foregroundStyle(BTheme.textDim)
                .frame(minWidth: 40, minHeight: 34)
                .contentShape(Rectangle())
            }
            Text(display == .scene ? "Scene" : (scene.collections?.viewLayer ?? "View Layer"))
                .font(BTheme.Font.ui(12)).foregroundStyle(BTheme.text)
            Spacer()
            Text("\(scene.objects.count)")
                .font(BTheme.Font.mono(10)).foregroundStyle(BTheme.textDim)
            // Blender's header button: a new collection inside the one
            // that is active (the Outliner's `collection_new`, nested).
            if let tree = scene.collections, let parent = tree.active ?? tree.sceneCollection {
                Button {
                    bridge?.run(CollectionsBpy.new(inside: parent.uid))
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 14)).foregroundStyle(BTheme.textDim)
                        .frame(width: 40, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .help("New Collection")
                .accessibilityLabel("New Collection")
                .disabled(session.isRunning)
            }
        }
    }

    private var searchRow: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12)).foregroundStyle(BTheme.textDim)
            TextField("Search", text: $search)
                .textFieldStyle(.plain)
                .font(BTheme.Font.ui(Touch.text))
                .foregroundStyle(BTheme.text)
                .autocorrectionDisabled()
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14)).foregroundStyle(BTheme.textDim)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(BTheme.field.opacity(0.5))
    }

    private var tree: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let rows = rows
                ForEach(rows) { row in
                    switch row.item {
                    case .collection(let entry):
                        collectionRow(entry, excluded: row.excluded, hasChildren: row.hasChildren)
                            .modifier(OutlinerDragging(drag: entry.isSceneCollection ? nil
                                                           : .collection(entry.uid, from: entry.parent),
                                                       key: row.id, dragged: $dragged, over: $over,
                                                       takes: { takes($0, collection: entry) },
                                                       drop: { drop($0, collection: entry) }))
                    case .object(let obj):
                        objectRow(obj, depth: row.depth, excluded: row.excluded)
                            .modifier(OutlinerDragging(drag: dragging(obj, from: row.collection),
                                                       key: row.id, dragged: $dragged, over: $over,
                                                       takes: { takes($0, object: obj) },
                                                       drop: { drop($0, object: obj) }))
                        if expanded.contains(obj.id) {
                            if obj.overlayDisplay == nil {
                                childRows(of: obj, depth: row.depth)
                            } else {
                                OutlinerObjectData(object: obj)
                                    .padding(.leading, CGFloat(row.depth) * Self.indent)
                            }
                        }
                    }
                }

                if rows.isEmpty && !search.isEmpty {
                    Text("No match for “\(search)”")
                        .font(BTheme.Font.ui(Touch.text)).foregroundStyle(BTheme.textDim)
                        .padding(.vertical, 10)
                }
            }
        }
    }

    /// How far in each level of the parent tree sits.
    static let indent: CGFloat = 18

    /// Sizes a finger can use (2026-11-03, the user on an iPad: the side
    /// panels were hard to use). Blender's rows are 20 pixels for a mouse;
    /// these were 20 points, with toggles 18 points wide and icons of 8 to
    /// 10. Rows are now 40 points, each toggle and triangle a 36-point
    /// column the full height of its row, and the text 13 points.
    enum Touch {
        static let row: CGFloat = 40
        static let text: CGFloat = 13
        static let icon: CGFloat = 14
        static let toggle: CGFloat = 36
        static let triangle: CGFloat = 30
    }

    // MARK: dragging

    /// The row's object, or every selected one when it is among them, as
    /// Blender's Outliner drags them.
    private func dragging(_ obj: BKObject, from collection: Int) -> OutlinerDrag {
        let together = scene.selection.contains(obj.id) ? scene.objects.filter { scene.selection.contains($0.id) } : [obj]
        return .objects(together.map(\.name), from: together.map { $0.id == obj.id ? collection : 0 })
    }

    private func takes(_ drag: OutlinerDrag, collection entry: CollectionTree.Entry) -> Bool {
        guard bridge != nil, !session.isRunning, scene.collections != nil else { return false }
        if case .collection(let uid, let parent) = drag { return uid != entry.uid && parent != entry.uid && !entry.path.contains(uid) }
        return true
    }

    private func takes(_ drag: OutlinerDrag, object: BKObject) -> Bool {
        guard bridge != nil, !session.isRunning, case .objects(let names, _) = drag else { return false }
        return !names.contains(object.name)
    }

    /// Onto a collection: moved into it. Onto an object: its children.
    private func drop(_ drag: OutlinerDrag, collection entry: CollectionTree.Entry) {
        switch drag {
        case .objects(let names, let sources): bridge?.run(CollectionsBpy.drop(names, from: sources, into: entry.uid))
        case .collection(let uid, let parent): bridge?.run(CollectionsBpy.drop(collection: uid, from: parent, into: entry.uid))
        }
        collapsed.remove(entry.id)
    }

    private func drop(_ drag: OutlinerDrag, object: BKObject) {
        guard case .objects(let names, _) = drag else { return }
        bridge?.run(CollectionsBpy.drop(names, onto: object.name))
    }

    #if DEBUG
    /// `-outliner-drop "Cube>@Collection 2;Light>Cube;@A>@B"`: those drops,
    /// through what a finger's drop calls; `@` names a collection.
    private func dropIfRequested() async {
        let args = ProcessInfo.processInfo.arguments
        guard bridge != nil, let i = args.firstIndex(of: "-outliner-drop"), i + 1 < args.count else { return }
        try? await Task.sleep(nanoseconds: 9_000_000_000)
        for step in args[i + 1].split(separator: ";").map(String.init) {
            let ends = step.split(separator: ">").map(String.init)
            func entry(_ s: String) -> CollectionTree.Entry? { scene.collections?.entries.first { "@" + $0.name == s } }
            var drag: OutlinerDrag?
            if let e = entry(ends[0]) { drag = .collection(e.uid, from: e.parent) }
            else if let o = scene.objects.first(where: { $0.name == ends[0] }) { drag = dragging(o, from: 0) }
            var taken = false
            if let drag {
                if let e = entry(ends[1]) { taken = takes(drag, collection: e); if taken { drop(drag, collection: e) } }
                else if let o = scene.objects.first(where: { $0.name == ends[1] }) { taken = takes(drag, object: o); if taken { drop(drag, object: o) } }
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            print("[bk] outliner-drop \(step): taken \(taken); "
                  + (scene.collections?.entries.map { "\($0.depth):\($0.name)\($0.objects)" }.joined(separator: " ") ?? "-")
                  + " parents \(scene.objects.map { "\($0.name)<\($0.parentName ?? "-")" })")
            fflush(stdout)
        }
    }
    #endif

    // MARK: collections

    /// A collection's row, as Blender's Outliner draws one: the triangle, the
    /// Exclude from View Layer checkbox, the icon (highlighted for the active
    /// collection), the name, and the restriction columns. A tap makes it
    /// Blender's active collection, where new objects go; a double-tap
    /// renames it; a long press has New Collection, Delete and Delete
    /// Hierarchy. Every one writes through the bridge and the row shows what
    /// the next pass reads back.
    @ViewBuilder
    private func collectionRow(_ entry: CollectionTree.Entry, excluded: Bool, hasChildren: Bool) -> some View {
        let tree = scene.collections ?? CollectionTree(viewLayer: "", entries: [entry])
        HStack(spacing: 2) {
            Button {
                if collapsed.contains(entry.id) { collapsed.remove(entry.id) }
                else { collapsed.insert(entry.id) }
            } label: {
                Image(systemName: collapsed.contains(entry.id) ? "chevron.right" : "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(BTheme.textDim.opacity(hasChildren ? 1 : 0.3))
                    .frame(width: Touch.triangle, height: Touch.row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel(collapsed.contains(entry.id) ? "Expand" : "Collapse")

            if !entry.isSceneCollection {
                // The checkbox: Exclude from View Layer, ticked when included.
                Button {
                    bridge?.run(CollectionsBpy.set(.exclude, of: entry, in: tree, on: entry.excluded))
                } label: {
                    Image(systemName: entry.excluded ? "square" : "checkmark.square.fill")
                        .font(.system(size: Touch.icon))
                        .foregroundStyle(entry.excluded ? BTheme.textDim : BTheme.text)
                        .frame(width: Touch.toggle, height: Touch.row)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .help(CollectionsBpy.Toggle.exclude.label)
                .accessibilityLabel(CollectionsBpy.Toggle.exclude.label)
                .accessibilityValue(entry.excluded ? "On" : "Off")
            }

            Image(systemName: entry.isSceneCollection ? "photo" : "square.stack.3d.up")
                .font(.system(size: Touch.icon))
                .foregroundStyle(entry.active ? BTheme.active : BTheme.textDim)
                .frame(width: 22)

            if renamingCollection == entry.id {
                TextField("", text: $draftCollectionName)
                    .textFieldStyle(.plain)
                    .font(BTheme.Font.ui(Touch.text))
                    .foregroundStyle(BTheme.text)
                    .autocorrectionDisabled()
                    .focused($collectionNameFocused)
                    .onAppear { collectionNameFocused = true }
                    .onSubmit { commitCollectionRename(entry) }
                    // Ended by a tap elsewhere too, as Blender's field is.
                    .onChange(of: collectionNameFocused) { _, now in
                        if !now, renamingCollection == entry.id { commitCollectionRename(entry) }
                    }
            } else {
                Text(verbatim: Translation.dataName(entry.name))
                    .font(BTheme.Font.ui(Touch.text))
                    .foregroundStyle(excluded || entry.hidden ? BTheme.textDim : BTheme.text)
                    .lineLimit(1)
                    .accessibilityLabel(entry.active ? "\(entry.name), active collection" : entry.name)
                    .onTapGesture(count: 2) {
                        guard !entry.isSceneCollection else { return }
                        renamingCollection = entry.id
                        draftCollectionName = entry.name
                    }
            }
            Spacer(minLength: 4)
            if !entry.isSceneCollection {
                collectionColumns(entry, in: tree)
            }
        }
        .padding(.leading, 4 + CGFloat(entry.depth) * Self.indent)
        .frame(height: Touch.row)
        .background(entry.active ? BTheme.select.opacity(0.18) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            guard renamingCollection != entry.id, !entry.active, !excluded else { return }
            bridge?.run(CollectionsBpy.setActive(entry, in: tree))
        }
        .contextMenu {
            Button("New Collection", systemImage: "folder.badge.plus") {
                bridge?.run(CollectionsBpy.new(inside: entry.uid))
            }
            if !entry.isSceneCollection {
                Divider()
                Button("Delete", role: .destructive) {
                    bridge?.run(CollectionsBpy.delete(entry.uid, hierarchy: false))
                }
                Button("Delete Hierarchy", role: .destructive) {
                    bridge?.run(CollectionsBpy.delete(entry.uid, hierarchy: true))
                }
            }
        }
    }

    /// A collection's restriction columns, as Blender's Outliner can show
    /// them: the eye (the view layer's Hide in Viewport), the arrow (Disable
    /// Selection) and the camera (Disable in Renders). The monitor, Disable
    /// in Viewports, shows only when it is set, as for objects.
    private func collectionColumns(_ entry: CollectionTree.Entry, in tree: CollectionTree) -> some View {
        HStack(spacing: 0) {
            if entry.disabled {
                Image(systemName: "display.trianglebadge.exclamationmark")
                    .font(.system(size: Touch.icon)).foregroundStyle(BTheme.active)
                    .frame(width: Touch.toggle, height: Touch.row)
                    .help("Disable in Viewports")
                    .accessibilityLabel("Disable in Viewports")
                    .accessibilityValue("On")
            }
            columnButton(entry.hidden ? "eye.slash" : "eye", on: entry.hidden,
                         label: CollectionsBpy.Toggle.hide.label) {
                bridge?.run(CollectionsBpy.set(.hide, of: entry, in: tree, on: entry.hidden))
            }
            columnButton(entry.selectable ? "cursorarrow" : "cursorarrow.slash", on: !entry.selectable,
                         label: CollectionsBpy.Toggle.selectable.label) {
                bridge?.run(CollectionsBpy.set(.selectable, of: entry, in: tree, on: !entry.selectable))
            }
            columnButton(entry.renders ? "camera" : "camera.fill", on: !entry.renders,
                         label: CollectionsBpy.Toggle.render.label) {
                bridge?.run(CollectionsBpy.set(.render, of: entry, in: tree, on: !entry.renders))
            }
        }
        .padding(.trailing, 6)
    }

    /// One restriction toggle. `on` is the property's own state (hidden,
    /// selection disabled, render disabled), which Blender's tooltip names.
    private func columnButton(_ icon: String, on: Bool, label: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: Touch.icon))
                .foregroundStyle(on ? BTheme.active : BTheme.textDim.opacity(0.8))
                .frame(width: Touch.toggle, height: Touch.row)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(on ? "On" : "Off")
        .disabled(session.isRunning)
    }

    private func commitCollectionRename(_ entry: CollectionTree.Entry) {
        let wanted = draftCollectionName.trimmingCharacters(in: .whitespaces)
        renamingCollection = nil
        guard !wanted.isEmpty, wanted != entry.name else { return }
        bridge?.run(CollectionsBpy.rename(entry.uid, from: entry.name, to: wanted))
    }

    // MARK: objects

    @ViewBuilder
    private func objectRow(_ obj: BKObject, depth: Int = 0, excluded: Bool = false) -> some View {
        HStack(spacing: 0) {
            // A child's guide back to its parent, as Blender's Outliner draws
            // one down the left of every nested row.
            if depth > 0 {
                Rectangle()
                    .fill(BTheme.textDim.opacity(0.35))
                    .frame(width: 1, height: Touch.row)
                    .padding(.leading, 14 + CGFloat(depth - 1) * Self.indent)
                    .padding(.trailing, Self.indent - 7)
                    .accessibilityHidden(true)
            }
            // The disclosure triangle, as Blender draws it.
            Button {
                if expanded.contains(obj.id) { expanded.remove(obj.id) }
                else { expanded.insert(obj.id) }
            } label: {
                Image(systemName: expanded.contains(obj.id) ? "chevron.down" : "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(BTheme.textDim)
                    .frame(width: Touch.triangle, height: Touch.row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
                .hoverEffect(.highlight)
            .padding(.leading, depth > 0 ? 0 : 8)

            Image(systemName: obj.outlinerIcon)
                .font(.system(size: Touch.icon))
                .foregroundStyle(obj.id == scene.activeID ? BTheme.active : BTheme.textDim)
                .frame(width: 22)

            if renaming == obj.id {
                TextField("", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(BTheme.Font.ui(Touch.text))
                    .foregroundStyle(BTheme.text)
                    .autocorrectionDisabled()
                    .onSubmit { commitRename(obj) }
            } else {
                // Dimmed when the viewport does not draw it, for whatever
                // reason — Blender greys the row the same way — except Local
                // View's, which Blender's Outliner does not show; and in an
                // excluded collection, where the object is not in the view
                // layer at all. Outside Local View and hidden with H (or
                // disabled) as well, it is dimmed for that: it read
                // `MESH|hidden|notlocal|layerhidden` and was drawn ungreyed.
                let dimmed = !obj.visible
                    && (!obj.outsideLocalView || obj.hiddenInViewLayer || obj.disabledInViewports)
                Text(verbatim: obj.name)
                    .font(BTheme.Font.ui(Touch.text))
                    .foregroundStyle(scene.selection.contains(obj.id) ? BTheme.title
                                     : excluded ? BTheme.textDim.opacity(0.6)
                                     : dimmed ? BTheme.textDim : BTheme.text)
                    .lineLimit(1)
                    .accessibilityLabel(obj.parentName.map { "\(obj.name), child of \($0)" } ?? obj.name)
                    // Blender renames from the Outliner with a double-click.
                    .onTapGesture(count: 2) {
                        renaming = obj.id
                        draftName = obj.name
                    }
            }

            Spacer(minLength: 4)
            restrictionColumns(obj)
        }
        .frame(height: Touch.row)
        .background(scene.selection.contains(obj.id)
                    ? BTheme.select.opacity(0.35) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture {
            guard renaming != obj.id else { return }
            // Selection only: no reason to read every mesh back for a click.
            bridge?.select(Bpy.select(obj.name))
        }
        .contextMenu { objectMenu(obj) }
    }

    /// Blender's Outliner menu for an object (`OUTLINER_MT_object`), on a
    /// long press or a right-click: Delete and Delete Hierarchy, the three
    /// select rows, and Rename, which Blender does with a double-click or F2
    /// (`outliner.item_rename`, "Rename"). Delete was in no menu before: the
    /// row had none, so an object could be deleted only from the 3D View.
    /// Deleting acts on objects, so it waits for Object Mode, as Blender's
    /// Outliner refuses to delete the object being edited.
    @ViewBuilder
    private func objectMenu(_ obj: BKObject) -> some View {
        let busy = session.isRunning
        let objectMode = scene.mode == .object
        let hasChildren = scene.objects.contains { $0.parentName == obj.name }
        Button("Delete", systemImage: "xmark", role: .destructive) {
            bridge?.run(OutlinerBpy.delete(obj.name, hierarchy: false))
        }
        .disabled(busy || !objectMode)
        Button("Delete Hierarchy", role: .destructive) {
            bridge?.run(OutlinerBpy.delete(obj.name, hierarchy: true))
        }
        .disabled(busy || !objectMode || !hasChildren)
        Divider()
        Button("Select", systemImage: "cursorarrow") {
            bridge?.select(OutlinerBpy.select(obj.name, hierarchy: false))
        }
        .disabled(busy || !objectMode)
        Button("Select Hierarchy") {
            bridge?.select(OutlinerBpy.select(obj.name, hierarchy: true))
        }
        .disabled(busy || !objectMode || !hasChildren)
        Button("Deselect") {
            bridge?.select(OutlinerBpy.deselect(obj.name))
        }
        .disabled(busy || !objectMode || !scene.selection.contains(obj.id))
        Divider()
        Button("Rename", systemImage: "pencil") {
            renaming = obj.id
            draftName = obj.name
        }
        .disabled(busy)
    }

    /// Blender's restriction columns: the eye (hide in viewport) and the camera
    /// (disable in render), with the monitor (disable in viewports) shown only
    /// for an object that has it set — Blender's Outliner hides that column by
    /// default, and here it is the way back for such an object, which Show
    /// Hidden Objects leaves off.
    ///
    /// The eye is the view layer's flag, `hide_get()`, the one H and Alt+H
    /// change. It used to show whether the object was drawn and write
    /// `hide_viewport`, so an object hidden with H showed a closed eye whose
    /// tap set a flag that was already off, and stayed hidden.
    private func restrictionColumns(_ obj: BKObject) -> some View {
        HStack(spacing: 0) {
            if obj.disabledInViewports {
                // The monitor: `hide_viewport`, whose name — "Disable in
                // Viewports" — is what Blender's tooltip and its step say,
                // turned on or off.
                Button {
                    bridge?.run(Bpy.setDisabledInViewports(obj.name, false), undo: "Disable in Viewports")
                } label: {
                    Image(systemName: "display.trianglebadge.exclamationmark")
                        .font(.system(size: Touch.icon))
                        .foregroundStyle(BTheme.active)
                        .frame(width: Touch.toggle, height: Touch.row)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .help("Disable in Viewports")
                .accessibilityLabel("Disable in Viewports")
                .accessibilityValue("On")
            }
            // The eye: the view layer's `hide_viewport`, "Hide in Viewport".
            Button {
                bridge?.run(Bpy.setHidden(obj.name, !obj.hiddenInViewLayer), undo: "Hide in Viewport")
            } label: {
                Image(systemName: obj.hiddenInViewLayer ? "eye.slash" : "eye")
                    .font(.system(size: Touch.icon))
                    .foregroundStyle(obj.hiddenInViewLayer ? BTheme.active : BTheme.textDim)
                    .frame(width: Touch.toggle, height: Touch.row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
                .hoverEffect(.highlight)
            .help("Hide in Viewport")
            .accessibilityLabel("Hide in Viewport")
            .accessibilityValue(obj.hiddenInViewLayer ? "On" : "Off")

            // The camera: `hide_render`, "Disable in Renders".
            Button {
                bridge?.run(Bpy.setHideRender(obj.name, !obj.hideRender), undo: "Disable in Renders")
            } label: {
                Image(systemName: obj.hideRender ? "camera.fill" : "camera")
                    .font(.system(size: Touch.icon))
                    .foregroundStyle(obj.hideRender ? BTheme.active : BTheme.textDim.opacity(0.7))
                    .frame(width: Touch.toggle, height: Touch.row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
                .hoverEffect(.highlight)
            .help("Disable in Renders")
            .accessibilityLabel("Disable in Renders")
            .accessibilityValue(obj.hideRender ? "On" : "Off")
        }
        .padding(.trailing, 6)
    }

    /// What an object owns, which is what Blender nests beneath it.
    @ViewBuilder
    private func childRows(of obj: BKObject, depth level: Int = 0) -> some View {
        let inset = CGFloat(level) * Self.indent
        Group {
            dataRows(of: obj)
        }
        .padding(.leading, inset)
    }

    @ViewBuilder
    private func dataRows(of obj: BKObject) -> some View {
        let strands = OutlinerStrandData(obj)
        row(icon: strands?.icon ?? "triangle", name: strands?.name ?? "\(obj.name) Mesh", depth: 2, selected: false, id: nil) {}
        // A hidden object keeps the mesh it was last drawn with, and nothing
        // it changes to while hidden reaches the app: its counts could be
        // ones Blender no longer holds.
        Text(obj.visible ? strands?.counts ?? "\(obj.mesh.vertices.count) verts · \(obj.mesh.indices.count / 3) tris"
                         : "hidden · not mirrored until shown")
            .font(BTheme.Font.mono(11))
            .foregroundStyle(BTheme.textDim.opacity(0.7))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 68)
            .frame(height: 24)

        // By name, as Blender's Outliner lists them: a Geometry Nodes
        // modifier's kind says nothing, and "Smooth by Angle" does.
        ForEach(obj.modifiers) { mod in
            row(icon: "wrench.and.screwdriver", name: mod.name,
                depth: 2, selected: false, id: nil) {}
        }
        ForEach(Array((strands?.materials ?? [obj.material.name]).enumerated()), id: \.offset) { _, name in
            row(icon: "circle.fill", name: name, depth: 2, selected: false, id: nil) {}
        }
        if obj.mesh.hasUVs {
            // Blender's name for the map when the mirror carried one; the
            // simulator's projection has none and Blender's default stands in.
            row(icon: "grid", name: obj.mesh.uvMapName.isEmpty ? "UVMap" : obj.mesh.uvMapName,
                depth: 2, selected: false, id: nil) {}
        }
        if !obj.vertexColours.isEmpty {
            row(icon: "paintpalette", name: "Col", depth: 2, selected: false, id: nil) {}
        }
        if !obj.vertexWeights.isEmpty {
            row(icon: "scalemass", name: "Group", depth: 2, selected: false, id: nil) {}
        }
    }

    private func row(icon: String, name: String, depth: Int, selected: Bool,
                     id: UUID?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: Touch.icon - 2)).foregroundStyle(BTheme.textDim)
            Text(verbatim: Translation.dataName(name))
                .font(BTheme.Font.ui(Touch.text))
                .foregroundStyle(selected ? BTheme.title : BTheme.text)
                .lineLimit(1)
            Spacer()
        }
        .padding(.leading, CGFloat(depth) * 18 + 14)
        .frame(height: Touch.row - 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }

    private func commitRename(_ obj: BKObject) {
        let wanted = draftName.trimmingCharacters(in: .whitespaces)
        renaming = nil
        guard !wanted.isEmpty, wanted != obj.name else { return }
        // Blender's `.001` rule lives in the data layer, so the name that comes
        // back may not be the one asked for — which is why the rename goes
        // through bpy rather than being applied here and echoed.
        bridge?.run(Bpy.rename(obj.name, to: wanted), undo: "Rename")
    }
}

/// What the Outliner's rows are dragged as.
enum OutlinerDrag: Equatable {
    /// Objects by name, each with the collection it was dragged from.
    case objects([String], from: [Int])
    case collection(Int, from: Int)
}

/// A row that can be dragged and dropped on: held, it lifts; a row that would
/// take it lights up while it is over it.
private struct OutlinerDragging: ViewModifier {
    let drag: OutlinerDrag?
    let key: String
    @Binding var dragged: OutlinerDrag?
    @Binding var over: String?
    let takes: (OutlinerDrag) -> Bool
    let drop: (OutlinerDrag) -> Void

    func body(content: Content) -> some View {
        lifted(content)
            .overlay {
                if over == key {
                    RoundedRectangle(cornerRadius: 4).stroke(BTheme.select, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .onDrop(of: [.text], delegate: Drop(key: key, dragged: $dragged, over: $over, takes: takes, drop: drop))
    }

    @ViewBuilder private func lifted(_ content: Content) -> some View {
        if let drag {
            content.onDrag {
                dragged = drag
                return NSItemProvider(object: "" as NSString)
            }
        } else {
            content
        }
    }

    private struct Drop: DropDelegate {
        let key: String
        @Binding var dragged: OutlinerDrag?
        @Binding var over: String?
        let takes: (OutlinerDrag) -> Bool
        let drop: (OutlinerDrag) -> Void

        func validateDrop(info: DropInfo) -> Bool { dragged.map(takes) ?? false }
        func dropEntered(info: DropInfo) { if validateDrop(info: info) { over = key } }
        func dropExited(info: DropInfo) { if over == key { over = nil } }
        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
        }
        func performDrop(info: DropInfo) -> Bool {
            over = nil
            guard let drag = dragged, takes(drag) else { return false }
            dragged = nil
            drop(drag)
            return true
        }
    }
}
