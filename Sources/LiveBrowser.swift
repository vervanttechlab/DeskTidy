import SwiftUI

private typealias BrowserState<T> = SwiftUI.State<T>

struct LiveBrowser: View {
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    @BrowserState private var folder = home.appendingPathComponent("Downloads", isDirectory: true)
    @BrowserState private var items: [FolderItem] = []
    @BrowserState private var selected: URL?
    @BrowserState private var issue: String?
    @BrowserState private var loading = true
    @BrowserState private var request = UUID()

    @BrowserState private var actions = LiveActions()
    @BrowserState private var activity: ItemActivity?
    @BrowserState private var activityURL: URL?
    @BrowserState private var checkedURL: URL?
    @BrowserState private var protectedReason: String?
    @BrowserState private var actionMessage = ""
    @BrowserState private var preferred: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var listFocused: Bool
    @BrowserState private var showQueue = false
    @BrowserState private var confirming = false
    @BrowserState private var deleting = false
    @BrowserState private var inspectingFolder = false
    @BrowserState private var queueMessage = ""
    @BrowserState private var copyMessage = ""
    @BrowserState private var copyTask: Task<Void, Never>?
    @AppStorage("liveDeletionQueueV1") private var savedQueue = Data()
    @AppStorage("liveDeletedSizeV1") private var deletedBytes = 0
    @AppStorage("liveKeptV1") private var savedKeeps = Data()

    @AppStorage("largestFirst") private var largest = false
    @AppStorage("protectedFoldersV1") private var savedProtection = Data()
    @AppStorage("verifiedCopyPathsV1") private var savedCopies = Data()
    @BrowserState private var snapshot: ReviewSnapshot?
    @BrowserState private var onlyNew = false
    @BrowserState private var kind: String?
    @BrowserState private var freeBytes: Int64?

    @BrowserState private var rows: [FolderItem] = []

    private func updateRows() {
        let candidates = onlyNew ? snapshot?.additions(items) ?? [] : items
        rows = StorageViewData.rows(kind.map { group in candidates.filter { $0.group == group } } ?? candidates, largest: largest)
    }

    private func selectVisible() {
        updateRows()
        let current = rows
        if !current.contains(where: { $0.url == selected }) { selected = current.first?.url }
        listFocused = true
    }

    private func saveReview() {
        let review = ReviewSnapshot(items)
        do {
            try review.save(for: folder)
            snapshot = review
            onlyNew = false
            actionMessage = "Review saved for " + folder.lastPathComponent
        } catch { actionMessage = error.localizedDescription }
    }

    private func persist() {
        savedProtection = (try? JSONEncoder().encode(actions.protectedFolders)) ?? savedProtection
        savedCopies = (try? JSONEncoder().encode(actions.copyPaths)) ?? savedCopies
        savedQueue = (try? JSONEncoder().encode(actions.queued)) ?? savedQueue
        savedKeeps = (try? JSONEncoder().encode(actions.kept)) ?? savedKeeps
    }

