import SwiftUI
import CryptoKit

extension ReviewSnapshot {
    private static func location(_ folder: URL) throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let id = SHA256.hash(data: Data(folder.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return support.appendingPathComponent("DeskTidy/Reviews").appendingPathComponent(id + ".json")
    }

    func save(for folder: URL) throws {
        let file = try Self.location(folder)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    static func read(for folder: URL) throws -> Self? {
        let url = try location(folder)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

func storageSize(_ value: Int64) -> String {
    value == 0 ? "0 bytes" : ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}

struct StorageOverview: View {
    let items: [FolderItem]
    let freeBytes: Int64?
    let snapshot: ReviewSnapshot?
    let save: () -> Void
    @Binding var additionsOnly: Bool
    @Binding var kind: String?
    @Binding var largest: Bool

    private struct TypeTotal {
        let name: String
        let bytes: Int64
    }

    private func typeTotals(_ rows: [FolderItem]) -> [TypeTotal] {
        let groups = Dictionary(grouping: rows, by: \.group)
        let totals = groups.map { TypeTotal(name: $0.key, bytes: StorageViewData.bytes($0.value)) }
        return totals.filter { $0.bytes > 0 }.sorted { a, b in
            a.bytes == b.bytes ? a.name < b.name : a.bytes > b.bytes
        }
    }

    var body: some View {
        let added = snapshot?.additions(items) ?? []
        let files = items.filter { $0.stamp != nil }
        VStack(alignment: .leading, spacing: 8) {
            Text(storageSize(StorageViewData.bytes(files))).font(.title.bold()).monospacedDigit()
            Text("Files in this folder · \(files.count)").font(.callout)
            let totals = typeTotals(additionsOnly ? added : files)
            if !totals.isEmpty {
                let sum = totals.reduce(Int64(0)) { $0 + $1.bytes }
                let colors: [Color] = [.teal, .blue, .orange, .indigo, .gray]
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(Array(totals.enumerated()), id: \.element.name) { index, group in
                            Button { kind = kind == group.name ? nil : group.name } label: {
                                Rectangle().fill(colors[index % colors.count])
                                    .frame(width: geo.size.width * CGFloat(group.bytes) / CGFloat(sum))
                            }.buttonStyle(.plain).help(group.name + " · " + storageSize(group.bytes))
                                .accessibilityLabel(group.name + ", " + storageSize(group.bytes))
                        }
                    }
                }.frame(height: 10).clipShape(Capsule())
            }
            if let freeBytes {
                Text(storageSize(freeBytes) + " available on volume").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Picker("Sort", selection: $largest) {
                    Text("By type").tag(false)
                    Text("Largest first").tag(true)
                }.pickerStyle(.segmented)
                Menu {
                    Button("All types") { kind = nil }
                    ForEach(Set(items.map(\.group)).sorted(), id: \.self) { group in
                        Button(group) { kind = group }
                    }
                } label: { Text(kind ?? "All types").lineLimit(1) }
            }
            if let snapshot {
                Toggle(isOn: $additionsOnly) {
                    Text("\(added.count) new · " + storageSize(StorageViewData.bytes(added)))
                }.toggleStyle(.checkbox)
                .help("Show files added since " + snapshot.date.formatted())
            }
            Button(snapshot == nil ? "Save first review" : "Finish review and update baseline", action: save)
                .font(.caption)
        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct QueueActivity: View {
    let url: URL
    private typealias ActivityState<T> = SwiftUI.State<T>
    @ActivityState private var activity: ItemActivity?
    var body: some View {
        Text(activity.map { activity in
            if let date = activity.lastUsed { return "Last used " + date.formatted(date: .abbreviated, time: .omitted) }
            if let date = activity.modified { return "Modified " + date.formatted(date: .abbreviated, time: .omitted) }
            return "Activity unknown"
        } ?? "Checking activity…")
        .font(.caption).foregroundStyle(.secondary)
        .task(id: url) {
            let value = await Task.detached(priority: .utility) { ItemActivity.read(url) }.value
            if !Task.isCancelled { activity = value }
        }
    }
}
