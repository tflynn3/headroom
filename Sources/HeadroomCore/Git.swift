import Foundation

/// What would be lost if a folder with git repositories in it disappeared.
public struct GitState: Codable, Hashable, Sendable {
    public var repositories = 0
    public var checked = 0
    /// Commits that no remote on another machine has.
    public var localOnlyCommits = 0
    public var uncommitted = 0
    public var stashes = 0
    public var failures = 0

    public var hasLocalOnlyWork: Bool { localOnlyCommits > 0 || uncommitted > 0 || stashes > 0 }
    public var incomplete: Bool { failures > 0 || checked < repositories }

    public var summary: String {
        var parts: [String] = []
        if localOnlyCommits > 0 { parts.append("\(localOnlyCommits) commit\(localOnlyCommits == 1 ? "" : "s") only on this Mac") }
        if uncommitted > 0 { parts.append("\(uncommitted) uncommitted change\(uncommitted == 1 ? "" : "s")") }
        if stashes > 0 { parts.append("\(stashes) stash\(stashes == 1 ? "" : "es")") }
        return parts.joined(separator: ", ")
    }
}

public enum Git {
    /// Repository settings must not be able to run code while we look at them.
    private static let safety = [
        "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "--no-optional-locks",
    ]

    static func run(_ repo: String, _ arguments: [String], timeout: TimeInterval = 20) -> Shell.Output {
        Shell.run(["git", "-C", repo] + safety + arguments,
                  environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"], timeout: timeout)
    }

    /// A remote on another machine. Paths, file URLs and loopback servers are still this Mac.
    public static func isOffMachine(_ url: String) -> Bool {
        let u = url.lowercased()
        if u.isEmpty || u.hasPrefix("file:") || u.hasPrefix("/") || u.hasPrefix(".") || u.hasPrefix("~") {
            return false
        }
        if let scheme = u.range(of: "://") {
            var host = u[scheme.upperBound...].prefix { $0 != "/" }
            if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
            return !(host.hasPrefix("localhost") || host.hasPrefix("127.") || host.hasPrefix("[::1]")
                     || host.hasPrefix("0.0.0.0"))
        }
        // scp style, user@host:path
        guard let colon = u.firstIndex(of: ":") else { return false }
        if let slash = u.firstIndex(of: "/"), slash < colon { return false }
        var host = u[..<colon]
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        return !(host == "localhost" || host.hasPrefix("127."))
    }

    public static func isLinkedWorktree(_ path: String) -> Bool {
        let dotGit = path + "/.git"
        var info = stat()
        guard lstat(dotGit, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let text = try? String(contentsOfFile: dotGit, encoding: .utf8) else { return false }
        return text.hasPrefix("gitdir:") && text.contains("/worktrees/")
    }

    /// The repository a linked worktree belongs to: the part of `gitdir:` before `/worktrees/`.
    static func sharedDirectory(ofWorktree path: String) -> String? {
        guard let text = try? String(contentsOfFile: path + "/.git", encoding: .utf8), text.hasPrefix("gitdir:"),
              let marker = text.range(of: "/worktrees/", options: .backwards) else { return nil }
        let directory = text[..<marker.lowerBound].dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        return directory.hasPrefix("/") ? directory : ScanConfig.resolve(path + "/" + directory)
    }

    /// Looks at up to `limit` repositories, shallowest first.
    public static func inspect(repositories: [String], limit: Int = 40) -> GitState {
        var state = GitState()
        let ordered = repositories.sorted {
            let a = $0.filter { $0 == "/" }.count, b = $1.filter { $0 == "/" }.count
            return a == b ? $0 < $1 : a < b
        }
        state.repositories = ordered.count
        for repo in ordered.prefix(limit) {
            state.checked += 1
            let status = run(repo, ["status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=dirty"])
            guard status.ok else { state.failures += 1; continue }
            state.uncommitted += status.stdout.split(separator: "\n").count

            // A linked worktree shares branches and stashes with its main repository, which stays put.
            if isLinkedWorktree(repo) { continue }

            guard run(repo, ["rev-parse", "--verify", "-q", "HEAD"]).ok else { continue }
            let remotes = run(repo, ["remote", "-v"]).stdout.split(separator: "\n").compactMap { line -> String? in
                let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
                guard parts.count >= 2, isOffMachine(String(parts[1])) else { return nil }
                return String(parts[0])
            }
            var arguments = ["rev-list", "--count", "--branches", "HEAD"]
            if !remotes.isEmpty { arguments += ["--not"] + Set(remotes).sorted().map { "--remotes=\($0)" } }
            let count = run(repo, arguments)
            if count.ok, let n = Int(count.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) {
                state.localOnlyCommits += n
            } else {
                state.failures += 1
            }
            state.stashes += run(repo, ["stash", "list"]).stdout.split(separator: "\n").count
        }
        return state
    }

    /// The nearest folder above `path` that holds a `.git`.
    public static func enclosingRepository(of path: String) -> String? {
        var current = (path as NSString).deletingLastPathComponent
        while current.count > 1 {
            var info = stat()
            if lstat(current + "/.git", &info) == 0 { return current }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// `true` if git tracks anything inside `path`, `false` if not, `nil` if git couldn't say.
    public static func tracksFiles(in path: String) -> Bool? {
        guard let repo = enclosingRepository(of: path) else { return false }
        let relative = String(path.dropFirst(repo.count + 1))
        let out = run(repo, ["ls-files", "--", ":(literal)\(relative)"])
        guard out.ok else { return nil }
        return !out.stdout.isEmpty
    }

    public static func isIgnored(_ path: String) -> Bool {
        guard let repo = enclosingRepository(of: path) else { return false }
        let relative = String(path.dropFirst(repo.count + 1))
        return run(repo, ["check-ignore", "-q", "--", relative]).status == 0
    }
}
