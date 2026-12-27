import Foundation

public struct Thresholds: Sendable {
    /// Smaller build folders, installers, logs and workspaces are grouped together.
    public var listed: Int64 = 50_000_000
    public var largeFile: Int64 = 100_000_000
    public var modelFile: Int64 = 100_000_000
    public var logFile: Int64 = 20_000_000
    public var temporary: Int64 = 50_000_000
    public var unknownCache: Int64 = 50_000_000
    public var installer: Int64 = 1_000_000
    public init() {}
}

public struct ScanConfig: Sendable {
    public var home: String
    /// Folders whose direct children are temporary.
    public var temporaryRoots: [String]
    public var otherRoots: [String]
    /// Extra folders whose children are each a workspace.
    public var workspaceRoots: [String]
    /// Nothing at, under or above these is ever removed.
    public var protectedPaths: [String]
    public var thresholds = Thresholds()
    public var cloneRoots: [String]
    /// The date this Mac was set up. Older timestamps were carried over from elsewhere.
    public var setupDate: Date
    public var queryColima = true

    public init(home: String, temporaryRoots: [String] = [], otherRoots: [String] = [], workspaceRoots: [String] = [],
                protectedPaths: [String] = [], cloneRoots: [String] = [], setupDate: Date = .distantPast) {
        self.home = ScanConfig.resolve(home)
        self.temporaryRoots = temporaryRoots.map(ScanConfig.resolve)
        self.otherRoots = otherRoots.map(ScanConfig.resolve)
        self.workspaceRoots = workspaceRoots.map(ScanConfig.resolve)
        self.protectedPaths = protectedPaths.map(ScanConfig.resolve)
        self.cloneRoots = cloneRoots
        self.setupDate = setupDate
    }

    public static func resolve(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        if let real = realpath(expanded, nil) {
            defer { free(real) }
            return String(cString: real)
        }
        return (expanded as NSString).standardizingPath
    }

    private static func darwinDirectory(_ name: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 1024)
        guard confstr(name, &buffer, buffer.count) > 0 else { return nil }
        let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return resolve(text)
    }

    public static func standard(protected: [String] = [], workspaceRoots: [String] = []) -> ScanConfig {
        let home = NSHomeDirectory()
        // The real per-user folders, whatever TMPDIR says.
        let temp = darwinDirectory(_CS_DARWIN_USER_TEMP_DIR)
        var temporary = ["/private/tmp", "/private/var/tmp"]
        if let temp { temporary.append(temp) }
        var clones: [String] = []
        if let temp {
            clones.append(((temp as NSString).deletingLastPathComponent as NSString).appendingPathComponent("X"))
        }
        var info = stat()
        var setup = Date.distantPast
        if stat("/private/var/db/.AppleSetupDone", &info) == 0 || stat(home, &info) == 0 {
            setup = Date(timeIntervalSince1970: TimeInterval(info.st_birthtimespec.tv_sec))
        }
        return ScanConfig(home: home, temporaryRoots: temporary, otherRoots: ["/opt/homebrew/var/log"],
                          workspaceRoots: workspaceRoots, protectedPaths: protected, cloneRoots: clones,
                          setupDate: setup)
    }
}

struct KnownFolder {
    var category: Category
    var title: String
    var verdict: Verdict
    var cleanup: CleanupKind
    var detail: String
    var tags: Set<String> = []
}

struct RebuildRule {
    /// Files next to the folder that show how to rebuild it. Empty means none are needed.
    var siblings: [String]
    var detail: String
    /// Generic names such as `build` count only when git ignores them.
    var requiresIgnore = false
}

/// Knowledge about where developer tools and coding agents keep things.
struct Catalog {
    let config: ScanConfig
    let known: [String: KnownFolder]

    var home: String { config.home }

