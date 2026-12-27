import Foundation

/// How Headroom groups disk use. The grouping follows how agentic coding fills a disk.
public enum Category: String, Codable, CaseIterable, Sendable, Identifiable {
    case builds, caches, vms, models, logs, installers, workspaces, agentData, largeFiles, storage

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .builds: return "Build outputs"
        case .caches: return "Tool caches"
        case .vms: return "VMs & containers"
        case .models: return "Models & datasets"
        case .logs: return "Logs"
        case .installers: return "Installers"
        case .workspaces: return "Workspaces"
        case .agentData: return "Agent history"
        case .storage: return "Apps & media"
        case .largeFiles: return "Large files"
        }
    }

    public var symbol: String {
        switch self {
        case .builds: return "hammer"
        case .caches: return "archivebox"
        case .vms: return "server.rack"
        case .models: return "cpu"
        case .logs: return "text.alignleft"
        case .installers: return "shippingbox"
        case .workspaces: return "folder"
        case .agentData: return "bubble.left.and.text.bubble.right"
        case .storage: return "externaldrive"
        case .largeFiles: return "doc"
        }
    }

    /// How this kind of thing grows, and why it can consume disk space.
    public var explainer: String {
        switch self {
        case .builds:
            return "Agents often give every task or test its own build folder, so the same toolchains get copied again and again. These are rebuilt from source."
        case .caches:
            return "Compilers and package managers keep downloads and intermediate results. Anything removed here is fetched or rebuilt when next needed, so the cost is a slower next build. Caches grow back."
        case .vms:
            return "Each Colima profile or container VM has its own disk that grows with every image and cluster and rarely shrinks. Stopped VMs keep their space. `colima delete` keeps the data disk unless you pass --data."
        case .models:
            return "Model weights and datasets downloaded for experiments. They are large, slow to fetch again and easy to forget."
        case .logs:
            return "A retry loop with no limit can write forever. Port-forward loops can repeatedly log the same connection error."
        case .installers:
            return "Disk images and downloaded app updates that stay behind after installing."
        case .workspaces:
            return "One folder per agent task or project. Old runs are often the biggest thing on the disk, but they can hold commits and files that exist nowhere else, so Headroom checks git before offering to remove one."
        case .agentData:
            return "Chat history, memory and settings kept by coding agents. Headroom shows the size and never deletes it."
        case .storage:
            return "Applications, app support, media folders and Trash. These totals are read-only. Open a row in Finder to manage it."
        case .largeFiles:
            return "Files of at least 100 MB that don't belong to any other group."
        }
    }
}

public enum Verdict: String, Codable, Sendable, CaseIterable {
    /// Rebuilds or downloads itself again.
    case safe
    /// Might hold something that matters. Needs a person to look.
    case review
    /// A process or login job is using it.
    case inUse
    /// Removing it would lose work or free little.
    case keep

    public var label: String {
        switch self {
        case .safe: return "Safe to remove"
        case .review: return "Check first"
        case .inUse: return "In use"
        case .keep: return "Leave alone"
        }
    }
}

public enum CleanupKind: Codable, Hashable, Sendable {
    case delete
    case deleteContents
    case trash
    case truncate
    case command([String])
    case colima(String)
    case gitWorktreeRemove
    case nothing

    public var summary: String {
        switch self {
        case .delete: return "Delete permanently"
        case .deleteContents: return "Empty the folder"
        case .trash: return "Move to the Trash"
        case .truncate: return "Empty the file (it stays in place)"
        case .command(let argv): return "Run `\(argv.joined(separator: " "))`"
        case .colima(let profile): return "Run `colima delete --data \(profile)`"
        case .gitWorktreeRemove: return "Remove the git worktree (branch and commits stay)"
        case .nothing: return "Nothing to do"
        }
    }

    /// Whether the action destroys something that cannot be put back from the Trash.
    public var isPermanent: Bool {
        switch self {
        case .trash, .nothing: return false
        default: return true
        }
    }
}

