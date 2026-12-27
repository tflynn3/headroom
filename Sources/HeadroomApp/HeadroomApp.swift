import AppKit
import HeadroomCore
import SwiftUI

@main
enum Launcher {
    static func main() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--render"), flag + 1 < arguments.count {
            MainActor.assumeIsolated { Renderer.render(into: arguments[flag + 1]) }
            return
        }
        HeadroomApp.main()
    }
}

struct HeadroomApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Headroom", id: "main") {
            MainWindow()
                .environment(model)
                .task { model.startMonitoring() }
        }
        .defaultSize(width: 1160, height: 800)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Scan Now") { model.scan() }
                    .keyboardShortcut("r")
                    .disabled(model.isScanning)
            }
        }

        MenuBarExtra {
            MenuBarView().environment(model)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: model.isLow ? "exclamationmark.triangle.fill" : "internaldrive")
                Text("\(model.volume.free / 1_000_000_000) GB")
            }
        }
        .menuBarExtraStyle(.window)

        Settings {
            PreferencesView().environment(model)
        }
    }
}

struct MainWindow: View {
    @Environment(AppModel.self) private var model

    @State private var showsSidebar = true

    var body: some View {
        GeometryReader { bounds in
            HStack(spacing: 0) {
                if showsSidebar {
                    Sidebar().listStyle(.sidebar)
                        .frame(width: 230, height: bounds.size.height)
                    Divider()
                }
                PaneView().frame(maxWidth: .infinity).frame(height: bounds.size.height).clipped()
            }
            .frame(width: bounds.size.width, height: bounds.size.height)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { showsSidebar.toggle() } label: {
                    Label(showsSidebar ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left")
                }
            }
            ToolbarItem(placement: .primaryAction) { ScanButton() }
        }
        .frame(minWidth: 900, minHeight: 580)
        .sheet(isPresented: Binding(get: { model.reviewItems != nil }, set: { if !$0 { model.closeReview() } })) {
            ReviewSheet().environment(model)
        }
        .sheet(item: Binding(get: { model.transfer }, set: { model.transfer = $0 })) { transfer in
            TransferSheet(transfer: transfer).environment(model)
        }
        .alert("Headroom", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.problem ?? "")
        }
    }
}

struct PaneView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.pane {
        case .overview: OverviewView()
        case .category(let category): CategoryView(category: category).id(category)
        case .rules: RulesView()
        case .activity: ActivityView()
        case .backups: BackupsView()
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: Binding<Pane?>(get: { model.pane }, set: { model.pane = $0 ?? .overview })) {
            Label("Overview", systemImage: "gauge.with.dots.needle.50percent").tag(Pane.overview)
            Section("Clean up") {
                ForEach([Category.builds, .caches, .vms, .models, .logs, .installers]) { row($0) }
            }
            Section("Your work") {
                ForEach([Category.workspaces, .agentData, .largeFiles, .storage]) { row($0) }
            }
            Section("Stay ahead") {
                Label("Agent rules", systemImage: "list.bullet.clipboard").tag(Pane.rules)
                Label("Backups", systemImage: "externaldrive").tag(Pane.backups)
                Label("Activity", systemImage: "clock.arrow.circlepath").tag(Pane.activity)
            }
        }
    }

    private func row(_ category: Category) -> some View {
        HStack {
            Label(category.title, systemImage: category.symbol)
            Spacer(minLength: 4)
            if let bytes = model.result?.bytes(in: category), bytes > 0 {
                Text(Format.bytes(bytes)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .tag(Pane.category(category))
    }
}

struct ScanButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isScanning {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("\(model.scannedFiles.formatted()) files").monospacedDigit().foregroundStyle(.secondary)
            }
            .help(model.scanStage)
        } else {
            Button { model.scan() } label: { Label("Scan", systemImage: "arrow.clockwise") }
                .help("Scan the disk again")
        }
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.bytes(model.volume.free)).font(.title.weight(.semibold))
                Text("free of \(Format.bytes(model.volume.total))").foregroundStyle(.secondary)
            }
            UsageMeter(volume: model.volume, low: model.isLow)
            if let result = model.result {
                Text("Scanned \(Format.age(result.date)) · \(Format.bytes(result.safeBytes())) safe to remove")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(model.insights.prefix(3)) { insight in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: insight.level.symbol).foregroundStyle(insight.level.tint).frame(width: 16)
                        Text(insight.title).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("No scan yet.").foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(model.isScanning ? "Scanning…" : "Scan now") { model.scan() }.disabled(model.isScanning)
                Button("Open Headroom") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 340)
        .task { model.startMonitoring() }
    }
}

/// How full the disk is, as one thin bar.
struct UsageMeter: View {
    var volume: VolumeInfo
    var low: Bool

    var body: some View {
        GeometryReader { proxy in
            let fraction = volume.total > 0 ? CGFloat(volume.used) / CGFloat(volume.total) : 0
            let fill: Color = low ? Insight.Level.critical.tint : Series.workspaces.color
            ZStack(alignment: .leading) {
                Capsule().fill(fill.opacity(0.18))
                Capsule().fill(fill).frame(width: max(8, proxy.size.width * fraction))
            }
        }
        .frame(height: 8)
        .accessibilityLabel("\(Format.bytes(volume.used)) used of \(Format.bytes(volume.total))")
    }
}