    init(config: ScanConfig) {
        self.config = config
        var table: [String: KnownFolder] = [:]
        func add(_ relative: String, _ category: Category, _ title: String, _ verdict: Verdict,
                 _ cleanup: CleanupKind, _ detail: String, tags: Set<String> = []) {
            let path = relative.hasPrefix("/") ? relative : config.home + "/" + relative
            table[path] = KnownFolder(category: category, title: title, verdict: verdict, cleanup: cleanup,
                                      detail: detail, tags: tags)
        }
        func cache(_ relative: String, _ title: String, _ detail: String = "Downloaded or rebuilt when next needed.",
                   _ cleanup: CleanupKind = .delete, tags: Set<String> = []) {
            add(relative, .caches, title, .safe, cleanup, detail, tags: tags)
        }

        cache("Library/Caches/go-build", "Go build cache", "Rebuilt by the next Go build.",
              .command(["go", "clean", "-cache"]), tags: ["go"])
        cache("go/pkg/mod", "Go module cache", "Modules are downloaded again when needed.",
              .command(["go", "clean", "-modcache"]), tags: ["go"])
        cache("Library/Caches/Homebrew", "Homebrew downloads")
        cache("Library/Caches/pip", "pip cache")
        cache(".cache/pip", "pip download cache")
        cache("Library/Caches/uv", "uv package cache")
        cache(".cache/ms-playwright", "Playwright browsers")
        cache(".cache/go-build", "Go compilation cache")
        cache(".cache/uv", "uv cache", "Downloaded again when needed. Existing environments keep working.")
        cache(".npm/_cacache", "npm cache")
        cache(".npm/_npx", "npx packages")
        for store in ["Library/pnpm/store", ".pnpm-store", ".local/share/pnpm/store"] {
            cache(store, "pnpm store",
                  "Packages are downloaded again. Space comes back only for ones no project still links to.")
        }
        cache("Library/Caches/pnpm", "pnpm metadata cache")
        cache("Library/Caches/Yarn", "Yarn cache")
        cache(".yarn/cache", "Yarn cache")
        cache(".bun/install/cache", "Bun cache")
        cache(".cargo/registry", "Cargo registry")
        cache(".cargo/git", "Cargo git checkouts")
        cache(".gradle/caches", "Gradle cache")
        add(".m2/repository", .caches, "Maven repository", .review, .delete,
            "May include artifacts you built and installed locally.")
        cache("Library/Caches/CocoaPods", "CocoaPods cache")
        cache("Library/Caches/org.swift.swiftpm", "Swift package cache")
        cache(".cache/zig", "Zig cache")
        cache("Library/Caches/zig", "Zig cache")
        cache("Library/Caches/bazel", "Bazel cache")
        cache(".cache/bazel", "Bazel cache")
        cache(".cache/bazel-disk", "Bazel disk cache", "Bazel rebuilds what it needs.")
        cache(".cache/bazel-repo", "Bazel repository cache")
        cache("Library/Caches/bazelisk", "Bazelisk downloads")
        cache("Library/Caches/ms-playwright", "Playwright browsers", "Installed again by `playwright install`.")
        cache(".cache/puppeteer", "Puppeteer browsers")
        cache(".cache/pre-commit", "pre-commit environments")
        cache("Library/Caches/golangci-lint", "golangci-lint cache")
        cache("Library/Caches/Google/Chrome", "Chrome cache", "Chrome downloads pages again.", .deleteContents,
              tags: ["while-running"])
        cache("Library/Caches/colima", "Colima downloads", "VM images, downloaded again for a new VM.")
        cache("Library/Developer/Xcode/DerivedData", "Xcode DerivedData", "Rebuilt by the next Xcode build.")
        cache("Library/Developer/Xcode/iOS DeviceSupport", "Xcode device support",
              "Copied again from a device when you connect it.")
        add("Library/Developer/Xcode/Archives", .caches, "Xcode archives", .review, .delete,
            "Release builds you may need for crash reports.")
        add("Library/Developer/CoreSimulator/Devices", .caches, "Simulators", .review,
            .command(["xcrun", "simctl", "delete", "unavailable"]),
            "Removes simulators whose system version is no longer installed.")
        add("Library/Caches/Codex", .caches, "Codex app cache", .review, .delete,
            "The Codex app recreates it. Quit the app first.")
        add("Library/Caches/com.openai.codex", .caches, "Codex app update cache", .review, .delete,
            "Agent tools have been seen running from inside it.")
        add(".cache/codex-runtimes", .caches, "Codex runtimes", .review, .delete,
            "Tools that Codex runs agents with. It downloads them again.")

        add(".cache/huggingface", .models, "Hugging Face cache", .review, .delete,
            "Models are downloaded again on next use, if you still have access.")
        add(".ollama/models", .models, "Ollama models", .review, .delete, "Pull them again with `ollama pull`.")
        add(".lmstudio/models", .models, "LM Studio models", .review, .delete, "Downloaded again from LM Studio.")
        add(".cache/lm-studio", .models, "LM Studio data", .review, .delete, "Downloaded again from LM Studio.")
        add(".cache/torch", .models, "PyTorch hub cache", .review, .delete, "Downloaded again on next use.")

        func agent(_ relative: String, _ title: String) {
            add(relative, .agentData, title, .keep, .nothing,
                "Chat history, memory and settings. Headroom never deletes these.")
        }
        agent(".codex/sessions", "Codex session history")
        agent(".codex", "Codex data")
        agent(".claude", "Claude Code data")
        agent(".t3/userdata", "T3 Code threads and settings")
        agent(".t3/runtime", "T3 Code runtime")
        agent(".t3/tools", "T3 Code tools")
        agent(".t3/backups", "T3 Code backups")
        agent(".gemini", "Gemini CLI data")
        agent(".cursor", "Cursor data")
        agent(".pi", "pi agent data")
        for app in ["Claude", "Codex", "Cursor", "Code"] {
            agent("Library/Application Support/\(app)", app == "Code" ? "VS Code data" : "\(app) app data")
        }

        add("Library/Logs", .logs, "App logs", .review, .deleteContents, "Logs written by apps and tools.",
            tags: ["while-running"])
        add("/opt/homebrew/var/log", .logs, "Homebrew service logs", .review, .deleteContents,
            "Logs from services started by Homebrew.", tags: ["while-running"])
        add("Library/Containers/com.docker.docker/Data/vms", .vms, "Docker Desktop disk", .keep, .nothing,
            "Reclaim space with `docker system prune` or Docker Desktop's settings.")
        known = table
    }

