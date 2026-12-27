import Foundation
import Testing
@testable import HeadroomCore

// Objective-C has a `Category` of its own.
private typealias Category = HeadroomCore.Category

/// A throwaway home folder.
private final class Fixture {
    let root: String
    let home: String

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: base + "/home", withIntermediateDirectories: true)
        root = ScanConfig.resolve(base)
        home = root + "/home"
    }

    deinit {
        _ = Shell.run(["chmod", "-R", "u+w", root])
        try? FileManager.default.removeItem(atPath: root)
    }

    @discardableResult
    func write(_ relative: String, megabytes: Double = 0, text: String? = nil) throws -> String {
        let path = relative.hasPrefix("/") ? relative : home + "/" + relative
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        let data = text.map { Data($0.utf8) } ?? Data(repeating: 7, count: max(1, Int(megabytes * 1_000_000)))
        #expect(FileManager.default.createFile(atPath: path, contents: data))
        return path
    }

    func git(_ relative: String, _ arguments: [String]) {
        let out = Shell.run(["git", "-C", home + "/" + relative, "-c", "user.name=t", "-c", "user.email=t@example.invalid",
                             "-c", "commit.gpgsign=false"] + arguments,
                            environment: ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"])
        #expect(out.ok, "git \(arguments) failed: \(out.stderr)")
    }

    func repository(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: home + "/" + relative, withIntermediateDirectories: true)
        git(relative, ["init", "-q", "-b", "main"])
    }

    var config: ScanConfig {
        var config = ScanConfig(home: home)
        config.queryColima = false
        config.thresholds.listed = 0
        config.thresholds.largeFile = 2_000_000
        config.thresholds.modelFile = 1_000_000
        config.thresholds.logFile = 1_000_000
        config.thresholds.installer = 1_000_000
        return config
    }

    func item(_ relative: String, cleanup: CleanupKind = .delete, category: Category = .builds,
              verdict: Verdict = .safe, tags: Set<String> = []) -> Item {
        Item(id: relative, category: category, title: relative, paths: [home + "/" + relative], verdict: verdict,
             cleanup: cleanup, detail: "", tags: tags)
    }

    func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: relative.hasPrefix("/") ? relative : home + "/" + relative)
    }
}

private let hash = "0123456789abcdef0123456789abcdef"

@Suite struct ScanTests {
    @Test func classifiesWhatAgentsLeaveBehind() throws {
        let f = try Fixture()
        // A Codex task whose commit has no remote.
        try f.repository("Documents/Codex/2026-10-23/task-a")
        try f.write("Documents/Codex/2026-10-23/task-a/main.go", text: "package main")
        f.git("Documents/Codex/2026-10-23/task-a", ["add", "."])
        f.git("Documents/Codex/2026-10-23/task-a", ["commit", "-qm", "work"])
        // A task outside git with dependencies, a Bazel root and a test database.
        let b = "Documents/Codex/2026-10-23/task-b"
        try f.write("\(b)/package.json", text: "{}")
        try f.write("\(b)/node_modules/lib/index.js", megabytes: 1.5)
        try f.write("\(b)/.runtime/bz/install/\(hash)/A-server.jar", megabytes: 1.2)
        try f.write("\(b)/.runtime/bz/\(hash)/execroot/out.o", megabytes: 0.5)
        try f.write("\(b)/.runtime/bz/\(hash)/server/pid", text: "1")
        try f.write("\(b)/.runtime/state/test.sqlite", megabytes: 0.3)
        // A project where one "build" folder is real source.
        try f.repository("app")
        try f.write("app/package.json", text: "{}")
        try f.write("app/.gitignore", text: "dist/\n")
        try f.write("app/build/release.sh", text: "echo")
        try f.write("app/dist/bundle.js", megabytes: 0.4)
        f.git("app", ["add", "."])
        f.git("app", ["commit", "-qm", "source"])
        try f.write(".cache/uv/archive/x.whl", megabytes: 1.1)
        try f.write(".cache/huggingface/hub/models--org--name/blobs/a", megabytes: 1.1)
        try f.write("Downloads/Tool.dmg", megabytes: 1.3)
        try f.write("experiments/weights.gguf", megabytes: 1.4)
        try f.write("experiments/forward.log", megabytes: 1.5)

        let result = DiskScanner.scan(f.config)
        func find(_ suffix: String, _ category: Category) -> Item? {
            result.items.first { $0.category == category && $0.path.hasSuffix(suffix) }
        }

        let taskA = try #require(find("/task-a", .workspaces))
        #expect(taskA.verdict == .keep)
        #expect(taskA.cleanup == .nothing)
        #expect(taskA.tags.contains("local-work"))
        let taskB = try #require(find("/task-b", .workspaces))
        #expect(taskB.verdict == .review)
        #expect(taskB.cleanup == .trash)

        let modules = try #require(find("/node_modules", .builds))
        #expect(modules.verdict == .safe)
        #expect(modules.title.contains("task-b"))
        let bazel = try #require(result.items.first { $0.tags.contains("bazel") })
        #expect(bazel.path.hasSuffix("/.runtime/bz"))
        #expect(bazel.bytes >= 1_700_000, "the output base counts toward its root")
        let state = try #require(find("/.runtime", .builds))
        #expect(state.verdict == .review)
        #expect(state.notes.contains { $0.contains("databases") })

        #expect(find("/app/build", .builds)?.verdict == .keep, "git tracks it")
        #expect(find("/app/dist", .builds)?.verdict == .safe, "git ignores it")
        #expect(find("/.cache/uv", .caches)?.verdict == .safe)
        let hub = try #require(find("/.cache/huggingface", .models))
        #expect(hub.verdict == .review)
        #expect(hub.notes.contains { $0.contains("org/name") })
        #expect(find("/Tool.dmg", .installers) != nil)
        #expect(find("/weights.gguf", .models) != nil)
        #expect(find("/forward.log", .logs)?.cleanup == .truncate)

        // Nothing is counted twice: nested items are left out of the workspace's own share.
        let inside = result.items.filter { $0.path.hasPrefix(taskB.path + "/") }.reduce(0) { $0 + $1.bytes }
        #expect(taskB.totalBytes == taskB.bytes + inside)
        #expect(!result.weeks.isEmpty)
    }

