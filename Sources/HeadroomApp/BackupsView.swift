import HeadroomCore
import SwiftUI

enum Transfer: Identifiable {
    case archive(Item)
    case restore(Backup)

    var id: String {
        switch self {
        case .archive(let item): item.id
        case .restore(let backup): backup.id.uuidString
        }
    }

    var path: String {
        switch self {
        case .archive(let item): item.path
        case .restore(let backup): backup.path
        }
    }
}

struct BackupsView: View {
    @Environment(AppModel.self) private var model
    @State private var records: [Backup] = []
    @State private var drives: [BackupDrive] = []

    private func refresh() {
        records = Backups(store: model.store).list()
        drives = BackupDrive.connected()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Backups").font(.title2.weight(.semibold))
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
            }
            Text(drives.isEmpty ? "Connect a writable external drive to archive or restore." :
                    "Connected · " + drives.map(\.name).joined(separator: ", ")).foregroundStyle(.secondary)
            Divider()
            if records.isEmpty {
                ContentUnavailableView("No backups yet", systemImage: "externaldrive",
                    description: Text("Open an eligible file or folder in a category and choose Archive to drive… in its details."))
            } else {
                List(records) { record in
                    HStack(spacing: 12) {
                        Image(systemName: "archivebox").font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Format.tilde(record.path)).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                            Text("\(record.volumeName) · \(Format.bytes(record.bytes)) compressed · \(record.date.formatted())")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let drive = drives.first(where: { $0.id == record.volumeID }) {
                            Button("Show") { reveal(drive.root.appendingPathComponent("Headroom Backups/" + record.filename).path) }
                            Button("Restore…") { model.transfer = .restore(record) }.disabled(model.isScanning)
                        } else {
                            Text("Drive offline").foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 6)
                }.listStyle(.plain)
            }
        }
        .padding(20)
        .onAppear(perform: refresh)
        .onChange(of: model.transfer?.id) { _, _ in refresh() }
        .navigationTitle("Backups")
    }
}

struct TransferSheet: View {
    let transfer: Transfer
    @Environment(AppModel.self) private var model
    @State private var drives = BackupDrive.connected()
    @State private var selected: BackupDrive?
    @State private var stage = ""
    @State private var result: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("External backup", systemImage: "externaldrive").font(.title2.bold())
            Text(transfer.path).font(.body.monospaced()).textSelection(.enabled)
            if let result {
                Text(result).textSelection(.enabled)
                HStack {
                    Spacer()
                    Button("Done") {
                        model.transfer = nil
                        model.pane = .backups
                        model.scan()
                    }.keyboardShortcut(.defaultAction)
                }
            } else if !stage.isEmpty {
                HStack { ProgressView().controlSize(.small); Text(stage) }
                Text("Keep the drive connected and Headroom open.").foregroundStyle(.secondary)
            } else {
                switch transfer {
                case .archive(let item):
                    Text("\(Format.bytes(item.totalBytes)) · \(item.detail)")
                    ForEach(item.notes, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    if drives.isEmpty {
                        Text("Connect a writable external drive and reopen this sheet.")
                    } else {
                        Picker("Destination", selection: $selected) {
                            Text("Choose a drive").tag(Optional<BackupDrive>.none)
                            ForEach(drives) { drive in
                                Text("\(drive.name) · \(Format.bytes(VolumeInfo.current(path: drive.root.path).free)) free")
                                    .tag(Optional(drive))
                            }
                        }
                        Text("Headroom will create an unencrypted .tar.gz in Headroom Backups and test a full restore on the drive. The original goes to Trash only after verification. Empty Trash in Finder to reclaim space.")
                    }
                case .restore(let backup):
                    Text("Restore from \(backup.volumeName) to the original location above. Existing files will never be replaced. The archive stays on the drive.")
                }
                HStack {
                    Spacer()
                    Button("Cancel") { model.transfer = nil }.keyboardShortcut(.cancelAction)
                    switch transfer {
                    case .archive:
                        Button("Archive & Move to Trash") { start() }.disabled(selected == nil)
                    case .restore:
                        Button("Restore") { start() }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24).frame(width: 520)
        .interactiveDismissDisabled(!stage.isEmpty)
        .onAppear { selected = drives.count == 1 ? drives.first : nil }
    }

    private func start() {
        stage = "Checking files"
        let store = model.store, config = model.config, drive = selected, operation = transfer
        Task {
            let entry = await Task.detached(priority: .userInitiated) {
                let backups = Backups(store: store)
                let action: String
                let message: String
                var ok = false
                do {
                    switch operation {
                    case .archive(let item):
                        action = "Archive"
                        guard let drive else { return ActivityEntry(title: item.title, action: action, paths: item.paths, bytes: 0, ok: false, message: "Drive unavailable.") }
                        try backups.archive(item, drive: drive, config: config) { text in
                            Task { @MainActor in stage = text }
                        }
                        message = "Verified on \(drive.name). Original moved to Trash. Empty Trash in Finder to free space."
                    case .restore(let record):
                        action = "Restore"
                        try backups.restore(record, config: config)
                        message = "Restored and verified. The backup is still on \(record.volumeName)."
                    }
                    ok = true
                } catch {
                    message = error.localizedDescription
                }
                let entry = ActivityEntry(title: (operation.path as NSString).lastPathComponent, action: action,
                                          paths: [operation.path], bytes: 0, ok: ok, message: message)
                store.append(entry)
                return entry
            }.value
            model.activity = store.activity()
            model.checked.remove(operation.id)
            result = entry.message
        }
    }
}