    /// Folders inside ~/Library that are worth scanning. The rest is left alone.
    var libraryRoots: [String] {
        [
            "Library/Logs", "Library/pnpm", "Library/org.swift.swiftpm",
            "Library/Developer/Xcode", "Library/Developer/CoreSimulator",
            "Pictures", "Movies", "Music", ".Trash",
        ].map { home + "/" + $0 }
    }

    private static let standardFolders: Set<String> = [
        "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "go",
    ]

    private static let projectContainers: Set<String> = [
        "repos", "services", "Developer", "Projects", "projects", "Code", "code", "src", "workspace", "dev",
    ]

    func relative(_ path: String) -> [Substring]? {
        guard path.hasPrefix(home + "/") else { return nil }
        return path.dropFirst(home.count + 1).split(separator: "/")
    }

    func inventoryOnly(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        return parent == "/Applications" || parent == home + "/Library/Application Support"
            || ["Pictures", "Music", "Movies", ".Trash"].contains { path == home + "/" + $0 }
    }

    /// Handled separately as read-only totals.
    func isSkipped(_ path: String, name: String) -> Bool {
        if name.hasSuffix(".photoslibrary") || name.hasSuffix(".musiclibrary") { return true }
        guard let parts = relative(path), parts.count == 1 else { return false }
        return ["Pictures", "Music", "Movies", ".Trash", "Library"].contains(String(parts[0]))
    }

    /// Folders split into their children so they can be scanned in parallel.
    func isContainer(_ path: String) -> Bool {
        if config.workspaceRoots.contains(path) { return true }
        if let parts = claudeParts(path), parts.count <= 2 { return true }
        if path == home + "/Library/Caches" { return true }
        guard let parts = relative(path) else { return false }
        let p = parts.map(String.init)
        switch p.count {
        case 1:
            return ["Documents", ".t3", ".cache"].contains(p[0]) || Self.projectContainers.contains(p[0])
        case 2:
            return (p[0] == "Documents" && p[1] == "Codex") || (p[0] == ".t3" && (p[1] == "worktrees" || p[1] == "scratch"))
        case 3:
            return (p[0] == "Documents" && p[1] == "Codex") || (p[0] == ".t3" && p[1] == "worktrees")
        default:
            return false
        }
    }

    /// Components below a temporary root when they start with Claude Code's `claude-<uid>` folder.
    private func claudeParts(_ path: String) -> [Substring]? {
        for root in config.temporaryRoots where path.hasPrefix(root + "/") {
            let parts = path.dropFirst(root.count + 1).split(separator: "/")
            if parts.first?.hasPrefix("claude-") == true { return parts }
        }
        return nil
    }