    @Test func switchedOffServicesMakeTheirBuildFoldersCheckFirst() throws {
        let f = try Fixture()
        try f.write("services/api/package.json", text: "{}")
        try f.write("services/api/node_modules/lib.js", megabytes: 0.5)
        func modules() -> Item? { DiskScanner.scan(f.config).items.first { $0.path.hasSuffix("node_modules") } }
        #expect(modules()?.verdict == .safe)
        let plist: [String: Any] = ["Label": "dev.example.api", "Disabled": true,
                                    "WorkingDirectory": f.home + "/services/api", "ProgramArguments": ["/usr/bin/true"]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try f.write("Library/LaunchAgents/dev.example.api.plist", text: String(decoding: data, as: UTF8.self))
        #expect(modules()?.verdict == .review)
    }

    @Test func protectedFoldersAreListedButNeverOffered() throws {
        let f = try Fixture()
        try f.write("code/site/package.json", text: "{}")
        try f.write("code/site/node_modules/lib.js", megabytes: 0.5)
        var config = f.config
        #expect(DiskScanner.scan(config).items.first { $0.path.hasSuffix("node_modules") }?.verdict == .safe)
        config.protectedPaths = [f.home + "/code/site"]
        let item = try #require(DiskScanner.scan(config).items.first { $0.path.hasSuffix("node_modules") })
        #expect(item.verdict == .keep)
        #expect(!item.canClean)
    }

    @Test func remotesOnThisMacDoNotCountAsCopies() throws {
        #expect(Git.isOffMachine("git@github.com:org/repo.git"))
        #expect(Git.isOffMachine("https://github.com/org/repo"))
        #expect(Git.isOffMachine("ssh://user@build.example.com/repo"))
        #expect(!Git.isOffMachine("/Users/me/repo.git"))
        #expect(!Git.isOffMachine("../sibling"))
        #expect(!Git.isOffMachine("file:///tmp/repo"))
        #expect(!Git.isOffMachine("http://127.0.0.1:33000/org/repo.git"))
        #expect(!Git.isOffMachine("http://user@localhost:3000/x"))

        let f = try Fixture()
        try f.repository("repo")
        try f.write("repo/a", text: "1")
        f.git("repo", ["add", "."])
        f.git("repo", ["commit", "-qm", "one"])
        f.git("repo", ["remote", "add", "origin", f.root + "/elsewhere.git"])
        f.git("repo", ["update-ref", "refs/remotes/origin/main", "HEAD"])
        #expect(Git.inspect(repositories: [f.home + "/repo"]).localOnlyCommits == 1, "a local path is not a backup")
        f.git("repo", ["remote", "set-url", "origin", "https://example.invalid/repo.git"])
        #expect(Git.inspect(repositories: [f.home + "/repo"]).localOnlyCommits == 0)
        try f.write("repo/new-file", text: "untracked")
        #expect(Git.inspect(repositories: [f.home + "/repo"]).uncommitted == 1)
    }
}

@Suite struct GuardTests {
    private func blocked(_ f: Fixture, _ item: Item, config: ScanConfig? = nil,
                         processes: ProcessSnapshot = ProcessSnapshot()) -> String? {
        let check = Guard.preflight([item], config: config ?? f.config, processes: processes)[0]
        return check.ready ? nil : check.blocked.joined()
    }

