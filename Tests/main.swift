import Foundation

var r = Review(resources: URL(fileURLWithPath: "Samples"))
let first = r.contents("Downloads").first { $0.name == "BPP Session Plan.pdf" }!
precondition(r.copy(of: first) != nil)
r.decide(first, .deleted)
precondition(r.ready == first.data.count && r.reclaimed == 0)
let survivor = r.copy(of: first)!
precondition(r.copy(of: survivor) == nil)
r.undo()
precondition(r.ready == 0 && r.pending("Downloads").contains { $0.id == first.id })
r.decide(first, .kept)
precondition(!r.pending("Home").contains(where: { $0.id == first.id }))
r.undo()
r.decide(first, .deleted)
r.emptyTrash()
precondition(r.ready == 0 && r.reclaimed == first.data.count && r.copy(of: survivor) == nil)
print("Review checks passed")
var directory = Review(resources: URL(fileURLWithPath: "Samples"))
let downloads = directory.contents("Downloads")
precondition(Set(downloads.map(\.group)) == ["PDF documents", "Images", "Videos", "Archives", "Spreadsheets"])
let picked = downloads[1]
precondition(directory.preview("Downloads", selection: picked.id)?.id == picked.id)
directory.decide(picked, .kept)
precondition(directory.contents("Downloads").count == downloads.count)
precondition(directory.preview("Downloads", selection: nil)?.id == downloads[0].id)
precondition(directory.preview("Downloads", selection: picked.id)?.id == picked.id)
directory.decide(downloads[0], .deleted)
precondition(directory.contents("Downloads").count == downloads.count - 1)
precondition(directory.preview("Downloads", selection: downloads[0].id)?.id != downloads[0].id)
directory.undo()
precondition(directory.preview("Downloads", selection: downloads[0].id)?.id == downloads[0].id)
print("Directory and preview checks passed")

let manager = FileManager.default
let fixture = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try manager.createDirectory(at: fixture, withIntermediateDirectories: true)
defer { try? manager.removeItem(at: fixture) }
for name in ["notes.weird", ".hidden", "README", "session.pdf"] {
    try Data().write(to: fixture.appendingPathComponent(name))
}
let nested = fixture.appendingPathComponent("Nested")
try manager.createDirectory(at: nested, withIntermediateDirectories: true)
try Data().write(to: nested.appendingPathComponent("item.txt"))
try manager.createSymbolicLink(at: fixture.appendingPathComponent("shortcut"), withDestinationURL: nested)
let live = try FolderItem.list(fixture)
precondition(live.count == 6 && live.filter(\.canBrowse).count == 1)
precondition(tryCount(nested) == 1)
func tryCount(_ url: URL) -> Int? { try? FolderItem.list(url).count }
precondition(tryCount(fixture.appendingPathComponent("missing")) == nil)
print("Live directory checks passed")

let downloadsFolder = fixture.appendingPathComponent("Downloads")
try manager.createDirectory(at: downloadsFolder, withIntermediateDirectories: true)
let draft = downloadsFolder.appendingPathComponent("draft.txt")
try Data("draft".utf8).write(to: draft)
let original = try FileStamp.read(draft)
var actions = LiveActions()
try actions.keep(draft, expected: original)
precondition(actions.kept[draft.path] == original)
_ = try actions.undo()
precondition(actions.kept.isEmpty)
let bin = fixture.appendingPathComponent("test-trash-item")
try actions.delete(draft, expected: original, home: fixture) { url in
    try manager.moveItem(at: url, to: bin)
    return bin
}
precondition(actions.trashedBytes == original.bytes)
try Data("replacement".utf8).write(to: draft)
do { _ = try actions.undo(); fatalError("overwrote replacement") } catch {}
try manager.removeItem(at: draft)
let restored = try actions.undo()
precondition(actions.trashedBytes == 0)
precondition(restored == draft && manager.fileExists(atPath: draft.path))
try Data().write(to: downloadsFolder.appendingPathComponent("pubspec.yaml"))
precondition(LiveActions.protection(draft, home: fixture) != nil)
print("Live action checks passed")

precondition(FolderItem.symbol(for: draft, group: "Folders") == "folder")
precondition(FolderItem.symbol(for: draft, group: "Links") == "link")
precondition(FolderItem.symbol(for: URL(fileURLWithPath: "/sample.XLSX"), group: "Other files") == "tablecells")
precondition(FolderItem.symbol(for: URL(fileURLWithPath: "/sample.zzz"), group: "Other files") == "doc")
print("Type icon checks passed")

