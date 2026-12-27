import Foundation

/// Week numbers counted from the Monday before the Mac was set up.
struct WeekScale {
    let base: Int
    let setup: Int
    let count: Int

    init(setup: Date, now: Date) {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .current
        let start = max(setup, now.addingTimeInterval(-104 * 7 * 86_400))
        let monday = calendar.dateInterval(of: .weekOfYear, for: start)?.start ?? start
        base = Int(monday.timeIntervalSince1970)
        self.setup = setup == .distantPast ? Int.min : Int(setup.timeIntervalSince1970)
        count = max(1, (Int(now.timeIntervalSince1970) - base) / 604_800 + 1)
    }

    /// A birth time from before this Mac existed was carried over by a copy, so use the change time.
    func index(birth: Int, change: Int) -> Int {
        let arrival = birth < setup ? change : birth
        return min(max((arrival - base) / 604_800, 0), count - 1)
    }

    /// Calendar arithmetic, so a daylight saving change doesn't move a Monday to Sunday night.
    func start(of index: Int) -> Date {
        let first = Date(timeIntervalSince1970: TimeInterval(base))
        return Calendar.current.date(byAdding: .day, value: 7 * index, to: first) ?? first
    }
}

private struct Frame {
    var path: String
    var name: String
    var level: Int
    /// An ancestor owns everything inside, so this folder isn't listed on its own.
    var ancestorSealed: Bool
    /// Nothing under this folder is listed on its own.
    var sealed: Bool
    var noFileItems: Bool
    var bytes: Int64 = 0
    var claimed: Int64 = 0
    var files = 0
    var newest = 0
    var weeks: [Int64]
    var databases = false
    var repositories: [String] = []
    var hasGit = false
    var hasExecroot = false
    var hasActionCache = false
    var hasServer = false
    var hasInstallHash = false
}

/// An item found while walking, with what the walk learned about its contents.
struct Found {
    var item: Item
    var weeks: [Int64]
    var databases = false
    var repositories: [String] = []
}

struct WalkOutput {
    var found: [Found] = []
    var looseWeeks: [Int64]
    var files = 0
    var unreadable: [String] = []
}

final class HardlinkSet: @unchecked Sendable {
    private struct Key: Hashable { let device: Int32; let inode: UInt64 }
    private let lock = NSLock()
    private var seen = Set<Key>()

    /// `true` the first time a file is met.
    func insert(_ device: Int32, _ inode: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return seen.insert(Key(device: device, inode: inode)).inserted
    }
}

struct Walker {
    let catalog: Catalog
    let scale: WeekScale
    let hardlinks: HardlinkSet
    let now: Date
    let progress: @Sendable (Int, String) -> Void

