import HeadroomCore
import SwiftUI

/// Shows exactly what will happen, after checking again, before anything is touched.
struct ReviewSheet: View {
    @Environment(AppModel.self) private var model
    @State private var excluded = Set<String>()
    @State private var acknowledged = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.report == nil ? "Review cleanup" : "Cleanup finished").font(.title2.weight(.semibold))
            if let report = model.report {
                result(report)
            } else if let checks = model.checks {
                list(checks)
                footer(checks.filter { !excluded.contains($0.id) })
            } else {
                Spacer()
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Checking what's in use and what git would lose…")
                }
                .frame(maxWidth: .infinity)
                Spacer()
                HStack {
                    Spacer()
                    Button("Cancel") { model.closeReview() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 660, height: 540)
        .interactiveDismissDisabled(model.isCleaning)
    }

    private func list(_ checks: [Check]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(checks.enumerated()), id: \.element.id) { index, check in
                    if index > 0 { Divider().padding(.vertical, 8) }
                    row(check)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    private func row(_ check: Check) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if check.ready {
                Toggle("Include " + check.item.title, isOn: Binding(
                    get: { !excluded.contains(check.id) },
                    set: { include in
                        if include { excluded.remove(check.id) } else { excluded.insert(check.id) }
                        acknowledged = false
                    }
                )).toggleStyle(.checkbox).labelsHidden().disabled(model.isCleaning)
            } else {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(Insight.Level.critical.tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(check.item.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(check.ready ? (check.paths.count == check.item.paths.count ? Format.bytes(check.item.totalBytes) : "Size unknown") : "Skipped").monospacedDigit()
                }
                if check.ready {
                    Text(check.item.cleanup.summary
                         + (check.paths.count == 1 ? " — \(Format.tilde(check.paths[0]))" : " — \(check.paths.count) places"))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(check.warnings.prefix(4)), id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(check.blocked.prefix(4)), id: \.self) { reason in
                    Text("Left alone: \(reason)").font(.caption).foregroundStyle(Insight.Level.critical.tint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if check.blocked.count > 4 {
                    Text("and \(check.blocked.count - 4) more left alone").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func footer(_ checks: [Check]) -> some View {
        let ready = checks.filter(\.ready)
        let needsLook = ready.contains(where: \.needsAcknowledgement)
        // Report mixed or overlapping selections conservatively. Group totals have no per-path breakdown.
        let overlaps = ready.contains { check in
            ready.contains { other in
                other.id != check.id && check.paths.contains { path in
                    other.paths.contains { path == $0 || path.hasPrefix($0 + "/") }
                }
            }
        }
        func size(_ checks: [Check]) -> String {
            if overlaps || checks.contains(where: { $0.paths.count != $0.item.paths.count }) { return "size unknown" }
            return Format.bytes(checks.reduce(0) { $0 + $1.item.totalBytes })
        }
        let trash = ready.filter { $0.item.cleanup == .trash }
        let direct = ready.filter { $0.item.cleanup != .trash }
        let permanent = ready.contains { $0.item.cleanup.isPermanent }
        return VStack(alignment: .leading, spacing: 10) {
            if needsLook {
                Toggle("I've looked at the “Check first” items and want them gone.", isOn: $acknowledged)
                    .toggleStyle(.checkbox)
            }
            HStack {
                VStack(alignment: .leading) {
                    if !trash.isEmpty { Text("To Trash · \(size(trash))") }
                    if !direct.isEmpty { Text("Cleanup targets · \(size(direct))") }
                    if !ready.isEmpty {
                        Text(trash.isEmpty ? "Actual free-space change is measured afterward." : "Trash releases space when emptied.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if permanent {
                        Text("Deletions are permanent.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.isCleaning {
                    ProgressView().controlSize(.small)
                    Text(model.cleaningStage).lineLimit(1).foregroundStyle(.secondary)
                }
                Button("Cancel") { model.closeReview() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isCleaning)
                Button(ready.count == 1 ? "Clean up 1 item" : "Clean up \(ready.count) items", role: .destructive) {
                    model.clean(excluding: excluded)
                }
                .disabled(ready.isEmpty || model.isCleaning || (needsLook && !acknowledged))
            }
        }
    }

    private func result(_ report: CleanReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(Format.bytes(report.freed)) freed").font(.system(size: 34, weight: .semibold))
            Text("Measured on the disk. \(Format.bytes(report.freeAfter)) free now.").foregroundStyle(.secondary)
            if report.entries.contains(where: { $0.action == CleanupKind.trash.summary }) {
                Text("Things moved to the Trash free their space when you empty it.").foregroundStyle(.secondary)
            }
            List(report.entries) { entry in
                HStack {
                    Image(systemName: entry.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(entry.ok ? Verdict.safe.tint : Insight.Level.critical.tint)
                    Text(entry.title).lineLimit(1)
                    Spacer()
                    Text(entry.message).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            HStack {
                Spacer()
                Button("Done") { model.closeReview() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}