    @Test func refusesLinksAndPathsOutsideItsFolders() throws {
        let f = try Fixture()
        try f.write("\(f.root)/outside/precious.txt", text: "keep")
        try f.write("work/cache/file", text: "x")
        try FileManager.default.createSymbolicLink(atPath: f.home + "/work/link", withDestinationPath: f.root + "/outside")

        #expect(blocked(f, f.item("work/link"))?.contains("symbolic link") == true)
        #expect(blocked(f, f.item("work/link/precious.txt"))?.contains("symbolic link") == true)
        var outside = f.item("x")
        outside.paths = [f.root + "/outside"]
        #expect(blocked(f, outside)?.contains("outside") == true)
        outside.paths = [f.home + "/work/../../outside"]
        #expect(blocked(f, outside)?.contains("plain absolute path") == true)
        outside.paths = [f.home]
        #expect(blocked(f, outside) != nil)
        #expect(blocked(f, f.item("work")) != nil, "a folder directly in home is never permanently deleted")
        #expect(blocked(f, f.item("work/cache")) == nil)
    }

    @Test func honoursProtectedPathsAndKeys() throws {
        let f = try Fixture()
        try f.write("projects/demo/node_modules/a", text: "x")
        try f.write(".ssh/old/id", text: "x")
        var config = f.config
        config.protectedPaths = [f.home + "/projects/demo"]
        #expect(blocked(f, f.item("projects/demo/node_modules"), config: config)?.contains("protected") == true)
        #expect(blocked(f, f.item(".ssh/old"))?.contains("keys") == true)
    }

    @Test func refusesTrackedFilesAndUnpushedWork() throws {
        let f = try Fixture()
        try f.repository("code/app")
        try f.write("code/app/build/script.sh", text: "echo")
        f.git("code/app", ["add", "."])
        f.git("code/app", ["commit", "-qm", "only here"])
        #expect(blocked(f, f.item("code/app/build"))?.contains("Git tracks") == true)
        #expect(blocked(f, f.item("code/app", cleanup: .trash, category: .workspaces, verdict: .review))?
            .contains("nowhere else") == true)
    }

    @Test func refusesFoldersSomeProcessIsUsing() throws {
        let f = try Fixture()
        try f.write("proj/node_modules/a", text: "x")
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        sleeper.currentDirectoryURL = URL(fileURLWithPath: f.home + "/proj/node_modules")
        try sleeper.run()
        defer { sleeper.terminate() }
        Thread.sleep(forTimeInterval: 0.3)
        let processes = ProcessSnapshot.capture(home: f.home)
        #expect(blocked(f, f.item("proj/node_modules"), processes: processes)?.contains("In use") == true)
    }

    @Test func refusesSafeBuildFoldersInsideABusyWorkspace() throws {
        let f = try Fixture()
        try f.write("Documents/Codex/2026-10-23/task/node_modules/a", text: "x")
        let workspace = f.home + "/Documents/Codex/2026-10-23/task"
        let processes = ProcessSnapshot(open: [(path: workspace, owner: "node (pid 9)")])
        let reason = blocked(f, f.item("Documents/Codex/2026-10-23/task/node_modules", tags: ["rebuild"]),
                             processes: processes)
        #expect(reason?.contains("in use") == true)
    }