    private var motion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.16) }

    private func navigate(_ step: Int) {
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.url == selected } ?? (step > 0 ? -1 : rows.count)
        let index = max(0, min(rows.count - 1, current + step))
        withAnimation(motion) { selected = rows[index].url }
    }

    private func applyDecision(_ item: FolderItem, keep: Bool) {
        guard !showQueue, !inspectingFolder else { return }
        if item.canBrowse && !keep {
            if let marked = actions.queued[item.url.path] {
                do {
                    try actions.toggleMark(item.url, expected: marked)
                    persist()
                    actionMessage = "Unmarked " + item.url.lastPathComponent
                } catch { actionMessage = error.localizedDescription }
                return
            }
            inspectingFolder = true
            copyTask?.cancel()
            actionMessage = "Checking contents of " + item.url.lastPathComponent + "…"
            let before = actions
            Task {
                defer { inspectingFolder = false; listFocused = true }
                do {
                    actions = try await Task.detached(priority: .userInitiated) {
                        var updated = before
                        try updated.markFolder(item.url)
                        return updated
                    }.value
                    persist()
                    let marked = actions.queued[item.url.path]
                    actionMessage = "Marked folder · " + String(marked?.folder?.files ?? 0) + " files · " + storageSize(marked?.bytes ?? 0)
                } catch { actionMessage = error.localizedDescription }
            }
            return
        }
        guard let stamp = item.stamp else { return }
        do {
            if keep {
                try actions.keep(item.url, expected: stamp)
                withAnimation(motion) { selected = actions.nextFile(after: item, in: rows, displayedOrder: true) }
                actionMessage = "Kept " + item.url.lastPathComponent
            } else {
                try actions.toggleMark(item.url, expected: stamp)
                actionMessage = (actions.queued[item.url.path] == nil ? "Unmarked " : "Marked for deletion: ") + item.url.lastPathComponent
            }
            persist()
            listFocused = true
        } catch { actionMessage = error.localizedDescription }
    }

    private func searchCopy(_ file: URL) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = Self.home.appendingPathComponent("Documents")
        panel.prompt = "Search for copy"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        copyTask?.cancel()
        copyMessage = "Comparing files in " + directory.lastPathComponent + "…"
        let exclusions = Set(actions.queued.keys)
        copyTask = Task {
            let worker = Task.detached(priority: .utility) { try CopySearch.find(file, in: directory, excluding: exclusions) }
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard !Task.isCancelled, selected == file else { return }
            switch result {
            case .success(let found):
                if let url = found.match {
                    actions.copyPaths[file.path] = url.path
                    persist()
                    copyMessage = "Verified identical copy: " + url.path
                }
                else { copyMessage = found.incomplete ? "No match verified. Some files could not be checked." : "No identical copy found among visible files in " + directory.path }
            case .failure(let error): copyMessage = error.localizedDescription
            }
        }
    }

    private func finalizeQueue() async {
        guard !deleting else { return }
        deleting = true
        let paths = actions.queued.keys.sorted()
        var failures: [String] = []
        var removed = 0
        for path in paths {
            let url = URL(fileURLWithPath: path)
            guard let stamp = actions.queued[path] else { continue }
            do {
                let before = actions
                actions = try await Task.detached(priority: .userInitiated) {
                    var updated = before
                    try updated.finalize(url)
                    return updated
                }.value
                deletedBytes += Int(stamp.bytes)
                removed += 1
                persist()
            } catch { failures.append(url.lastPathComponent + ": " + error.localizedDescription) }
            await Task.yield()
        }
        queueMessage = "Deleted " + String(removed) + " items." + (failures.isEmpty ? "" : " Still queued: " + failures.joined(separator: "\n"))
        deleting = false
        load(folder)
    }

    private var queueView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Selected for deletion").font(.title2.bold())
            Text("Items stay in their original locations until you confirm permanent deletion.")
            Text("\(actions.queued.count) items · " + ByteCountFormatter.string(fromByteCount: actions.pendingBytes, countStyle: .file))
            if actions.queued.isEmpty { Text("Use Space to mark a file or folder for deletion.").foregroundStyle(.secondary) }
            List(actions.queued.keys.sorted(), id: \.self) { path in
                HStack {
                    VStack(alignment: .leading) {
                        Text(URL(fileURLWithPath: path).lastPathComponent).bold()
                        Text(path).font(.caption).foregroundStyle(.secondary)
                        if let tree = actions.queued[path]?.folder {
                            Label("Entire folder · \(tree.files) files inside", systemImage: "folder.fill").font(.caption.bold())
                        }
                        QueueActivity(url: URL(fileURLWithPath: path))
                        if actions.protects(URL(fileURLWithPath: path)) {
                            Label("Protected · deletion blocked", systemImage: "lock.fill").font(.caption)
                        }
                        if let copy = actions.copyPaths[path] {
                            Text("Copy to recheck: " + copy).font(.caption)
                        }
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: actions.queued[path]?.bytes ?? 0, countStyle: .file))
                    Button("Preview") {
                        let url = URL(fileURLWithPath: path)
                        showQueue = false
                        load(url.deletingLastPathComponent(), selecting: url)
                    }
                    Button("Remove from queue") { actions.unstage(URL(fileURLWithPath: path)); persist() }
                }
            }
            Text("Total file size permanently deleted: " + ByteCountFormatter.string(fromByteCount: Int64(deletedBytes), countStyle: .file)).font(.caption)
            if !queueMessage.isEmpty { ScrollView { Text(queueMessage).textSelection(.enabled) }.frame(maxHeight: 65) }
            HStack {
                Button("Done") { showQueue = false }
                Spacer()
                Button("Permanently delete selected items…", role: .destructive) { confirming = true }
                    .disabled(actions.queued.isEmpty)
            }
        }.padding(20).frame(minWidth: 640, minHeight: 420).disabled(deleting)
        .interactiveDismissDisabled(deleting)
        .alert("Permanently delete \(actions.queued.count) items?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Delete permanently", role: .destructive) { Task { await finalizeQueue() } }
        } message: {
            Text("This removes selected files, folders and their contents from disk and cannot be undone. Total file size: " + ByteCountFormatter.string(fromByteCount: actions.pendingBytes, countStyle: .file))
        }
    }

    private func load(_ directory: URL, selecting: URL? = nil) {
        if selecting == nil { actionMessage = "" }
        onlyNew = false
        kind = nil
        snapshot = nil
        freeBytes = nil
        preferred = selecting
        folder = directory
        selected = nil
        items = []
        rows = []
        issue = nil
        loading = true
        request = UUID()
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }

    var body: some View {
        let visible = rows
        let groups = Dictionary(grouping: visible, by: \.group)
        let position = visible.firstIndex { $0.url == selected }
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Locations").font(.headline)
                let standard = [Self.home] + ["Downloads", "Documents", "Desktop"].map { Self.home.appendingPathComponent($0, isDirectory: true) }
                let locations = standard.contains { $0.standardizedFileURL.path == folder.standardizedFileURL.path } ? standard : standard + [folder]
                ForEach(locations, id: \.path) { location in
                    let active = location.standardizedFileURL.path == folder.standardizedFileURL.path
                    Button { load(location) } label: {
                        HStack {
                            Label(location.path == Self.home.path ? "Home" : location.lastPathComponent,
                                  systemImage: location.path == Self.home.path ? "house" : "folder")
                            Spacer(minLength: 2)
                            if active { Image(systemName: "chevron.right") }
                        }.padding(6).contentShape(Rectangle())
                        .background(active ? Color.accentColor.opacity(0.23) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    }.buttonStyle(.plain).help(location.path)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
                Button("Open folder…", action: choose)
                Spacer()
                let path = folder.standardizedFileURL.path
                let explicit = actions.protectedFolders.contains(path)
                Button {
                    if explicit { actions.protectedFolders.remove(path) }
                    else { actions.protectedFolders.insert(path) }
                    persist()
                } label: {
                    Label(explicit ? "Unprotect this folder" : "Protect this folder", systemImage: explicit ? "lock.fill" : "lock.open")
                }.disabled(!explicit && actions.protects(folder))
                if actions.protects(folder) { Text("Folder and contents protected").font(.caption).foregroundStyle(.secondary) }
            }.padding().frame(width: 165)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button { load(folder.deletingLastPathComponent()) } label: { Image(systemName: "arrow.up") }
                        .help("Parent folder").disabled(folder.path == "/")
                    Text(folder.lastPathComponent.isEmpty ? "/" : folder.lastPathComponent).font(.headline)
                    Spacer()
                    Button { load(folder) } label: { Image(systemName: "arrow.clockwise") }.help("Refresh")
                }
                Text(folder.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if loading { ProgressView("Reading folder…") }
                else if let issue {
                    Text(issue)
                    Button("Choose folder…", action: choose)
                } else {
                    Text("\(items.count) items · \(items.filter(\.canBrowse).count) folders").font(.callout)
                    if items.isEmpty { Text("This folder is empty.").foregroundStyle(.secondary) }
                }
                if !loading && issue == nil {
                    StorageOverview(items: items, freeBytes: freeBytes, snapshot: snapshot, save: saveReview,
                                    additionsOnly: $onlyNew, kind: $kind, largest: $largest)
                }
                ScrollViewReader { proxy in
                    List(selection: $selected) {
                        ForEach(largest ? (visible.isEmpty ? [] : ["Largest first"]) : groups.keys.sorted(), id: \.self) { group in
                            let members = largest ? visible : groups[group] ?? []
                            Section("\(group) · \(members.count) · " + storageSize(StorageViewData.bytes(members))) {
                                ForEach(members) { item in
                                    HStack {
                                        Image(systemName: FolderItem.symbol(for: item.url, group: item.group))
                                            .foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
                                        Text(item.url.lastPathComponent).lineLimit(1)
                                        Spacer(minLength: 3)
                                        if let bytes = item.stamp?.bytes {
                                            Text(storageSize(bytes)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                        }
                                        if actions.queued[item.url.path] != nil {
                                            Label("Marked", systemImage: "checkmark.square.fill").font(.caption.bold())
                                        } else if let stamp = item.stamp, actions.kept[item.url.path] == stamp {
                                            Image(systemName: "checkmark").accessibilityLabel("Kept")
                                        }
                                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    .padding(.vertical, 2)
                                    .overlay(alignment: .leading) {
                                        if selected == item.url { Capsule().fill(Color.accentColor).frame(width: 3).offset(x: -6).allowsHitTesting(false) }
                                    }
                                    .tag(item.url).id(item.url)
                                    .listRowBackground(selected == item.url ? Color.accentColor.opacity(0.24) : (actions.queued[item.url.path] == nil ? Color.clear : Color.orange.opacity(0.18)))
                                }
                            }
                        }
                    }
                    .focused($listFocused)
                    .onKeyPress(keys: [.leftArrow, .rightArrow, .space, .return], phases: [.down]) { key in
                        guard !showQueue, key.modifiers.isEmpty else { return .ignored }
                        if key.key == .leftArrow { navigate(-1) }
                        else if key.key == .rightArrow { navigate(1) }
                        else if key.key == .return { queueMessage = ""; showQueue = true }
                        else if let row = items.first(where: { $0.url == selected }) {
                            applyDecision(row, keep: false)
                        }
                        return .handled
                    }
                    .onKeyPress(keys: [.return, .space], phases: [.repeat]) { _ in .handled }
                    .onChange(of: selected) { _, url in
                        if let url { proxy.scrollTo(url) }
                    }
                }
                Button {
                    queueMessage = ""
                    showQueue = true
                } label: {
                    Label("Review selected (\(actions.queued.count)) · " + storageSize(actions.pendingBytes), systemImage: "tray.full")
                        .frame(maxWidth: .infinity, minHeight: 24)
                }.buttonStyle(.borderedProminent)
            }.padding().frame(minWidth: 280, idealWidth: 340, maxWidth: 410)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                let item = items.first { $0.url == selected }
                let protection = item.flatMap { item in
                    actions.protects(item.url) ? "You protected this folder and its contents." : item.stamp == nil && !item.canBrowse ? "Packages and links are protected." :
                        (checkedURL == item.url ? protectedReason : "Checking file protection…")
                }
                Text(position.map { "Item \($0 + 1) of \(visible.count)" } ?? "Choose an item").font(.callout.bold())
                HStack {
                    Button {
                        if let item { applyDecision(item, keep: true) }
                    } label: {
                        Label("Keep", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }.buttonStyle(.borderedProminent).tint(.teal)
                    .keyboardShortcut("k", modifiers: .command)
                    .help("Keep and show the next file (⌘K)")
                    .disabled(item?.stamp == nil || item.map { actions.kept[$0.url.path] == $0.stamp } == true)
                    Button(role: .destructive) {
                        if let item { applyDecision(item, keep: false) }
                    } label: {
                        Label(item.map { actions.queued[$0.url.path] != nil } == true ? "Unmark" : "Mark for deletion", systemImage: "checkmark.square")
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }.buttonStyle(.bordered).keyboardShortcut(.delete, modifiers: .command)
                    .help("Mark or unmark this file (Space in the list)")
                    .disabled(item == nil || (protection != nil && item.map { actions.queued[$0.url.path] != nil } != true))
                    Button {
                        do {
                            let url = try actions.undo()
                            persist()
                            actionMessage = "Undid the last action on " + url.lastPathComponent
                            load(url.deletingLastPathComponent(), selecting: url)
                        } catch { actionMessage = error.localizedDescription }
                    } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward").frame(minHeight: 34)
                    }.buttonStyle(.bordered).keyboardShortcut("z", modifiers: .command).disabled(actions.history.isEmpty)
                }
                Text("Arrow keys to browse · Space to mark or unmark · Enter to review selected").font(.caption).foregroundStyle(.secondary)
                if let protection { Text(protection).font(.caption).foregroundStyle(.secondary) }
                if !actionMessage.isEmpty {
                    Text(actionMessage).font(.callout).textSelection(.enabled)
                }
                Divider()
                if let item = items.first(where: { $0.url == selected }) {
                    Text(item.url.lastPathComponent).font(.title2.bold())
                    Text(item.url.path).font(.caption).textSelection(.enabled)
                    if activityURL == item.url, let activity {
                        VStack(alignment: .leading, spacing: 3) {
                            let kept = item.stamp.map { actions.kept[item.url.path] == $0 } ?? false
                            Text(kept ? "You chose Keep" : (activity.suggestKeep() ? "Consider keeping · activity recorded" : "Importance needs your review")).font(.callout.bold())
                            Text("Last used: " + (activity.lastUsed?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown") +
                                 " · Recorded uses: " + (activity.uses.map(String.init) ?? "Unknown"))
                            if let date = activity.modified {
                                Text((item.canBrowse ? "Folder last changed: " : "Last modified: ") + date.formatted(date: .abbreviated, time: .omitted))
                            }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    if item.canBrowse { Button("Open this folder") { load(item.url) } }
                    else {
                        Text(item.group + (item.bytes.map { " · " + ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""))
                        if item.canPreview {
                            Button("Find identical copy in folder…") { searchCopy(item.url) }
                            if !copyMessage.isEmpty { Text(copyMessage).font(.callout).textSelection(.enabled) }
                            FilePreview(url: item.url).id(item.url).transition(.opacity)
                        }
                    }
                } else if !loading && issue == nil && !items.isEmpty {
                    Label(visible.isEmpty ? "No matching items" : "Choose a file to preview", systemImage: "checkmark.circle").font(.title2)
                    Text("Select a row to revisit it.").foregroundStyle(.secondary)
                } else { Text("Select an item to see its details.").foregroundStyle(.secondary) }
                Spacer(minLength: 0)
            }.padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .disabled(inspectingFolder)
        .onChange(of: largest) { _, _ in selectVisible() }
        .onChange(of: onlyNew) { _, _ in selectVisible() }
        .onChange(of: kind) { _, _ in selectVisible() }
        .onChange(of: showQueue) { _, open in if open { copyTask?.cancel() } }
        .sheet(isPresented: $showQueue, onDismiss: { listFocused = true }) { queueView }
        .onChange(of: selected) { _, _ in copyTask?.cancel(); copyMessage = "" }
        .onDisappear { copyTask?.cancel() }
        .onAppear {
            actions.protectedFolders = (try? JSONDecoder().decode(Set<String>.self, from: savedProtection)) ?? []
            actions.copyPaths = (try? JSONDecoder().decode([String: String].self, from: savedCopies)) ?? [:]
            actions.queued = (try? JSONDecoder().decode([String: FileStamp].self, from: savedQueue)) ?? [:]
            actions.kept = (try? JSONDecoder().decode([String: FileStamp].self, from: savedKeeps)) ?? [:]
        }
        .task(id: selected) {
            activityURL = nil
            guard let url = selected else { return }
            let result = await Task.detached(priority: .utility) { ItemActivity.read(url) }.value
            guard !Task.isCancelled, selected == url else { return }
            activity = result
            activityURL = url
        }
        .task(id: selected) {
            checkedURL = nil
            guard let url = selected else { return }
            let reason = await Task.detached(priority: .userInitiated) { LiveActions.protection(url) }.value
            guard !Task.isCancelled, selected == url else { return }
            protectedReason = reason
            checkedURL = url
        }
        .task(id: request) {
            let directory = folder
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    (try FolderItem.list(directory), try? ReviewSnapshot.read(for: directory),
                     try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity)
                }
            }.value
            guard !Task.isCancelled, directory == folder else { return }
            loading = false
            switch result {
            case .success(let payload):
                let (listing, previous, capacity) = payload
                items = listing
                snapshot = previous
                freeBytes = capacity.map(Int64.init)
                updateRows()
                let ordered = rows
                selected = ordered.first { $0.url == preferred }?.url ?? ordered.first { $0.stamp != nil }?.url ?? ordered.first?.url
                if !showQueue { listFocused = true }
            case .failure(let error): issue = error.localizedDescription
            }
        }
    }
}
