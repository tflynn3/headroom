import Foundation

/// The result of looking at an item again, just before touching it.
public struct Check: Identifiable, Sendable {
    public var item: Item
    /// Paths that passed every check.
    public var paths: [String]
    /// Why some or all paths were refused.
    public var blocked: [String]
    public var warnings: [String]
    public var id: String { item.id }
    public var ready: Bool { !paths.isEmpty }
    /// "Check first" items need a person to say they looked.
    public var needsAcknowledgement: Bool { item.verdict == .review }
}

public enum Guard {
    public static func preflight(_ items: [Item], config: ScanConfig,
                                 processes: ProcessSnapshot? = nil) -> [Check] {
        let running = processes ?? ProcessSnapshot.capture(home: config.home)
        let needsColima = items.contains { if case .colima = $0.cleanup { return true } else { return false } }
        let colima = needsColima && config.queryColima ? DiskScanner.colimaStatus() : [:]
        return items.map { check($0, config: config, processes: running, colima: colima) }
    }

    static func check(_ item: Item, config: ScanConfig, processes: ProcessSnapshot,
                      colima: [String: String]) -> Check {
        var result = Check(item: item, paths: [], blocked: [], warnings: [])
        guard item.canClean else {
            result.blocked.append(item.verdict == .inUse || item.verdict == .keep ? item.detail : "Nothing to do here.")
            return result
        }
        guard processes.complete else {
            result.blocked.append("Couldn't check what's running, so nothing will be removed. Try again.")
            return result
        }
        if item.verdict == .review { result.warnings.append(item.detail) }
        result.warnings += item.notes
        if item.cleanup == .trash { result.warnings.append("Space comes back once you empty the Trash.") }

        if case .colima(let profile) = item.cleanup {
            if colima[profile] != "Stopped" {
                result.blocked.append("The VM must be stopped. Colima reports: \(colima[profile] ?? "unknown profile").")
            } else if let job = processes.loginJobs.first(where: { $0.enabled && $0.startsColima(profile) }) {
                result.blocked.append("The login job \(job.label) would recreate it. Disable it first.")
            } else {
                result.paths = item.paths
            }
            return result
        }

        for path in item.paths {
            if let problem = problem(path, item: item, config: config, processes: processes, warnings: &result.warnings) {
                result.blocked.append("\(Format.tilde(path, home: config.home)): \(problem)")
            } else {
                result.paths.append(path)
            }
        }
        return result
    }

    /// Folders that are never removed or emptied, whatever an item says.
    static func untouchable(_ config: ScanConfig) -> Set<String> {
        let home = config.home
        var set: Set<String> = [home, "/", "/private", "/private/tmp", "/private/var", "/private/var/tmp", "/Users",
                                "/Applications", "/Library", "/System", "/opt", "/opt/homebrew"]
        for relative in [
            "Applications", "Desktop", "Documents", "Documents/Codex", "Downloads", "Library", "Movies", "Music",
            "Pictures", "Public", "go", ".cache", ".config", ".local", ".codex", ".claude", ".t3", ".colima", ".lima",
            ".ssh", "Library/Application Support", "Library/Caches", "Library/Containers", "Library/Developer",
            "Library/Preferences",
        ] {
            set.insert(home + "/" + relative)
        }
        set.formUnion(config.temporaryRoots)
        return set
    }

    /// The reason `path` must not be touched, or `nil` if it may be.
    static func problem(_ path: String, item: Item, config: ScanConfig, processes: ProcessSnapshot,
                        warnings: inout [String]) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard path.hasPrefix("/"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            return "Not a plain absolute path."
        }
        var info = stat()
        guard lstat(path, &info) == 0 else { return "It's already gone." }
        if info.st_mode & S_IFMT == S_IFLNK { return "It's a symbolic link." }
        guard ScanConfig.resolve(path) == path else { return "A folder above it is a symbolic link." }

        let home = config.home
        let managed = [home] + config.temporaryRoots + config.otherRoots + config.workspaceRoots
        guard managed.contains(where: { path.hasPrefix($0 + "/") }) || config.otherRoots.contains(path) else {
            return "It's outside the folders Headroom manages."
        }
        if untouchable(config).contains(path) { return "Headroom never removes this folder." }
        if (path as NSString).deletingLastPathComponent == home + "/Documents/Codex" {
            return "A whole day of Codex tasks. Remove tasks one at a time."
        }
        func overlaps(_ other: String) -> Bool {
            path == other || path.hasPrefix(other + "/") || other.hasPrefix(path + "/")
        }
        for secret in [".ssh", ".gnupg", "Library/Keychains", "Library/Application Support/Headroom"] {
            if overlaps(home + "/" + secret) { return "It holds keys or Headroom's own records." }
        }
        if config.protectedPaths.contains(where: overlaps) { return "You marked it as protected." }
        var parent = stat()
        if lstat((path as NSString).deletingLastPathComponent, &parent) == 0, parent.st_dev != info.st_dev {
            return "It's a mounted volume."
        }
        if path.hasPrefix(home + "/"), path.dropFirst(home.count + 1).split(separator: "/").count < 2,
           item.cleanup != .trash, !item.tags.contains("known") {
            return "Too close to your home folder to delete permanently."
        }
        let isDirectory = info.st_mode & S_IFMT == S_IFDIR