    func walk(_ root: String) -> WalkOutput {
        let zeros = [Int64](repeating: 0, count: scale.count)
        var out = WalkOutput(looseWeeks: zeros)
        var loose = Frame(path: (root as NSString).deletingLastPathComponent, name: "", level: -1,
                          ancestorSealed: false, sealed: false, noFileItems: false, weeks: zeros)
        var stack: [Frame] = []

        let rootCopy = strdup(root)
        defer { free(rootCopy) }
        var argv: [UnsafeMutablePointer<CChar>?] = [rootCopy, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return out }
        defer { fts_close(stream) }
        let inventory = catalog.inventoryOnly(root)
        let fileFloor = min(catalog.config.thresholds.logFile, catalog.config.thresholds.installer,
                            catalog.config.thresholds.modelFile, catalog.config.thresholds.largeFile)

        while let entry = fts_read(stream) {
            let info = Int32(entry.pointee.fts_info)
            let level = Int(entry.pointee.fts_level)
            // The name is the tail of the path.
            let namePointer = UnsafePointer<CChar>(entry.pointee.fts_path)!
                .advanced(by: Int(entry.pointee.fts_pathlen) - Int(entry.pointee.fts_namelen))

            switch info {
            case FTS_D:
                let path = String(cString: entry.pointee.fts_path)
                let name = String(cString: namePointer)
                if !inventory, catalog.isSkipped(path, name: name) {
                    fts_set(stream, entry, FTS_SKIP)
                    continue
                }
                note(child: name, in: &stack)
                let parentSealed = stack.last?.sealed ?? false
                let sealed = inventory || parentSealed || catalog.isOpaque(path: path, name: name)
                stack.append(Frame(path: path, name: name, level: level, ancestorSealed: parentSealed, sealed: sealed,
                                   noFileItems: (stack.last?.noFileItems ?? false) || catalog.known[path] != nil
                                       || catalog.isScratch(path),
                                   weeks: zeros))

            case FTS_DP:
                guard let top = stack.last, top.level == level else { continue }
                stack.removeLast()
                finish(top, stack: &stack, loose: &loose, out: &out)

            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                guard let status = entry.pointee.fts_statp?.pointee else { continue }
                out.files += 1
                if out.files % 4096 == 0 { progress(4096, root) }
                let regular = status.st_mode & S_IFMT == S_IFREG
                if regular, status.st_nlink > 1, !hardlinks.insert(status.st_dev, status.st_ino) { continue }
                let bytes = Int64(status.st_blocks) * 512
                let week = scale.index(birth: status.st_birthtimespec.tv_sec, change: status.st_ctimespec.tv_sec)
                let modified = status.st_mtimespec.tv_sec

                if strcmp(namePointer, ".git") == 0, let top = stack.indices.last {
                    stack[top].hasGit = true
                    stack[top].repositories.append(stack[top].path)
                }

                let listable = !(stack.last?.sealed ?? false) && !(stack.last?.noFileItems ?? false)
                if regular, listable, bytes >= fileFloor, !inventory,
                   var item = catalog.fileItem(path: String(cString: entry.pointee.fts_path), bytes: bytes) {
                    item.modified = Date(timeIntervalSince1970: TimeInterval(modified))
                    var weeks = zeros
                    weeks[week] = bytes
                    out.found.append(Found(item: item, weeks: weeks))
                    if let top = stack.indices.last {
                        stack[top].claimed += bytes
                        stack[top].newest = max(stack[top].newest, modified)
                    }
                    continue
                }

                let database = regular && isDatabase(namePointer)
                if let top = stack.indices.last {
                    stack[top].bytes += bytes
                    stack[top].files += 1
                    stack[top].newest = max(stack[top].newest, modified)
                    stack[top].weeks[week] += bytes
                    if database { stack[top].databases = true }
                } else {
                    loose.bytes += bytes
                    loose.weeks[week] += bytes
                }

            case FTS_DNR, FTS_ERR, FTS_NS:
                let code = entry.pointee.fts_errno
                if code == EPERM || code == EACCES, out.unreadable.count < 40 {
                    out.unreadable.append(String(cString: entry.pointee.fts_path))
                }
                if let top = stack.last, top.level == level, top.path == String(cString: entry.pointee.fts_path) {
                    stack.removeLast()
                    finish(top, stack: &stack, loose: &loose, out: &out)
                }

            default:
                break
            }
        }
        while let top = stack.popLast() { finish(top, stack: &stack, loose: &loose, out: &out) }
        progress(out.files % 4096, root)
        out.looseWeeks = loose.weeks
        return out
    }

    private func isDatabase(_ name: UnsafePointer<CChar>) -> Bool {
        if strcmp(name, "PG_VERSION") == 0 { return true }
        guard let dot = strrchr(name, 46) else { return false }
        return strcmp(dot, ".sqlite") == 0 || strcmp(dot, ".sqlite3") == 0 || strcmp(dot, ".db") == 0
    }

    private func note(child name: String, in stack: inout [Frame]) {
        guard let top = stack.indices.last else { return }
        switch name {
        case "execroot": stack[top].hasExecroot = true
        case "action_cache": stack[top].hasActionCache = true
        case "server": stack[top].hasServer = true
        case ".git":
            stack[top].hasGit = true
            stack[top].repositories.append(stack[top].path)
        default:
            if stack[top].name == "install", top > 0, Catalog.isBazelHash(name) { stack[top - 1].hasInstallHash = true }
        }
    }

    private func finish(_ frame: Frame, stack: inout [Frame], loose: inout Frame, out: inout WalkOutput) {
        var item = frame.ancestorSealed ? nil : classify(frame)
        if item != nil {
            item!.bytes = frame.bytes
            item!.totalBytes = frame.bytes + frame.claimed
            item!.files = frame.files
            if frame.newest > 0 { item!.modified = Date(timeIntervalSince1970: TimeInterval(frame.newest)) }
            out.found.append(Found(item: item!, weeks: frame.weeks, databases: frame.databases,
                                   repositories: frame.repositories))
        }

        func merge(into parent: inout Frame) {
            if item != nil {
                parent.claimed += frame.bytes + frame.claimed
            } else {
                parent.bytes += frame.bytes
                parent.claimed += frame.claimed
                parent.files += frame.files
                for i in frame.weeks.indices where frame.weeks[i] != 0 { parent.weeks[i] += frame.weeks[i] }
            }
            parent.newest = max(parent.newest, frame.newest)
            parent.databases = parent.databases || frame.databases
            parent.repositories += frame.repositories
        }
        if let top = stack.indices.last { merge(into: &stack[top]) } else { merge(into: &loose) }
    }

