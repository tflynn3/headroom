import Foundation
import CryptoKit

public struct BackupDrive: Identifiable, Hashable, Sendable {
    public let id: String
    public let root: URL
    public var name: String { root.lastPathComponent }

    public static func connected() -> [Self] {
        let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsLocalKey, .volumeIsReadOnlyKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                            options: .skipHiddenVolumes) ?? []
        return volumes.compactMap { url in
            guard url.path.hasPrefix("/Volumes/"), let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsInternal == false, values.volumeIsLocal == true, values.volumeIsReadOnly == false,
                  let id = values.volumeUUIDString else { return nil }
            return Self(id: id, root: url)
        }.sorted { $0.name < $1.name }
    }
}

public extension Item {
    var canArchive: Bool {
        canClean && paths.count == 1 && (cleanup == .trash || cleanup == .delete)
            && !tags.contains("while-running") && !tags.contains("temporary")
            && path.hasPrefix(NSHomeDirectory() + "/")
    }
}

public struct Backup: Codable, Identifiable, Sendable {
    public let id: UUID
    public let date: Date
    public let path: String
    public let volumeID: String
    public let volumeName: String
    public let bytes: Int64
    let checksum: Data
    let contents: Data
    public var filename: String { id.uuidString + ".tar.gz" }
}

struct BackupFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

public struct Backups: Sendable {
    let store: Store
    private var records: URL { store.directory.appendingPathComponent("Backups") }
    private var fm: FileManager { .default }

    public init(store: Store) { self.store = store }