    @Test func refusesWhatALoginJobRuns() throws {
        let f = try Fixture()
        try f.write("tools/server/node_modules/a", text: "x")
        let job = LoginJob(label: "dev.example.server", plist: "", arguments: [],
                           strings: [f.home + "/tools/server/node_modules/a"], enabled: true)
        let processes = ProcessSnapshot(loginJobs: [job])
        #expect(blocked(f, f.item("tools/server/node_modules"), processes: processes)?.contains("login job") == true)
        #expect(LoginJob(label: "x", plist: "", arguments: ["/opt/homebrew/bin/colima", "start", "byoc", "--foreground"],
                         strings: [], enabled: true).startsColima("byoc"))
        #expect(!LoginJob(label: "x", plist: "", arguments: ["colima", "start", "other"], strings: [], enabled: true)
            .startsColima("byoc"))
    }

    @Test func refusesEverythingWhenItCannotSeeProcesses() throws {
        let f = try Fixture()
        try f.write("a/b/c", text: "x")
        var processes = ProcessSnapshot()
        processes.complete = false
        #expect(blocked(f, f.item("a/b"), processes: processes)?.contains("Couldn't check") == true)
    }

    @Test func inUseAndKeepItemsAreNeverReady() throws {
        let f = try Fixture()
        try f.write("a/b/c", text: "x")
        for verdict in [Verdict.inUse, .keep] {
            #expect(blocked(f, f.item("a/b", verdict: verdict)) != nil)
        }
    }
}

@Suite struct CleanerTests {
    @Test func removesReadOnlyTreesWithoutFollowingLinks() throws {
        let f = try Fixture()
        try f.write("\(f.root)/outside/precious.txt", text: "keep")
        try f.write("proj/bz/out/deep/file", text: "x")
        try FileManager.default.createSymbolicLink(atPath: f.home + "/proj/bz/escape", withDestinationPath: f.root + "/outside")
        _ = Shell.run(["chmod", "a-w", f.home + "/proj/bz/out/deep", f.home + "/proj/bz/out", f.root + "/outside"])
        defer { _ = Shell.run(["chmod", "u+w", f.root + "/outside"]) }

        let store = Store(directory: URL(fileURLWithPath: f.root + "/data"))
        let checks = Guard.preflight([f.item("proj/bz")], config: f.config, processes: ProcessSnapshot())
        let report = Cleaner.clean(checks, config: f.config, store: store)

        #expect(report.failures == 0)
        #expect(!f.exists("proj/bz"))
        #expect(f.exists("\(f.root)/outside/precious.txt"))
        let mode = try FileManager.default.attributesOfItem(atPath: f.root + "/outside")[.posixPermissions] as? Int
        #expect((mode ?? 0) & 0o200 == 0, "a linked folder's permissions are left alone")
        #expect(store.activity().count == 1)
        #expect(store.history().last?.kind == "cleanup")
    }

    @Test func emptiesLogsAndContentsButKeepsTheFolder() throws {
        let f = try Fixture()
        let log = try f.write("proj/run.log", megabytes: 1)
        try f.write("Library/Caches/Google/Chrome/Default/Cache/a", text: "x")
        try Cleaner.perform(.truncate, paths: [log], config: f.config)
        try Cleaner.perform(.deleteContents, paths: [f.home + "/Library/Caches/Google/Chrome"], config: f.config)
        let size = try FileManager.default.attributesOfItem(atPath: log)[.size] as? Int
        #expect(size == 0)
        #expect(f.exists("Library/Caches/Google/Chrome"))
        #expect(!f.exists("Library/Caches/Google/Chrome/Default"))
    }

    @Test func removesCleanWorktreesAndKeepsTheirCommits() throws {
        let f = try Fixture()
        try f.repository("code/main")
        try f.write("code/main/a", text: "1")
        f.git("code/main", ["add", "."])
        f.git("code/main", ["commit", "-qm", "base"])
        f.git("code/main", ["worktree", "add", "-q", "-b", "agent", f.home + "/trees/one/wt"])
        #expect(Git.isLinkedWorktree(f.home + "/trees/one/wt"))
        let item = f.item("trees/one/wt", cleanup: .gitWorktreeRemove, category: .workspaces, verdict: .review)

        try f.write("trees/one/wt/dirty", text: "unsaved")
        #expect(!Guard.preflight([item], config: f.config, processes: ProcessSnapshot())[0].ready)
        try FileManager.default.removeItem(atPath: f.home + "/trees/one/wt/dirty")

        let checks = Guard.preflight([item], config: f.config, processes: ProcessSnapshot())
        #expect(checks[0].ready, "\(checks[0].blocked)")
        let report = Cleaner.clean(checks, config: f.config, store: Store(directory: URL(fileURLWithPath: f.root + "/data")))
        #expect(report.failures == 0, "\(report.entries.map(\.message))")
        #expect(!f.exists("trees/one/wt"))
        f.git("code/main", ["rev-parse", "--verify", "agent"])
    }

