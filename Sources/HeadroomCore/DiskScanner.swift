import Foundation

public struct ScanProgress: Sendable {
    public var files: Int
    public var stage: String
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    @discardableResult
    func with<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

public enum DiskScanner {
    public static func scan(_ config: ScanConfig,
                            progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }) -> ScanResult {
        let started = Date()
        let catalog = Catalog(config: config)
        let scale = WeekScale(setup: config.setupDate, now: started)
        progress(ScanProgress(files: 0, stage: "Checking what's running"))
        let processes = ProcessSnapshot.capture(home: config.home)

        let (jobs, refused) = jobs(catalog)
        let counter = Locked(0)
        let outputs = Locked([WalkOutput]())
        let links = HardlinkSet()
        let report: @Sendable (Int, String) -> Void = { added, root in
            let total = counter.with { $0 += added; return $0 }
            progress(ScanProgress(files: total, stage: Format.tilde(root, home: config.home)))
        }
        DispatchQueue.concurrentPerform(iterations: jobs.count) { index in
            let walker = Walker(catalog: catalog, scale: scale, hardlinks: links, now: started, progress: report)
            let output = walker.walk(jobs[index])
            outputs.with { $0.append(output) }
        }

        let walked = outputs.with { $0 }
        var found = merge(walked.flatMap(\.found))
        found += cloneItems(config)

        progress(ScanProgress(files: counter.with { $0 }, stage: "Checking git, running processes and VMs"))
        let colima = config.queryColima ? colimaStatus() : [:]
        let analysed = Locked(found)
        DispatchQueue.concurrentPerform(iterations: found.count) { index in
            var entry = found[index]
            analyse(&entry, processes: processes, colima: colima)
            analysed.with { $0[index] = entry }
        }
        found = analysed.with { $0 }
        annotate(&found, protected: config.protectedPaths)

        let weeks = buckets(found, loose: walked.map(\.looseWeeks), scale: scale)
        let items = group(found.map(\.item), thresholds: config.thresholds)
            .sorted { $0.totalBytes == $1.totalBytes ? $0.id < $1.id : $0.totalBytes > $1.totalBytes }

        var notes: [ProcessNote] = []
        let browsers = processes.headlessBrowsers.filter { $0.elapsed > 86_400 }
        if let oldest = browsers.map(\.elapsed).max() {
            notes.append(ProcessNote(
                title: "\(browsers.count) headless test browser\(browsers.count == 1 ? "" : "s") left running",
                detail: "The oldest has run for \(Int(oldest / 86_400)) days. Automation often leaves these behind. Quit them in Activity Monitor if no test needs them."))
        }
        if config.queryColima {
            let snapshots = Shell.run(["tmutil", "listlocalsnapshots", "/"]).stdout
                .split(separator: "\n").filter { $0.hasPrefix("com.apple.TimeMachine") }
            if !snapshots.isEmpty {
                notes.append(ProcessNote(title: "\(snapshots.count) local Time Machine snapshot\(snapshots.count == 1 ? "" : "s")",
                                         detail: "Space from deleted files may not show as free until these expire."))
            }
        }

        var unreadable = Array(Set(refused + walked.flatMap(\.unreadable))).sorted()
        if unreadable.count > 40 { unreadable = Array(unreadable.prefix(40)) }
        return ScanResult(date: started, seconds: Date().timeIntervalSince(started),
                          volume: VolumeInfo.current(path: config.home), items: items, weeks: weeks,
                          unreadable: unreadable, filesScanned: walked.reduce(0) { $0 + $1.files },
                          processNotes: notes)
    }

