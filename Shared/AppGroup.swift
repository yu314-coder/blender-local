import Foundation

/// Where the user's files are, for the app and for its Files extension (this
/// file is in both targets).
///
/// The Files app shows Blender Local in its sidebar, under Locations, through
/// a File Provider extension (`FileProvider/`). An extension is another
/// process: it cannot read the app's own `Documents`, only a container the
/// two share. So the user's folder is the shared container's `Documents`, the
/// app moves what was in its own `Documents` there once (`migrate`), and `~`
/// in Python and the terminal is the shared container (`exportHome`), so that
/// `~/Documents` is still the user's folder.
///
/// Everything here falls back to the app's own container when the shared one
/// is not there (a build signed without the App Group): the app then behaves
/// as it did before, with no sidebar location.
public enum AppGroup {

    public static let id = "group.euleryu.blenderkit"

    /// The app's own container, read before `exportHome` moves `HOME`.
    public static let sandboxHome: String = NSHomeDirectory()

    public static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
    }

    public static var isAvailable: Bool { container != nil }

    /// The user's folder: what Files shows as Blender Local.
    public static var documentsURL: URL {
        (container ?? URL(fileURLWithPath: sandboxHome, isDirectory: true))
            .appendingPathComponent("Documents", isDirectory: true)
    }

    /// What `~` is in Python and the terminal.
    public static var home: String { container?.path ?? sandboxHome }

    // MARK: the move

    /// Moves what the app kept in its own `Documents` into the shared one, and
    /// Blender's settings (`~/.config`) with it. Safe on every launch: it
    /// moves what is there and does nothing when nothing is. Nothing is ever
    /// replaced: a name both folders hold is kept twice.
    /// Returns what could not be moved, for the log.
    @discardableResult
    public static func migrate() -> [String] {
        guard let container else { return [] }
        _ = sandboxHome
        let files = FileManager.default
        let old = URL(fileURLWithPath: sandboxHome, isDirectory: true)
        let documents = documentsURL
        try? files.createDirectory(at: documents, withIntermediateDirectories: true)
        var failed: [String] = []
        let names = (try? files.contentsOfDirectory(atPath: old.appendingPathComponent("Documents").path)) ?? []
        // Inbox is the system's: files other apps hand over are put there.
        for name in names where name != "Inbox" && name != ".DS_Store" {
            let from = old.appendingPathComponent("Documents").appendingPathComponent(name)
            if !move(from, into: documents, files: files) { failed.append(name) }
        }
        let config = old.appendingPathComponent(".config")
        let newConfig = container.appendingPathComponent(".config")
        if files.fileExists(atPath: config.path), !files.fileExists(atPath: newConfig.path) {
            if (try? files.moveItem(at: config, to: newConfig)) == nil,
               (try? files.copyItem(at: config, to: newConfig)) == nil { failed.append(".config") }
        }
        return failed
    }

    /// One item into `folder`, under its own name, or under "name 2" when the
    /// folder has that name already and it is not the same folder to merge.
    private static func move(_ from: URL, into folder: URL, files: FileManager) -> Bool {
        var to = folder.appendingPathComponent(from.lastPathComponent)
        var isFolder: ObjCBool = false, wasFolder: ObjCBool = false
        if files.fileExists(atPath: to.path, isDirectory: &isFolder),
           files.fileExists(atPath: from.path, isDirectory: &wasFolder) {
            if isFolder.boolValue && wasFolder.boolValue {
                // Two folders of one name: their contents, one by one.
                var whole = true
                for name in (try? files.contentsOfDirectory(atPath: from.path)) ?? [] {
                    whole = move(from.appendingPathComponent(name), into: to, files: files) && whole
                }
                if whole { try? files.removeItem(at: from) }
                return whole
            }
            let stem = to.deletingPathExtension().lastPathComponent, ext = to.pathExtension
            var n = 2
            while files.fileExists(atPath: to.path) {
                to = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
                n += 1
            }
        }
        if (try? files.moveItem(at: from, to: to)) != nil { return true }
        // Across containers a move can be refused: a copy, then the original
        // removed only once the copy is whole.
        guard (try? files.copyItem(at: from, to: to)) != nil else { return false }
        try? files.removeItem(at: from)
        return true
    }

    /// `~` becomes the shared container, for Python, Blender and the
    /// terminal, so `~/Documents` is the folder Files shows. Once, before the
    /// interpreter starts. Foundation's own home stays the app's container.
    public static func exportHome() {
        _ = sandboxHome
        guard let container else { return }
        setenv("HOME", container.path, 1)
    }

    // MARK: Files' names for things

    /// An item's identifier in Files is its path under `documentsURL`.
    public static let rootIdentifier = "_blenderlocal_root_"

    /// The file an identifier names, or nil when it would leave the folder.
    public static func url(forIdentifier id: String) -> URL? {
        let root = documentsURL.standardizedFileURL
        if id == rootIdentifier || id.isEmpty { return root }
        let candidate = root.appendingPathComponent(id).standardizedFileURL
        guard candidate.path == root.path || candidate.path.hasPrefix(root.path + "/") else { return nil }
        return candidate
    }

    public static func identifier(forURL url: URL) -> String {
        let root = documentsURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == root { return rootIdentifier }
        if path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        return path
    }
}
