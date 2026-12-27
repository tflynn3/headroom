import AppKit
import HeadroomCore
import Observation
import ServiceManagement
import UserNotifications

enum Pane: Hashable {
    case overview
    case category(Category)
    case rules
    case activity
    case backups
}

/// Everything the window, the menu bar and the settings share.
@Observable @MainActor
final class AppModel {
    let store: Store
    var preferences: Preferences { didSet { store.save(preferences) } }
    var result: ScanResult?
    var volume = VolumeInfo.current()
    var history: [Snapshot] = []
    var activity: [ActivityEntry] = []
    var inspectedItem: Item.ID?
    var pane: Pane = .overview

    var transfer: Transfer?
    var isScanning = false
    var scannedFiles = 0
    var scanStage = ""

    /// Item ids ticked for cleanup.
    var checked: Set<String> = []
    var reviewItems: [Item]?
    private var reviewID: UUID?
    var checks: [Check]?
    var isCleaning = false
    var cleaningStage = ""
    var report: CleanReport?
    var problem: String?

    private var monitor: Task<Void, Never>?
    private var lastAlert = Date.distantPast
    private var lastSeenFree: (date: Date, free: Int64)?

    init(store: Store = Store()) {
        self.store = store
        preferences = store.preferences()
        reload()
    }

    var config: ScanConfig { preferences.scanConfig() }

    var isLow: Bool { volume.free < preferences.lowSpaceBytes }

    var insights: [Insight] {
        guard let result else { return [] }
        return Insights.make(result, history: history, free: volume.free, lowSpace: preferences.lowSpaceBytes)
    }

    func reload() {
        result = store.lastScan()
        history = store.history()
        activity = store.activity()
        volume = VolumeInfo.current()
        let known = Set(result?.items.map(\.id) ?? [])
        checked.formIntersection(known)
    }

    // MARK: Scanning

    func scan() {
        guard !isScanning, transfer == nil, reviewItems == nil else { return }
        isScanning = true
        scannedFiles = 0
        scanStage = "Starting"
        let config = config
        let store = store
        Task.detached(priority: .userInitiated) {
            let result = DiskScanner.scan(config) { progress in
                Task { @MainActor in
                    guard self.isScanning else { return }
                    self.scannedFiles = max(self.scannedFiles, progress.files)
                    self.scanStage = progress.stage
                }
            }
            var failure: String?
            do { try store.record(result) } catch { failure = "Couldn't save the scan: \(error.localizedDescription)" }
            let message = failure
            await MainActor.run {
                self.isScanning = false
                self.reload()
                if message != nil { self.result = result }
                self.problem = message
            }
        }
    }

    // MARK: Cleaning

    func items(in category: Category) -> [Item] { result?.items(in: category) ?? [] }

    var checkedItems: [Item] { result?.items.filter { checked.contains($0.id) } ?? [] }

    func review(_ items: [Item]) {
        guard !items.isEmpty else { return }
        let id = UUID()
        reviewID = id
        reviewItems = items
        checks = nil
        report = nil
        let config = config
        Task.detached(priority: .userInitiated) {
            let checks = Guard.preflight(items, config: config)
            await MainActor.run {
                guard self.reviewID == id else { return }
                self.checks = checks
            }
        }
    }

    func closeReview() {
        let cleaned = report != nil
        reviewID = nil
        reviewItems = nil
        checks = nil
        report = nil
        if cleaned { scan() }
    }

    func clean(excluding excluded: Set<String>) {
        guard let checks, !isCleaning else { return }
        isCleaning = true
        let config = config
        let store = store
        // Look again: something may have started since the sheet opened.
        let items = checks.filter { $0.ready && !excluded.contains($0.id) }.map(\.item)
        Task.detached(priority: .userInitiated) {
            let approved = Dictionary(uniqueKeysWithValues: checks.map { ($0.id, Set($0.paths)) })
            let fresh = Guard.preflight(items, config: config).map { check in
                var limited = check
                limited.paths.removeAll { path in
                    !(approved[check.id]?.contains(path) ?? false)
                }
                return limited
            }
            let report = Cleaner.clean(fresh, config: config, store: store) { title in
                Task { @MainActor in self.cleaningStage = title }
            }
            await MainActor.run {
                self.isCleaning = false
                self.report = report
                self.checks = fresh
                let done = Set(report.entries.filter(\.ok).map(\.title))
                for check in fresh where check.ready && check.paths.count == check.item.paths.count && done.contains(check.item.title) {
                    self.result?.items.removeAll { $0.id == check.item.id }
                    self.checked.remove(check.item.id)
                }
                self.history = store.history()
                self.activity = store.activity()
                self.volume = VolumeInfo.current()
            }
        }
    }

    // MARK: Watching free space

    func startMonitoring() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    private func tick() {
        volume = VolumeInfo.current()
        if let last = history.last, Date().timeIntervalSince(last.date) < 3600 {
        } else {
            store.append(Snapshot(total: volume.total, free: volume.free, kind: "sample"))
            history = store.history()
        }
        // A sudden drop is what a runaway agent run or log loop looks like.
        if let seen = lastSeenFree, seen.free - volume.free > 30_000_000_000 {
            alert("Something is filling the disk",
                  "\(Format.bytes(seen.free - volume.free)) used in the last \(max(5, Int(Date().timeIntervalSince(seen.date) / 60))) minutes. \(Format.bytes(volume.free)) free.")
        } else if isLow {
            alert("Space is getting low", "\(Format.bytes(volume.free)) free. Open Headroom to see what can go.")
        }
        lastSeenFree = (Date(), volume.free)
        // Rescan on schedule, but only after the first scan, which asks for folder access.
        if preferences.rescanHours > 0, let result,
           Date().timeIntervalSince(result.date) > Double(preferences.rescanHours) * 3600 {
            scan()
        }
    }

    private func alert(_ title: String, _ body: String) {
        guard preferences.notify, Bundle.main.bundleIdentifier != nil,
              Date().timeIntervalSince(lastAlert) > 6 * 3600 else { return }
        lastAlert = Date()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func setNotifications(_ on: Bool) {
        guard on else { preferences.notify = false; return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            Task { @MainActor in
                self.preferences.notify = granted
                if !granted {
                    self.problem = "Notifications are off for Headroom. Turn them on in System Settings → Notifications."
                        + (error.map { " (\($0.localizedDescription))" } ?? "")
                }
            }
        }
    }

    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            problem = "Couldn't change the login item: \(error.localizedDescription)"
        }
    }
}