    @Test func removesWorktreesOfABareRepository() throws {
        let f = try Fixture()
        try f.repository("seed")
        try f.write("seed/a", text: "1")
        f.git("seed", ["add", "."])
        f.git("seed", ["commit", "-qm", "base"])
        f.git("seed", ["clone", "-q", "--bare", f.home + "/seed", f.home + "/hub/bare.git"])
        f.git("hub/bare.git", ["worktree", "add", "-q", "-b", "agent", f.home + "/trees/b/wt"])
        try Cleaner.perform(.gitWorktreeRemove, paths: [f.home + "/trees/b/wt"], config: f.config)
        #expect(!f.exists("trees/b/wt"))
        f.git("hub/bare.git", ["rev-parse", "--verify", "agent"])
    }

    @Test func historyIsCapped() throws {
        let f = try Fixture()
        let store = Store(directory: URL(fileURLWithPath: f.root + "/data"))
        for i in 0..<3 {
            store.append(Snapshot(date: Date(timeIntervalSince1970: Double(i)), total: 10, free: Int64(i), kind: "sample"))
        }
        #expect(store.history().map(\.free) == [0, 1, 2])
        var preferences = Preferences()
        preferences.protectedPaths = ["/x"]
        store.save(preferences)
        #expect(store.preferences().protectedPaths == ["/x"])
    }
}

@Suite struct EnrichmentTests {
    @Test func identifiesManifestsAndComparesWholeProjectSizes() throws {
        let f = try Fixture()
        _ = try f.write("repos/example/pyproject.toml")
        _ = try f.write("repos/example/go.mod")
        var first = DiskScanner.scan(f.config)
        let project = try #require(first.items.first { $0.path.hasSuffix("/repos/example") })
        let pattern = try #require(ArtifactContext.match(project, path: project.path))
        #expect(pattern.name == "Go · Python")
        #expect(pattern.evidence.contains("pyproject.toml"))
        let store = Store(directory: URL(fileURLWithPath: f.root + "/records"))
        first.date = Date(timeIntervalSince1970: 100)
        try store.record(first)
        var next = first
        next.date = Date(timeIntervalSince1970: 200)
        let index = try #require(next.items.firstIndex { $0.id == project.id })
        next.items[index].totalBytes += 8192
        try store.record(next)
        let saved = try #require(store.lastScan())
        #expect(saved.change(next.items[index]) == 8192)
        var entry = ActivityEntry(title: project.title, action: "Delete", paths: project.paths, bytes: 1, ok: true, message: "")
        #expect(saved.lastCleanup(of: project, activity: [entry]) == nil)
        entry.date = first.date
        #expect(saved.lastCleanup(of: project, activity: [entry])?.id == entry.id)
        entry.ok = false
        #expect(saved.lastCleanup(of: project, activity: [entry]) == nil)
    }
}

struct BackupTests {
    @Test func protectsInventoryAndFindsMoreCaches() throws {
        let f = try Fixture()
        try f.write("Pictures/Photos.photoslibrary/large.log", megabytes: 3)
        try f.write("Movies/node_modules/movie", megabytes: 1)
        try f.write("Library/Application Support/Example/download.dmg", megabytes: 3)
        try f.write(".cache/pip/wheel", megabytes: 1)
        try f.write(".cache/other/data", megabytes: 1)
        var config = f.config
        config.thresholds.unknownCache = 500_000
        let result = DiskScanner.scan(config)
        #expect(result.items(in: .storage).count == 3)
        #expect(result.bytes(in: .storage) >= 7_000_000)
        #expect(result.items.filter(\.canClean).allSatisfy { $0.category == .caches })
        #expect(result.items.first { $0.path.hasSuffix("/pip") }?.verdict == .safe)
        #expect(result.items.first { $0.path.hasSuffix("/other") }?.verdict == .review)
    }