let guarded = fixture.appendingPathComponent("Downloads/Project draft.txt")
try Data("first".utf8).write(to: guarded)
let beforeEdit = try FileStamp.read(guarded)
try Data("second version".utf8).write(to: guarded)
try manager.removeItem(at: downloadsFolder.appendingPathComponent("pubspec.yaml"))
do {
    try actions.delete(guarded, expected: beforeEdit, home: fixture) { _ in fatalError("Trashed a changed file") }
    fatalError("Expected a stale-file error")
} catch {}
for path in ["Projects/App/file", "Downloads/.private", "Library/item"] {
    precondition(LiveActions.protection(fixture.appendingPathComponent(path), home: fixture) != nil)
}
print("Changed-file and protected-location checks passed")

let reviewRows = try FolderItem.list(fixture)
let reviewable = reviewRows.filter { $0.stamp != nil }.sorted { $0.group < $1.group }
var decisions = LiveActions()
let lastReview = reviewable.last!
precondition(decisions.nextFile(after: lastReview, in: reviewRows) == reviewable.first!.url)
for row in reviewable.dropLast() { try decisions.keep(row.url, expected: row.stamp!) }
precondition(decisions.nextFile(after: lastReview, in: reviewRows) == nil)
print("Review advancement checks passed")

let pendingFile = downloadsFolder.appendingPathComponent("pending.log")
try Data("queue test".utf8).write(to: pendingFile)
let pendingStamp = try FileStamp.read(pendingFile)
var staging = LiveActions()
try staging.stage(pendingFile, expected: pendingStamp, home: fixture)
precondition(manager.fileExists(atPath: pendingFile.path) && staging.pendingBytes == pendingStamp.bytes)
var reopened = LiveActions()
reopened.queued = try JSONDecoder().decode([String: FileStamp].self, from: JSONEncoder().encode(staging.queued))
precondition(reopened.queued == staging.queued)
_ = try staging.undo()
precondition(staging.queued.isEmpty)
try Data("edited since review".utf8).write(to: pendingFile)
do { try reopened.finalize(pendingFile, home: fixture); fatalError("Deleted a changed file") } catch {}
precondition(!reopened.queued.isEmpty && manager.fileExists(atPath: pendingFile.path))
reopened.unstage(pendingFile)
try reopened.stage(pendingFile, expected: FileStamp.read(pendingFile), home: fixture)
try reopened.finalize(pendingFile, home: fixture)
precondition(reopened.queued.isEmpty && !manager.fileExists(atPath: pendingFile.path))
precondition(reopened.history.isEmpty)
print("Queue persistence, undo, revalidation and deletion checks passed")
let searchDir = fixture.appendingPathComponent("Search")
try manager.createDirectory(at: searchDir, withIntermediateDirectories: true)
let same = searchDir.appendingPathComponent("renamed.txt")
try manager.copyItem(at: draft, to: same)
let verified = try CopySearch.find(draft, in: searchDir, excluding: [])
precondition(verified.match?.resolvingSymlinksInPath().path == same.resolvingSymlinksInPath().path)
let ignored = try CopySearch.find(draft, in: searchDir, excluding: [same.path])
precondition(ignored.match == nil)
print("Surviving-copy checks passed")

var selectionActions = LiveActions()
let selectionStamp = try FileStamp.read(draft)
try selectionActions.toggleMark(draft, expected: selectionStamp, home: fixture)
precondition(selectionActions.queued[draft.path] == selectionStamp)
try selectionActions.toggleMark(draft, expected: selectionStamp, home: fixture)
precondition(selectionActions.queued.isEmpty && manager.fileExists(atPath: draft.path))
_ = try selectionActions.undo()
precondition(selectionActions.queued[draft.path] == selectionStamp)
print("Mark, unmark and undo checks passed")
let today = Date()
let oldDate = today.addingTimeInterval(-90 * 86400)
precondition(ItemActivity(lastUsed: today, modified: nil, uses: nil).suggestKeep(at: today))
precondition(ItemActivity(lastUsed: nil, modified: oldDate, uses: 4).suggestKeep(at: today))
precondition(!ItemActivity(lastUsed: nil, modified: oldDate, uses: nil).suggestKeep(at: today))
print("Activity recommendation checks passed")

