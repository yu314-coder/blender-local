import FileProvider
import UniformTypeIdentifiers

/// Blender Local in the Files app's sidebar: the user's folder (the shared
/// container's `Documents`, `AppGroup`) as a location of its own.
///
/// The plain `NSFileProviderExtension`, with no sync engine: there is no
/// server, only a folder on the device. An identifier is a path in that
/// folder; a file another app opens is copied into the provider's storage
/// (`startProvidingItem`) and copied back when it changes (`itemChanged`).
final class FileProviderExtension: NSFileProviderExtension {

    private let files = FileManager.default

    override init() {
        super.init()
        try? files.createDirectory(at: AppGroup.documentsURL, withIntermediateDirectories: true)
    }

    // MARK: identifier, the real file, the copy in storage

    private func realURL(for identifier: NSFileProviderItemIdentifier) -> URL? {
        AppGroup.url(forIdentifier: identifier == .rootContainer ? AppGroup.rootIdentifier : identifier.rawValue)
    }

    /// Copies are kept at `<storage>/<identifier, base64>/<file name>`: a
    /// folder each, so two files of one name never meet, and the identifier
    /// reads back from the path.
    private var storage: URL { NSFileProviderManager.default.documentStorageURL }

    private static func encode(_ raw: String) -> String {
        Data(raw.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decode(_ name: String) -> String? {
        var text = name.replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "-", with: "+")
        while text.count % 4 != 0 { text += "=" }
        return Data(base64Encoded: text).flatMap { String(data: $0, encoding: .utf8) }
    }

    override func item(for identifier: NSFileProviderItemIdentifier) throws -> NSFileProviderItem {
        guard let item = FileItem(identifier: identifier) else { throw NSFileProviderError(.noSuchItem) }
        return item
    }

    override func urlForItem(withPersistentIdentifier identifier: NSFileProviderItemIdentifier) -> URL? {
        guard let item = FileItem(identifier: identifier), item.contentType != .folder else { return nil }
        return storage.appendingPathComponent(Self.encode(identifier.rawValue), isDirectory: true)
            .appendingPathComponent(item.filename)
    }

    override func persistentIdentifierForItem(at url: URL) -> NSFileProviderItemIdentifier? {
        guard let raw = Self.decode(url.deletingLastPathComponent().lastPathComponent) else { return nil }
        return raw == AppGroup.rootIdentifier ? .rootContainer : NSFileProviderItemIdentifier(raw)
    }

    // MARK: a file's contents

    override func providePlaceholder(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        guard let identifier = persistentIdentifierForItem(at: url),
              let item = FileItem(identifier: identifier) else {
            completionHandler(NSFileProviderError(.noSuchItem))
            return
        }
        do {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try NSFileProviderManager.writePlaceholder(at: NSFileProviderManager.placeholderURL(for: url),
                                                       withMetadata: item)
            completionHandler(nil)
        } catch { completionHandler(error) }
    }

    override func startProvidingItem(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        guard let identifier = persistentIdentifierForItem(at: url), let real = realURL(for: identifier),
              files.fileExists(atPath: real.path) else {
            completionHandler(NSFileProviderError(.noSuchItem))
            return
        }
        do {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if files.fileExists(atPath: url.path) {
                // A copy from before: kept only if the real file is no newer
                // and no other size.
                let copy = try? files.attributesOfItem(atPath: url.path)
                let now = try? files.attributesOfItem(atPath: real.path)
                let current = ((copy?[.modificationDate] as? Date) ?? .distantPast)
                        >= ((now?[.modificationDate] as? Date) ?? .distantPast)
                    && (copy?[.size] as? NSNumber) == (now?[.size] as? NSNumber)
                if !current {
                    try files.removeItem(at: url)
                    try files.copyItem(at: real, to: url)
                }
            } else {
                try files.copyItem(at: real, to: url)
            }
            completionHandler(nil)
        } catch { completionHandler(error) }
    }

    /// Another app changed the copy: the real file gets it. Written beside
    /// the real file first, then swapped in, so a copy that fails half way
    /// leaves the real file as it was.
    override func itemChanged(at url: URL) {
        guard files.fileExists(atPath: url.path),
              let identifier = persistentIdentifierForItem(at: url), let real = realURL(for: identifier) else { return }
        let copy = try? files.attributesOfItem(atPath: url.path)
        let now = try? files.attributesOfItem(atPath: real.path)
        if let a = copy?[.modificationDate] as? Date, let b = now?[.modificationDate] as? Date,
           a <= b, (copy?[.size] as? NSNumber) == (now?[.size] as? NSNumber) { return }
        let incoming = real.deletingLastPathComponent()
            .appendingPathComponent(".\(real.lastPathComponent).incoming")
        try? files.removeItem(at: incoming)
        guard (try? files.copyItem(at: url, to: incoming)) != nil else { return }
        if files.fileExists(atPath: real.path) {
            if (try? files.replaceItemAt(real, withItemAt: incoming)) == nil { try? files.removeItem(at: incoming) }
        } else if (try? files.moveItem(at: incoming, to: real)) == nil {
            try? files.removeItem(at: incoming)
        }
    }

    override func stopProvidingItem(at url: URL) {
        itemChanged(at: url)
        try? files.removeItem(at: url)
        providePlaceholder(at: url) { _ in }
    }

    // MARK: what Files' own buttons do

    override func createDirectory(withName directoryName: String,
                                  inParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier,
                                  completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
        guard let parent = realURL(for: parentItemIdentifier) else {
            completionHandler(nil, NSFileProviderError(.noSuchItem)); return
        }
        let folder = parent.appendingPathComponent(directoryName, isDirectory: true)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            completionHandler(FileItem(url: folder), nil)
        } catch { completionHandler(nil, error) }
    }

