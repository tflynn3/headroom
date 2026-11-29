import AppKit
import HeadroomCore
import SwiftUI

/// `Headroom --render <folder>` draws each screen to a PNG from the saved scan, without showing anything.
@MainActor
enum Renderer {
    static func render(into folder: String) {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let model = AppModel()

        func shoot(_ name: String, width: CGFloat, height: CGFloat, dark: Bool, pane: Pane = .overview,
                   @ViewBuilder _ view: () -> some View) {
            model.pane = pane
            let root = view().environment(model)
                .frame(width: width, height: height, alignment: .top)
                .background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            if let png = bitmap.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
                print("rendered \(name)")
            }
            window.orderOut(nil)
        }

        let overviewHeight: CGFloat = 1560
        for dark in [false, true] {
            shoot("overview-\(dark ? "dark" : "light")", width: 900, height: overviewHeight, dark: dark) {
                OverviewContent().padding(24)
            }
        }
        shoot("window", width: 1160, height: 760, dark: false) { MainWindow() }
        shoot("builds", width: 920, height: 640, dark: false, pane: .category(.builds)) { CategoryView(category: .builds) }
        shoot("vms", width: 920, height: 420, dark: true, pane: .category(.vms)) { CategoryView(category: .vms) }
        shoot("rules", width: 820, height: 1250, dark: false) { RulesContent().padding(24) }
        shoot("menubar", width: 340, height: 330, dark: true) { MenuBarView() }
        if let result = model.result {
            if let detail = result.items(in: .workspaces).first(where: \.canClean) {
                shoot("detail", width: 290, height: 520, dark: false) { ItemDetail(item: detail) {} }
            }
            let candidates = result.items.filter(\.canClean)
            let sample = Array(candidates.filter { $0.verdict == .safe }.prefix(3))
                + Array(candidates.filter { $0.verdict == .review }.prefix(2))
            model.reviewItems = sample
            model.checks = Guard.preflight(sample, config: model.config)
            shoot("review", width: 660, height: 540, dark: false) { ReviewSheet() }
        }
    }
}
