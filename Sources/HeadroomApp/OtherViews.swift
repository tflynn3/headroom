import AppKit
import HeadroomCore
import SwiftUI

struct RulesView: View {
    var body: some View {
        ScrollView {
            RulesContent()
                .padding(24)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        .navigationTitle("Agent rules")
    }
}

struct RulesContent: View {
    private let link = "ln -s /Applications/Headroom.app/Contents/Helpers/headroom /opt/homebrew/bin/headroom"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Stop it filling up").font(.title2.weight(.semibold))
                Text("Cleaning up helps once. These keep the same growth from coming back.").foregroundStyle(.secondary)
            }
            ForEach(AgentRules.all()) { rule in
                Card(title: rule.title) {
                    Text(rule.why).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    snippet(rule.text, where: rule.where_)
                }
            }
            Card(title: "Let agents check space themselves") {
                Text("The rules above use the `headroom` command. `headroom status` exits with code 2 when space is low. `headroom clean` only previews unless given --yes, and can only remove “Safe to remove” items.")
                    .fixedSize(horizontal: false, vertical: true)
                snippet(link, where: "Terminal, once")
            }
            Card(title: "Codex app worktrees") {
                Text("Codex keeps your 15 most recent managed worktrees by default, each with its own dependencies and build caches. Lower the limit in its settings if disk is tight.")
                    .fixedSize(horizontal: false, vertical: true)
                Link("Codex worktree documentation", destination: URL(string: "https://developers.openai.com/codex/app/worktrees")!)
            }
        }
    }

    private func snippet(_ text: String, where place: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(place).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Copy") { copyToClipboard(text) }.controlSize(.small)
            }
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

struct ActivityView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.activity.isEmpty {
                ContentUnavailableView("Nothing cleaned yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Every cleanup is recorded here, with what was removed."))
            } else {
                Table(model.activity) {
                    TableColumn("When") { Text($0.date.formatted(date: .abbreviated, time: .shortened)) }
                        .width(min: 130, ideal: 150)
                    TableColumn("What") { entry in
                        Text(entry.title).lineLimit(1).help(entry.paths.joined(separator: "\n"))
                    }
                    TableColumn("Action") { Text($0.action).lineLimit(1) }
                    TableColumn("Size") { Text(Format.bytes($0.bytes)).monospacedDigit() }.width(80)
                    TableColumn("Result") { entry in
                        HStack {
                            Image(systemName: entry.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(entry.ok ? Verdict.safe.tint : Insight.Level.critical.tint)
                            Text(entry.message).lineLimit(1).help(entry.message)
                        }
                    }
                }
            }
        }
        .navigationTitle("Activity")
    }
}

struct PreferencesView: View {
    @Environment(AppModel.self) private var model
    @State private var opensAtLogin = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Warnings") {
                Stepper("Warn below \(model.preferences.lowSpaceGB) GB free", value: $model.preferences.lowSpaceGB,
                        in: 10...900, step: 10)
                Toggle("Send a notification", isOn: Binding(get: { model.preferences.notify },
                                                             set: { model.setNotifications($0) }))
            }
            Section("Watching") {
                Picker("Rescan automatically", selection: $model.preferences.rescanHours) {
                    Text("Every 6 hours").tag(6)
                    Text("Daily").tag(24)
                    Text("Weekly").tag(168)
                    Text("Never").tag(0)
                }
                Toggle("Open Headroom at login", isOn: Binding(get: { opensAtLogin }, set: {
                    model.setOpensAtLogin($0)
                    opensAtLogin = model.opensAtLogin
                }))
            }
            folders("Never remove anything in", paths: $model.preferences.protectedPaths)
            folders("Also treat folders inside these as workspaces", paths: $model.preferences.workspaceRoots)
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 520)
        .onAppear { opensAtLogin = model.opensAtLogin }
    }

    private func folders(_ title: String, paths: Binding<[String]>) -> some View {
        Section(title) {
            ForEach(paths.wrappedValue, id: \.self) { path in
                HStack {
                    Text(Format.tilde(path)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Remove") { paths.wrappedValue.removeAll { $0 == path } }
                }
            }
            Button("Add folder…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = true
                if panel.runModal() == .OK {
                    for url in panel.urls where !paths.wrappedValue.contains(url.path) {
                        paths.wrappedValue.append(url.path)
                    }
                }
            }
        }
    }
}
