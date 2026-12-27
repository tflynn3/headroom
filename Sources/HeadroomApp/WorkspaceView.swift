import HeadroomCore
import SwiftUI

struct WorkspaceView: View {
    let item: Item
    let close: () -> Void
    @State private var version = UUID()
    @State private var details = false
    @State private var tree: WorkspaceTree?
    @State private var count = 0
    @State private var failure: String?
    @State private var pathIndex = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button("Workspaces", systemImage: "chevron.left", action: close)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                VerdictBadge(verdict: item.verdict)
                Button("Details", systemImage: "info.circle") { details.toggle() }
                    .popover(isPresented: $details) {
                        ItemDetail(item: item) { details = false }.frame(width: 320, height: 450)
                    }
                Button("Refresh", systemImage: "arrow.clockwise") { version = UUID() }
                    .help("Measure this workspace again")
            }.padding(16)
            if item.paths.count > 1 {
                Picker("Workspace", selection: $pathIndex) {
                    ForEach(item.paths.indices, id: \.self) { i in Text(Format.tilde(item.paths[i])).tag(i) }
                }.padding(.horizontal).padding(.bottom, 8)
            }
            Divider()
            if let tree {
                WorkspaceContents(tree: tree, scanned: item.paths.count == 1 ? item.totalBytes : nil)
                    .id(version)
            } else if let failure {
                ContentUnavailableView("Workspace unavailable", systemImage: "folder.badge.questionmark",
                                       description: Text(failure + " Check access or run a new scan."))
            } else {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Measuring " + item.title).font(.headline)
                    Text("\(count.formatted()) entries checked").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: pathIndex) { version = UUID() }
        .task(id: version) {
            failure = nil
            tree = nil
            count = 0
            let path = item.paths[pathIndex], request = version
            let work = Task.detached(priority: .userInitiated) {
                try WorkspaceTree.measure(path) { total in
                    Task { @MainActor in if version == request { count = total } }
                }
            }
            await withTaskCancellationHandler {
                do {
                    let snapshot = try await work.value
                    if !Task.isCancelled { tree = snapshot }
                } catch {
                    if !Task.isCancelled { failure = error.localizedDescription }
                }
            } onCancel: { work.cancel() }
        }
    }
}

