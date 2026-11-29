import Foundation

public struct Insight: Identifiable, Hashable, Sendable {
    public enum Level: Int, Sendable { case critical, warning, good, info }

    public var id: String
    public var level: Level
    public var title: String
    public var detail: String
    /// The list this suggestion is about.
    public var category: Category?
    /// Points at the agent rules rather than a list.
    public var showsRules = false
}

public enum Insights {
    public static func make(_ result: ScanResult, history: [Snapshot], free: Int64? = nil,
                            lowSpace: Int64) -> [Insight] {
        var found: [Insight] = []
        func add(_ id: String, _ level: Insight.Level, _ title: String, _ detail: String,
                 _ category: Category? = nil, rules: Bool = false) {
            found.append(Insight(id: id, level: level, title: title, detail: detail, category: category,
                                 showsRules: rules))
        }
        let available = free ?? result.volume.free

        if available < lowSpace {
            add("low", .critical, "Space is low: \(Format.bytes(available)) free",
                "Check available space before starting another large build.", .builds)
        }

        // Logs that grew since the last scan are usually a loop that never gives up.
        let scans = history.filter { $0.kind == "scan" }
        if scans.count >= 2, let previous = scans.dropLast().last {
            for item in result.items(in: .logs) where item.paths.count == 1 {
                guard let before = previous.logs[item.path], item.bytes - before > 100_000_000 else { continue }
                add("log:" + item.path, .warning, "\(item.title) grew \(Format.bytes(item.bytes - before))",
                    "Since \(Format.day(previous.date)). Look for a retry loop with no delay or limit.", .logs, rules: false)
            }
        }
        let huge = result.items(in: .logs).filter { $0.totalBytes >= 1_000_000_000 }
        if !huge.isEmpty {
            add("biglogs", .warning, "\(Format.bytes(huge.reduce(0) { $0 + $1.totalBytes })) of logs over 1 GB each",
                "Logs this size usually mean something is repeating the same error.", .logs)
        }

        if let earlier = history.first(where: { result.date.timeIntervalSince($0.date) < 8 * 86_400 && $0.date < result.date }) {
            let grew = earlier.free - available
            if grew > 20_000_000_000 {
                var mostly = ""
                if let previous = scans.last(where: { $0.date < result.date }), !previous.categories.isEmpty {
                    let deltas = Category.allCases.map { ($0, result.bytes(in: $0) - (previous.categories[$0.rawValue] ?? 0)) }
                    if let top = deltas.max(by: { $0.1 < $1.1 }), top.1 > 5_000_000_000 {
                        mostly = " Mostly \(top.0.title.lowercased()) (+\(Format.bytes(top.1)))."
                    }
                }
                add("growth", .warning, "Disk use grew \(Format.bytes(grew)) since \(Format.day(earlier.date))",
                    "Free space was \(Format.bytes(earlier.free)) then.\(mostly)")
            }
        }

        let safe = result.items.filter { $0.verdict == .safe && $0.cleanup != .nothing }
        let safeBytes = safe.reduce(0) { $0 + $1.bytes }
        if safeBytes >= 1_000_000_000 {
            let top = safe.sorted { $0.bytes > $1.bytes }.prefix(3).map { "\($0.title) \(Format.bytes($0.bytes))" }
            let biggest = Category.allCases.max { result.safeBytes(in: $0) < result.safeBytes(in: $1) }
            add("safe", .good, "\(Format.bytes(safeBytes)) is safe to remove",
                "All of it rebuilds or downloads again. Biggest: \(top.joined(separator: ", ")).", biggest)
        }

        let stopped = result.items(in: .vms).filter { $0.verdict == .review }
        if !stopped.isEmpty {
            let names = stopped.map { $0.title.replacingOccurrences(of: "Colima ", with: "") }.joined(separator: ", ")
            add("vms", .info, "\(stopped.count) stopped VM\(stopped.count == 1 ? "" : "s") hold\(stopped.count == 1 ? "s" : "") \(Format.bytes(stopped.reduce(0) { $0 + $1.bytes }))",
                "\(names). Delete the ones you're finished with.", .vms)
        }

        let bazel = result.items.filter { $0.tags.contains("bazel") }
        let roots = bazel.reduce(0) { $0 + $1.paths.count }
        if roots >= 3 {
            add("bazel", .warning, "\(roots) separate Bazel output roots",
                "Each one copies Bazel and its dependencies. Have agents share one.", .builds, rules: true)
        }

        let models = result.bytes(in: .models)
        if models >= 5_000_000_000 {
            add("models", .info, "\(Format.bytes(models)) of models and datasets",
                "Keep the ones you're using; the rest can usually be downloaded again.", .models)
        }

        let local = result.items(in: .workspaces).filter { $0.tags.contains("local-work") && !$0.tags.contains("group") }
        if !local.isEmpty {
            add("local", .info, "\(local.count) workspace\(local.count == 1 ? "" : "s") hold\(local.count == 1 ? "s" : "") work only on this Mac",
                "Commits or changes with no copy elsewhere. Push them; a disk cleanup or failure would lose them.", .workspaces)
        }

        for (index, note) in result.processNotes.enumerated() {
            add("process\(index)", .info, note.title, note.detail)
        }

        return found.enumerated().sorted {
            $0.element.level == $1.element.level ? $0.offset < $1.offset : $0.element.level.rawValue < $1.element.level.rawValue
        }.map(\.element)
    }
}
