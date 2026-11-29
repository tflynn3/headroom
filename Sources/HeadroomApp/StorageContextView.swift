import AppKit
import SwiftUI
import HeadroomCore

struct ArtifactIcon: View {
    let item: Item
    var size: CGFloat = 22
    private static let cache = NSCache<NSString, NSImage>()

    private var icon: NSImage? {
        guard !item.tags.contains("group") else { return nil }
        let context = ArtifactContext.match(item, path: item.path)
        let key = (context?.name ?? item.path) as NSString
        if let cached = Self.cache.object(forKey: key) { return cached }
        var image: NSImage?
        if let app = context?.app,
           let location = NSWorkspace.shared.fullPath(forApplication: app) {
            image = NSWorkspace.shared.icon(forFile: location)
        }
        if image == nil, let logo = context?.icon {
            let installed = Bundle.main.url(forResource: logo, withExtension: "svg", subdirectory: "Icons")
            let url = installed ?? Bundle.module.url(forResource: logo, withExtension: "svg", subdirectory: "Icons")
            image = url.flatMap(NSImage.init(contentsOf:))
        }
        if image == nil { image = NSWorkspace.shared.icon(forFile: item.path) }
        if let image { Self.cache.setObject(image, forKey: key) }
        return image
    }

    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable().scaledToFit() }
            else { Image(systemName: item.category.symbol) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct ScanChangesView: View {
    let result: ScanResult
    @Environment(AppModel.self) private var model

    private func open(_ item: Item) {
        model.inspectedItem = item.id
        model.pane = .category(item.category)
    }

    private func link(_ item: Item, value: String) -> some View {
        Button { open(item) } label: {
            HStack {
                ArtifactIcon(item: item)
                Text(item.title).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(value).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption2)
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        Card(title: "Since last scan") {
            if let baseline = result.baseline {
                Text("Compared with \(baseline.date.formatted(date: .abbreviated, time: .shortened)). Sizes cover locations measured in both scans.")
                    .font(.caption).foregroundStyle(.secondary)
                let changed = result.items.filter { (result.change($0) ?? 0) != 0 }.sorted {
                    abs(result.change($0) ?? 0) > abs(result.change($1) ?? 0)
                }
                if changed.isEmpty { Text("Comparable locations stayed the same size.") }
                ForEach([true, false], id: \.self) { projects in
                    let rows = changed.filter { ($0.category == .workspaces) == projects }.prefix(4)
                    if !rows.isEmpty {
                        Text(projects ? "Projects" : "Tools and files").font(.subheadline.bold())
                        ForEach(rows) { item in
                            let delta = result.change(item) ?? 0
                            link(item, value: (delta > 0 ? "+" : "−") + Format.bytes(abs(delta)))
                        }
                    }
                }
            } else {
                Text("The next scan will compare project and file sizes with this scan.").foregroundStyle(.secondary)
            }
            let seen = result.items.filter { result.lastCleanup(of: $0, activity: model.activity) != nil }
            if let baseline = result.baseline {
                let firstListed = result.items.filter { !$0.tags.contains("group") && baseline.sizes[$0.id] == nil }
                if !firstListed.isEmpty {
                    Text("Newly listed individually").font(.subheadline.bold())
                    ForEach(firstListed.prefix(3)) { item in link(item, value: Format.bytes(item.totalBytes)) }
                }
            }
            if !seen.isEmpty {
                Divider()
                Text("Seen after cleanup").font(.subheadline.bold())
                ForEach(seen.prefix(4)) { item in link(item, value: "View history") }
            }
        }
    }
}

struct PatternDetails: View {
    let item: Item
    @Environment(AppModel.self) private var model

    var body: some View {
        let matches = Dictionary(grouping: item.paths.compactMap { ArtifactContext.match(item, path: $0) }, by: \.name)
        ForEach(matches.keys.sorted(), id: \.self) { name in
            if let entries = matches[name], let context = entries.first {
                Text(name).font(.subheadline.bold())
                Text(context.explanation)
                Text(entries.count > 1 ? "\(entries.count) matching paths, including \(context.evidence)" : "Matched \(context.evidence)")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
        if let result = model.result {
            if let delta = result.change(item) {
                LabeledContent("Since last scan", value: (delta > 0 ? "+" : "") + Format.bytes(delta))
            }
            if let entry = result.lastCleanup(of: item, activity: model.activity) {
                Text("Seen after cleanup").font(.subheadline.bold())
                Text("\(entry.action) on \(entry.date.formatted()). A later scan found the same path. Emptying a folder or log can leave the path in place.")
            }
            if item.paths.count == 1, let project = result.workspace(containing: item.path) {
                LabeledContent("Inside workspace", value: Format.tilde(project))
            }
            if item.category == .workspaces && item.paths.count == 1 {
                let nested = result.items.filter { child in
                    child.id != item.id && child.paths.count == 1 && child.path.hasPrefix(item.path + "/")
                }.sorted { $0.totalBytes > $1.totalBytes }
                if !nested.isEmpty {
                    Text("Largest items inside").font(.subheadline.bold())
                    ForEach(nested.prefix(4)) { child in
                        LabeledContent(child.title, value: Format.bytes(child.totalBytes)).font(.callout)
                    }
                }
            }
        }
    }
}