    /// A name `folder` does not have yet: "name", then "name 2", "name 3".
    private func free(_ name: String, in folder: URL) -> URL {
        var to = folder.appendingPathComponent(name)
        let stem = to.deletingPathExtension().lastPathComponent, ext = to.pathExtension
        var n = 2
        while files.fileExists(atPath: to.path) {
            to = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        return to
    }

    override func importDocument(at fileURL: URL,
                                 toParentItemIdentifier parentItemIdentifier: NSFileProviderItemIdentifier,
                                 completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
        guard let parent = realURL(for: parentItemIdentifier) else {
            completionHandler(nil, NSFileProviderError(.noSuchItem)); return
        }
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
        let to = free(fileURL.lastPathComponent, in: parent)
        do {
            try files.copyItem(at: fileURL, to: to)
            completionHandler(FileItem(url: to), nil)
        } catch { completionHandler(nil, error) }
    }

    override func renameItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier, toName itemName: String,
                             completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
        guard let from = realURL(for: itemIdentifier), itemIdentifier != .rootContainer else {
            completionHandler(nil, NSFileProviderError(.noSuchItem)); return
        }
        let to = from.deletingLastPathComponent().appendingPathComponent(itemName)
        guard !files.fileExists(atPath: to.path) else {
            completionHandler(nil, NSFileProviderError(.filenameCollision)); return
        }
        do {
            try files.moveItem(at: from, to: to)
            completionHandler(FileItem(url: to), nil)
        } catch { completionHandler(nil, error) }
    }

    override func reparentItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier,
                               toParentItemWithIdentifier parentItemIdentifier: NSFileProviderItemIdentifier,
                               newName: String?,
                               completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) {
        guard let from = realURL(for: itemIdentifier), itemIdentifier != .rootContainer,
              let parent = realURL(for: parentItemIdentifier) else {
            completionHandler(nil, NSFileProviderError(.noSuchItem)); return
        }
        let to = parent.appendingPathComponent(newName ?? from.lastPathComponent)
        guard !files.fileExists(atPath: to.path) else {
            completionHandler(nil, NSFileProviderError(.filenameCollision)); return
        }
        do {
            try files.moveItem(at: from, to: to)
            completionHandler(FileItem(url: to), nil)
        } catch { completionHandler(nil, error) }
    }

    override func deleteItem(withIdentifier itemIdentifier: NSFileProviderItemIdentifier,
                             completionHandler: @escaping (Error?) -> Void) {
        guard let url = realURL(for: itemIdentifier), itemIdentifier != .rootContainer else {
            completionHandler(NSFileProviderError(.noSuchItem)); return
        }
        do {
            try files.removeItem(at: url)
            completionHandler(nil)
        } catch { completionHandler(error) }
    }

    override func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier) throws -> NSFileProviderEnumerator {
        FolderEnumerator(identifier: containerItemIdentifier)
    }
}

/// A file or folder of the user's, as Files is told of it.
final class FileItem: NSObject, NSFileProviderItem {

    let url: URL
    private let identifier: NSFileProviderItemIdentifier
    private let attributes: [FileAttributeKey: Any]

    /// Nil when the identifier names nothing on disk.
    init?(identifier: NSFileProviderItemIdentifier) {
        let raw = identifier == .rootContainer ? AppGroup.rootIdentifier : identifier.rawValue
        guard let url = AppGroup.url(forIdentifier: raw), FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        self.url = url
        self.identifier = identifier
        attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        super.init()
    }

    init(url: URL) {
        self.url = url
        let raw = AppGroup.identifier(forURL: url)
        identifier = raw == AppGroup.rootIdentifier ? .rootContainer : NSFileProviderItemIdentifier(raw)
        attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
        super.init()
    }

    private var isFolder: Bool { (attributes[.type] as? FileAttributeType) == .typeDirectory }

    var itemIdentifier: NSFileProviderItemIdentifier { identifier }

    var parentItemIdentifier: NSFileProviderItemIdentifier {
        identifier == .rootContainer ? .rootContainer : FileItem(url: url.deletingLastPathComponent()).itemIdentifier
    }

    var filename: String { identifier == .rootContainer ? "Blender Local" : url.lastPathComponent }

