import AppKit
import HeadroomCore
import SwiftUI

// Objective-C has a `Category` of its own.
typealias Category = HeadroomCore.Category

extension Color {
    /// A colour with its own step for dark mode.
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        func make(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? make(dark) : make(light)
        })
    }
}

/// A chart series. Colour follows the thing, never its rank.
enum Series: String, CaseIterable {
    case workspaces, builds, vms, caches, models, rest

    init(_ key: String) { self = Series(rawValue: key) ?? .rest }

    var label: String {
        switch self {
        case .workspaces: return "Workspaces"
        case .builds: return "Build outputs"
        case .vms: return "VMs"
        case .caches: return "Tool caches"
        case .models: return "Models"
        case .rest: return "Other"
        }
    }

    /// Validated categorical slots 1–5, in order, so neighbours stay distinct.
    var color: Color {
        switch self {
        case .workspaces: return .adaptive(0x2A78D6, 0x3987E5)
        case .builds: return .adaptive(0xEB6834, 0xD95926)
        case .vms: return .adaptive(0x1BAF7A, 0x199E70)
        case .caches: return .adaptive(0xEDA100, 0xC98500)
        case .models: return .adaptive(0xE87BA4, 0xD55181)
        case .rest: return .adaptive(0xA9A79F, 0x6F6E69)
        }
    }

    static let unlisted = Color.adaptive(0xD4D2CA, 0x46453F)
    static let free = Color.adaptive(0xEDECE8, 0x2C2C2A)
}

extension Category {
    var series: Series { Series(rawValue) }
}

extension Verdict {
    var symbol: String {
        switch self {
        case .safe: return "checkmark.circle.fill"
        case .review: return "exclamationmark.triangle.fill"
        case .inUse: return "lock.fill"
        case .keep: return "hand.raised.fill"
        }
    }

    var tint: Color {
        switch self {
        case .safe: return .adaptive(0x0CA30C, 0x0CA30C)
        case .review: return .adaptive(0xC98500, 0xFAB219)
        case .inUse: return .adaptive(0x2A78D6, 0x3987E5)
        case .keep: return .secondary
        }
    }
}

extension Insight.Level {
    var symbol: String {
        switch self {
        case .critical: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .good: return "sparkles"
        case .info: return "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .critical: return .adaptive(0xD03B3B, 0xD03B3B)
        case .warning: return .adaptive(0xC98500, 0xFAB219)
        case .good: return .adaptive(0x0CA30C, 0x0CA30C)
        case .info: return .secondary
        }
    }
}

struct VerdictBadge: View {
    var verdict: Verdict

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: verdict.symbol).foregroundStyle(verdict.tint).imageScale(.small)
            Text(verdict.label).lineLimit(1)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title { Text(title).font(.headline) }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
    }
}

func reveal(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
