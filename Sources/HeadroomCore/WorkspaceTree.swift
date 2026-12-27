import Foundation

/// A read-only snapshot of one workspace. Preorder indices keep each subtree contiguous.
public struct WorkspaceTree: Sendable {
    public struct Node: Identifiable, Sendable {
        public let id: Int
        public let parent: Int?
        public let name: String
        public let isFolder: Bool
        public let isLink: Bool
        public fileprivate(set) var bytes: Int64
        public fileprivate(set) var files: Int
        public fileprivate(set) var modified: Date?
        public fileprivate(set) var skipped = 0
        fileprivate var end: Int

        public var fileType: String {
            if isLink { return "Links" }
            let ext = (name as NSString).pathExtension
            return ext.isEmpty ? "No extension" : "." + ext.lowercased()
        }
    }

    public let path: String
    public let nodes: [Node]
    public let sharedLinks: Int

    public func fullPath(_ id: Int) -> String {
        var parts: [String] = []
        var index = id
        while let parent = nodes[index].parent {
            parts.append(nodes[index].name)
            index = parent
        }
        return parts.isEmpty ? path : path + "/" + parts.reversed().joined(separator: "/")
    }

    public func children(of id: Int) -> [Int] {
        var indices: [Int] = []
        var next = id + 1
        while next < nodes[id].end {
            indices.append(next)
            next = nodes[next].end
        }
        return indices.sorted(by: larger)
    }

    public func files(in id: Int, type: String? = nil) -> [Int] {
        (id + 1 ..< nodes[id].end).filter {
            !nodes[$0].isFolder && (type == nil || nodes[$0].fileType == type)
        }.sorted(by: larger)
    }

    private func larger(_ a: Int, _ b: Int) -> Bool {
        let lhs = nodes[a], rhs = nodes[b]
        return lhs.bytes == rhs.bytes ? lhs.name < rhs.name : lhs.bytes > rhs.bytes
    }

    public struct FileType: Identifiable, Sendable {
        public let id: String
        public fileprivate(set) var files = 0
        public fileprivate(set) var bytes: Int64 = 0
    }

    public func types(in id: Int) -> [FileType] {
        var groups: [String: FileType] = [:]
        for node in nodes[(id + 1)..<nodes[id].end] where !node.isFolder {
            let key = node.fileType
            groups[key, default: FileType(id: key)].files += 1
            groups[key]?.bytes += node.bytes
        }
        return groups.values.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }

    public static func measure(_ path: String, progress: @Sendable (Int) -> Void = { _ in }) throws -> Self {
        var root = stat()
        guard path.hasPrefix("/"), ScanConfig.resolve(path) == path, lstat(path, &root) == 0,
              root.st_mode & S_IFMT == S_IFDIR else { throw CocoaError(.fileReadNoSuchFile) }
        let copy = strdup(path)
        defer { free(copy) }
        var args: [UnsafeMutablePointer<CChar>?] = [copy, nil]
        guard let stream = fts_open(&args, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { fts_close(stream) }

        var nodes: [Node] = []
        var stack: [Int] = []
        let links = HardlinkSet()
        var shared = 0
        func finish(_ id: Int) {
            nodes[id].end = nodes.count
            guard let parent = nodes[id].parent else { return }
            let child = nodes[id]
            nodes[parent].bytes += child.bytes
            nodes[parent].files += child.files
            nodes[parent].skipped += child.skipped
            if let date = child.modified, date > (nodes[parent].modified ?? .distantPast) {
                nodes[parent].modified = date
            }
        }
        while let entry = fts_read(stream) {
            try Task.checkCancellation()
            let e = entry.pointee
            let kind = Int32(e.fts_info)
            if kind == FTS_DP {
                if let id = stack.popLast() { finish(id) }
                continue
            }
            if kind == FTS_DNR || kind == FTS_NS || kind == FTS_ERR {
                guard let id = stack.last else { throw CocoaError(.fileReadNoPermission) }
                nodes[id].skipped += 1
                if stack.count > Int(e.fts_level) {
                    stack.removeLast()
                    finish(id)
                }
                continue
            }
            guard let info = e.fts_statp?.pointee else { continue }
            let folder = kind == FTS_D
            let name = String(cString: e.fts_path.advanced(by: Int(e.fts_pathlen) - Int(e.fts_namelen)))
            let duplicate = !folder && kind == FTS_F && info.st_nlink > 1 && !links.insert(info.st_dev, info.st_ino)
            if duplicate { shared += 1 }
            let id = nodes.count
            nodes.append(Node(id: id, parent: stack.last, name: name, isFolder: folder,
                              isLink: kind == FTS_SL || kind == FTS_SLNONE,
                              bytes: folder || duplicate ? 0 : Int64(info.st_blocks) * 512,
                              files: folder ? 0 : 1,
                              modified: folder ? nil : Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)),
                              end: id + 1))
            if folder {
                if info.st_dev != root.st_dev { nodes[id].skipped = 1 }
                stack.append(id)
            } else { finish(id) }
            if nodes.count.isMultiple(of: 8192) { progress(nodes.count) }
        }
        guard nodes.first?.isFolder == true, stack.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return Self(path: path, nodes: nodes, sharedLinks: shared)
    }
}
