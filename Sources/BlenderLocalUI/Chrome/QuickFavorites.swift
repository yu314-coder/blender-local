import SwiftUI

/// One row of Blender's Quick Favorites (Q): a command of the 3D View's
/// keymap, by its title, or an operator, by its `bpy.ops` path. A row can
/// carry a key of its own — Blender's Assign Shortcut.
struct QuickFavorite: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case command, operation }
    var kind: Kind
    /// A command's title in the keymap ("Subdivide"), an operator's name.
    var title: String
    /// `mesh.subdivide`, for an operator.
    var path: String?
    /// "shift+ctrl+k": the modifiers in Blender's order, then the key.
    var shortcut: String?

    var id: String { kind.rawValue + ":" + (path ?? title) }
}

/// The Quick Favorites, kept between launches. Blender keeps them with the
/// preferences too (`UserDef.user_menus`), not with the file.
@MainActor @Observable final class QuickFavorites {
    static let shared = QuickFavorites()
    static let key = "bl_quick_favorites"

    private(set) var items: [QuickFavorite] = []

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([QuickFavorite].self, from: data) {
            items = saved
        }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: Self.key)
    }

    func contains(_ item: QuickFavorite) -> Bool { items.contains { $0.id == item.id } }

    func add(_ item: QuickFavorite) {
        guard !contains(item) else { return }
        items.append(item)
        save()
    }

    func remove(_ item: QuickFavorite) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// Gives the row the key, taking it from any other row that had it.
    func assign(_ shortcut: String?, to item: QuickFavorite) {
        for i in items.indices {
            if items[i].id == item.id {
                items[i].shortcut = shortcut
            } else if let shortcut, items[i].shortcut == shortcut {
                items[i].shortcut = nil
            }
        }
        save()
    }

    /// The keys the rows carry, for the 3D View's key commands.
    var chords: [String] { items.compactMap(\.shortcut) }

    func item(for chord: String) -> QuickFavorite? {
        items.first { $0.shortcut == chord }
    }

    /// "shift+ctrl+k" as Blender writes a key: "Shift Ctrl K".
    static func label(_ chord: String) -> String {
        chord.split(separator: "+").map { part -> String in
            switch part {
            case "cmd": return "⌘"
            case "ctrl": return "Ctrl"
            case "shift": return "Shift"
            case "alt": return "Alt"
            case "accent_grave": return "`"
            case "period": return "."
            case "comma": return ","
            case "slash": return "/"
            case "minus": return "-"
            case "equal": return "="
            default:
                // "numpad_1" is Blender's "Numpad 1"; "space", "home", "f3".
                let words = part.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }
                return words.joined(separator: " ")
            }
        }.joined(separator: " ")
    }

    /// A chord from its parts, in Blender's order; nil unless the key is one
    /// letter or digit.
    static func chord(shift: Bool, ctrl: Bool, alt: Bool, cmd: Bool, key: String) -> String? {
        let key = key.trimmingCharacters(in: .whitespaces).lowercased()
        guard key.count == 1, let c = key.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(c), c.isASCII else { return nil }
        var parts: [String] = []
        if shift { parts.append("shift") }
        if ctrl { parts.append("ctrl") }
        if alt { parts.append("alt") }
        if cmd { parts.append("cmd") }
        return (parts + [key]).joined(separator: "+")
    }
}

/// Blender's Quick Favorites, as a sheet: the rows run with a tap; Edit
/// removes, reorders and gives a row a key; the lists under it add a command
/// of the 3D View or any operator.
struct QuickFavoritesPanel: View {
    /// The 3D View's commands that mean something now: title and Blender's key.
    var commands: [(title: String, chord: String)]
    var catalogue: OperatorCatalogue
    var bridge: BpyBridge?
    /// What a key does in the 3D View now, to say what a new one replaces.
    var meaning: (String) -> String?
    var run: (QuickFavorite) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var favorites = QuickFavorites.shared
    @State private var editing = false
    @State private var text = ""
    @State private var assigning: QuickFavorite?

    private var matchingCommands: [(title: String, chord: String)] {
        let seen = Set(favorites.items.filter { $0.kind == .command }.map(\.title))
        var titles = Set<String>()
        return commands.filter {
            !seen.contains($0.title) && titles.insert($0.title).inserted
                && (text.isEmpty || $0.title.localizedCaseInsensitiveContains(text))
        }
    }

