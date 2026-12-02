import Foundation
import UniformTypeIdentifiers
import CoreServices

struct ItemActivity: Sendable {
    let lastUsed: Date?
    let modified: Date?
    let uses: Int?

    static func read(_ url: URL) -> Self {
        let metadata = MDItemCreateWithURL(nil, url as CFURL)
        let used = metadata.flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date }
        let count = metadata.flatMap { MDItemCopyAttribute($0, "kMDItemUseCount" as CFString) as? NSNumber }
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return Self(lastUsed: used, modified: modified, uses: count?.intValue)
    }

    func suggestKeep(at now: Date = Date()) -> Bool {
        let cutoff = now.addingTimeInterval(-30 * 86400)
        return (uses ?? 0) >= 3 || [lastUsed, modified].compactMap { $0 }.contains { (cutoff...now).contains($0) }
    }
}


struct FolderItem: Identifiable, Sendable {
    let url: URL
    let group: String
    let canBrowse: Bool
    let canPreview: Bool
    let bytes: Int?
    let stamp: FileStamp?
    var id: URL { url }

    static func symbol(for url: URL, group: String) -> String {
        switch group {
        case "Folders": return "folder"
        case "Links": return "link"
        case "Images": return "photo"
        case "Videos": return "film"
        case "Audio": return "waveform"
        case "Archives": return "archivebox"
        default: break
        }
        switch url.pathExtension.lowercased() {
        case "pdf": return "doc.richtext"
        case "doc", "docx", "odt", "rtf", "pages", "txt", "md": return "doc.text"
        case "xls", "xlsx", "ods", "numbers", "csv", "tsv": return "tablecells"
        case "ppt", "pptx", "odp", "key": return "rectangle.on.rectangle"
        case "png", "jpg", "jpeg", "heic", "gif", "svg", "webp": return "photo"
        case "mov", "mp4", "mkv", "webm": return "film"
        case "mp3", "wav", "m4a", "flac": return "waveform"
        case "zip", "gz", "7z", "tar", "rar": return "archivebox"
        case "swift", "dart", "js", "ts", "php", "py", "html", "css": return "chevron.left.forwardslash.chevron.right"
        case "app": return "app"
        default: return "doc"
        }
    }

    static func list(_ folder: URL) throws -> [FolderItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey,
                                         .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: Array(keys), options: [])
        return urls.map { url in
            let info = try? url.resourceValues(forKeys: keys)
            let link = info?.isSymbolicLink == true
            let folder = info?.isDirectory == true && info?.isPackage != true && !link
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
            let group: String
            if link { group = "Links" }
            else if folder { group = "Folders" }
            else if let type, type.conforms(to: .image) { group = "Images" }
            else if let type, type.conforms(to: .movie) { group = "Videos" }
            else if let type, type.conforms(to: .audio) { group = "Audio" }
            else if let type, type.conforms(to: .archive) { group = "Archives" }
            else { group = type?.localizedDescription ?? "Other files" }
            return FolderItem(url: url, group: group, canBrowse: folder,
                canPreview: info?.isRegularFile == true && !link, bytes: info?.fileSize,
                stamp: info?.isRegularFile == true && !link ? try? FileStamp.read(url) : nil)
        }.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
    }
}

enum StorageViewData {
    static func bytes(_ items: [FolderItem]) -> Int64 {
        items.reduce(0) { $0 + ($1.stamp?.bytes ?? 0) }
    }

    static func rows(_ items: [FolderItem], largest: Bool) -> [FolderItem] {
        items.sorted { a, b in
            if largest {
                let lhs = a.stamp?.bytes ?? -1, rhs = b.stamp?.bytes ?? -1
                if lhs != rhs { return lhs > rhs }
            } else if a.group != b.group { return a.group < b.group }
            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
    }
}

struct ReviewSnapshot: Codable {
    let date: Date
    let files: Set<String>

    init(_ items: [FolderItem]) {
        date = Date()
        files = Set(items.compactMap(Self.identity))
    }

    private static func identity(_ item: FolderItem) -> String? {
        item.stamp.map { "\($0.device):\($0.inode):" + item.url.lastPathComponent }
    }

    func additions(_ items: [FolderItem]) -> [FolderItem] {
        items.filter { item in Self.identity(item).map { !files.contains($0) } ?? false }
    }
}
