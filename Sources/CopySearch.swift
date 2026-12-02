import Foundation

struct CopySearch {
    var match: URL?
    var incomplete = false

    static func find(_ file: URL, in directory: URL, excluding: Set<String>) throws -> Self {
        var result = Self()
        let excludedPaths = Set(excluding.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
        let original = try FileStamp.read(file)
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let entries = fm.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants, .skipsHiddenFiles], errorHandler: { _, _ in
                result.incomplete = true
                return true
            }) else { throw ActionIssue("Unable to search this folder.") }
        for case let candidate as URL in entries {
            try Task.checkCancellation()
            guard candidate.path != file.path, !excludedPaths.contains(candidate.standardizedFileURL.path) else { continue }
            do {
                let info = try candidate.resourceValues(forKeys: keys)
                guard info.isRegularFile == true, info.isSymbolicLink != true,
                      info.fileSize == Int(original.bytes) else { continue }
                let stamp = try FileStamp.read(candidate)
                guard original.inode != stamp.inode || original.device != stamp.device else { continue }
                if try sameContents(file, candidate), try FileStamp.read(candidate) == stamp {
                    result.match = candidate
                    break
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.incomplete = true }
        }
        guard try FileStamp.read(file) == original else { throw ActionIssue("The selected file changed during comparison.") }
        return result
    }

    static func sameContents(_ a: URL, _ b: URL) throws -> Bool {
        let left = try FileHandle(forReadingFrom: a)
        defer { try? left.close() }
        let right = try FileHandle(forReadingFrom: b)
        defer { try? right.close() }
        while true {
            try Task.checkCancellation()
            let chunk = try left.read(upToCount: 262144)
            guard chunk == (try right.read(upToCount: 262144)) else { return false }
            if chunk?.isEmpty != false { return true }
        }
    }
}
