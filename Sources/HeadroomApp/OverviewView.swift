import AppKit
import HeadroomCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            OverviewContent()
                .padding(24)
                .frame(maxWidth: 960, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .navigationTitle("Overview")
    }
}

struct OverviewContent: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            if model.isScanning {
                Card {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading) {
                            Text("Scanning · \(model.scannedFiles.formatted()) files")
                            Text(model.scanStage).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
            if let result = model.result {
                accessCard(result)
                let candidates = result.deepCleanup
                if !candidates.isEmpty {
                    Card(title: "Deep cleanup") {
                        HStack(spacing: 18) {
                            Text("Includes safe items plus installers and unfamiliar caches unchanged for 30 days. Review before deleting.")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Review " + Format.bytes(candidates.reduce(0) { $0 + $1.bytes }) + "…") {
                                model.review(candidates)
                            }.disabled(model.isScanning)
                        }
                    }
                }
                ScanChangesView(result: result)
                UsageCard(result: result)
                if !model.insights.isEmpty { suggestions }
                Card(title: "When today's files arrived") { ArrivalChart(weeks: result.weeks) }
                Card(title: "Free space over time") {
                    FreeSpaceChart(history: model.history, threshold: model.preferences.lowSpaceBytes,
                                   total: model.volume.total)
                }
                footer(result)
            } else if !model.isScanning {
                welcome
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Format.bytes(model.volume.free)).font(.system(size: 52, weight: .semibold))
                Text("free of \(Format.bytes(model.volume.total))").font(.title3).foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: model.isLow ? "exclamationmark.octagon.fill" : "checkmark.circle.fill")
                        .foregroundStyle(model.isLow ? Insight.Level.critical.tint : Insight.Level.good.tint)
                    Text(model.isLow ? "Low on space" : "Enough room")
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            Text("Warns below \(model.preferences.lowSpaceGB) GB"
                 + (model.result.map { " · last scan \(Format.age($0.date))" } ?? ""))
                .foregroundStyle(.secondary)
        }
    }

    /// Without these folders the scan misses most agent workspaces.
    @ViewBuilder private func accessCard(_ result: ScanResult) -> some View {
        let home = model.config.home
        let missing = ["Documents", "Desktop", "Downloads"].filter { result.unreadable.contains(home + "/" + $0) }
        if !missing.isEmpty {
            Card(title: "Headroom couldn't read \(missing.joined(separator: " and "))") {
                Text("This scan is incomplete. Turn Headroom on under Privacy & Security → Files and Folders, then scan again.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Privacy settings") {
                    let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
                    if let url = URL(string: address) { NSWorkspace.shared.open(url) }
                }
            }
        }
    }

    private var welcome: some View {
        Card(title: "Scan this Mac") {
            Text("Headroom looks through your home folder and temporary folders for build outputs, caches, VMs, models, logs and agent workspaces. Nothing is changed by scanning.")
            Text("macOS will ask to let Headroom read your Documents, Desktop and Downloads folders. Codex keeps its workspaces in Documents.")
                .foregroundStyle(.secondary)
            Button("Scan now") { model.scan() }.buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    private var suggestions: some View {
        Card(title: "Worth doing") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(model.insights.prefix(8).enumerated()), id: \.element.id) { index, insight in
                    if index > 0 { Divider().padding(.vertical, 9) }
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: insight.level.symbol).foregroundStyle(insight.level.tint).frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(insight.title).fontWeight(.medium)
                            Text(insight.detail).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 12)
                        if insight.showsRules {
                            Button("Agent rules") { model.pane = .rules }
                        } else if let category = insight.category {
                            Button("Show") { model.pane = .category(category) }
                        }
                    }
                }
            }
        }
    }

    private func footer(_ result: ScanResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(result.filesScanned.formatted()) files in \(Int(result.seconds)) seconds. Includes app and media totals. Only selected Library folders are scanned.")
            if !result.unreadable.isEmpty {
                Text("macOS kept \(result.unreadable.count) folder\(result.unreadable.count == 1 ? "" : "s") private.")
                    .help(result.unreadable.map { Format.tilde($0) }.joined(separator: "\n"))
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

/// One thin bar for the whole disk, with each part named and measured beside it.
struct UsageCard: View {
    @Environment(AppModel.self) private var model
    var result: ScanResult

    private struct Part: Identifiable {
        var id: String
        var label: String
        var bytes: Int64
        var color: Color
        var safe: Int64 = 0
        var category: Category?
    }

    private var parts: [Part] {
        let order: [Category] = [.workspaces, .builds, .vms, .caches, .models, .logs, .installers, .agentData, .largeFiles, .storage]
        var parts = order.compactMap { category -> Part? in
            let bytes = result.bytes(in: category)
            guard bytes > 0 else { return nil }
            return Part(id: category.rawValue, label: category.title, bytes: bytes, color: category.series.color,
                        safe: result.safeBytes(in: category), category: category)
        }
        let listed = parts.reduce(0) { $0 + $1.bytes }
        parts.append(Part(id: "unlisted", label: "macOS and everything else",
                          bytes: max(0, result.volume.used - listed), color: Series.unlisted))
        return parts
    }

    var body: some View {
        Card(title: "What's using it") {
            GeometryReader { proxy in
                let total = max(1, result.volume.total)
                let shown = parts.filter { Double($0.bytes) / Double(total) > 0.002 }
                let room = proxy.size.width - CGFloat(shown.count) * 2
                HStack(spacing: 2) {
                    ForEach(shown) { part in
                        Rectangle().fill(part.color)
                            .frame(width: max(2, room * CGFloat(part.bytes) / CGFloat(total)))
                            .help("\(part.label): \(Format.bytes(part.bytes))")
                    }
                    Rectangle().fill(Series.free).help("Free: \(Format.bytes(result.volume.free))")
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            .accessibilityElement()
            .accessibilityLabel(parts.map { "\($0.label) \(Format.bytes($0.bytes))" }.joined(separator: ", "))

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                ForEach(parts) { part in
                    GridRow {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 2).fill(part.color).frame(width: 10, height: 10)
                            if let category = part.category {
                                Button { model.pane = .category(category) } label: {
                                    HStack(spacing: 4) {
                                        Text(part.label)
                                        Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.tertiary)
                                    }
                                }
                                .buttonStyle(.plain)
                            } else {
                                Text(part.label).foregroundStyle(.secondary)
                            }
                        }
                        Text(part.safe > 0 ? "\(Format.bytes(part.safe)) safe to remove" : "")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Text(Format.bytes(part.bytes)).monospacedDigit().gridColumnAlignment(.trailing)
                    }
                }
            }
        }
    }
}