    /// The project name, when `path` is one Claude Code session's scratch folder.
    func claudeSession(_ path: String) -> String? {
        guard let parts = claudeParts(path), parts.count == 3 else { return nil }
        // Claude names the folder after the project path with "/" and "." turned into "-".
        var project = String(parts[1])
        let encodedHome = home.map { $0 == "/" || $0 == "." ? "-" : String($0) }.joined() + "-"
        if project.hasPrefix(encodedHome) { project = String(project.dropFirst(encodedHome.count)) }
        if project.hasPrefix("-t3-scratch-") { project = "T3 " + project.dropFirst("-t3-scratch-".count + 11) }
        return project.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Temporary folders are listed whole, not file by file.
    func isScratch(_ path: String) -> Bool {
        config.temporaryRoots.contains((path as NSString).deletingLastPathComponent) || claudeSession(path) != nil
    }

    /// The kind of workspace a folder is, or `nil` if it isn't one.
    func workspaceKind(_ path: String, hasGit: Bool) -> String? {
        let parent = (path as NSString).deletingLastPathComponent
        if parent.hasSuffix("/.claude/worktrees") { return "Claude Code worktree" }
        if config.workspaceRoots.contains(parent) { return "Workspace" }
        guard let parts = relative(path) else { return nil }
        let p = parts.map(String.init)
        switch p.count {
        case 1:
            if p[0].hasPrefix(".") || Self.standardFolders.contains(p[0]) || Self.projectContainers.contains(p[0]) { return nil }
            return "Project"
        case 2:
            if Self.projectContainers.contains(p[0]) { return "Project" }
            if p[0] == "Documents", p[1] != "Codex", hasGit { return "Project" }
            return nil
        case 3:
            if p[0] == ".t3", p[1] == "scratch" { return "T3 scratch thread" }
            return nil
        case 4:
            if p[0] == "Documents", p[1] == "Codex" { return "Codex task" }
            if p[0] == ".t3", p[1] == "worktrees" { return "T3 worktree" }
            if p[0] == ".codex", p[1] == "worktrees" { return "Codex worktree" }
            return nil
        default:
            return nil
        }
    }

    func workspaceTitle(_ path: String, kind: String) -> String {
        let name = (path as NSString).lastPathComponent
        let parent = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        switch kind {
        case "Codex task": return "\(name) · \(parent)"
        case "Codex worktree", "T3 worktree": return "\(parent)/\(name)"
        default: return name
        }
    }

    /// The VM a folder belongs to, as (tool, name).
    func vm(_ path: String) -> (tool: String, name: String)? {
        guard let parts = relative(path) else { return nil }
        let p = parts.map(String.init)
        func colima(_ folder: String) -> String? {
            if folder == "colima" { return "default" }
            return folder.hasPrefix("colima-") ? String(folder.dropFirst(7)) : nil
        }
        if p.count == 4, p[0] == ".colima", p[1] == "_lima", p[2] == "_disks", let name = colima(p[3]) { return ("Colima", name) }
        if p.count == 3, p[0] == ".colima", p[1] == "_lima", let name = colima(p[2]) { return ("Colima", name) }
        if p.count == 2, p[0] == ".lima", !p[1].hasPrefix("_") { return ("Lima", p[1]) }
        if p.count == 1, p[0] == ".orbstack" { return ("OrbStack", "data") }
        return nil
    }

    static let rebuildRules: [String: RebuildRule] = {
        let node = RebuildRule(siblings: ["package.json"], detail: "Reinstalled from package.json.")
        let python = RebuildRule(siblings: ["requirements.txt", "pyproject.toml", "uv.lock", "poetry.lock", "Pipfile", "setup.py"],
                                 detail: "Recreated from the project's dependency list.")
        let generic = RebuildRule(siblings: ["package.json", "Cargo.toml", "pyproject.toml", "setup.py", "CMakeLists.txt",
                                             "build.gradle", "build.gradle.kts", "go.mod"],
                                  detail: "Ignored by git and rebuilt from source.", requiresIgnore: true)
        return [
            "node_modules": node,
            ".parcel-cache": node,
            ".svelte-kit": node,
            ".nuxt": node,
            ".next": RebuildRule(siblings: ["package.json"], detail: "Next.js rebuilds it."),
            ".turbo": RebuildRule(siblings: ["package.json"], detail: "Turborepo rebuilds it."),
            ".venv": python,
            "venv": python,
            "target": RebuildRule(siblings: ["Cargo.toml", "pom.xml"], detail: "Rebuilt by the next build."),
            ".build": RebuildRule(siblings: ["Package.swift"], detail: "Rebuilt by `swift build`."),
            ".zig-cache": RebuildRule(siblings: ["build.zig"], detail: "Rebuilt by `zig build`."),
            "zig-out": RebuildRule(siblings: ["build.zig"], detail: "Rebuilt by `zig build`."),
            ".godot": RebuildRule(siblings: ["project.godot"], detail: "Godot reimports assets when the project opens."),
            "DerivedData": RebuildRule(siblings: [], detail: "Rebuilt by the next Xcode build."),
            ".gradle": RebuildRule(siblings: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"],
                                   detail: "Rebuilt by Gradle."),
            "Pods": RebuildRule(siblings: ["Podfile"], detail: "Reinstalled by `pod install`."),
            ".terraform": RebuildRule(siblings: ["main.tf", "versions.tf", "providers.tf"], detail: "Restored by `terraform init`."),
            "build": generic,
            "dist": generic,
        ]
    }()

    /// Folders that agents fill with build roots, test databases and logs together.
    static let runStateNames: Set<String> = [".runtime", ".factory"]

    private static let opaqueNames: Set<String> = [
        "node_modules", ".venv", "venv", "target", ".build", ".next", ".turbo", ".zig-cache", "zig-out", ".godot",
        "DerivedData", ".gradle", "Pods", ".terraform", ".git",
    ]

    private static let bundleSuffixes = [".app", ".framework", ".xcarchive", ".imovielibrary", ".bundle"]

    /// Contents belong to the folder as a whole, so nothing inside is listed separately.
    func isOpaque(path: String, name: String) -> Bool {
        if Self.opaqueNames.contains(name) || Self.bundleSuffixes.contains(where: name.hasSuffix) { return true }
        if let folder = known[path], folder.category != .agentData { return true }
        return vm(path) != nil
    }

    static func isBazelHash(_ name: String) -> Bool {
        name.utf8.count == 32 && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// Files listed on their own: models, logs, installers, disk images and anything very large.
    func fileItem(path: String, bytes: Int64) -> Item? {
        let t = config.thresholds
        let name = (path as NSString).lastPathComponent
        let lower = name.lowercased()
        func item(_ category: Category, _ verdict: Verdict, _ cleanup: CleanupKind, _ detail: String,
                  tags: Set<String> = []) -> Item {
            Item(id: "file:" + path, category: category, title: name, paths: [path], bytes: bytes, files: 1,
                 verdict: verdict, cleanup: cleanup, detail: detail, tags: tags.union(["file"]))
        }
        func ends(_ suffixes: [String]) -> Bool { suffixes.contains(where: lower.hasSuffix) }

        if let parts = relative(path), parts.count >= 2, parts[0] == "Downloads", bytes >= t.installer,
           ends([".dmg", ".pkg", ".xip", ".iso"]) {
            return item(.installers, .review, .delete, "Installer in Downloads.", tags: ["installer"])
        }
        if bytes >= t.logFile, ends([".log", ".err", ".out"]) || lower.contains(".log.") {
            return item(.logs, .review, .truncate, "Emptying keeps the file, so a running writer carries on.",
                        tags: ["log"])
        }
        if bytes >= t.modelFile,
           ends([".gguf", ".safetensors", ".pt", ".pth", ".ckpt", ".onnx", ".mlmodel", ".tflite", ".h5"])
            || (lower.hasSuffix(".bin") && (lower.hasPrefix("pytorch_model") || lower.hasPrefix("ggml"))) {
            return item(.models, .review, .delete, "Model weights. Check you can download them again.")
        }
        guard bytes >= t.largeFile else { return nil }
        if ends([".tar", ".tar.gz", ".tgz", ".zip", ".tar.zst", ".zst", ".7z", ".tar.bz2", ".tar.xz", ".xz",
                 ".parquet", ".jsonl", ".arrow"]) {
            return item(.models, .review, .delete, "Dataset or archive. Check you can get it again.")
        }
        if ends([".img", ".raw", ".qcow2", ".vmdk"]) {
            return item(.vms, .review, .delete, "Disk image.")
        }
        if ends([".sqlite", ".db"]) {
            return item(.largeFiles, .keep, .nothing, "A database. Shrink it from the app that owns it.")
        }
        if ends([".pack"]) {
            return item(.largeFiles, .keep, .nothing, "Part of a git repository. `git gc` may shrink it.")
        }
        return item(.largeFiles, .review, .trash, "Large file.")
    }
}