    var capabilities: NSFileProviderItemCapabilities {
        if identifier == .rootContainer { return [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems] }
        return isFolder
            ? [.allowsReading, .allowsContentEnumerating, .allowsAddingSubItems, .allowsRenaming,
               .allowsReparenting, .allowsDeleting]
            : [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsDeleting]
    }

    var contentType: UTType {
        isFolder ? .folder : (UTType(filenameExtension: url.pathExtension) ?? .data)
    }

    var documentSize: NSNumber? { isFolder ? nil : attributes[.size] as? NSNumber }
    var creationDate: Date? { attributes[.creationDate] as? Date }
    var contentModificationDate: Date? { attributes[.modificationDate] as? Date }

    /// Changes when the file does, so Files asks for the new contents.
    var versionIdentifier: Data? {
        let changed = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        return Data("\(changed)-\(size)".utf8)
    }
}

/// A folder's contents for Files, a page at a time, so a folder of thousands
/// of frames does not cost the extension its small share of memory.
final class FolderEnumerator: NSObject, NSFileProviderEnumerator {

    private let identifier: NSFileProviderItemIdentifier
    private static let pageSize = 256

    init(identifier: NSFileProviderItemIdentifier) {
        self.identifier = identifier
        super.init()
    }

    func invalidate() {}

    /// The folder listed. The working set, Files' own list of what it
    /// watches, is the top folder.
    private var folder: URL? {
        if identifier == .workingSet || identifier == .rootContainer { return AppGroup.documentsURL }
        return AppGroup.url(forIdentifier: identifier.rawValue)
    }

    /// What is in the folder, by name. Names that begin with a dot are the
    /// app's own working files (a save half written), and are left out.
    private func children() -> [URL] {
        guard let folder else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        guard folder != nil else {
            observer.finishEnumeratingWithError(NSFileProviderError(.noSuchItem))
            return
        }
        let all = children()
        let from = String(data: page.rawValue, encoding: .utf8).flatMap { $0.hasPrefix("at:") ? Int($0.dropFirst(3)) : nil } ?? 0
        let to = min(from + Self.pageSize, all.count)
        if from < to { observer.didEnumerate(all[from..<to].map { FileItem(url: $0) }) }
        if to < all.count {
            observer.finishEnumerating(upTo: NSFileProviderPage(Data("at:\(to)".utf8)))
        } else {
            remember(all)
            observer.finishEnumerating(upTo: nil)
        }
    }

    /// What changed since `anchor`: what is new or has another size or date,
    /// and what was listed last time and is gone.
    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        let now = NSFileProviderSyncAnchor(signature())
        guard now.rawValue != anchor.rawValue else {
            observer.finishEnumeratingChanges(upTo: now, moreComing: false)
            return
        }
        let all = children()
        let before = remembered()
        let changed = all.filter { before[AppGroup.identifier(forURL: $0)] != Self.mark(of: $0) }
        var at = 0
        while at < changed.count {
            let to = min(at + Self.pageSize, changed.count)
            observer.didUpdate(changed[at..<to].map { FileItem(url: $0) })
            at = to
        }
        let gone = Set(before.keys).subtracting(all.map { AppGroup.identifier(forURL: $0) })
        if !gone.isEmpty { observer.didDeleteItems(withIdentifiers: gone.map { NSFileProviderItemIdentifier($0) }) }
        remember(all)
        observer.finishEnumeratingChanges(upTo: now, moreComing: false)
    }

    // What the folder held when it was last listed, kept beside the user's
    // folder and not in it: one line an item, its identifier and its mark.

    private static func mark(of url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return "\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)-\(values?.fileSize ?? 0)"
    }

    private var record: URL? {
        guard let container = AppGroup.container else { return nil }
        let folder = container.appendingPathComponent(".files-listed", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = identifier == .rootContainer ? "_root_" : identifier == .workingSet ? "_working_" : identifier.rawValue
        return folder.appendingPathComponent(Data(name.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_") + ".txt")
    }

    private func remember(_ all: [URL]) {
        guard let record else { return }
        let text = all.map { "\(AppGroup.identifier(forURL: $0))\t\(Self.mark(of: $0))" }.joined(separator: "\n")
        try? Data(text.utf8).write(to: record)
    }

    private func remembered() -> [String: String] {
        guard let record, let text = try? String(contentsOf: record, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let tab = line.lastIndex(of: "\t") else { continue }
            out[String(line[..<tab])] = String(line[line.index(after: tab)...])
        }
        return out
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(NSFileProviderSyncAnchor(signature()))
    }

    /// The folder's names, sizes and dates as one number: the same while
    /// nothing in it changes.
    private func signature() -> Data {
        var hash: UInt64 = 1469598103934665603
        for url in children() {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let line = "\(url.lastPathComponent):\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0):\(values?.fileSize ?? 0)|"
            for byte in line.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        }
        return withUnsafeBytes(of: hash.littleEndian) { Data($0) }
    }
}
