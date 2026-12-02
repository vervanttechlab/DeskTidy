import Foundation
import Darwin

struct ActionIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct FileStamp: Codable, Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let bytes: Int64
    let seconds: Int
    let nanos: Int
    var folder: FolderSummary? = nil

    static func read(_ url: URL) throws -> Self {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard value.st_mode & S_IFMT == S_IFREG else { throw ActionIssue("Select a regular file.") }
        return Self(device: value.st_dev, inode: value.st_ino, bytes: value.st_size,
                    seconds: value.st_mtimespec.tv_sec, nanos: value.st_mtimespec.tv_nsec)
    }
}

struct LiveActions {
    enum Entry {
        case keep(URL, FileStamp?, previouslyQueued: FileStamp?)
        case folderMarked(URL, [String: FileStamp])
        case staged(URL, previouslyKept: FileStamp?)
        case unmarked(URL, FileStamp)
        case trash(URL, URL, FileStamp)
    }
    var kept: [String: FileStamp] = [:]
    private(set) var history: [Entry] = []

    var queued: [String: FileStamp] = [:]
    var protectedFolders: Set<String> = []
    var copyPaths: [String: String] = [:]

    func queuedAncestor(of url: URL) -> Bool {
        queued.contains { path, stamp in
            stamp.folder != nil && url.standardizedFileURL.path.hasPrefix(path + "/")
        }
    }

    mutating func markFolder(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        guard !queuedAncestor(of: url) else { throw ActionIssue("Its parent folder is already marked.") }
        let tree = try FolderDeletion.inspect(url, actions: self, home: home)
        let prefix = url.path + "/"
        let children = queued.filter { $0.key.hasPrefix(prefix) }
        for path in children.keys { queued.removeValue(forKey: path) }
        history.append(.folderMarked(url, children))
        queued[url.path] = tree.stamp
    }

    func protects(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return protectedFolders.contains { root in
            let components = URL(fileURLWithPath: root).resolvingSymlinksInPath().standardizedFileURL.pathComponents
            return path.starts(with: components) { $0.caseInsensitiveCompare($1) == .orderedSame }
        }
    }

    var pendingBytes: Int64 { queued.values.reduce(0) { $0 + $1.bytes } }

    mutating func stage(_ url: URL, expected: FileStamp,
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        guard !queuedAncestor(of: url) else { throw ActionIssue("Its parent folder is already marked.") }
        if protects(url) { throw ActionIssue("You protected this folder.") }
        if let reason = Self.protection(url, home: home) { throw ActionIssue(reason) }
        try verify(url, expected)
        if let existing = queued[url.path] {
            guard existing == expected else { throw ActionIssue("Remove the older entry from the queue before marking this version.") }
            return
        }
        history.append(.staged(url, previouslyKept: kept.removeValue(forKey: url.path)))
        queued[url.path] = expected
    }

    mutating func toggleMark(_ url: URL, expected: FileStamp,
                             home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        if let previous = queued.removeValue(forKey: url.path) {
            history.append(.unmarked(url, previous))
        } else {
            try stage(url, expected: expected, home: home)
        }
    }

    mutating func unstage(_ url: URL) {
        queued.removeValue(forKey: url.path)
        history.removeAll {
            switch $0 {
            case let .folderMarked(path, _), let .unmarked(path, _), let .staged(path, _), let .keep(path, _, _), let .trash(path, _, _): return path == url
            }
        }
    }

