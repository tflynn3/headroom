import Foundation

/// Runs developer tools. Apps get a minimal PATH, so tools are looked up explicitly.
public enum Shell {
    public static let searchPath = [
        "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
    ]

    public struct Output: Sendable {
        public var status: Int32
        public var stdout: String
        public var stderr: String
        public var timedOut: Bool
        public var ok: Bool { status == 0 && !timedOut }
    }

    public static func find(_ tool: String) -> String? {
        let fm = FileManager.default
        if tool.hasPrefix("/") { return fm.isExecutableFile(atPath: tool) ? tool : nil }
        return searchPath.map { "\($0)/\(tool)" }.first { fm.isExecutableFile(atPath: $0) }
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    public static func run(_ argv: [String], cwd: String? = nil, environment extra: [String: String] = [:],
                           timeout: TimeInterval = 60) -> Output {
        guard let name = argv.first, let tool = find(name) else {
            return Output(status: 127, stdout: "", stderr: "\(argv.first ?? "command") was not found", timedOut: false)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = Array(argv.dropFirst())
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath.joined(separator: ":")
        for (key, value) in extra { env[key] = value }
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            return Output(status: 126, stdout: "", stderr: error.localizedDescription, timedOut: false)
        }
        let outBox = Box(), errBox = Box()
        let group = DispatchGroup()
        for (pipe, box) in [(out, outBox), (err, errBox)] {
            group.enter()
            Thread.detachNewThread {
                box.data = pipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
        }
        var timedOut = false
        if group.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if group.wait(timeout: .now() + 3) == .timedOut { kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        let finished = group.wait(timeout: .now() + 2) == .success
        return Output(status: process.terminationStatus,
                      stdout: finished ? String(decoding: outBox.data, as: UTF8.self) : "",
                      stderr: finished ? String(decoding: errBox.data, as: UTF8.self) : "",
                      timedOut: timedOut)
    }
}