    private var matchingOperators: [OperatorCatalogue.Entry] {
        guard !text.isEmpty else { return [] }
        let seen = Set(favorites.items.compactMap(\.path))
        return catalogue.search(text, limit: 30).filter { !seen.contains($0.path) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if favorites.items.isEmpty {
                        Text("No menu items found. Add a command or an operator from the lists below.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(favorites.items) { item in
                        Button {
                            if editing { assigning = item } else { dismiss(); run(item) }
                        } label: {
                            HStack {
                                Text(Translation.iface(item.title))
                                Spacer()
                                if let shortcut = item.shortcut {
                                    Text(QuickFavorites.label(shortcut)).foregroundStyle(.secondary)
                                } else if editing {
                                    Text("Assign Shortcut").foregroundStyle(.secondary)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    .onDelete { offsets in offsets.map { favorites.items[$0] }.forEach(favorites.remove) }
                    .onMove { favorites.move(from: $0, to: $1) }
                }
                Section("Add to Quick Favorites") {
                    TextField("Search", text: $text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    ForEach(matchingCommands, id: \.title) { command in
                        Button {
                            favorites.add(QuickFavorite(kind: .command, title: command.title))
                        } label: {
                            HStack {
                                Image(systemName: "plus.circle")
                                Text(Translation.iface(command.title))
                                Spacer()
                                Text(QuickFavorites.label(command.chord)).foregroundStyle(.secondary)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    ForEach(matchingOperators) { entry in
                        Button {
                            favorites.add(QuickFavorite(kind: .operation, title: entry.label, path: entry.path))
                        } label: {
                            HStack {
                                Image(systemName: "plus.circle")
                                Text(entry.label)
                                Spacer()
                                Text(entry.path).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
            }
            .environment(\.editMode, .constant(editing ? .active : .inactive))
            .navigationTitle("Quick Favorites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(editing ? "Done" : "Edit") { editing.toggle() }
                }
            }
            .sheet(item: $assigning) { item in
                AssignShortcutSheet(item: item, meaning: meaning)
            }
            .onAppear { if let bridge { catalogue.load(using: bridge) } }
        }
    }
}

/// Blender's Assign Shortcut for a Quick Favorites row: the modifiers and one
/// letter or digit. The key works in the 3D View with a keyboard attached.
private struct AssignShortcutSheet: View {
    let item: QuickFavorite
    var meaning: (String) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var shift = false
    @State private var ctrl = false
    @State private var alt = false
    @State private var cmd = false
    @State private var key = ""

    private var chord: String? {
        QuickFavorites.chord(shift: shift, ctrl: ctrl, alt: alt, cmd: cmd, key: key)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Shift", isOn: $shift)
                    Toggle("Ctrl", isOn: $ctrl)
                    Toggle("Alt", isOn: $alt)
                    Toggle("⌘", isOn: $cmd)
                    TextField("Key", text: $key)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } footer: {
                    if let chord {
                        if let other = QuickFavorites.shared.item(for: chord), other.id != item.id {
                            Text(verbatim: "\(QuickFavorites.label(chord)): \(other.title)")
                        } else if let taken = meaning(chord) {
                            Text(verbatim: "\(QuickFavorites.label(chord)): \(Translation.iface(taken))")
                        }
                    } else {
                        Text("One letter or digit, with any of the keys above.")
                    }
                }
                if item.shortcut != nil {
                    Section {
                        Button("Remove Shortcut", role: .destructive) {
                            QuickFavorites.shared.assign(nil, to: item)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("Assign Shortcut")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        QuickFavorites.shared.assign(chord, to: item)
                        dismiss()
                    }
                    .disabled(chord == nil)
                }
            }
            .onAppear {
                guard let parts = item.shortcut?.split(separator: "+").map(String.init), let last = parts.last else { return }
                shift = parts.contains("shift"); ctrl = parts.contains("ctrl")
                alt = parts.contains("alt"); cmd = parts.contains("cmd")
                key = last
            }
        }
        .presentationDetents([.medium])
    }
}
