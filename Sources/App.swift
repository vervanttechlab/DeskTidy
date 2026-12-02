import SwiftUI
import PDFKit
import QuickLookUI

struct PagePreview: NSViewRepresentable {
    let bytes: Data
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePage
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        view.document = PDFDocument(data: bytes)
    }
}

struct FilePreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        QLPreviewView(frame: .zero, style: .normal)!
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem?.previewItemURL != url {
            view.previewItem = url as NSURL
        }
    }
}

private typealias ViewState<Value> = SwiftUI.State<Value>

struct Workspace: View {
    @ViewState private var review = Review()
    @ViewState private var folder = "Downloads"
    @ViewState private var selectedID: String?
    @ViewState private var reset = false
    @AppStorage("sampleReviewV1") private var saved = Data()
    let folders = ["Home", "Downloads", "Documents", "Desktop"]
    func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
    func save() { saved = (try? JSONEncoder().encode(review.decisions)) ?? Data() }
    private var current: Sample? { review.preview(folder, selection: selectedID) }

    private func decide(_ file: Sample, _ decision: Decision) {
        let queue = review.pending(folder)
        let index = queue.firstIndex { $0.id == file.id } ?? 0
        review.decide(file, decision)
        let remaining = review.pending(folder)
        selectedID = remaining.indices.contains(index) ? remaining[index].id : remaining.first?.id
        save()
    }

    private func undo() {
        guard let id = review.history.last else { return }
        review.undo()
        if !review.contents(folder).contains(where: { $0.id == id }) {
            folder = String(id.prefix { $0 != "/" })
        }
        selectedID = id
        save()
    }

    private var directoryList: some View {
        let files = review.contents(folder)
        return VStack(alignment: .leading, spacing: 8) {
            Text(folder).font(.title2.bold())
            Text("\(files.count) \(files.count == 1 ? "file" : "files") · \(review.pending(folder).count) to review")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(Set(files.map(\.group)).sorted(), id: \.self) { group in
                            let members = files.filter { $0.group == group }
                            Text("\(group) · \(members.count)").font(.caption.bold())
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                            ForEach(members) { file in
                            let active = file.id == current?.id
                            Button { selectedID = file.id } label: {
                                HStack {
                                    Image(systemName: FolderItem.symbol(for: URL(fileURLWithPath: file.id), group: group))
                                        .foregroundStyle(.secondary).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(file.name).font(.callout).lineLimit(2)
                                        Text((file.id as NSString).deletingLastPathComponent)
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if review.decisions[file.id] == .kept {
                                        Image(systemName: "checkmark").accessibilityLabel("Kept")
                                    }
                                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(active ? Color.accentColor.opacity(0.20) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).id(file.id)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            }
                        }
                    }
                }.onChange(of: current?.id) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }.padding(12).frame(width: 216)
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                Label("DeskTidy", systemImage: "square.stack.3d.up.fill").font(.title2.bold())
                Text("SAMPLE WORKSPACE").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(folders, id: \.self) { item in
                    Button { folder = item; selectedID = nil } label: {
                        HStack {
                            Image(systemName: item == "Home" ? "house" : "folder")
                            Text(item)
                            Spacer()
                            Text("\(review.contents(item).count)").monospacedDigit()
                        }.padding(8).background(folder == item ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain)
                }
                Spacer()
                Label("Sample files only", systemImage: "lock.shield")
                Button("Reset demo") { reset = true }
            }.padding(20).frame(width: 204).background(.quaternary.opacity(0.6))
            directoryList
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let file = current {
                    Text(file.name).font(.title3.bold())
                    Text("~/"+file.id).font(.callout).foregroundStyle(.secondary)
                    Group {
                        if let url = file.source {
                            FilePreview(url: url)
                        } else {
                            PagePreview(bytes: file.data)
                        }
                    }.clipShape(RoundedRectangle(cornerRadius: 8))
                    if let copy = review.copy(of: file) {
                        Label("Identical copy in ~/" + copy.id, systemImage: "doc.on.doc").foregroundStyle(.teal)
                    } else { Label("No identical copy in the sample folders", systemImage: "doc.text.magnifyingglass") }
                    HStack {
                        Button("Keep") { decide(file, .kept) }.buttonStyle(.borderedProminent)
                        Button("Delete") { decide(file, .deleted) }
                        Spacer()
                        Text(review.decisions[file.id] == .kept ? "Kept in this folder." : "Delete moves this sample to demo Trash.").font(.caption)
                    }.disabled(review.decisions[file.id] == .kept)
                } else {
                    Spacer()
                    Label("Review complete for " + folder, systemImage: "checkmark.circle").font(.title2)
                    Spacer()
                }
                Divider()
                HStack {
                    VStack(alignment: .leading) {
                        Text("Ready to reclaim").font(.caption)
                        Text(size(review.ready)).bold()
                    }
                    VStack(alignment: .leading) {
                        Text("Estimated reclaimed").font(.caption)
                        Text(size(review.reclaimed)).bold()
                    }
                    Spacer()
                    Button("Undo") { undo() }.disabled(review.history.isEmpty)
                    Button("Empty demo Trash") { review.emptyTrash(); save() }.disabled(review.ready == 0)
                }
            }.padding(24).frame(maxWidth: .infinity)
        }.frame(minWidth: 980, minHeight: 600).tint(.teal)
        .onAppear { review.decisions = (try? JSONDecoder().decode([String: Decision].self, from: saved)) ?? [:] }
        .alert("Reset sample review?", isPresented: $reset) {
            Button("Reset") { review = Review(); selectedID = nil; save() }
            Button("Cancel", role: .cancel) {}
        }
    }
}
@main struct DeskTidy: App {
    var body: some Scene { Window("DeskTidy", id: "review") {
        TabView {
            LiveBrowser().tabItem { Text("My files") }
            Workspace().tabItem { Text("Sample review") }
        }.frame(minWidth: 980, minHeight: 600)
    }.defaultSize(width: 1120, height: 730) }
}