    public func list() -> [Backup] {
        let urls = (try? fm.contentsOfDirectory(at: records, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.compactMap { url in
            try? JSONDecoder().decode(Backup.self, from: Data(contentsOf: url))
        }.sorted { $0.date > $1.date }
    }

    private func folder(_ drive: BackupDrive) throws -> URL {
        guard BackupDrive.connected().contains(drive) else { throw BackupFailure("Reconnect " + drive.name + ".") }
        let folder = drive.root.appendingPathComponent("Headroom Backups", isDirectory: true)
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        var volume = stat(), directory = stat()
        guard lstat(drive.root.path, &volume) == 0, lstat(folder.path, &directory) == 0,
              directory.st_mode & S_IFMT == S_IFDIR, directory.st_dev == volume.st_dev,
              ScanConfig.resolve(folder.path) == folder.path else { throw BackupFailure("Invalid backup folder.") }
        return folder
    }

    private func tar(_ args: [String]) throws {
        let output = Shell.run(["/usr/bin/tar"] + args, timeout: 86_400)
        guard output.ok else { throw BackupFailure("Archive operation failed. " + output.stderr.prefix(500)) }
    }

    private func checksum(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        return Data(hash.finalize())
    }

    // Include empty folders, file names, contents and link targets. Never traverse links or nested volumes.
    private func fingerprint(_ url: URL, device: dev_t? = nil) throws -> Data {
        var info = stat()
        guard lstat(url.path, &info) == 0, device == nil || device == info.st_dev else {
            throw BackupFailure("Missing item or nested volume at " + url.path)
        }
        var hash = SHA256()
        hash.update(data: Data(String(info.st_mode & S_IFMT).utf8))
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            for name in try fm.contentsOfDirectory(atPath: url.path).sorted() {
                hash.update(data: Data(name.utf8))
                hash.update(data: Data([0]))
                hash.update(data: try fingerprint(url.appendingPathComponent(name), device: info.st_dev))
            }
        case S_IFREG:
            hash.update(data: try checksum(url))
        case S_IFLNK where device != nil:
            hash.update(data: Data(try fm.destinationOfSymbolicLink(atPath: url.path).utf8))
        default: throw BackupFailure("Unsupported file at " + url.path)
        }
        return Data(hash.finalize())
    }

    private func extract(_ archive: URL, into parent: URL, name: String, expected: Data,
                         publish: Bool) throws {
        let stage = parent.appendingPathComponent(".headroom-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        try tar(["-xzf", archive.path, "-C", stage.path])
        let copy = stage.appendingPathComponent(name)
        guard try fm.contentsOfDirectory(atPath: stage.path) == [name], try fingerprint(copy) == expected else {
            throw BackupFailure("The extracted contents differ from the original.")
        }
        if publish {
            guard renamex_np(copy.path, parent.appendingPathComponent(name).path, UInt32(RENAME_EXCL)) == 0 else {
                throw BackupFailure("Could not restore without overwriting an existing item.")
            }
        }
    }

    public func archive(_ item: Item, drive: BackupDrive, config: ScanConfig,
                        progress: @Sendable (String) -> Void) throws {
        guard item.canArchive, item.path.hasPrefix(config.home + "/") else { throw BackupFailure("Unavailable for this item.") }
        func check() throws {
            let result = Guard.preflight([item], config: config)[0]
            guard result.paths == item.paths else { throw BackupFailure(result.blocked.joined(separator: "\n")) }
        }
        try check()
        let source = URL(fileURLWithPath: item.path)
        let record = try create(source, in: folder(drive), drive: drive, progress: progress)
        progress("Rechecking the original")
        let archive = try folder(drive).appendingPathComponent(record.filename)
        guard try checksum(archive) == record.checksum, try fingerprint(source) == record.contents else {
            throw BackupFailure("The original changed or the drive disconnected. Original kept.")
        }
        try check()
        guard try folder(drive) == archive.deletingLastPathComponent() else { throw BackupFailure("Drive changed.") }
        try fm.trashItem(at: source, resultingItemURL: nil)
    }

    func create(_ source: URL, in directory: URL, drive: BackupDrive,
                progress: @Sendable (String) -> Void) throws -> Backup {
        let id = UUID()
        let archive = directory.appendingPathComponent(id.uuidString + ".tar.gz")
        var saved = false
        defer { if !saved { try? fm.removeItem(at: archive) } }
        progress("Reading original contents")
        let expected = try fingerprint(source)
        progress("Compressing to " + drive.name)
        try tar(["-czf", archive.path, "-C", source.deletingLastPathComponent().path, "--", source.lastPathComponent])
        let file = try FileHandle(forWritingTo: archive)
        try file.synchronize()
        try file.close()
        progress("Testing recovery on " + drive.name)
        let digest = try checksum(archive)
        try extract(archive, into: directory, name: source.lastPathComponent, expected: expected, publish: false)
        let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let record = Backup(id: id, date: Date(), path: source.path, volumeID: drive.id, volumeName: drive.name,
                            bytes: Int64(size), checksum: digest, contents: expected)
        try fm.createDirectory(at: records, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(record).write(to: records.appendingPathComponent(id.uuidString + ".json"), options: .atomic)
        saved = true
        return record
    }

    public func restore(_ backup: Backup, config: ScanConfig) throws {
        guard let drive = BackupDrive.connected().first(where: { $0.id == backup.volumeID }) else {
            throw BackupFailure("Reconnect " + backup.volumeName + ".")
        }
        try restore(backup, from: folder(drive), config: config)
    }

    func restore(_ backup: Backup, from directory: URL, config: ScanConfig) throws {
        let destination = URL(fileURLWithPath: backup.path)
        let parent = destination.deletingLastPathComponent()
        var info = stat()
        guard backup.path.hasPrefix(config.home + "/"), destination.standardizedFileURL.path == backup.path,
              ScanConfig.resolve(parent.path) == parent.path, fm.fileExists(atPath: parent.path),
              !config.protectedPaths.contains(where: { backup.path == $0 || backup.path.hasPrefix($0 + "/") || $0.hasPrefix(backup.path + "/") }),
              lstat(backup.path, &info) != 0, errno == ENOENT else {
            throw BackupFailure("The original location is occupied, protected or missing its parent folder. Nothing was overwritten.")
        }
        let archive = directory.appendingPathComponent(backup.filename)
        guard try checksum(archive) == backup.checksum else { throw BackupFailure("Archive checksum mismatch. Restore stopped.") }
        try extract(archive, into: parent, name: destination.lastPathComponent, expected: backup.contents, publish: true)
    }
}