    @Test func verifiesAndRestoresWithoutOverwriting() throws {
        let f = try Fixture()
        let fm = FileManager.default
        let folder = URL(fileURLWithPath: f.home + "/Downloads/-sample folder")
        let data = try f.write("Downloads/-sample folder/content", megabytes: 1)
        try fm.createSymbolicLink(atPath: folder.path + "/link", withDestinationPath: "content")
        let directory = URL(fileURLWithPath: f.root)
        let drive = BackupDrive(id: "test", root: directory)
        let backups = Backups(store: Store(directory: directory))
        let record = try backups.create(folder, in: directory, drive: drive) { _ in }
        #expect(record.bytes < 100_000)
        #expect(backups.list().first?.id == record.id)
        #expect(throws: BackupFailure.self) { try backups.restore(record, from: directory, config: f.config) }
        try fm.removeItem(at: folder)
        var protected = f.config
        protected.protectedPaths = [data]
        #expect(throws: BackupFailure.self) { try backups.restore(record, from: directory, config: protected) }
        try backups.restore(record, from: directory, config: f.config)
        #expect(fm.contents(atPath: data) == Data(repeating: 7, count: 1_000_000))
        #expect(try fm.destinationOfSymbolicLink(atPath: folder.path + "/link") == "content")
        try fm.removeItem(at: folder)
        try Data("corrupt".utf8).write(to: directory.appendingPathComponent(record.filename))
        #expect(throws: BackupFailure.self) { try backups.restore(record, from: directory, config: f.config) }
        #expect(!fm.fileExists(atPath: folder.path))
    }
}

extension BackupTests {
    @Test func deepCleanupLimitsReviewItemsToStaleCachesAndInstallers() throws {
        let f = try Fixture()
        var scan = DiskScanner.scan(f.config)
        let safe = f.item("build")
        var cache = f.item("cache", category: .caches, verdict: .review, tags: ["unknown-cache"])
        cache.modified = scan.date.addingTimeInterval(-31 * 86_400)
        var installer = f.item("installer", category: .installers, verdict: .review)
        installer.modified = cache.modified
        var recent = installer
        recent.modified = scan.date
        var busy = cache
        busy.verdict = .inUse
        var personal = installer
        personal.category = .largeFiles
        scan.items = [safe, cache, installer, recent, busy, personal]
        #expect(scan.deepCleanup == [safe, cache, installer])
    }
}

struct WorkspaceTreeTests {
    @Test func includesHiddenNestedFilesAndDoesNotFollowLinks() throws {
        let f = try Fixture()
        let root = f.home + "/repos/sample"
        let file = try f.write("repos/sample/.build/sub/output.bin", megabytes: 2)
        try f.write("repos/sample/other.BIN", megabytes: 1)
        try f.write("repos/sample/README")
        try f.write("elsewhere/huge", megabytes: 3)
        let fm = FileManager.default
        try fm.createDirectory(atPath: root + "/empty", withIntermediateDirectories: false)
        try fm.linkItem(atPath: file, toPath: root + "/copy.bin")
        try fm.createSymbolicLink(atPath: root + "/shortcut", withDestinationPath: f.home + "/elsewhere")
        let tree = try WorkspaceTree.measure(root)
        let top = tree.nodes[0]
        #expect(tree.children(of: 0).count == 6)
        #expect(top.bytes >= 3_000_000 && top.bytes < 3_100_000)
        #expect(top.files == 5)
        #expect(tree.sharedLinks == 1)
        #expect(tree.files(in: 0, type: ".bin").count == 3)
        #expect(tree.types(in: 0).first?.id == ".bin")
        #expect(tree.types(in: 0).reduce(Int64(0)) { $0 + $1.bytes } == top.bytes)
        let build = try #require(tree.nodes.first { $0.name == ".build" })
        let nested = try #require(tree.files(in: build.id).first)
        #expect(tree.fullPath(nested) == file)
        #expect(tree.children(of: build.id).count == 1)
        #expect(tree.nodes.first { $0.name == "shortcut" }?.isLink == true)
        #expect(throws: CocoaError.self) { try WorkspaceTree.measure(root + "/shortcut") }
    }

    @Test func everyWorkspaceIsListedAndMeasured() throws {
        let f = try Fixture()
        try f.write("repos/a/package.json")
        try f.write("repos/a/node_modules/dependency/data", megabytes: 1.2)
        try f.write("repos/b/file", megabytes: 0.1)
        var config = f.config
        config.thresholds.listed = 50_000_000
        let items = DiskScanner.scan(config).items(in: .workspaces)
        #expect(items.count == 2)
        for item in items {
            #expect(item.paths.count == 1)
            let tree = try WorkspaceTree.measure(item.path)
            #expect(tree.nodes[0].bytes == item.totalBytes)
        }
    }
}
