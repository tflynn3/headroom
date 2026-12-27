import HeadroomCore
import SwiftUI

extension Item {
    var changed: Date { modified ?? .distantPast }
    var statusRank: Int { Verdict.allCases.firstIndex(of: verdict) ?? 9 }
    var whereText: String {
        guard paths.count > 1 else { return Format.tilde(path) }
        // Name the folder most of them sit in, looking four levels down.
        let folders = paths.map { $0.split(separator: "/").dropLast().prefix(4).joined(separator: "/") }
        let counts = Dictionary(folders.map { ($0, 1) }, uniquingKeysWith: +)
        guard let top = counts.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), top.value * 2 >= paths.count else {
            return "\(paths.count) places"
        }
        return "\(paths.count) places, \(top.value == paths.count ? "all" : "most") in \(Format.tilde("/" + top.key))"
    }
}

struct CategoryView: View {
    var category: Category
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var focus: Item.ID?
    @State private var sortOrder = [KeyPathComparator(\Item.totalBytes, order: .reverse)]

    private var items: [Item] { model.items(in: category).sorted(using: sortOrder) }
    private var visible: [Item] {
        query.isEmpty ? items : items.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.path.localizedCaseInsensitiveContains(query)
        }
    }
    private var chosen: [Item] { items.filter { model.checked.contains($0.id) } }

    var body: some View {
        let selected = focus.flatMap { id in items.first { $0.id == id } }
        ZStack {
            categoryList
                .opacity(category == .workspaces && selected != nil ? 0 : 1)
                .allowsHitTesting(category != .workspaces || selected == nil)
                .accessibilityHidden(category == .workspaces && selected != nil)
            if category == .workspaces, let selected {
                WorkspaceView(item: selected) { focus = nil }
                    .id(selected.id)
            }
        }
        .navigationTitle(category.title)
    }

    private var categoryList: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header
                Divider()
                if items.isEmpty {
                    ContentUnavailableView(model.result == nil ? "No scan yet" : "Nothing here",
                                           systemImage: category.symbol,
                                           description: Text(model.result == nil ? "Run a scan from the toolbar."
                                                             : "The last scan found nothing in this group."))
                        .frame(maxHeight: .infinity)
                } else {
                    GeometryReader { bounds in
                        table.frame(width: bounds.size.width, height: bounds.size.height)
                    }
                    Divider()
                    if category != .storage { footer }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if category != .workspaces, let item = items.first(where: { $0.id == focus }) {
                Divider()
                ItemDetail(item: item) { focus = nil }
                    .frame(width: 290)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .onAppear {
            if let id = model.inspectedItem { focus = id; model.inspectedItem = nil }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(category.title).font(.title2.weight(.semibold))
                Text(Format.bytes(model.result?.bytes(in: category) ?? 0)).font(.title3).foregroundStyle(.secondary)
                if category == .workspaces {
                    Spacer()
                    TextField("Find workspace by name or path", text: $query)
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 245)
                }
                if let safe = model.result?.safeBytes(in: category), safe > 0 {
                    Text("· \(Format.bytes(safe)) safe to remove").foregroundStyle(.secondary)
                }
            }
            if category == .workspaces {
                Text("Select a workspace to explore folders, largest files and file types. Row sizes include nested build outputs and caches. The category total excludes data counted elsewhere.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text(category.explainer).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var table: some View {
        let visible = visible
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer().frame(width: 20)
                sortButton("Name", key: \.title).frame(maxWidth: .infinity, alignment: .leading)
                sortButton("Size", key: \.totalBytes).frame(width: 65, alignment: .trailing)
                sortButton("Changed", key: \.changed).frame(width: 83, alignment: .leading)
                sortButton("Status", key: \.statusRank).frame(width: 122, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    if visible.isEmpty { Text("No matching workspaces").foregroundStyle(.secondary).padding() }
                    ForEach(visible) { item in
                        HStack(spacing: 8) {
                            Toggle("Select \(item.title)", isOn: Binding(
                                get: { model.checked.contains(item.id) },
                                set: { on in
                                    if on { model.checked.insert(item.id) } else { model.checked.remove(item.id) }
                                    if category != .workspaces { focus = item.id }
                                }))
                                .labelsHidden().toggleStyle(.checkbox).disabled(!item.canClean)
                                .frame(width: 20)
                            Button {
                                focus = item.id
                            } label: {
                                HStack(spacing: 8) {
                                    ArtifactIcon(item: item)
                                    VStack(alignment: .leading) {
                                        Text(item.title)
                                        Text(item.whereText).font(.caption).foregroundStyle(.secondary)
                                    }
                                    .lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(Format.bytes(item.totalBytes)).frame(width: 65, alignment: .trailing)
                                    Text(Format.age(item.modified)).frame(width: 83, alignment: .leading)
                                    VerdictBadge(verdict: item.verdict).frame(width: 122, alignment: .leading)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .help(item.detail)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(focus == item.id ? Color.accentColor.opacity(0.18) : .clear)
                        .contextMenu {
                            if item.canArchive { ArchiveButton(item: item) }
                            Button("Show in Finder") { reveal(item.path) }
                            Button("Copy path") { copyToClipboard(item.paths.joined(separator: "\n")) }
                        }
                        Divider()
                    }
                }
            }
        }
    }

    private func sortButton<Value: Comparable>(_ title: String, key: KeyPath<Item, Value> & Sendable) -> some View {
        let forward = KeyPathComparator(key)
        let reverse = KeyPathComparator(key, order: .reverse)
        let active = sortOrder.first
        return Button {
            sortOrder = [active == forward ? reverse : forward]
        } label: {
            HStack(spacing: 2) {
                Text(title)
                if active == forward || active == reverse {
                    Image(systemName: active == forward ? "chevron.up" : "chevron.down")
                }
            }
        }
        .font(.caption).buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(chosen.isEmpty ? "\(items.count) item\(items.count == 1 ? "" : "s")"
                                : "\(chosen.count) selected · \(Format.bytes(chosen.reduce(0) { $0 + $1.totalBytes }))")
                .foregroundStyle(.secondary)
            Spacer()
            if category != .workspaces {
                Button("Select safe") {
                    for item in items where item.verdict == .safe && item.canClean { model.checked.insert(item.id) }
                }
                .disabled(!items.contains { $0.verdict == .safe && $0.canClean })
            }
            Button("Clear") { for item in items { model.checked.remove(item.id) } }
                .disabled(chosen.isEmpty)
            Button("Review cleanup…") { model.review(chosen) }
                .buttonStyle(.borderedProminent)
                .disabled(chosen.isEmpty)
        }
        .padding(12)
    }
}

struct ItemDetail: View {
    var item: Item
    var close: () -> Void

    var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        ArtifactIcon(item: item, size: 30)
                        Text(item.title).font(.headline).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button(action: close) { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .help("Hide details")
                    }
                    VerdictBadge(verdict: item.verdict)
                    Text(item.detail).fixedSize(horizontal: false, vertical: true)
                    ForEach(item.notes, id: \.self) { note in
                        Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                    PatternDetails(item: item)
                    LabeledContent("Size", value: Format.bytes(item.totalBytes))
                    if item.files > 0 { LabeledContent("Files", value: item.files.formatted()) }
                    LabeledContent("Changed", value: Format.age(item.modified))
                    if item.canClean {
                        Divider()
                        Text("Cleaning it would").font(.subheadline.weight(.semibold))
                        Text(item.cleanup.summary).fixedSize(horizontal: false, vertical: true)
                        if item.canArchive { ArchiveButton(item: item) }
                    }
                    Divider()
                    Text("Where").font(.subheadline.weight(.semibold))
                    ForEach(item.paths.prefix(40), id: \.self) { path in
                        HStack(alignment: .top, spacing: 6) {
                            Text(Format.tilde(path)).font(.caption.monospaced()).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Button { reveal(path) } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(.borderless)
                                .help("Show in Finder")
                        }
                    }
                    if item.paths.count > 40 {
                        Text("and \(item.paths.count - 40) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
    }
}

private struct ArchiveButton: View {
    let item: Item
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("Archive to drive…", systemImage: "externaldrive") { model.transfer = .archive(item) }
            .disabled(model.isScanning)
    }
}