private struct WorkspaceContents: View {
    let tree: WorkspaceTree
    let scanned: Int64?
    private enum Mode: String, CaseIterable { case folders = "Contents", files = "Largest files", types = "File types" }
    private struct Selection: Hashable {
        var folder = 0
        var mode = Mode.folders
        var type: String?
    }
    @State private var selection = Selection()
    @State private var rows: [Int] = []
    @State private var types: [WorkspaceTree.FileType] = []
    @State private var loading = true
    @State private var limit = 150
    @State private var search = ""
    private var folder: WorkspaceTree.Node { tree.nodes[selection.folder] }
    private var showingTypes: Bool { selection.mode == .types && selection.type == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button {
                    if selection.type != nil { selection.type = nil }
                    else if let parent = folder.parent { selection = Selection(folder: parent) }
                } label: { Image(systemName: "arrow.up") }
                .disabled(folder.parent == nil && selection.type == nil)
                .help("Up one level")
                Button {
                    selection = Selection()
                } label: { Image(systemName: "house") }.help("Workspace root")
                VStack(alignment: .leading, spacing: 2) {
                    Text(selection.type ?? folder.name).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                    Text(Format.tilde(tree.fullPath(folder.id))).lineLimit(1).truncationMode(.middle)
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .help(tree.fullPath(folder.id))
                }
                Spacer()
                Button("Finder", systemImage: "folder") { reveal(tree.fullPath(folder.id)) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Format.bytes(folder.bytes)).font(.title.bold())
                Text("\(folder.files.formatted()) files").foregroundStyle(.secondary)
                if folder.id != 0 {
                    Text(percent(folder.bytes, of: tree.nodes[0].bytes) + " of workspace")
                } else if let scanned, scanned != folder.bytes {
                    Text("Last scan · " + Format.bytes(scanned)).foregroundStyle(.secondary)
                        .help("Files may have changed. The main scan also counts shared hard links only once across workspaces.")
                }
                Spacer()
                Text("Changed " + Format.age(folder.modified)).foregroundStyle(.secondary)
            }.lineLimit(1)
            if folder.skipped > 0 {
                Label("Partial total · \(folder.skipped) inaccessible entries or mounted volumes skipped", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.callout)
            }
            HStack {
                Picker("Display", selection: Binding(get: { selection.mode }, set: {
                    selection = Selection(folder: folder.id, mode: $0)
                })) {
                    ForEach(Mode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 360)
                Spacer()
                TextField("Filter by name", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
            }
        }.padding(16)
        Divider()
        if loading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            results.id(selection)
        }
        Divider()
        Text("Allocated space · Shares use the open folder total · Links aren’t followed"
             + (tree.sharedLinks > 0 ? " · Hard links counted once" : ""))
            .font(.caption).foregroundStyle(.secondary).padding(12)
            .task(id: selection) { await loadRows() }
    }

    private func loadRows() async {
        loading = true
        search = ""
        limit = 150
        let current = selection, snapshot = tree
        let result = await Task.detached(priority: .userInitiated) { () -> ([Int], [WorkspaceTree.FileType]) in
            switch current.mode {
            case .folders: return (snapshot.children(of: current.folder), [])
            case .types where current.type == nil: return ([], snapshot.types(in: current.folder))
            default: return (snapshot.files(in: current.folder, type: current.type), [])
            }
        }.value
        guard !Task.isCancelled else { return }
        (rows, types) = result
        loading = false
    }

    private var results: some View {
        let indices = search.isEmpty ? rows : rows.filter { tree.nodes[$0].name.localizedCaseInsensitiveContains(search) }
        let groups = search.isEmpty ? types : types.filter { $0.id.localizedCaseInsensitiveContains(search) }
        let total = showingTypes ? groups.count : indices.count
        return ScrollView {
            LazyVStack(spacing: 0) {
                if total == 0 {
                    Text(search.isEmpty ? "Nothing in this view" : "No matching names").foregroundStyle(.secondary).padding(30)
                }
                if showingTypes {
                    ForEach(groups.prefix(limit)) { group in
                        Button { selection.type = group.id } label: {
                            row(group.id, icon: "doc.on.doc", detail: "\(group.files.formatted()) files",
                                bytes: group.bytes, opens: true)
                        }.buttonStyle(.plain)
                        Divider()
                    }
                } else {
                    ForEach(indices.prefix(limit), id: \.self) { id in
                        entry(tree.nodes[id])
                        Divider()
                    }
                }
                if total > limit {
                    Button("Show more · \((total - limit).formatted()) remaining") { limit += 300 }.padding()
                }
            }.padding(.horizontal, 16)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func entry(_ node: WorkspaceTree.Node) -> some View {
        let path = tree.fullPath(node.id)
        let detail = node.isFolder ? "\(node.files.formatted()) files · " + Format.age(node.modified)
            : selection.mode == .folders ? Format.age(node.modified) : String(path.dropFirst(tree.path.count + 1))
        return HStack {
            Button {
                if node.isFolder { selection = Selection(folder: node.id) }
                else { reveal(path) }
            } label: {
                row(node.name, icon: node.isFolder ? "folder.fill" : node.isLink ? "link" : "doc",
                    detail: detail, bytes: node.bytes, opens: node.isFolder)
            }.buttonStyle(.plain)
            Button { reveal(path) } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.borderless).help("Show in Finder")
        }
        .help(path)
        .contextMenu {
            Button("Show in Finder") { reveal(path) }
            Button("Copy path") { copyToClipboard(path) }
            if let parent = node.parent, parent != selection.folder {
                Button("Open containing folder") { selection = Selection(folder: parent) }
            }
        }
    }

    private func percent(_ value: Int64, of total: Int64) -> String {
        let ratio = Double(value) / Double(max(1, total))
        return value > 0 && ratio < 0.001 ? "<0.1%" : String(format: "%.1f%%", ratio * 100)
    }

    private func row(_ title: String, icon: String, detail: String, bytes: Int64, opens: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(opens ? Color.accentColor : .secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            GeometryReader { box in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.13))
                    Capsule().fill(Color.accentColor)
                        .frame(width: box.size.width * CGFloat(bytes) / CGFloat(max(1, folder.bytes)))
                }
            }.frame(width: 110, height: 7)
            Text(percent(bytes, of: folder.bytes)).foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
            Text(Format.bytes(bytes)).frame(width: 80, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption).opacity(opens ? 0.55 : 0)
        }.monospacedDigit().padding(.vertical, 9).contentShape(Rectangle())
    }
}
