import Foundation
import CryptoKit
import Darwin

struct FolderSummary: Codable, Equatable, Sendable {
    let files: Int
    let digest: String
}

struct FolderDeletion {
    struct Entry {
        let names: [String]
        let stamp: FileStamp
        let directory: Bool
    }
    let entries: [Entry]
    let stamp: FileStamp

    static func inspect(_ url: URL, actions: LiveActions, home: URL) throws -> Self {
        let root = url.standardizedFileURL
        if let reason = LiveActions.protection(root, home: home) { throw ActionIssue(reason) }
        let reserved = ["Desktop", "Documents", "Downloads", "Pictures", "Music", "Movies", "Public", "Applications", "Library", "Projects", "Sites"]
        if root.deletingLastPathComponent().path == home.standardizedFileURL.path &&
            reserved.contains(where: { $0.caseInsensitiveCompare(root.lastPathComponent) == .orderedSame }) {
            throw ActionIssue("Choose a folder inside this location.")
        }
        var entries: [Entry] = []
        var total: Int64 = 0
        var files = 0
        var hash = SHA256()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func visit(_ current: URL, names: [String], device: Int32?) throws {
            try Task.checkCancellation()
            let name = current.lastPathComponent
            let lower = name.lowercased()
            let forbidden = ["projects", "library", "applications", "node_modules", "pubspec.yaml", "package.json", "package.swift", "cargo.toml", "pyproject.toml", "go.mod", "build.gradle", "build.gradle.kts"]
            guard !actions.protects(current), !(name.hasPrefix(".") && name != ".DS_Store"),
                  !forbidden.contains(lower), !["app", "xcodeproj", "xcworkspace"].contains(current.pathExtension.lowercased()) else {
                throw ActionIssue("Folder contains protected content: " + current.path)
            }
            var value = stat()
            guard lstat(current.path, &value) == 0 else { throw ActionIssue("Cannot inspect " + current.path) }
            let directory = value.st_mode & S_IFMT == S_IFDIR
            guard (directory || value.st_mode & S_IFMT == S_IFREG), device == nil || device == value.st_dev else {
                throw ActionIssue("Folder contains a link, mounted volume, or special item: " + current.path)
            }
            let record = FileStamp(device: value.st_dev, inode: value.st_ino, bytes: value.st_size,
                                   seconds: value.st_mtimespec.tv_sec, nanos: value.st_mtimespec.tv_nsec)
            if directory {
                guard try current.resourceValues(forKeys: [.isPackageKey]).isPackage != true else { throw ActionIssue("Protected package: " + current.path) }
                let children = try FileManager.default.contentsOfDirectory(atPath: current.path).sorted()
                for child in children { try visit(current.appendingPathComponent(child), names: names + [child], device: value.st_dev) }
            } else {
                guard actions.kept[current.path] != record else { throw ActionIssue("You previously kept " + current.path) }
                total += record.bytes
                files += 1
            }
            hash.update(data: try encoder.encode(names))
            hash.update(data: try encoder.encode(record))
            entries.append(Entry(names: names, stamp: record, directory: directory))
        }
        try visit(root, names: [], device: nil)
        let original = entries[entries.count - 1].stamp
        let digest = Data(hash.finalize()).base64EncodedString()
        return Self(entries: entries, stamp: FileStamp(device: original.device, inode: original.inode, bytes: total,
                    seconds: original.seconds, nanos: original.nanos, folder: FolderSummary(files: files, digest: digest)))
    }

    // Remove only individually inspected entries. A newly arrived child makes rmdir fail.
    func remove(from root: URL) throws {
        let parent = open(root.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw ActionIssue("Cannot open the parent folder.") }
        defer { close(parent) }
        let rootFD = openat(parent, root.lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { throw ActionIssue("Folder moved or changed.") }
        defer { close(rootFD) }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0, rootInfo.st_dev == stamp.device, rootInfo.st_ino == stamp.inode else {
            throw ActionIssue("Folder identity changed. Review it again.")
        }
        for entry in entries {
            var fd = dup(entry.names.isEmpty ? parent : rootFD)
            guard fd >= 0 else { throw ActionIssue("Unable to open the folder.") }
            defer { close(fd) }
            for component in entry.names.dropLast() {
                let child = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard child >= 0 else { throw ActionIssue("Folder contents changed during deletion.") }
                close(fd)
                fd = child
            }
            let name = entry.names.last ?? root.lastPathComponent
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_dev == entry.stamp.device, info.st_ino == entry.stamp.inode,
                  entry.directory || (info.st_size == entry.stamp.bytes && info.st_mtimespec.tv_sec == entry.stamp.seconds && info.st_mtimespec.tv_nsec == entry.stamp.nanos),
                  unlinkat(fd, name, entry.directory ? AT_REMOVEDIR : 0) == 0 else {
                throw ActionIssue("Stopped at " + name + ". Review the remaining folder contents before retrying.")
            }
        }
    }
}