    private func classify(_ frame: Frame) -> Item? {
        let path = frame.path, name = frame.name
        let parent = (path as NSString).deletingLastPathComponent
        let total = frame.bytes + frame.claimed
        let thresholds = catalog.config.thresholds
        func item(_ id: String, _ category: Category, _ title: String, _ verdict: Verdict, _ cleanup: CleanupKind,
                  _ detail: String, tags: Set<String> = []) -> Item {
            Item(id: id, category: category, title: title, paths: [path], verdict: verdict, cleanup: cleanup,
                 detail: detail, tags: tags)
        }
        func exists(_ p: String) -> Bool { access(p, F_OK) == 0 }

        if let folder = catalog.known[path] {
            return item("known:" + path, folder.category, folder.title, folder.verdict, folder.cleanup, folder.detail,
                        tags: folder.tags.union(["known"]))
        }
        if frame.level == 0, catalog.inventoryOnly(path) {
            let title = parent.hasSuffix("/Application Support") ? "App data · " + name : (name == ".Trash" ? "Trash" : name)
            return item("inventory:" + path, .storage, title, .keep, .nothing,
                        "Measured for reference only. Manage this in Finder or the owning app.")
        }
        if parent == catalog.home + "/Library/Caches",
           name.lowercased().contains("updater") || name.hasSuffix(".ShipIt") {
            return item("update:" + path, .installers, "Downloaded update · \(name)", .safe, .delete,
                        "The app downloads it again if it still wants it.", tags: ["installer"])
        }
        if name == "org.sparkle-project.Sparkle", path.contains("/Library/Caches/") {
            let app = (parent as NSString).lastPathComponent
            return item("update:" + path, .installers, "Downloaded update · \(app)", .safe, .delete,
                        "The app downloads it again if it still wants it.", tags: ["installer"])
        }
        if let vm = catalog.vm(path) {
            return item("vm:\(vm.tool):\(vm.name)", .vms, "\(vm.tool) \(vm.name)", .review,
                        vm.tool == "Colima" ? .colima(vm.name) : .nothing, "Virtual machine disk.",
                        tags: ["vm", vm.tool])
        }
        if let kind = catalog.workspaceKind(path, hasGit: frame.hasGit) {
            return item("ws:" + path, .workspaces, catalog.workspaceTitle(path, kind: kind), .review, .trash, kind,
                        tags: ["workspace", "kind:" + kind])
        }
        if frame.hasInstallHash {
            return item("bazel:" + path, .builds, "Bazel output root", .safe, .delete,
                        "Bazel recreates it on the next build.", tags: ["bazel"])
        }
        if frame.hasExecroot, frame.hasActionCache || frame.hasServer {
            return item("bazel-base:" + path, .builds, "Bazel output base", .safe, .delete,
                        "Bazel recreates it on the next build.", tags: ["bazel"])
        }
        if Catalog.runStateNames.contains(name) {
            var found = item("state:" + path, .builds, "\(name) run state", .review, .delete,
                             "Build roots, test data and logs from agent runs.", tags: ["run-state"])
            if frame.databases { found.notes.append("Holds databases, which aren't rebuilt from source.") }
            return found
        }
        if let rule = Catalog.rebuildRules[name] {
            let marked = rule.siblings.isEmpty || rule.siblings.contains { exists(parent + "/" + $0) }
            if name == ".venv" || name == "venv", !exists(path + "/pyvenv.cfg") { return nil }
            if !marked, name == "target" || name == ".build" || rule.requiresIgnore { return nil }
            var tags: Set<String> = ["rebuild"]
            if rule.requiresIgnore { tags.insert("needs-ignore") }
            return item("build:" + path, .builds, "\(name) · \((parent as NSString).lastPathComponent)",
                        marked ? .safe : .review, .delete,
                        marked ? rule.detail : "No dependency list beside it, so it may not be rebuildable.", tags: tags)
        }
        if name == "vendor" {
            return item("build:" + path, .builds, "vendor · \((parent as NSString).lastPathComponent)", .review, .delete,
                        "Vendored dependencies, which may have been added by hand.", tags: ["vendor"])
        }
        if let project = catalog.claudeSession(path), total >= 1_000_000 {
            let idle = frame.newest > 0 && now.timeIntervalSince1970 - TimeInterval(frame.newest) > 3 * 86_400
            return item("temp:" + path, .caches, "Claude scratch · \(project)", idle ? .safe : .review, .delete,
                        idle ? "A Claude Code session's scratch space, untouched for over 3 days."
                             : "A Claude Code session's scratch space, used in the last 3 days.",
                        tags: ["temporary"])
        }
        if catalog.config.temporaryRoots.contains(parent), total >= thresholds.temporary {
            let idle = frame.newest > 0 && now.timeIntervalSince1970 - TimeInterval(frame.newest) > 86_400
            return item("temp:" + path, .caches, "Temporary · \(name)", idle ? .safe : .review, .delete,
                        idle ? "Temporary files untouched for over a day." : "Temporary files written in the last day.",
                        tags: ["temporary"])
        }
        if (parent == catalog.home + "/Library/Caches" || parent == catalog.home + "/.cache"),
           frame.bytes >= thresholds.unknownCache, frame.claimed == 0 {
            return item("cache:" + path, .caches, "App cache · \(name)", .review, .delete,
                        "A cache Headroom doesn't know. Quit the app before removing it.", tags: ["unknown-cache"])
        }
        return nil
    }
}
