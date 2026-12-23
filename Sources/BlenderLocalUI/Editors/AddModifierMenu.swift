import SwiftUI

/// Properties ▸ Modifiers ▸ Add Modifier: Blender's menu for the object's type
/// (`ModifierCatalog`), each category with the ones inside it, and its Search.
///
/// Every add is priced by the vertex budget first (`Bpy.addModifierRow`). A
/// node group the budget cannot count yet is greyed with the reason under its
/// name; tapped in Search, it says in the banner what does the same meanwhile.
struct AddModifierMenu: View {
    var session: BpySession
    var bridge: BpyBridge?
    var object: BKObject

    /// The file's own modifier node groups, which Blender lists under
    /// Unassigned.
    @State private var own: [String] = []
    @State private var searching = false
    @State private var searched = ""

    var body: some View {
        let type = object.blenderType
        let categories = ModifierCatalog.menu(for: type)
        let catalogs = categories.filter(\.isCatalog)
        Menu {
            Button { searching = true } label: { Label("Search...", systemImage: "magnifyingglass") }
            Divider()
            ForEach(categories.filter { !$0.isCatalog }, id: \.name) { AddModifierCategory(category: $0, button: button) }
            if !catalogs.isEmpty {
                Divider()
                ForEach(catalogs, id: \.name) { AddModifierCategory(category: $0, button: button) }
            }
            if let nodes = ModifierCatalog.geometryNodes(on: type) {
                if !own.isEmpty {
                    Divider()
                    Menu(ModifierCatalog.unassigned) {
                        Section(ModifierCatalog.nonAssets) {
                            ForEach(own, id: \.self) { button(ModifierCatalog.ownRow($0)) }
                        }
                    }
                }
                Divider()
                button(nodes)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "wrench.and.screwdriver").font(.system(size: 11))
                Text("Add Modifier").font(BTheme.Font.ui(12))
                Spacer()
            }
            .foregroundStyle(BTheme.text)
            .padding(.horizontal, 9)
            .frame(height: BTheme.Metric.rowHeight)
            .frame(maxWidth: .infinity)
            .background(BTheme.widget)
            .clipShape(RoundedRectangle(cornerRadius: BTheme.Metric.corner))
        }
        .background(KeyedRefresh(key: { refreshKey }, refresh: { readOwn() }))
        .sheet(isPresented: $searching) {
            AddModifierSearch(rows: ModifierCatalog.listed(for: object.blenderType, own: own), text: searched,
                              reason: reason, cancel: { searching = false }) { row in
                searching = false
                add(row)
            }
        }
        #if DEBUG
        // `-add-modifier-search <text>`: Search open with the text typed, once
        // the tab is drawn, to be photographed.
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            guard let i = arguments.firstIndex(of: "-add-modifier-search"), i + 1 < arguments.count else { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            searched = arguments[i + 1]
            searching = true
        }
        #endif
    }

    private struct RefreshKey: Equatable { var revision: Int, running: Bool }

    private var refreshKey: RefreshKey { RefreshKey(revision: session.backendRevision, running: session.isRunning) }

    private func readOwn() {
        guard session.usesRealBlender, let bridge, !session.isRunning,
              let text = bridge.capture(Bpy.ownModifierGroups), let names = ModifierCatalog.ownNames(text),
              names != own else { return }
        own = names
    }

    /// Why a row is greyed: the budget cannot count it, or the simulator's
    /// stand-in does not model it.
    private func reason(_ row: ModifierCatalog.Row) -> String? {
        if !session.usesRealBlender, !row.simulatorCanAdd { return "Not in the simulator" }
        return ModifierCatalog.greyed(row, on: object.blenderType)
    }

    @ViewBuilder private func button(_ row: ModifierCatalog.Row) -> some View {
        let reason = reason(row)
        Button { add(row) } label: {
            if let kind = row.kind {
                Label(row.label, systemImage: kind.icon)
            } else {
                AddModifierName(row: row)
            }
            // One line: the menu does not grow a row for a second.
            if let reason { Text(reason) }
        }
        .disabled(reason != nil)
    }

    private func add(_ row: ModifierCatalog.Row) {
        bridge?.run(Bpy.addModifierRow(row, on: object.mesh), undo: UndoStep.addModifier)
    }
}

/// A row's name: Blender's in the app's language, a group of the file's as its
/// owner wrote it.
private struct AddModifierName: View {
    let row: ModifierCatalog.Row

    var body: some View {
        if row.own { Text(verbatim: row.label) } else { Text(row.label) }
    }
}

/// One category's menu: Blender's rows, its asset catalog's behind a line, and
/// the catalogs inside that.
private struct AddModifierCategory<Row: View>: View {
    let category: ModifierCatalog.Category
    let button: (ModifierCatalog.Row) -> Row

    var body: some View {
        Menu(category.name) {
            ForEach(category.rows, id: \.self) { button($0) }
            if !category.rows.isEmpty, !category.groups.isEmpty { Divider() }
            ForEach(category.groups, id: \.self) { button($0) }
            ForEach(category.children, id: \.name) { AddModifierCategory(category: $0, button: button) }
        }
    }
}

/// Add Modifier's Search (`wm.search_single_menu`): every row with the menus it
/// is in, narrowed as it is typed.
private struct AddModifierSearch: View {
    let rows: [ModifierCatalog.Found]
    @State var text: String
    let reason: (ModifierCatalog.Row) -> String?
    let cancel: () -> Void
    let pick: (ModifierCatalog.Row) -> Void

    var body: some View {
        NavigationStack {
            List(ModifierCatalog.search(text, in: rows, translated: Translation.iface), id: \.self) { found in
                let reason = reason(found.row)
                Button { pick(found.row) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        AddModifierName(row: found.row).foregroundStyle(reason == nil ? BTheme.text : BTheme.textDim)
                        if !found.path.isEmpty {
                            Text(verbatim: found.path.map(Translation.iface).joined(separator: " ▸ "))
                                .font(.caption).foregroundStyle(BTheme.textDim)
                        }
                        if let reason { Text(reason).font(.caption).foregroundStyle(BTheme.textDim) }
                    }
                }
            }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search")
            .navigationTitle("Add Modifier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        }
    }
}
