import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Where what the user brings in is kept: folders in the app's own location
/// in Files (Blender Local ▸ HDRIs, Textures, Libraries), where a saved
/// scene finds its images and linked files again.
enum LibraryFiles {
    static let imageTypes: [UTType] = {
        var types: [UTType] = [.image]
        for ending in ["hdr", "exr"] {
            if let type = UTType(filenameExtension: ending) { types.append(type) }
        }
        return types + [.data]
    }()

    static let imageEndings: Set<String> = ["png", "jpg", "jpeg", "tif", "tiff", "tga", "bmp", "webp", "hdr", "exr"]

    static var documents: URL { SceneDocument.documentsURL }

    /// The folder the Asset Browser reads: every .blend in the app's
    /// location, the user's own saved scenes included.
    static var assetLibrary: URL { documents }

    static var previewCache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("asset-previews", isDirectory: true)
    }

    /// The real file behind a picked URL. A file picked from the app's own
    /// location in Files arrives as the File Provider's stand-in,
    /// `<storage>/<its path under Documents, base64>/<name>`, which may not
    /// hold the contents (Append answered "could not be read", build 26):
    /// the file itself, in Documents, is what is read. Any other URL is
    /// returned as it is.
    static func resolve(_ url: URL) -> URL {
        var text = url.deletingLastPathComponent().lastPathComponent
            .replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "-", with: "+")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text), let raw = String(data: data, encoding: .utf8),
              let real = AppGroup.url(forIdentifier: raw),
              real.lastPathComponent == url.lastPathComponent,
              FileManager.default.fileExists(atPath: real.path) else { return url }
        return real
    }

    /// Whether `url` is inside the app's location.
    static func isInLocation(_ url: URL) -> Bool {
        let home = documents.resolvingSymlinksInPath().standardizedFileURL.path
        return url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(home + "/")
    }

    /// What a picked file holds: the file itself for one from the app's own
    /// location (`resolve`), and through a file coordinator otherwise, so
    /// that iCloud or another app's File Provider fetches the contents first.
    /// Nil when it cannot be read.
    static func contents(of picked: URL) -> Data? {
        let url = resolve(picked)
        let access = picked.startAccessingSecurityScopedResource()
        defer { if access { picked.stopAccessingSecurityScopedResource() } }
        var data: Data?
        var failure: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { readable in
            data = try? Data(contentsOf: readable)
        }
        return data ?? (try? Data(contentsOf: url))
    }

    /// A copy of `url` at `target`, read through a file coordinator so that
    /// another app's File Provider hands over the contents first.
    static func copy(_ url: URL, to target: URL) -> Bool {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var done = false
        var failure: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &failure) { readable in
            done = (try? FileManager.default.copyItem(at: readable, to: target)) != nil
        }
        if !done { done = (try? FileManager.default.copyItem(at: url, to: target)) != nil }
        #if DEBUG
        if !done { print("[bk-library] copy of \(url.path) failed: \(failure?.localizedDescription ?? "copyItem")"); fflush(stdout) }
        #endif
        return done
    }

    /// `url` as a file in `folder` of the app's location: itself when it is
    /// already inside the location, else a copy (the one there is reused when
    /// it is the same size, and a different file of that name gets " 2").
    static func keep(_ picked: URL, in folder: String) -> URL? {
        let url = resolve(picked)
        if isInLocation(url) { return url }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let target = documents.appendingPathComponent(folder, isDirectory: true)
        guard (try? fm.createDirectory(at: target, withIntermediateDirectories: true)) != nil else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        let stem = url.deletingPathExtension().lastPathComponent, ending = url.pathExtension
        var copy = target.appendingPathComponent(url.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: copy.path) {
            let there = (try? copy.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
            if there == size { return copy }
            copy = target.appendingPathComponent("\(stem) \(n)" + (ending.isEmpty ? "" : "." + ending))
            n += 1
        }
        return Self.copy(url, to: copy) ? copy : nil
    }

    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    /// The last line a `capture` printed, as JSON.
    static func decode<T: Decodable>(_ type: T.Type, from text: String?) -> T? {
        guard let line = text?.split(separator: "\n").last, let data = line.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

/// File ▸ Append… or Link…, once the .blend is chosen.
struct LibraryChoice: Identifiable {
    let url: URL
    let link: Bool
    var id: String { url.path + (link ? "#link" : "#append") }
    var title: String { link ? "Link" : "Append" }
}

/// What Blender's file browser shows inside a .blend: its data-blocks by
/// kind, picked and then appended or linked (`wm.append`, `wm.link`).
struct AppendSheet: View {
    let choice: LibraryChoice
    var session: BpySession
    var bridge: BpyBridge?
    @Environment(\.dismiss) private var dismiss
    @State private var contents: [String: [String]]?
    @State private var picked: [String: Set<String>] = [:]
    @State private var problem: String?
    @State private var working = false

    /// Blender's file browser order.
    private static let kinds = ["Collection", "Object", "Material", "World", "NodeTree", "Action", "Mesh",
                                "Image", "Camera", "Light", "Curve", "Curves", "GreasePencil", "Armature", "Texture",
                                "Brush", "Text"]
    private var count: Int { picked.values.reduce(0) { $0 + $1.count } }

    var body: some View {
        NavigationStack {
            Group {
                if let contents {
                    if contents.isEmpty {
                        Text("\(choice.url.lastPathComponent) holds nothing to bring in.")
                            .foregroundStyle(.secondary).padding()
                    } else {
                        List {
                            ForEach(Self.kinds.filter { contents[$0] != nil }, id: \.self) { kind in
                                Section(kind) {
                                    ForEach(contents[kind] ?? [], id: \.self) { name in
                                        let on = picked[kind]?.contains(name) ?? false
                                        Button {
                                            if on { picked[kind]?.remove(name) } else { picked[kind, default: []].insert(name) }
                                        } label: {
                                            HStack {
                                                Text(verbatim: name).foregroundStyle(Color.primary)
                                                Spacer()
                                                if on { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                } else if let problem {
                    Text(problem).foregroundStyle(.secondary).padding()
                } else {
                    ProgressView("Reading \(choice.url.lastPathComponent)…")
                }
            }
            .navigationTitle(choice.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(choice.title) { run() }.disabled(count == 0 || working)
                }
            }
            .alert(choice.title, isPresented: Binding(get: { contents != nil && problem != nil },
                                                      set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(problem ?? "") }
        }
        .presentationBackground(BTheme.properties)
        .task { read() }
    }

    private func read() {
        guard contents == nil else { return }
        guard let bridge else { problem = "\(choice.title) needs Blender."; return }
        let text = bridge.capture("import _blenderkit_library\nprint(_blenderkit_library.contents(\(Bpy.quote(choice.url.path))))")
        if let read = LibraryFiles.decode([String: [String]].self, from: text) {
            contents = read
            #if DEBUG
            // `-append-pick Object/Cube,Material/Red`: picked and run, for a test.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-append-pick"), i + 1 < args.count {
                for item in args[i + 1].split(separator: ",") {
                    let parts = item.split(separator: "/", maxSplits: 1).map(String.init)
                    if parts.count == 2 { picked[parts[0], default: []].insert(parts[1]) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { run() }
            }
            #endif
        } else {
            problem = "Blender could not read \(choice.url.lastPathComponent)."
        }
    }

    private func run() {
        guard let bridge, !session.isRunning else { return }
        working = true
        let picks = picked.filter { !$0.value.isEmpty }.mapValues { $0.sorted() }
        let python = "import _blenderkit_library, json\n_blenderkit_library.append(\(Bpy.quote(choice.url.path)), "
            + "json.loads(\(Bpy.quote(LibraryFiles.json(picks)))), link=\(choice.link ? "True" : "False"))"
        let outcome = bridge.run(python, undo: choice.title, working: choice.link ? "Linking" : "Appending")
        working = false
        if outcome.succeeded {
            session.note("\(choice.link ? "Linked" : "Appended") \(count) from \(choice.url.lastPathComponent).")
            dismiss()
        } else {
            problem = "\(choice.title) failed: " + (outcome.error ?? "nothing arrived.")
        }
    }
}

/// One asset, as `_blenderkit_library.assets` lists it.
struct LibraryAsset: Decodable, Identifiable, Hashable {
    var file: String
    var kind: String
    var name: String
    var preview: String?
    var id: String { file + "|" + kind + "|" + name }
}

/// Blender's Asset Browser, over the .blend files in the app's location: the
/// data-blocks those files mark as assets, by kind, with their previews. A
/// tap puts one in the scene as dropping it in the 3D Viewport does.
struct AssetBrowserSheet: View {
    var session: BpySession
    var bridge: BpyBridge?
    @Environment(\.dismiss) private var dismiss
    @State private var assets: [LibraryAsset]?
    @State private var kind = "All"
    @State private var search = ""
    /// Blender's Import Method: Append, or Link.
    @AppStorage("assetImportLink") private var link = false
    @State private var message: String?

    private static let titles = ["Object": "Objects", "Collection": "Collections", "Material": "Materials",
                                 "World": "Worlds", "NodeTree": "Node Groups", "Action": "Actions"]
    private static let icons = ["Object": "cube", "Collection": "square.stack.3d.up", "Material": "circle.lefthalf.filled",
                                "World": "globe.americas", "NodeTree": "point.3.connected.trianglepath.dotted",
                                "Action": "figure.walk.motion"]

    private var kinds: [String] {
        ["All"] + ["Collection", "Object", "Material", "World", "NodeTree", "Action"].filter { k in
            assets?.contains { $0.kind == k } ?? false
        }
    }

    private var shown: [LibraryAsset] {
        (assets ?? []).filter {
            (kind == "All" || $0.kind == kind)
                && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let assets {
                    if assets.isEmpty { empty } else { grid }
                } else {
                    ProgressView("Reading the asset library…")
                }
            }
            .navigationTitle("Asset Browser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Import Method", selection: $link) {
                            Text("Append").tag(false)
                            Text("Link").tag(true)
                        }
                        Divider()
                        Button("Mark as Asset") { mark(true) }
                        Button("Clear Asset") { mark(false) }
                        // The app's own rows: Blender marks a material from
                        // its field's menu.
                        Button("Mark Active Material as Asset") { mark(true, material: true) }
                        Button("Clear Active Material's Asset") { mark(false, material: true) }
                        Divider()
                        Button("Refresh Asset Library") { assets = nil; read(fresh: true) }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .alert("Asset Browser", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
        }
        .presentationBackground(BTheme.properties)
        .task { read(fresh: false) }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "books.vertical").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("No assets yet").font(.headline)
            Text("Copy .blend files that hold assets into Blender Local in the Files app, or select objects here and choose Mark as Asset, then save the scene.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(28)
    }

    private var grid: some View {
        VStack(spacing: 0) {
            if kinds.count > 2 {
                Picker("Kind", selection: $kind) {
                    ForEach(kinds, id: \.self) { Text($0 == "All" ? "All" : (Self.titles[$0] ?? $0)).tag($0) }
                }
                .pickerStyle(.segmented).padding(.horizontal, 14).padding(.top, 8)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 12)], spacing: 14) {
                    ForEach(shown) { asset in
                        Button { use(asset) } label: { tile(asset) }.buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
        }
    }

    private func tile(_ asset: LibraryAsset) -> some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(BTheme.field)
                if let path = asset.preview, let image = UIImage(contentsOfFile: path) {
                    Image(uiImage: image).resizable().scaledToFit().padding(4)
                } else {
                    Image(systemName: Self.icons[asset.kind] ?? "cube").font(.system(size: 30)).foregroundStyle(.secondary)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            Text(verbatim: asset.name).font(.caption).lineLimit(1).truncationMode(.middle)
            Text(verbatim: URL(fileURLWithPath: asset.file).deletingPathExtension().lastPathComponent)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
        .contentShape(Rectangle())
        .accessibilityLabel("\(asset.name), \(asset.kind)")
    }

    private func read(fresh: Bool) {
        guard assets == nil else { return }
        guard let bridge else { assets = []; return }
        if fresh { try? FileManager.default.removeItem(at: LibraryFiles.previewCache) }
        // The scene being worked on is the one file left out: its assets are
        // already here.
        let text = bridge.capture("import _blenderkit_library\nprint(_blenderkit_library.assets("
            + "\(Bpy.quote(LibraryFiles.assetLibrary.path)), \(Bpy.quote(LibraryFiles.previewCache.path)), "
            + "skip=('autosave.blend',)))")
        assets = LibraryFiles.decode([LibraryAsset].self, from: text) ?? []
        #if DEBUG
        print("[bk-assets] \(assets?.count ?? 0) assets: \((assets ?? []).prefix(12).map { "\($0.kind)/\($0.name)\($0.preview == nil ? "" : "*")" })")
        fflush(stdout)
        // `-asset-use Material/Gold`: that asset is tapped, for a test.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-asset-use"), i + 1 < args.count {
            let parts = args[i + 1].split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2, let asset = assets?.first(where: { $0.kind == parts[0] && $0.name == parts[1] }) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { use(asset) }
            }
        }
        #endif
    }

    private func use(_ asset: LibraryAsset) {
        guard let bridge, !session.isRunning else { return }
        let python = "import _blenderkit_library\nprint(_blenderkit_library.use_asset(\(Bpy.quote(asset.file)), "
            + "\(Bpy.quote(asset.kind)), \(Bpy.quote(asset.name)), link=\(link ? "True" : "False")))"
        let outcome = bridge.run(python, undo: link ? "Link" : "Append", working: link ? "Linking" : "Appending")
        if outcome.succeeded {
            session.note("\(link ? "Linked" : "Appended") \(asset.name).")
            #if DEBUG
            print("[bk-assets] used \(asset.kind)/\(asset.name)"); fflush(stdout)
            #endif
            dismiss()
        } else {
            message = (link ? "Link" : "Append") + " failed: " + (outcome.error ?? "nothing arrived.")
        }
    }

    private func mark(_ on: Bool, material: Bool = false) {
        guard let bridge, !session.isRunning else { return }
        let python = "import _blenderkit_library\nprint('[bk-marked]', _blenderkit_library.mark_asset("
            + "\(on ? "True" : "False"), material=\(material ? "True" : "False")))"
        let outcome = bridge.run(python, undo: on ? "Mark as Asset" : "Clear Asset")
        let what = material ? "The active material" : "What is selected"
        message = outcome.succeeded
            ? (on ? "\(what) is marked as an asset. Save the scene (File ▸ Save As…) and it shows here."
                  : "\(what) is no longer an asset.")
            : (outcome.error ?? "That did not work.")
    }
}
