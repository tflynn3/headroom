import Foundation
import HeadroomCore

let usage = """
headroom — keep this Mac's disk from filling up

  headroom status [--json]   Free space and suggestions. Exits 2 when space is low.
  headroom scan [--json]     Scan the disk (takes a few minutes).
  headroom list [group]      Items from the last scan, with numbers. Groups:
                             \(Category.allCases.map(\.rawValue).joined(separator: ", "))
  headroom clean <n>... | --safe [--yes]
                             Preview removing items. Nothing changes without --yes.
                             Only "Safe to remove" items; review the rest in the app.
  headroom rules             Snippets that stop agents filling the disk.
"""

let store = Store()
let preferences = store.preferences()
var arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.isEmpty ? "status" : arguments.removeFirst()
let flags = Set(arguments.filter { $0.hasPrefix("--") })
let words = arguments.filter { !$0.hasPrefix("--") }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadScan() -> ScanResult {
    guard let result = store.lastScan() else { fail("No scan yet. Run `headroom scan` first.") }
    return result
}

func printJSON(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? String(text.prefix(width - 1)) + " " : text + String(repeating: " ", count: width - text.count)
}

func status() -> Never {
    let config = preferences.scanConfig()
    let volume = VolumeInfo.current(path: config.home)
    let low = volume.free < preferences.lowSpaceBytes
    let result = store.lastScan()
    if flags.contains("--json") {
        var object: [String: Any] = ["freeBytes": volume.free, "totalBytes": volume.total, "low": low,
                                     "lowSpaceBytes": preferences.lowSpaceBytes]
        if let result {
            object["lastScan"] = ISO8601DateFormatter().string(from: result.date)
            object["safeBytes"] = result.safeBytes()
        }
        printJSON(object)
    } else {
        print("\(Format.bytes(volume.free)) free of \(Format.bytes(volume.total)) — "
              + (low ? "LOW (below \(preferences.lowSpaceGB) GB)" : "ok (warns below \(preferences.lowSpaceGB) GB)"))
        if let result {
            let suggestions = Insights.make(result, history: store.history(), free: volume.free,
                                            lowSpace: preferences.lowSpaceBytes)
            for insight in suggestions.prefix(5) { print("  • \(insight.title)") }
            print("Last scan \(Format.age(result.date)).")
        } else {
            print("No scan yet. Run `headroom scan` for details.")
        }
    }
    exit(low ? 2 : 0)
}

func scan() {
    let config = preferences.scanConfig()
    let quiet = flags.contains("--json") || flags.contains("--quiet") || isatty(STDERR_FILENO) == 0
    let result = DiskScanner.scan(config) { progress in
        guard !quiet else { return }
        let line = "\r\u{1B}[K\(progress.files) files · \(progress.stage)"
        FileHandle.standardError.write(Data(line.utf8.prefix(110)))
    }
    if !quiet { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
    do { try store.record(result) } catch { fail("Couldn't save the scan: \(error.localizedDescription)") }
    if flags.contains("--json") {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        print(String(decoding: try! encoder.encode(result), as: UTF8.self))
        return
    }
    print("Scanned \(result.filesScanned) files in \(Int(result.seconds)) s. "
          + "\(Format.bytes(result.volume.free)) free of \(Format.bytes(result.volume.total)).\n")
    print(pad("Group", 20) + pad("Size", 10) + "Safe to remove")
    for category in Category.allCases where result.bytes(in: category) > 0 {
        let safe = result.safeBytes(in: category)
        print(pad(category.title, 20) + pad(Format.bytes(result.bytes(in: category)), 10)
              + (safe > 0 ? Format.bytes(safe) : "—"))
    }
    print("\n`headroom list` shows the items.")
}

func list() {
    let result = loadScan()
    var groups = Category.allCases
    if let word = words.first {
        guard let group = Category(rawValue: word) else { fail("Unknown group. Try: \(Category.allCases.map(\.rawValue).joined(separator: ", "))") }
        groups = [group]
    }
    let numbers = Dictionary(uniqueKeysWithValues: result.items.enumerated().map { ($0.element.id, $0.offset + 1) })
    for group in groups {
        let items = result.items(in: group)
        if items.isEmpty { continue }
        print("\n\(group.title.uppercased())  \(Format.bytes(result.bytes(in: group)))")
        for item in items {
            let place = item.paths.count == 1 ? Format.tilde(item.path) : "\(item.paths.count) places"
            print(pad("\(numbers[item.id]!)", 5) + pad(Format.bytes(item.totalBytes), 10) + pad(item.verdict.label, 16)
                  + pad(item.title, 44) + place)
        }
    }
}

func clean() {
    let result = loadScan()
    var chosen: [Item] = []
    if flags.contains("--safe") {
        chosen = result.items.filter { $0.verdict == .safe && $0.cleanup != .nothing }
    } else {
        for word in words {
            guard let n = Int(word), n >= 1, n <= result.items.count else { fail("'\(word)' isn't an item number from `headroom list`.") }
            chosen.append(result.items[n - 1])
        }
    }
    if chosen.isEmpty { fail("Name item numbers from `headroom list`, or use --safe.") }
    let refused = chosen.filter { $0.verdict != .safe }
    for item in refused { print("✗ \(item.title): \(item.verdict.label). \(item.detail) Use the app for this.") }
    chosen.removeAll { $0.verdict != .safe }
    if chosen.isEmpty { exit(1) }

    let config = preferences.scanConfig()
    let checks = Guard.preflight(chosen, config: config)
    for check in checks {
        if check.ready {
            print("✓ \(check.item.title)  \(Format.bytes(check.item.totalBytes))  — \(check.item.cleanup.summary)")
            for path in check.paths.prefix(5) { print("    \(Format.tilde(path))") }
            if check.paths.count > 5 { print("    … and \(check.paths.count - 5) more") }
            for warning in check.warnings { print("    note: \(warning)") }
        }
        for reason in check.blocked { print("✗ \(check.item.title): \(reason)") }
    }
    let ready = checks.filter(\.ready)
    let estimate = ready.reduce(0) { $0 + $1.item.totalBytes }
    guard flags.contains("--yes") else {
        print("\nDry run: nothing was changed. \(ready.count) item(s), about \(Format.bytes(estimate)). Add --yes to remove them.")
        return
    }
    let report = Cleaner.clean(checks, config: config, store: store)
    for entry in report.entries where !entry.ok { print("✗ \(entry.title): \(entry.message)") }
    print("\nFreed \(Format.bytes(report.freed)) (measured). \(Format.bytes(report.freeAfter)) free now.")
    if report.failures > 0 { exit(1) }
}

switch command {
case "status": status()
case "scan": scan()
case "list": list()
case "clean": clean()
case "rules":
    for rule in AgentRules.all() {
        print("## \(rule.title)  →  \(rule.where_)\n\(rule.why)\n\n\(rule.text)\n")
    }
case "help", "--help", "-h": print(usage)
default: fail("Unknown command '\(command)'.\n\n\(usage)")
}
