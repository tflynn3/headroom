import Foundation

/// A launchd agent or daemon, and the paths its definition mentions.
public struct LoginJob: Sendable {
    public var label: String
    public var plist: String
    public var arguments: [String]
    public var strings: [String]
    public var enabled: Bool

    public func mentions(_ path: String) -> Bool {
        strings.contains { $0 == path || $0.contains(path + "/") || $0.hasSuffix(path) }
    }

    public func startsColima(_ profile: String) -> Bool {
        let joined = arguments.joined(separator: " ")
        guard joined.contains("colima"), joined.contains("start") else { return false }
        let words = joined.split(separator: " ").map(String.init)
        guard let start = words.firstIndex(of: "start") else { return false }
        let named = words.dropFirst(start + 1).first { !$0.hasPrefix("-") }
        if let flag = words.firstIndex(where: { $0 == "--profile" || $0 == "-p" }), flag + 1 < words.count {
            return words[flag + 1] == profile
        }
        return (named ?? "default") == profile
    }
}

public struct RunningProcess: Sendable {
    public var pid: Int32
    public var elapsed: TimeInterval
    public var command: String

    public var name: String {
        if let app = command.range(of: ".app/Contents/MacOS/") {
            let after = command[app.upperBound...]
            return String(after.prefix { $0 != "/" }.prefix { $0 != "-" }).trimmingCharacters(in: .whitespaces)
        }
        let first = command.split(separator: " ").first.map(String.init) ?? command
        return (first as NSString).lastPathComponent
    }
}

/// What is running right now, so nothing in use gets removed.
public struct ProcessSnapshot: Sendable {
    private var openPaths: [String]
    private var openOwners: [String]
    public var processes: [RunningProcess]
    public var loginJobs: [LoginJob]
    /// `false` if `lsof` or `ps` couldn't answer, in which case nothing may be removed.
    public var complete = true

    public init(open: [(path: String, owner: String)] = [], processes: [RunningProcess] = [],
                loginJobs: [LoginJob] = []) {
        let sorted = open.sorted { $0.path < $1.path }
        openPaths = sorted.map(\.path)
        openOwners = sorted.map(\.owner)
        self.processes = processes
        self.loginJobs = loginJobs
    }

    public static func capture(home: String) -> ProcessSnapshot {
        let me = getpid()
        var open: [(path: String, owner: String)] = []
        // Run from "/", or lsof would list itself as using whatever folder Headroom was started in.
        let lsof = Shell.run(["lsof", "-n", "-P", "-w", "-F", "pcn"], cwd: "/", timeout: 90)
        var pid: Int32 = 0
        var command = ""
        for line in lsof.stdout.split(separator: "\n") {
            guard let kind = line.first else { continue }
            let value = line.dropFirst()
            switch kind {
            case "p": pid = Int32(value) ?? 0
            case "c": command = String(value)
            case "n":
                if pid != me, value.hasPrefix("/"), value.count > 1 {
                    open.append((String(value), "\(command) (pid \(pid))"))
                }
            default: break
            }
        }

        var processes: [RunningProcess] = []
        let ps = Shell.run(["ps", "axww", "-o", "pid=,etime=,command="], timeout: 30)
        for line in ps.stdout.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let id = Int32(parts[0]), id != me else { continue }
            processes.append(RunningProcess(pid: id, elapsed: elapsed(String(parts[1])), command: String(parts[2])))
        }

        var snapshot = ProcessSnapshot(open: open, processes: processes, loginJobs: readLoginJobs(home: home))
        // lsof exits 1 for harmless reasons, so judge it by whether it answered in time.
        snapshot.complete = !lsof.timedOut && !open.isEmpty && !ps.timedOut && !processes.isEmpty
        return snapshot
    }

    /// `ps` prints elapsed time as [[dd-]hh:]mm:ss.
    static func elapsed(_ text: String) -> TimeInterval {
        var days = 0.0
        var rest = Substring(text)
        if let dash = rest.firstIndex(of: "-") {
            days = Double(rest[..<dash]) ?? 0
            rest = rest[rest.index(after: dash)...]
        }
        let seconds = rest.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
        return days * 86_400 + seconds
    }

    static func readLoginJobs(home: String) -> [LoginJob] {
        let uid = getuid()
        let disabledText = Shell.run(["launchctl", "print-disabled", "gui/\(uid)"]).stdout
            + Shell.run(["launchctl", "print-disabled", "system"]).stdout
        var disabled = Set<String>()
        for line in disabledText.split(separator: "\n") {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if value == "disabled" || value == "true" {
                disabled.insert(parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")))
            }
        }

        var jobs: [LoginJob] = []
        for directory in [home + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            for name in names where name.hasSuffix(".plist") {
                let path = directory + "/" + name
                guard let data = FileManager.default.contents(atPath: path),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                else { continue }
                let label = plist["Label"] as? String ?? String(name.dropLast(6))
                let arguments = (plist["ProgramArguments"] as? [String]) ?? (plist["Program"] as? String).map { [$0] } ?? []
                var strings = arguments
                for key in ["Program", "WorkingDirectory", "StandardOutPath", "StandardErrorPath"] {
                    if let value = plist[key] as? String { strings.append(value) }
                }
                if let env = plist["EnvironmentVariables"] as? [String: String] { strings += env.values }
                if let watch = plist["WatchPaths"] as? [String] { strings += watch }
                let off = disabled.contains(label) || (plist["Disabled"] as? Bool ?? false)
                jobs.append(LoginJob(label: label, plist: path, arguments: arguments, strings: strings, enabled: !off))
            }
        }
        return jobs
    }

    private func lowerBound(_ key: String) -> Int {
        var low = 0, high = openPaths.count
        while low < high {
            let mid = (low + high) / 2
            if openPaths[mid] < key { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Processes that have a file or working folder at or under `path`, or name it on their command line.
    public func users(of path: String) -> [String] {
        var owners: [String] = []
        var seen = Set<String>()
        func add(_ owner: String) {
            if seen.insert(owner).inserted { owners.append(owner) }
        }
        var i = lowerBound(path)
        while i < openPaths.count, openPaths[i] == path { add(openOwners[i]); i += 1 }
        let prefix = path + "/"
        i = lowerBound(prefix)
        while i < openPaths.count, openPaths[i].hasPrefix(prefix), owners.count < 20 { add(openOwners[i]); i += 1 }

        for process in processes {
            let command = process.command
            guard command.contains(path) else { continue }
            let quoted = [path + "/", path + " ", path + "\"", path + "'", path + ":"]
            if command.hasSuffix(path) || quoted.contains(where: command.contains) {
                add("\(process.name) (pid \(process.pid))")
            }
        }
        return owners
    }

    public func isRunning(where match: (RunningProcess) -> Bool) -> Bool {
        processes.contains(where: match)
    }

    public func jobs(mentioning path: String) -> [LoginJob] {
        loginJobs.filter { $0.mentions(path) }
    }

    /// Headless test browsers left behind by automation.
    public var headlessBrowsers: [RunningProcess] {
        processes.filter {
            $0.command.contains("--headless") && !$0.command.contains("--type=")
                && ($0.command.contains("Chrom") || $0.command.contains("chrom"))
        }
    }
}