    mutating func finalize(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        guard let stamp = queued[url.path] else { throw ActionIssue("File is no longer queued.") }
        if protects(url) { throw ActionIssue("You protected this folder.") }
        if let reason = Self.protection(url, home: home) { throw ActionIssue(reason) }
        if stamp.folder != nil {
            let tree = try FolderDeletion.inspect(url, actions: self, home: home)
            guard tree.stamp == stamp else { throw ActionIssue("Folder contents changed. Unmark and review the folder again.") }
            let prefix = url.path + "/"
            for (source, survivor) in copyPaths where source.hasPrefix(prefix) {
                let file = URL(fileURLWithPath: source)
                guard FileManager.default.fileExists(atPath: source) else { continue }
                guard !survivor.hasPrefix(prefix), queued[survivor] == nil, !queuedAncestor(of: URL(fileURLWithPath: survivor)),
                      try CopySearch.sameContents(file, URL(fileURLWithPath: survivor)) else {
                    throw ActionIssue("A verified copy inside this selection needs review.")
                }
            }
            try tree.remove(from: url)
            history.removeAll { entry in
                switch entry {
                case let .folderMarked(path, _), let .unmarked(path, _), let .staged(path, _),
                     let .keep(path, _, _), let .trash(path, _, _):
                    return path.path.hasPrefix(prefix)
                }
            }
            copyPaths = copyPaths.filter { !$0.key.hasPrefix(prefix) }
            unstage(url)
            return
        }
        try verify(url, stamp)
        if let path = copyPaths[url.path] {
            let copy = URL(fileURLWithPath: path)
            let other = try FileStamp.read(copy)
            guard queued[path] == nil, !queuedAncestor(of: copy), stamp.device != other.device || stamp.inode != other.inode,
                  try CopySearch.sameContents(url, copy), try FileStamp.read(copy) == other else {
                throw ActionIssue("The surviving copy is marked, changed, or unavailable.")
            }
            try verify(url, stamp)
        }
        guard unlink(url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        unstage(url)
        copyPaths.removeValue(forKey: url.path)
        kept.removeValue(forKey: url.path)
    }

    var trashedBytes: Int64 {
        history.reduce(0) { total, entry in
            if case let .trash(_, _, stamp) = entry { return total + stamp.bytes }
            return total
        }
    }

    static func protection(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let path = url.standardizedFileURL.pathComponents
        let root = home.standardizedFileURL.pathComponents
        let parts = path.dropFirst(root.count)
        guard path.starts(with: root), let top = parts.first,
              parts.count == 1 || ["Documents", "Desktop", "Downloads"].contains(top)
        else { return "Delete is available for personal files in Home, Documents, Desktop and Downloads." }
        guard !parts.contains(where: { $0.hasPrefix(".") || ["projects","library","node_modules","applications"].contains($0.lowercased()) }),
              url.resolvingSymlinksInPath().standardizedFileURL == url.standardizedFileURL
        else { return "This location is protected." }
        let fm = FileManager.default
        var dir = url.deletingLastPathComponent()
        while dir.pathComponents.count > root.count {
            let markers = [".git", "pubspec.yaml", "package.json", "Package.swift", "Cargo.toml", "pyproject.toml", "go.mod", "build.gradle", "build.gradle.kts"]
            if markers.contains(where: { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }) {
                return "Files in development projects are protected."
            }
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return "Unable to verify this folder." }
            if names.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) ||
                (try? dir.resourceValues(forKeys: [.isPackageKey]).isPackage) == true {
                return "Files in projects and app packages are protected."
            }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    func nextFile(after item: FolderItem, in items: [FolderItem], displayedOrder: Bool = false) -> URL? {
        let ordered = displayedOrder ? items : items.sorted { $0.group < $1.group }
        guard let index = ordered.firstIndex(where: { $0.id == item.id }) else { return nil }
        return (ordered.dropFirst(index + 1) + ordered.prefix(index)).first {
            guard let stamp = $0.stamp else { return false }
            return kept[$0.url.path] != stamp && queued[$0.url.path] != stamp
        }?.url
    }

    private func verify(_ url: URL, _ expected: FileStamp) throws {
        guard try FileStamp.read(url) == expected else { throw ActionIssue("The file changed. Refresh the folder and review it again.") }
    }

    mutating func keep(_ url: URL, expected: FileStamp) throws {
        try verify(url, expected)
        guard kept[url.path] != expected else { return }
        history.append(.keep(url, kept.updateValue(expected, forKey: url.path), previouslyQueued: queued.removeValue(forKey: url.path)))
    }

    static func moveToTrash(_ url: URL) throws -> URL {
        var destination: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
        guard let destination else { throw ActionIssue("Moved to Trash. Use Finder’s Put Back to restore this file.") }
        return destination as URL
    }

    mutating func delete(_ url: URL, expected: FileStamp,
                         home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         trash: (URL) throws -> URL = Self.moveToTrash) throws {
        if protects(url) { throw ActionIssue("You protected this folder.") }
        if let reason = Self.protection(url, home: home) { throw ActionIssue(reason) }
        try verify(url, expected)
        let destination = try trash(url)
        history.append(.trash(url, destination, expected))
    }

    mutating func undo() throws -> URL {
        guard let last = history.last else { throw ActionIssue("No action to undo.") }
        let restored: URL
        switch last {
        case let .folderMarked(url, children):
            queued.removeValue(forKey: url.path)
            queued.merge(children) { current, _ in current }
            restored = url
        case let .unmarked(url, stamp):
            queued[url.path] = stamp
            restored = url
        case let .staged(url, previouslyKept):
            queued.removeValue(forKey: url.path)
            kept[url.path] = previouslyKept
            restored = url
        case let .keep(url, previous, previouslyQueued):
            queued[url.path] = previouslyQueued
            kept[url.path] = previous
            restored = url
        case let .trash(url, trashURL, stamp):
            try verify(trashURL, stamp)
            guard url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == url.deletingLastPathComponent().standardizedFileURL.path
            else { throw ActionIssue("The original folder changed. Restore the file from Finder’s Trash.") }
            // RENAME_EXCL checks for a conflict atomically, including dangling links.
            guard renamex_np(trashURL.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                if errno == EEXIST { throw ActionIssue("Another item has the original name. Rename it before undoing.") }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            restored = url
        }
        history.removeLast()
        return restored
    }
}
