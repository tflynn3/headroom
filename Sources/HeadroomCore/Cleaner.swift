import Foundation

public struct CleanReport: Sendable {
    public var entries: [ActivityEntry]
    public var freeBefore: Int64
    public var freeAfter: Int64
    /// Measured from the disk, so it reflects what really came back.
    public var freed: Int64 { max(0, freeAfter - freeBefore) }
    public var failures: Int { entries.filter { !$0.ok }.count }
}

private struct CleanError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

public enum Cleaner {
    /// Acts only on paths that passed `Guard.preflight`.
    public static func clean(_ checks: [Check], config: ScanConfig, store: Store,
                             progress: @escaping @Sendable (String) -> Void = { _ in }) -> CleanReport {
        let before = VolumeInfo.current(path: config.home).free
        var entries: [ActivityEntry] = []
        for check in checks where check.ready {
            let item = check.item
            progress(item.title)
            var ok = true
            var message = "Done."
            do {
                try perform(item.cleanup, paths: check.paths, config: config)
                if !check.blocked.isEmpty { message = "Done. \(check.blocked.count) path(s) were left alone." }
            } catch {
                ok = false
                message = error.localizedDescription
            }
            let entry = ActivityEntry(title: item.title, action: item.cleanup.summary, paths: check.paths,
                                      bytes: item.totalBytes, ok: ok, message: message)
            store.append(entry)
            entries.append(entry)
        }
        let volume = VolumeInfo.current(path: config.home)
        if !entries.isEmpty {
            store.append(Snapshot(total: volume.total, free: volume.free, kind: "cleanup"))
        }
        return CleanReport(entries: entries, freeBefore: before, freeAfter: volume.free)
    }

    static func perform(_ cleanup: CleanupKind, paths: [String], config: ScanConfig) throws {
        func run(_ argv: [String], environment: [String: String] = [:]) throws {
            let out = Shell.run(argv, environment: environment, timeout: 900)
            if !out.ok {
                let reason = out.stderr.split(separator: "\n").last.map(String.init) ?? "exit \(out.status)"
                throw CleanError("\(argv[0]) failed: \(reason)")
            }
        }

        switch cleanup {
        case .delete:
            for path in paths { try removeTree(path) }
        case .deleteContents:
            for path in paths {
                for name in try FileManager.default.contentsOfDirectory(atPath: path) {
                    try removeTree(path + "/" + name)
                }
            }
        case .trash:
            for path in paths {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            }
        case .truncate:
            for path in paths {
                let descriptor = open(path, O_WRONLY | O_NOFOLLOW)
                guard descriptor >= 0 else { throw CleanError("Couldn't open \(path).") }
                defer { close(descriptor) }
                guard ftruncate(descriptor, 0) == 0 else { throw CleanError("Couldn't empty \(path).") }
            }
        case .command(let argv):
            // Point Go at exactly the folder that was listed.
            var environment: [String: String] = [:]
            if let path = paths.first, argv.first == "go" {
                environment[argv.contains("-modcache") ? "GOMODCACHE" : "GOCACHE"] = path
            }
            try run(argv, environment: environment)
        case .colima(let profile):
            // Without --data the large data disk stays behind.
            try run(["colima", "delete", "--data", "--force", profile])
        case .gitWorktreeRemove:
            for path in paths {
                guard let shared = Git.sharedDirectory(ofWorktree: path) else {
                    throw CleanError("Couldn't find the main repository for \(path).")
                }
                // No --force: git refuses if anything is uncommitted.
                let out = Git.run(shared, ["worktree", "remove", path], timeout: 600)
                if !out.ok { throw CleanError("git worktree remove failed: \(out.stderr)") }
            }
        case .nothing:
            break
        }
    }

    /// Removes a file or folder tree. Symbolic links are removed, never followed.
    static func removeTree(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        if info.st_mode & S_IFMT == S_IFDIR {
            try makeWritable(path, device: info.st_dev)
        }
        try FileManager.default.removeItem(atPath: path)
    }

    /// Bazel and Go leave read-only folders behind, which can't be emptied until they're writable.
    private static func makeWritable(_ path: String, device: dev_t) throws {
        let copy = strdup(path)
        defer { free(copy) }
        var argv: [UnsafeMutablePointer<CChar>?] = [copy, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return }
        defer { fts_close(stream) }
        var readOnly: [(String, mode_t)] = []
        while let entry = fts_read(stream) {
            let kind = Int32(entry.pointee.fts_info)
            guard kind == FTS_D || kind == FTS_DNR, let status = entry.pointee.fts_statp?.pointee else { continue }
            let current = String(cString: entry.pointee.fts_path)
            // Look at the whole tree first: never delete across into another volume.
            if status.st_dev != device { throw CleanError("\(current) is another volume, so nothing was removed.") }
            if status.st_mode & S_IWUSR == 0 { readOnly.append((current, status.st_mode)) }
        }
        for (folder, mode) in readOnly { chmod(folder, (mode | S_IWUSR) & 0o7777) }
    }
}