let overview = try FolderItem.list(downloadsFolder)
let overviewBytes = overview.compactMap(\.stamp).reduce(Int64(0)) { $0 + $1.bytes }
precondition(StorageViewData.bytes(overview) == overviewBytes)
let largest = StorageViewData.rows(overview, largest: true)
precondition(largest.map { $0.stamp?.bytes ?? -1 } == largest.map { $0.stamp?.bytes ?? -1 }.sorted(by: >))
var safety = LiveActions()
try safety.stage(draft, expected: FileStamp.read(draft), home: fixture)
safety.protectedFolders = [downloadsFolder.path]
do { try safety.finalize(draft, home: fixture); fatalError("Removed protected file") } catch {}
precondition(manager.fileExists(atPath: draft.path))
safety.protectedFolders = []
safety.copyPaths[draft.path] = same.path
try Data("altered copy".utf8).write(to: same)
do { try safety.finalize(draft, home: fixture); fatalError("Ignored changed surviving copy") } catch {}
precondition(manager.fileExists(atPath: draft.path))
print("Storage order, protected queue and copy recheck passed")

let baseline = ReviewSnapshot(overview)
let storedBaseline = try JSONDecoder().decode(ReviewSnapshot.self, from: JSONEncoder().encode(baseline))
precondition(storedBaseline.additions(overview).isEmpty)
let addedURL = downloadsFolder.appendingPathComponent("new recording.mov")
try Data(repeating: 42, count: 4096).write(to: addedURL)
let refreshed = try FolderItem.list(downloadsFolder)
let additions = storedBaseline.additions(refreshed)
precondition(additions.map { $0.url.resolvingSymlinksInPath().path } == [addedURL.resolvingSymlinksInPath().path] && StorageViewData.bytes(additions) == 4096)
let bySize = StorageViewData.rows(refreshed, largest: true)
precondition(bySize.first?.url.resolvingSymlinksInPath().path == addedURL.resolvingSymlinksInPath().path)
let plain = LiveActions()
precondition(plain.nextFile(after: bySize[0], in: bySize, displayedOrder: true) == bySize[1].url)
let protectedRecord = try JSONEncoder().encode(Set([downloadsFolder.path]))
safety.protectedFolders = try JSONDecoder().decode(Set<String>.self, from: protectedRecord)
precondition(safety.protects(downloadsFolder.appendingPathComponent("nested/file")))
precondition(!safety.protects(fixture.appendingPathComponent("Downloads-backup/file")))
print("Saved baseline, new-file totals, displayed order and protection boundaries passed")

let bulk = downloadsFolder.appendingPathComponent("Workshop exports", isDirectory: true)
let sub = bulk.appendingPathComponent("Print", isDirectory: true)
try manager.createDirectory(at: sub, withIntermediateDirectories: true)
let handout = sub.appendingPathComponent("sheet.txt")
try Data("print".utf8).write(to: handout)
var bulkActions = LiveActions()
try bulkActions.markFolder(bulk, home: fixture)
precondition(bulkActions.pendingBytes == 5 && bulkActions.queued[bulk.path]?.folder?.files == 1)
let later = bulk.appendingPathComponent("late.txt")
try Data().write(to: later)
do { try bulkActions.finalize(bulk, home: fixture); fatalError("Deleted changed folder") } catch {}
precondition(manager.fileExists(atPath: handout.path))
bulkActions.unstage(bulk)
try bulkActions.markFolder(bulk, home: fixture)
bulkActions.protectedFolders = [sub.path]
do { try bulkActions.finalize(bulk, home: fixture); fatalError("Deleted protected descendant") } catch {}
bulkActions.protectedFolders = []
try bulkActions.finalize(bulk, home: fixture)
precondition(!manager.fileExists(atPath: bulk.path))
print("Whole-folder queue and deletion checks passed")
try manager.createDirectory(at: sub, withIntermediateDirectories: true)
try Data("child".utf8).write(to: handout)
try bulkActions.stage(handout, expected: FileStamp.read(handout), home: fixture)
try bulkActions.markFolder(bulk, home: fixture)
precondition(bulkActions.queued.count == 1 && bulkActions.pendingBytes == 5)
let storedTree = try JSONDecoder().decode([String: FileStamp].self, from: JSONEncoder().encode(bulkActions.queued))
precondition(storedTree == bulkActions.queued)
_ = try bulkActions.undo()
precondition(bulkActions.queued[handout.path] != nil)
try Data().write(to: sub.appendingPathComponent("pubspec.yaml"))
do { try bulkActions.markFolder(bulk, home: fixture); fatalError("Marked Flutter project") } catch {}
precondition(bulkActions.queued.count == 1 && bulkActions.queued[handout.path] != nil)
print("Nested queue deduplication, persistence, Undo and Flutter protection passed")
