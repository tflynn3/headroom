import Foundation

/// Describes a recognizable storage format. A match identifies a convention, never the writer.
public struct ArtifactContext: Hashable, Sendable {
    public let name: String
    public let icon: String?
    public let app: String?
    public let explanation: String
    public let evidence: String

    public static let manifestPatterns = [
        ("go.mod", "Go", "go"), ("Cargo.toml", "Rust", "rust"),
        ("Package.swift", "Swift", "swift"), ("pyproject.toml", "Python", "python"),
        ("requirements.txt", "Python", "python"), ("package.json", "Node.js ecosystem", "nodejs"),
        ("project.godot", "Godot", "godot"), ("build.zig", "Zig", "zig")
    ]

    public static func match(_ item: Item, path: String) -> Self? {
        let file = (path as NSString).lastPathComponent.lowercased()
        let ext = (file as NSString).pathExtension
        let p = path.lowercased()
        func info(_ name: String, _ icon: String?, _ text: String, app: String? = nil,
                  evidence: String? = nil) -> Self {
            Self(name: name, icon: icon, app: app, explanation: text,
                 evidence: evidence ?? (path as NSString).lastPathComponent)
        }

        if item.category == .workspaces, let markers = item.projectMarkers,
           let first = manifestPatterns.first(where: { markers.contains($0.0) }) {
            let names = manifestPatterns.filter { markers.contains($0.0) }.map { $0.1 }
            var seen = Set<String>()
            return info(names.filter { seen.insert($0).inserted }.joined(separator: " · "), first.2,
                        "These manifests at the workspace root identify its tools and dependencies.",
                        evidence: markers.joined(separator: ", "))
        }
        if item.title.hasPrefix("Claude scratch ·"), !item.tags.contains("group") {
            return info("Claude Code scratch", "claude", "A temporary session directory can contain generated source, nested builds and test fixtures. Its encoded parent folder supplies the project hint.", app: "Claude", evidence: (path as NSString).deletingLastPathComponent)
        }
        switch file {
        case "com.google.googleupdater", "com.google.chrome.code_sign_clone":
            return info("Google software update", "chrome", file.hasSuffix("clone")
                        ? "A macOS signing clone associated with Chrome. Shared blocks can make the apparent folder size larger than the space released."
                        : "Downloaded updater files used by Google software. An updater can populate its cache again during a future update.")
        case "bazel", "bazel-cache", "bazelisk":
            return info("Bazel", "bazel", "Bazel stores downloaded tools, build actions and generated outputs. Isolated output roots can duplicate work across agent runs.")
        case "codex-runtimes": return info("Codex runtimes", nil, "Shared runtime downloads used by Codex tools. Active agents may depend on the installed copy.", app: "Codex")
        case "golangci-lint": return info("Go lint cache", "go", "Cached analysis results help the linter avoid repeating work across Go packages.")
        case "colima" where item.category == .caches: return info("Colima downloads", nil, "Downloaded VM images used when creating a virtual machine. The active profile disk is stored separately.")
        case "code cache", "gpucache", "crashpad":
            return info("Browser engine data", nil, "Chromium-based browsers and desktop apps commonly use these directories for compiled code, GPU caches or crash diagnostics. Check the enclosing application folder for ownership.")
        case "com.openai.codex", "codex":
            guard item.category == .agentData || item.category == .caches else { break }
            return info("Codex", nil, item.category == .agentData ? "Local desktop app data may include settings and workspace state." : "Application-managed cached resources and updates. Agent processes can launch tools from this location.", app: "Codex")
        case ".gemini": return info("Gemini CLI", nil, "Local agent configuration and session-related data. Review backup coverage before moving it.")
        case "node_modules", "_cacache", "_npx":
            return info("Node.js", "nodejs", "Installed JavaScript packages or package-manager downloads. A lockfile records exact versions and helps reproduce an installation.")
        case ".next": return info("Next.js", "nextjs", "Compiled routes, server bundles and build caches. The next build can regenerate these outputs from project sources.")
        case ".venv", "venv": return info("Python", "python", "A project-specific interpreter environment with installed packages. Local package edits and unrecorded dependencies can be hard to reproduce.")
        case "go-build": return info("Go", "go", "Compiled packages and test results shared by Go builds. Clearing the cache makes subsequent builds recompile packages.")
        case ".godot": return info("Godot", "godot", "Editor state and imported resources, including converted textures and meshes. Opening the project can trigger a lengthy reimport.")
        case ".zig-cache", "zig-cache", "zig-out": return info("Zig", "zig", "Build intermediates or installed build products. The build graph and toolchain determine what is regenerated.")
        case ".build" where item.category == .builds: return info("SwiftPM pattern", "swift", "Swift Package Manager commonly stores compiled targets, dependency checkouts and artifacts here. Rebuilding may require network access.")
        case "deriveddata": return info("Xcode", "swift", "Compiled products, index data and intermediates. Xcode can rebuild and reindex them.", app: "Xcode")
        case ".factory", ".runtime":
            return info("Agent run state", nil, "A run can contain nested checkouts, logs, test databases and generated builds. Inspect for unique work before treating the directory as disposable.")
        case "pytorch_model.bin": return info("PyTorch", "pytorch", "Serialized model weights. Restoring this file requires the original checkpoint or access to its distribution.")
        default: break
        }
        if item.tags.contains("file") || item.category == .largeFiles || item.category == .models {
            switch ext {
            case "3mf": return info("3MF print project", nil, "A 3MF package can include geometry, plate layout and slicer settings. An exported mesh may preserve only the geometry.", app: "BambuStudio")
            case "stl": return info("STL mesh", nil, "Triangle geometry for a printable surface. The mesh may be an original export with no editable CAD source.")
            case "blend": return info("Blender", nil, "A scene can contain meshes, animation, materials and packed assets.", app: "Blender")
            case "gguf": return info("GGUF", nil, "A model container used by local inference engines. It can hold quantized weights, tokenizer data and model metadata.")
            case "safetensors", "onnx": return info(ext == "onnx" ? "ONNX" : "Safetensors", nil, "A portable model artifact. A filename alone cannot establish whether it is a public download or a locally trained model.")
            case "sqlite", "sqlite3": return info("SQLite", nil, "An application database. A neighboring -wal file can contain committed changes that have yet to reach the main database.")
            case "dmg", "pkg", "xip":
                return info("macOS distribution package", nil, "A disk image, installer package or signed archive used to distribute software. Removing a downloaded installer usually leaves the installed application in place.")
            case "pages", "numbers", "key":
                let app = ["pages": "Pages", "numbers": "Numbers", "key": "Keynote"][ext]!
                return info(app + " document", nil, "An editable document that can include embedded media and revision-specific work. A PDF export may omit editable content.", app: app)
            case "parquet", "arrow": return info("Columnar data", nil, "A structured dataset optimized for analytical reads. Locally prepared training or analysis data may have no downloadable equivalent.")
            case "pdf": return info("PDF document", nil, "A portable document that can contain embedded fonts, page images and annotations. It may be the only saved copy.")
            case "qcow2", "vmdk": return info("Virtual disk", nil, "A guest filesystem image can contain installed software, databases and user files. Removing the image removes that guest state.")
            case "pack" where p.contains("/.git/objects/pack/"): return info("Git", "git", "Packed commit, tree and file objects shared by repository history. Git manages these as a set with index files.")
            case "tar", "tgz", "zip", "7z", "gz", "xz", "zst": return info("Archive or compressed file", nil, "Compressed contents may include a backup, dataset or original export. Check the contents and source before removing it.")
            default: break
            }
        }
        let known: [(String, String, String?, String?, String)] = [
            ("/go/pkg/mod", "Go modules", "go", nil, "Downloaded module source shared by Go projects. Private modules may require credentials to fetch again."),
            ("/.cargo/registry", "Cargo", "rust", nil, "Downloaded Rust crates and registry metadata shared by builds."),
            ("/pnpm/store", "pnpm", "pnpm", nil, "A content-addressed package store. Projects can share file data through hard links."),
            ("/.cache/uv", "uv · Python", "python", nil, "Downloaded Python distributions and built wheels reused across environments."),
            ("/caches/pip", "pip · Python", "python", nil, "Cached downloads and wheels reused by future package installations."),
            ("/caches/homebrew", "Homebrew", "homebrew", nil, "Downloaded bottles and source archives used when installing packages."),
            ("/.colima/", "Colima", nil, nil, "A container VM can hold images, volumes and Kubernetes state. Stopping a profile preserves its disk."),
            ("/com.docker.docker/", "Docker Desktop", "docker", "Docker", "The VM stores container images, volumes and writable layers shared across projects."),
            ("/.cache/huggingface", "Hugging Face", "huggingface", nil, "Model revisions can share blobs. Restoring a gated or removed revision may require access to the original files."),
            ("/google/chrome", "Google Chrome", "chrome", "Google Chrome", "Chrome-managed storage. Browser caches and profiles serve different purposes, so use the item’s specific cleanup verdict."),
            ("/.t3/", "T3 Code", nil, "T3 Code (Beta)", "T3 separates thread data, worktrees, runtime installations and backups. The matched location identifies which area contains this item."),
            ("/.codex", "Codex", nil, "Codex", "Codex stores session records, settings and worktrees in distinct locations. Session history can be unique to this Mac."),
            ("/.claude", "Claude Code", "claude", "Claude", "Claude Code stores local conversations, settings and workspace state. Project files and local history can have different backup coverage."),
            ("/application support/code", "Visual Studio Code", "vscode", "Visual Studio Code", "Editor-managed state can include workspace settings, extension data and local history.")
        ]
        if let rule = known.first(where: { p.contains($0.0 + "/") || p.hasSuffix($0.0) || ($0.0.hasSuffix("/") && p.contains($0.0)) }) {
            return info(rule.1, rule.2, rule.4, app: rule.3, evidence: rule.0)
        }
        return nil
    }
}

public struct ScanBaseline: Codable, Sendable {
    public let date: Date
    public let sizes: [String: Int64]

    public init(_ result: ScanResult) {
        date = result.date
        sizes = result.items.reduce(into: [:]) { sizes, item in
            if !item.tags.contains("group") { sizes[item.id] = item.totalBytes }
        }
    }
}

extension ScanResult {
    public func change(_ item: Item) -> Int64? {
        baseline?.sizes[item.id].map { item.totalBytes - $0 }
    }

    public func lastCleanup(of item: Item, activity: [ActivityEntry]) -> ActivityEntry? {
        let paths = Set(item.paths)
        return activity.first { entry in
            entry.ok && entry.date < date && !paths.isDisjoint(with: entry.paths)
        }
    }

    public func workspace(containing path: String) -> String? {
        items.filter { $0.category == .workspaces }.flatMap(\.paths)
            .filter { path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }
}
