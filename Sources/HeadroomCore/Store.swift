import Foundation

/// Free space at a moment, so growth can be seen over time.
public struct Snapshot: Codable, Hashable, Sendable, Identifiable {
    public var date: Date
    public var total: Int64
    public var free: Int64
    public var categories: [String: Int64]
    /// Size of each listed log file, for spotting runaway writers.
    public var logs: [String: Int64]
    /// "scan", "sample", "cleanup" or "imported".
    public var kind: String
    public var id: Date { date }

    public init(date: Date = Date(), total: Int64, free: Int64, categories: [String: Int64] = [:],
                logs: [String: Int64] = [:], kind: String) {
        self.date = date
        self.total = total
        self.free = free
        self.categories = categories
        self.logs = logs
        self.kind = kind
    }
}

public struct ActivityEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var title: String
    public var action: String
    public var paths: [String]
    public var bytes: Int64
    public var ok: Bool
    public var message: String

    public init(title: String, action: String, paths: [String], bytes: Int64, ok: Bool, message: String) {
        id = UUID()
        date = Date()
        self.title = title
        self.action = action
        self.paths = paths
        self.bytes = bytes
        self.ok = ok
        self.message = message
    }
}

/// Shared by the app and the command-line tool.
public struct Preferences: Codable, Hashable, Sendable {
    /// Warn below this much free space. A large agent run can use well over 100 GB.
    public var lowSpaceGB = 150
    public var rescanHours = 24
    public var notify = false
    public var protectedPaths: [String] = []
    public var workspaceRoots: [String] = []
    public init() {}

    public var lowSpaceBytes: Int64 { Int64(lowSpaceGB) * 1_000_000_000 }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        lowSpaceGB = try values.decodeIfPresent(Int.self, forKey: .lowSpaceGB) ?? 150
        rescanHours = try values.decodeIfPresent(Int.self, forKey: .rescanHours) ?? 24
        notify = try values.decodeIfPresent(Bool.self, forKey: .notify) ?? false
        protectedPaths = try values.decodeIfPresent([String].self, forKey: .protectedPaths) ?? []
        workspaceRoots = try values.decodeIfPresent([String].self, forKey: .workspaceRoots) ?? []
    }

    /// Where to scan, honouring the settings. `HEADROOM_HOME` points at a test folder instead.
    public func scanConfig() -> ScanConfig {
        if let home = ProcessInfo.processInfo.environment["HEADROOM_HOME"], !home.isEmpty {
            var config = ScanConfig(home: home, workspaceRoots: workspaceRoots, protectedPaths: protectedPaths)
            config.queryColima = false
            return config
        }
        return ScanConfig.standard(protected: protectedPaths, workspaceRoots: workspaceRoots)
    }
}

/// Headroom's own small data folder.
public struct Store: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else if let override = ProcessInfo.processInfo.environment["HEADROOM_DATA_DIR"], !override.isEmpty {
            self.directory = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            self.directory = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support/Headroom", isDirectory: true)
        }
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private var preferencesURL: URL { directory.appendingPathComponent("settings.json") }

    public func preferences() -> Preferences {
        guard let data = try? Data(contentsOf: preferencesURL),
              let saved = try? Self.decoder.decode(Preferences.self, from: data) else { return Preferences() }
        return saved
    }

    public func save(_ preferences: Preferences) {
        try? ensureDirectory()
        try? Self.encoder.encode(preferences).write(to: preferencesURL, options: .atomic)
    }

    private var scanURL: URL { directory.appendingPathComponent("last-scan.json") }
    private var historyURL: URL { directory.appendingPathComponent("history.jsonl") }
    private var activityURL: URL { directory.appendingPathComponent("activity.jsonl") }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    public func save(_ result: ScanResult) throws {
        try ensureDirectory()
        try Self.encoder.encode(result).write(to: scanURL, options: .atomic)
    }

    public func lastScan() -> ScanResult? {
        guard let data = try? Data(contentsOf: scanURL) else { return nil }
        return try? Self.decoder.decode(ScanResult.self, from: data)
    }

    private func appendLine<T: Encodable>(_ value: T, to url: URL, keeping limit: Int) {
        do {
            try ensureDirectory()
            var line = try Self.encoder.encode(value)
            line.append(0x0A)
            var existing = (try? Data(contentsOf: url)) ?? Data()
            existing.append(line)
            let lines = existing.split(separator: 0x0A)
            if lines.count > limit {
                existing = Data(lines.suffix(limit).joined(separator: [0x0A]))
                existing.append(0x0A)
            }
            try existing.write(to: url, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("headroom: could not save \(url.lastPathComponent): \(error)\n".utf8))
        }
    }

    private func readLines<T: Decodable>(_ type: T.Type, from url: URL) -> [T] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? Self.decoder.decode(T.self, from: Data($0)) }
    }

    public func append(_ snapshot: Snapshot) { appendLine(snapshot, to: historyURL, keeping: 3000) }

    public func history() -> [Snapshot] {
        readLines(Snapshot.self, from: historyURL).sorted { $0.date < $1.date }
    }

    public func append(_ entry: ActivityEntry) { appendLine(entry, to: activityURL, keeping: 2000) }

    public func activity() -> [ActivityEntry] {
        readLines(ActivityEntry.self, from: activityURL).sorted { $0.date > $1.date }
    }

    /// Records a finished scan as both the latest result and a point in history.
    public func record(_ result: ScanResult) throws {
        var result = result
        if let previous = lastScan(), previous.date < result.date { result.baseline = ScanBaseline(previous) }
        try save(result)
        var categories: [String: Int64] = [:]
        for category in Category.allCases { categories[category.rawValue] = result.bytes(in: category) }
        var logs: [String: Int64] = [:]
        for item in result.items(in: .logs) where item.paths.count == 1 { logs[item.path] = item.bytes }
        append(Snapshot(date: result.date, total: result.volume.total, free: result.volume.free,
                        categories: categories, logs: logs, kind: "scan"))
    }
}