public struct Item: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var category: Category
    public var title: String
    public var paths: [String]
    /// Bytes counted toward this category. Never overlaps another item.
    public var bytes: Int64
    /// Size of the whole folder, including items listed separately inside it.
    public var totalBytes: Int64
    public var files: Int
    public var modified: Date?
    public var verdict: Verdict
    public var cleanup: CleanupKind
    /// One line saying why it has this verdict.
    public var detail: String
    public var notes: [String]
    public var projectMarkers: [String]?
    public var tags: Set<String>

    public init(id: String, category: Category, title: String, paths: [String], bytes: Int64 = 0,
                totalBytes: Int64 = 0, files: Int = 0, modified: Date? = nil, verdict: Verdict,
                cleanup: CleanupKind, detail: String, notes: [String] = [], tags: Set<String> = []) {
        self.id = id
        self.category = category
        self.title = title
        self.paths = paths
        self.bytes = bytes
        self.totalBytes = max(totalBytes, bytes)
        self.files = files
        self.modified = modified
        self.verdict = verdict
        self.cleanup = cleanup
        self.detail = detail
        self.notes = notes
        self.tags = tags
    }

    public var path: String { paths.first ?? "" }

    public var canClean: Bool { (verdict == .safe || verdict == .review) && cleanup != .nothing }
}

public struct VolumeInfo: Codable, Hashable, Sendable {
    public var total: Int64
    public var free: Int64
    public var used: Int64 { total - free }

    public init(total: Int64, free: Int64) {
        self.total = total
        self.free = free
    }

    public static func current(path: String = NSHomeDirectory()) -> VolumeInfo {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return VolumeInfo(total: 0, free: 0) }
        let block = Int64(fs.f_bsize)
        return VolumeInfo(total: Int64(fs.f_blocks) * block, free: Int64(fs.f_bavail) * block)
    }
}

public struct WeekBucket: Codable, Hashable, Sendable {
    public var start: Date
    /// Keyed by `Category.rawValue`, plus "other".
    public var bytes: [String: Int64]
    public var total: Int64 { bytes.values.reduce(0, +) }
}

/// A long-running process worth knowing about even though it isn't a file.
public struct ProcessNote: Codable, Hashable, Sendable {
    public var title: String
    public var detail: String
}

public struct ScanResult: Codable, Sendable {
    public var date: Date
    public var seconds: Double
    public var volume: VolumeInfo
    public var items: [Item]
    public var weeks: [WeekBucket]
    public var unreadable: [String]
    public var filesScanned: Int
    public var processNotes: [ProcessNote]
    public var baseline: ScanBaseline? = nil

    public func items(in category: Category) -> [Item] {
        items.filter { $0.category == category }.sorted { $0.totalBytes > $1.totalBytes }
    }

    public func bytes(in category: Category) -> Int64 {
        items.reduce(0) { $0 + ($1.category == category ? $1.bytes : 0) }
    }

    /// Extend the normal selection only to stale installers and unrecognized caches.
    public var deepCleanup: [Item] {
        items.filter { item in
            guard item.canClean else { return false }
            if item.verdict == .safe { return true }
            guard item.paths.count == 1, let changed = item.modified,
                  date.timeIntervalSince(changed) >= 30 * 86_400 else { return false }
            return item.category == .installers || item.tags.contains("unknown-cache")
        }
    }

    public func safeBytes(in category: Category? = nil) -> Int64 {
        items.reduce(0) { sum, item in
            guard item.verdict == .safe, item.cleanup != .nothing,
                  category == nil || item.category == category else { return sum }
            return sum + item.bytes
        }
    }
}

public enum Format {
    /// Decimal units, matching Finder.
    public static func bytes(_ value: Int64) -> String {
        let v = Double(value)
        if abs(v) >= 100e9 { return String(format: "%.0f GB", v / 1e9) }
        if abs(v) >= 1e9 { return String(format: "%.1f GB", v / 1e9) }
        if abs(v) >= 1e6 { return String(format: "%.0f MB", v / 1e6) }
        if abs(v) >= 1e3 { return String(format: "%.0f KB", v / 1e3) }
        return "\(value) B"
    }

    public static func tilde(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    public static func age(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let days = Int(now.timeIntervalSince(date) / 86_400)
        if days <= 0 { return "today" }
        if days == 1 { return "yesterday" }
        if days < 14 { return "\(days) days ago" }
        if days < 60 { return "\(days / 7) weeks ago" }
        if days < 730 { return "\(days / 30) months ago" }
        return "\(days / 365) years ago"
    }

    public static func day(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "MMM d"
        return f.string(from: date)
    }
}