        switch item.cleanup {
        case .truncate:
            return info.st_mode & S_IFMT == S_IFREG ? nil : "It isn't a regular file."
        case .command(let argv):
            if Shell.find(argv[0]) == nil { return "\(argv[0]) isn't installed." }
        case .gitWorktreeRemove:
            guard Git.isLinkedWorktree(path) else { return "It's no longer a linked git worktree." }
        case .nothing, .colima:
            return "Nothing to do."
        default:
            break
        }

        let owners = processes.users(of: path)
        if !owners.isEmpty {
            let who = owners.prefix(2).joined(separator: ", ")
            if item.tags.contains("while-running") {
                warnings.append("\(who) has it open.")
            } else {
                return "In use by \(who)."
            }
        }
        if item.tags.contains("go"), processes.isRunning(where: { $0.command.contains("/go/pkg/tool/") || $0.name == "go" }) {
            return "A Go build is running."
        }
        if let job = processes.jobs(mentioning: path).first(where: \.enabled) {
            return "The login job \(job.label) uses it."
        }

        if item.category == .builds, let (workspace, who) = busyWorkspace(above: path, config: config, processes: processes) {
            let reason = "\(Format.tilde(workspace, home: home)) is in use by \(who)."
            if item.verdict == .safe { return reason }
            warnings.append(reason)
        }

        // Package caches and Bazel keep clones of their own; everything else is checked for work that would be lost.
        if item.tags.contains("known") || item.tags.contains("bazel") || item.cleanup == .deleteContents { return nil }
        if item.cleanup != .gitWorktreeRemove {
            switch Git.tracksFiles(in: path) {
            case .some(true): return "Git tracks files here."
            case .none: return "Git couldn't be checked."
            case .some(false): break
            }
        }
        guard isDirectory else { return nil }
        guard let repositories = repositories(under: path) else {
            return "It couldn't be searched for git repositories, or has a mounted volume inside."
        }
        if !repositories.isEmpty {
            let state = Git.inspect(repositories: repositories, limit: 60)
            if item.cleanup == .gitWorktreeRemove {
                return state.uncommitted == 0 && state.failures == 0 ? nil : "The worktree has uncommitted changes."
            }
            if state.hasLocalOnlyWork { return "Work found nowhere else: \(state.summary)." }
            if state.incomplete { return "\(state.repositories) git repositories inside, too many to check them all." }
        }
        return nil
    }

    /// The workspace containing `path`, if a process or login job is using it.
    static func busyWorkspace(above path: String, config: ScanConfig,
                              processes: ProcessSnapshot) -> (String, String)? {
        let catalog = Catalog(config: config)
        var current = (path as NSString).deletingLastPathComponent
        while current.hasPrefix(config.home + "/") {
            if catalog.workspaceKind(current, hasGit: access(current + "/.git", F_OK) == 0) != nil {
                if let owner = processes.users(of: current).first { return (current, owner) }
                if let job = processes.jobs(mentioning: current).first(where: \.enabled) { return (current, job.label) }
                return nil
            }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// Every folder at or under `path` that holds a `.git`, or `nil` if it can't be searched safely.
    static func repositories(under path: String) -> [String]? {
        let copy = strdup(path)
        defer { free(copy) }
        var argv: [UnsafeMutablePointer<CChar>?] = [copy, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(stream) }
        var found: [String] = []
        var device: dev_t?
        while let entry = fts_read(stream) {
            let info = Int32(entry.pointee.fts_info)
            guard info == FTS_D || info == FTS_F, let status = entry.pointee.fts_statp?.pointee else { continue }
            if info == FTS_D {
                if device == nil { device = status.st_dev }
                if status.st_dev != device { return nil }
            }
            let current = String(cString: entry.pointee.fts_path)
            if (current as NSString).lastPathComponent == ".git" {
                found.append((current as NSString).deletingLastPathComponent)
                if info == FTS_D { fts_set(stream, entry, FTS_SKIP) }
            }
        }
        return found
    }
}