    /// What to walk in parallel, and any folder macOS wouldn't let us list.
    static func jobs(_ catalog: Catalog) -> (jobs: [String], refused: [String]) {
        var jobs: [String] = []
        var refused: [String] = []
        let fm = FileManager.default
        func split(_ directory: String, depth: Int) {
            let names: [String]
            do { names = try fm.contentsOfDirectory(atPath: directory) } catch {
                if (error as NSError).code == NSFileReadNoPermissionError { refused.append(directory) }
                return
            }
            for name in names {
                let path = directory + "/" + name
                if catalog.isSkipped(path, name: name) { continue }
                var info = stat()
                guard lstat(path, &info) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR, depth < 4, catalog.isContainer(path) {
                    split(path, depth: depth + 1)
                } else {
                    jobs.append(path)
                }
            }
        }
        let config = catalog.config
        split(config.home, depth: 0)
        for path in catalog.libraryRoots where fm.fileExists(atPath: path) { jobs.append(path) }
        // Keep inventory roots outside the managed cleanup roots.
        split(config.home + "/Library/Application Support", depth: 0)
        if config.home == NSHomeDirectory() { split("/Applications", depth: 0) }
        let caches = config.home + "/Library/Caches"
        if fm.fileExists(atPath: caches) { split(caches, depth: 0) }
        if fm.fileExists(atPath: "/Applications/Docker.app") {
            let docker = config.home + "/Library/Containers/com.docker.docker/Data/vms"
            if fm.fileExists(atPath: docker) { jobs.append(docker) }
        }
        for root in config.temporaryRoots { split(root, depth: 0) }
        for root in config.otherRoots where fm.fileExists(atPath: root) { jobs.append(root) }
        for root in config.workspaceRoots where !root.hasPrefix(config.home + "/") { split(root, depth: 0) }
        var seen = Set<String>()
        return (jobs.filter { seen.insert($0).inserted }, refused)
    }

    /// Joins the parts of one thing: a VM's two folders, or a Bazel root and its output bases.
    static func merge(_ input: [Found]) -> [Found] {
        var byID: [String: Found] = [:]
        func absorb(_ entry: Found, into id: String, keepingPaths: Bool) {
            guard var existing = byID[id] else { byID[id] = entry; return }
            if keepingPaths { existing.item.paths = Array(Set(existing.item.paths + entry.item.paths)).sorted() }
            existing.item.bytes += entry.item.bytes
            existing.item.totalBytes += entry.item.totalBytes
            existing.item.files += entry.item.files
            existing.item.modified = [existing.item.modified, entry.item.modified].compactMap { $0 }.max()
            for i in entry.weeks.indices { existing.weeks[i] += entry.weeks[i] }
            existing.databases = existing.databases || entry.databases
            existing.repositories += entry.repositories
            byID[id] = existing
        }
        let bases = input.filter { $0.item.id.hasPrefix("bazel-base:") }
        for entry in input where !entry.item.id.hasPrefix("bazel-base:") { absorb(entry, into: entry.item.id, keepingPaths: true) }
        for entry in bases {
            let parent = (entry.item.path as NSString).deletingLastPathComponent
            let root = "bazel:" + parent
            // A base inside its root goes when the root goes, so the root's path already covers it.
            absorb(entry, into: byID[root] != nil ? root : entry.item.id, keepingPaths: false)
        }
        return byID.values.sorted { $0.item.id < $1.item.id }
    }

    /// Chrome's signing clones look enormous to disk tools but share their blocks with the app.
    static func cloneItems(_ config: ScanConfig) -> [Found] {
        var results: [Found] = []
        let fm = FileManager.default
        for root in config.cloneRoots {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] where name.hasSuffix("code_sign_clone") {
                let path = root + "/" + name
                var apparent: Int64 = 0, unique: Int64 = 0, files = 0
                let walker = fm.enumerator(atPath: path)
                while let relative = walker?.nextObject() as? String {
                    let file = path + "/" + relative
                    var info = stat()
                    guard lstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                    files += 1
                    let allocated = Int64(info.st_blocks) * 512
                    apparent += allocated
                    unique += min(allocated, privateBytes(file) ?? allocated)
                }
                guard apparent >= config.thresholds.temporary else { continue }
                let app = name.replacingOccurrences(of: ".code_sign_clone", with: "")
                    .replacingOccurrences(of: "com.google.", with: "")
                let item = Item(id: "clone:" + path, category: .caches, title: "Signing clones · \(app)", paths: [path],
                                bytes: unique, files: files, verdict: .keep, cleanup: .nothing,
                                detail: "Disk tools report \(Format.bytes(apparent)), but these are APFS copies. Only \(Format.bytes(unique)) is really their own.",
                                tags: ["clone"])
                results.append(Found(item: item, weeks: []))
            }
        }
        return results
    }

    /// Bytes that would come back if just this file were deleted (APFS).
    static func privateBytes(_ path: String) -> Int64? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(0x0000_0008) // ATTR_CMNEXT_PRIVATESIZE
        var buffer = [UInt8](repeating: 0, count: 32)
        let options = UInt32(FSOPT_NOFOLLOW) | 0x0000_0020 // FSOPT_ATTR_CMN_EXTENDED
        let status = buffer.withUnsafeMutableBytes { getattrlist(path, &list, $0.baseAddress, $0.count, options) }
        guard status == 0 else { return nil }
        return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
    }

    static func colimaStatus() -> [String: String] {
        let out = Shell.run(["colima", "list", "--json"], timeout: 30)
        var status: [String: String] = [:]
        for line in out.stdout.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = object["name"] as? String, let state = object["status"] as? String else { continue }
            status[name] = state
        }
        return status
    }

    private static func names(_ owners: [String]) -> String {
        var unique: [String] = []
        for owner in owners {
            let name = owner.components(separatedBy: " (pid").first ?? owner
            if !unique.contains(name) { unique.append(name) }
        }
        let shown = unique.prefix(3).joined(separator: ", ")
        return unique.count > 3 ? shown + " and others" : shown
    }

    private static func analyse(_ found: inout Found, processes: ProcessSnapshot, colima: [String: String]) {
        var item = found.item
        defer { found.item = item }
        if item.category == .storage || item.category == .agentData || item.tags.contains("clone") { return }

        if item.tags.contains("vm") {
            analyseVM(&item, processes: processes, colima: colima)
            return
        }

        let owners = item.paths.flatMap { processes.users(of: $0) }
        let jobs = item.paths.flatMap { processes.jobs(mentioning: $0) }
        let active = jobs.filter(\.enabled)
        for job in jobs where !job.enabled { item.notes.append("A disabled login job mentions it: \(job.label).") }
        if jobs.contains(where: { !$0.enabled }) { item.tags.insert("dormant-job") }

        if item.tags.contains("log") {
            if !owners.isEmpty { item.notes.append("Being written by \(names(owners)).") }
            return
        }
        if item.category == .workspaces {
            analyseWorkspace(&item, repositories: found.repositories, owners: owners, jobs: active)
            return
        }

        if !owners.isEmpty, item.tags.contains("while-running") {
            item.notes.append("\(names(owners)) is open. Restart it if it behaves oddly afterwards.")
        } else if !owners.isEmpty {
            item.verdict = .inUse
            item.detail = "In use by \(names(owners))."
            return
        }
        if let job = active.first {
            item.verdict = .inUse
            item.detail = "A login job uses it: \(job.label)."
            return
        }
        guard item.verdict == .safe || item.verdict == .review else { return }

        if item.tags.contains("rebuild") || item.tags.contains("vendor") || item.tags.contains("run-state") {
            switch Git.tracksFiles(in: item.path) {
            case .some(true):
                item.verdict = .keep
                item.cleanup = .nothing
                item.detail = "Git tracks files in here, so it isn't just build output."
                return
            case .none:
                item.verdict = .review
                item.detail = "Git couldn't say whether it tracks files in here."
            case .some(false):
                if item.tags.contains("needs-ignore"), !Git.isIgnored(item.path) {
                    item.verdict = .review
                    item.detail = "Git doesn't ignore it, so it may hold work."
                }
            }
        }
        // Package caches and Bazel hold git clones of their own; anything else with a repository gets checked.
        if !found.repositories.isEmpty, !item.tags.contains("known"), !item.tags.contains("bazel") {
            let state = Git.inspect(repositories: found.repositories, limit: 12)
            if state.hasLocalOnlyWork {
                item.verdict = .keep
                item.cleanup = .nothing
                item.detail = "Holds git work found nowhere else: \(state.summary)."
            } else if state.incomplete {
                item.verdict = .review
                item.notes.append("Holds \(state.repositories) git repositories; \(state.checked - state.failures) were checked.")
            }
        }
        if found.databases, !item.tags.contains("run-state"), !item.tags.contains("known"), item.category == .builds {
            item.notes.append("Holds database files.")
        }
        if item.path.hasSuffix("/.cache/huggingface") {
            let models = ((try? FileManager.default.contentsOfDirectory(atPath: item.path + "/hub")) ?? [])
                .filter { $0.hasPrefix("models--") }
                .map { $0.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/") }
                .sorted()
            if !models.isEmpty { item.notes.append("Models: \(models.joined(separator: ", ")).") }
        }
    }

    private static func analyseVM(_ item: inout Item, processes: ProcessSnapshot, colima: [String: String]) {
        guard item.tags.contains("Colima") else {
            item.verdict = .keep
            item.cleanup = .nothing
            item.detail = "Manage it with its own tool."
            return
        }
        let profile = String(item.id.split(separator: ":").last ?? "default")
        let jobs = processes.loginJobs.filter { $0.startsColima(profile) }
        let state = colima[profile]
        if state == "Running" {
            item.verdict = .inUse
            item.detail = "Running now."
        } else if let job = jobs.first(where: \.enabled) {
            item.verdict = .inUse
            item.detail = "The login job \(job.label) starts it and would recreate it."
        } else if state == nil {
            item.verdict = .review
            item.cleanup = .nothing
            item.detail = "Colima doesn't list this profile. Check it before removing anything."
        } else {
            item.verdict = .review
            item.detail = "Stopped. Deleting removes its images, volumes and clusters for good."
        }
        for job in jobs where !job.enabled { item.notes.append("A disabled login job also starts it: \(job.label).") }
    }

    private static func analyseWorkspace(_ item: inout Item, repositories: [String], owners: [String],
                                         jobs: [LoginJob]) {
        let path = item.path
        item.projectMarkers = ArtifactContext.manifestPatterns.map { $0.0 }.filter {
            FileManager.default.fileExists(atPath: path + "/" + $0)
        }
        let linked = Git.isLinkedWorktree(path)
        var repos = Array(Set(repositories))
        // A project can sit inside a repository that starts higher up.
        if !repos.contains(path), let outer = Git.enclosingRepository(of: path), outer != NSHomeDirectory() {
            repos.append(outer)
        }
        let state = repos.isEmpty ? GitState() : Git.inspect(repositories: repos)
        let kind = item.tags.first { $0.hasPrefix("kind:") }.map { String($0.dropFirst(5)) } ?? "Workspace"
        if state.repositories > 0 {
            item.notes.append("\(state.repositories) git repositor\(state.repositories == 1 ? "y" : "ies")"
                              + (state.incomplete ? ", \(state.checked - state.failures) checked" : ""))
        }
        if state.hasLocalOnlyWork {
            item.notes.append(state.summary.prefix(1).uppercased() + state.summary.dropFirst() + ".")
            item.tags.insert("local-work")
        }
        if !owners.isEmpty {
            item.verdict = .inUse
            item.cleanup = .nothing
            item.detail = "\(kind) in use by \(names(owners))."
        } else if let job = jobs.first {
            item.verdict = .inUse
            item.cleanup = .nothing
            item.detail = "\(kind) that the login job \(job.label) runs from."
        } else if linked, state.uncommitted == 0, !state.incomplete, state.localOnlyCommits == 0 {
            item.verdict = .review
            item.cleanup = .gitWorktreeRemove
            item.detail = "\(kind) with nothing uncommitted. Its branch and commits stay in the main repository."
        } else if state.hasLocalOnlyWork {
            item.verdict = .keep
            item.cleanup = .nothing
            item.detail = "\(kind) with work that exists only on this Mac. Push it first."
        } else if state.incomplete {
            item.verdict = .keep
            item.cleanup = .nothing
            item.detail = "\(kind) with more git repositories than could be checked."
        } else if state.repositories == 0 {
            item.verdict = .review
            item.detail = "\(kind) outside git. Anything here may exist only on this Mac."
        } else {
            item.verdict = .review
            item.detail = "\(kind) with every commit on a remote. Ignored files would go too."
        }
    }

    /// Notes that depend on how items sit inside one another.
    static func annotate(_ found: inout [Found], protected: [String]) {
        let workspaces = found.map(\.item).filter { $0.category == .workspaces }
        // Folders that are in use, and scratch space touched recently.
        func isActive(_ item: Item) -> Bool {
            if item.tags.contains("temporary") { return item.verdict != Verdict.safe }
            let container = item.category == Category.workspaces || item.tags.contains("run-state")
            return container && item.verdict == Verdict.inUse
        }
        let busy: [Item] = found.map(\.item).filter(isActive)
        let dormant: [Item] = workspaces.filter { $0.tags.contains("dormant-job") }
        for index in found.indices {
            var item = found[index].item
            defer { found[index].item = item }
            if item.paths.contains(where: { path in
                protected.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
            }) {
                item.verdict = .keep
                item.cleanup = .nothing
                item.detail = "You marked it as protected."
                continue
            }
            if item.category == .workspaces {
                if item.canClean, !item.tags.contains("group"), let modified = item.modified,
                   Date().timeIntervalSince(modified) < 3 * 86_400 {
                    item.notes.insert("Changed \(Format.age(modified)). You or an agent may still be working on it.", at: 0)
                }
                let elsewhere = item.totalBytes - item.bytes
                if elsewhere > 100_000_000 {
                    item.notes.append("\(Format.bytes(elsewhere)) of it is also listed under other groups, and goes with it.")
                }
                continue
            }
            // Name build folders after the workspace they belong to.
            if item.category == .builds, let owner = workspaces.filter({ item.path.hasPrefix($0.path + "/") })
                .max(by: { $0.path.count < $1.path.count }) {
                let name = item.title.components(separatedBy: " · ").first ?? item.title
                item.title = "\(name) · \(owner.title)"
            }
            // Something can be in use without having this particular folder open.
            if item.verdict == .safe, let owner = busy.first(where: { item.path.hasPrefix($0.path + "/") }) {
                item.verdict = .review
                item.detail = owner.verdict == .inUse ? "Inside \(owner.title), which is in use."
                                                      : "Inside \(owner.title), which was used recently."
            }
            // A switched-off service may be switched on again, and rebuilding can pull different versions.
            if item.verdict == .safe, item.category == .builds,
               item.tags.contains("dormant-job") || dormant.contains(where: { item.path.hasPrefix($0.path + "/") }) {
                item.verdict = .review
                item.detail = "A switched-off login job uses this project. It would need rebuilding before the job runs again."
            }
        }
    }

    static func buckets(_ found: [Found], loose: [[Int64]], scale: WeekScale) -> [WeekBucket] {
        var weeks = (0..<scale.count).map { WeekBucket(start: scale.start(of: $0), bytes: [:]) }
        for entry in found {
            for (index, value) in entry.weeks.enumerated() where value != 0 && index < weeks.count {
                weeks[index].bytes[entry.item.category.rawValue, default: 0] += value
            }
        }
        for histogram in loose {
            for (index, value) in histogram.enumerated() where value != 0 && index < weeks.count {
                weeks[index].bytes["other", default: 0] += value
            }
        }
        return Array(weeks.drop { $0.total == 0 })
    }

    /// Folds many small things into one row per kind so the lists stay readable.
    static func group(_ items: [Item], thresholds: Thresholds) -> [Item] {
        var kept: [Item] = []
        var small: [String: [Item]] = [:]
        for item in items {
            let groupable: Bool
            switch item.cleanup {
            case .delete, .truncate, .nothing, .trash: groupable = true
            default: groupable = false
            }
            if item.totalBytes >= thresholds.listed || item.category == .vms || item.category == .models
                || item.tags.contains("clone") || !groupable {
                kept.append(item)
                continue
            }
            if item.totalBytes < 1_000_000 { continue }
            let key: String
            switch item.category {
            case .workspaces, .agentData: key = "\(item.category.rawValue)|all"
            default: key = "\(item.category.rawValue)|\(item.verdict.rawValue)|\(item.cleanup.summary)"
            }
            small[key, default: []].append(item)
        }
        for (key, members) in small {
            guard members.count > 1, let first = members.first else { kept += members; continue }
            let mixed = first.category == .workspaces || first.category == .agentData
            let noun: String
            switch first.category {
            case .builds: noun = "build folders"
            case .caches: noun = "caches"
            case .logs: noun = "logs"
            case .installers: noun = "installers"
            case .workspaces: noun = "workspaces"
            case .agentData: noun = "agent folders"
            default: noun = "items"
            }
            let small = "Each is under \(Format.bytes(thresholds.listed))"
            let detail: String
            if mixed {
                detail = small + "."
            } else if first.verdict == .safe {
                detail = small + " and rebuilds or downloads again."
            } else if first.verdict == .review {
                let inside = members.filter { $0.detail.hasPrefix("Inside ") }.count
                detail = small + ". " + (inside > 0 ? "\(inside) sit inside folders that are in use or were used recently. " : "")
                    + "Look through the places before removing them."
            } else {
                detail = small + ". " + (first.verdict == .inUse ? "Each is in use." : "Each holds something to keep.")
            }
            var group = Item(id: "group:" + key, category: first.category, title: "\(members.count) smaller \(noun)",
                             paths: members.flatMap(\.paths).sorted(),
                             bytes: members.reduce(0) { $0 + $1.bytes },
                             totalBytes: members.reduce(0) { $0 + $1.totalBytes },
                             files: members.reduce(0) { $0 + $1.files },
                             modified: members.compactMap(\.modified).max(),
                             verdict: mixed ? .keep : first.verdict,
                             cleanup: mixed ? .nothing : first.cleanup,
                             detail: detail,
                             tags: members.reduce(into: Set(["group"])) { $0.formUnion($1.tags) })
            if first.category == .workspaces, members.contains(where: { $0.tags.contains("local-work") }) {
                let count = members.filter { $0.tags.contains("local-work") }.count
                group.notes.append("\(count) of them have work that exists only on this Mac.")
            }
            kept.append(group)
        }
        return kept
    }
}
