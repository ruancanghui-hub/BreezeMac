import Darwin
import Foundation

/// A short-lived snapshot for a cache already admitted by SafeCache and TrashService.
/// No persisted paths or digests can independently authorize removal.
struct CacheManifest: Sendable {
    struct PartialRemoval: LocalizedError {
        let removed: Int
        var errorDescription: String? {
            "已永久移除 \(removed) 个子项后停止。剩余内容请在废纸篓中核对。"
        }
    }

    private enum Failure: LocalizedError {
        case changed
        var errorDescription: String? { "缓存已变化或无法完整核实，已停止处理。" }
    }

    private struct Entry: Hashable, Sendable {
        let name: String
        let identity: FileIdentity
        let children: [Entry]
    }

    private let path: String
    private let rootID, parentID: FileIdentity
    private let entries: [Entry]
    private let process = getpid()
    private static let flags = O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY
    static let maxEntries = 500_000
    static let unsupported = UInt32(SF_DATALESS | UF_DATAVAULT | SF_FIRMLINK | SF_RESTRICTED
        | UF_IMMUTABLE | SF_IMMUTABLE | SF_NOUNLINK | UF_APPEND | SF_APPEND)

    // The Finder can rename the root and change its ctime. Its identity is
    // separately checked at each location. Hash all descendant names and nodes.
    var stamp: Int {
        var hasher = Hasher()
        hasher.combine(entries)
        return hasher.finalize()
    }

    func intersects(_ openNodes: Set<ino_t>) -> Bool {
        openNodes.contains(rootID.inode) || entries.contains { entry in
            openNodes.contains(entry.identity.inode) || entry.children.contains { openNodes.contains($0.identity.inode) }
        }
    }

    static func read(_ root: URL, matching identity: FileIdentity) throws -> Self {
        try Task.checkCancellation()
        let path = root.path
        guard root.isFileURL, root.host?.isEmpty != false, path.hasPrefix("/"),
              !path.contains("//"), !path.utf8.contains(0), !root.lastPathComponent.hasPrefix("."),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              path.hasSuffix("/" + root.lastPathComponent), identity.isDirectory else { throw Failure.changed }
        let parent = open(root.deletingLastPathComponent().path, flags)
        guard parent >= 0 else { throw Failure.changed }
        defer { close(parent) }
        let parentID = try directoryID(parent, on: identity.device)
        var volume = statfs()
        guard fstatfs(parent, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw Failure.changed }
        let folder = try openFolder(root.lastPathComponent, in: parent, matching: identity)
        defer { close(folder) }
        var budget = maxEntries
        let entries = try inspect(folder, identity, budget: &budget)
        guard try childID(root.lastPathComponent, in: parent, on: identity.device) == identity
        else { throw Failure.changed }
        return Self(path: path, rootID: identity, parentID: parentID, entries: entries)
    }

    /// Only a fresh snapshot of the exact Trash entry can be used for removal.
    func remove(_ root: URL, matching identity: FileIdentity) throws {
        try Task.checkCancellation()
        let bin = root.deletingLastPathComponent()
        guard process == getpid(), root.isFileURL, root.host?.isEmpty != false,
              root.path.utf8.elementsEqual(path.utf8), bin.lastPathComponent == ".Trash",
              identity == rootID else { throw Failure.changed }
        let home = open(bin.deletingLastPathComponent().path, Self.flags)
        guard home >= 0 else { throw Failure.changed }
        defer { close(home) }
        let trash = openat(home, ".Trash", Self.flags)
        guard trash >= 0 else { throw Failure.changed }
        defer { close(trash) }
        guard parentID.sameNode(try Self.directoryID(trash, on: identity.device)) else { throw Failure.changed }
        let name = root.lastPathComponent
        let folder = try Self.openFolder(name, in: trash, matching: identity)
        defer { close(folder) }
        func verifyRoot(_ current: FileIdentity) throws {
            guard parentID.sameNode(try Self.childID(".Trash", in: home, on: identity.device)),
                  try Self.childID(name, in: trash, on: identity.device) == current else { throw Failure.changed }
        }
        // Check every file before the first unlink, including nested edits that
        // leave the root's timestamps unchanged. Do not allocate a second tree.
        var budget = Self.maxEntries
        _ = try Self.inspect(folder, identity, budget: &budget, expected: entries)
        var removed = 0
        do {
            let current = try Self.erase(entries, in: folder, identity: identity,
                                         removed: &removed, verifyPath: verifyRoot)
            try Task.checkCancellation()
            try verifyRoot(current)
            guard unlinkat(trash, name, AT_REMOVEDIR) == 0 else { throw Failure.changed }
        } catch {
            if removed > 0 { throw PartialRemoval(removed: removed) }
            throw error
        }
    }

    private static func checked(_ info: stat, on device: dev_t) throws -> FileIdentity {
        guard info.st_dev == device, info.st_uid == geteuid(), info.st_flags & unsupported == 0,
              let id = FileIdentity(info), id.isDirectory || id.links == 1 else { throw Failure.changed }
        return id
    }

    private static func directoryID(_ fd: Int32, on device: dev_t) throws -> FileIdentity {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Failure.changed }
        return try checked(info, on: device)
    }

    private static func childID(_ name: String, in fd: Int32, on device: dev_t) throws -> FileIdentity {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Failure.changed }
        return try checked(info, on: device)
    }

    private static func openFolder(_ name: String, in parent: Int32, matching identity: FileIdentity) throws -> Int32 {
        guard identity.isDirectory, try childID(name, in: parent, on: identity.device) == identity
        else { throw Failure.changed }
        let fd = openat(parent, name, flags)
        guard fd >= 0 else { throw Failure.changed }
        guard (try? directoryID(fd, on: identity.device)) == identity else { close(fd); throw Failure.changed }
        return fd
    }

    private static func names(_ fd: Int32, budget: inout Int) throws -> [String] {
        let handle = openat(fd, ".", flags)
        guard handle >= 0 else { throw Failure.changed }
        guard let stream = fdopendir(handle) else { close(handle); throw Failure.changed }
        defer { closedir(stream) }
        var result: [String] = []
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw Failure.changed }
                break
            }
            let count = Int(entry.pointee.d_namlen)
            let name = try withUnsafeBytes(of: &entry.pointee.d_name) { bytes -> String in
                guard (1...128).contains(count), bytes.count > count, bytes[count] == 0,
                      bytes.prefix(count).allSatisfy({ (33...126).contains($0) && $0 != 47 })
                else { throw Failure.changed }
                return String(decoding: bytes.prefix(count), as: UTF8.self)
            }
            if name == "." || name == ".." { continue }
            // All supported cache layouts use short ASCII keys. Never skip a hidden entry.
            guard !name.hasPrefix("."), budget > 0 else { throw Failure.changed }
            budget -= 1
            result.append(name)
        }
        result.sort()
        return result
    }

    private static func inspect(_ fd: Int32, _ id: FileIdentity, depth: Int = 0, budget: inout Int,
                                expected: [Entry]? = nil) throws -> [Entry] {
        let names = try names(fd, budget: &budget)
        if let expected, expected.count != names.count { throw Failure.changed }
        var result: [Entry] = []
        if expected == nil { result.reserveCapacity(names.count) }
        for (index, name) in names.enumerated() {
            try Task.checkCancellation()
            guard index == 0 || names[index - 1] != name else { throw Failure.changed }
            let node = try childID(name, in: fd, on: id.device)
            let prior = expected?[index]
            if let prior, prior.name != name || prior.identity != node { throw Failure.changed }
            var children: [Entry] = []
            if node.isDirectory {
                guard depth == 0 else { throw Failure.changed }
                let child = try openFolder(name, in: fd, matching: node)
                defer { close(child) }
                children = try inspect(child, node, depth: 1, budget: &budget, expected: prior?.children)
            }
            if prior == nil { result.append(Entry(name: name, identity: node, children: children)) }
        }
        guard try directoryID(fd, on: id.device) == id else { throw Failure.changed }
        return expected ?? result
    }

    // Only remove names in the verified snapshot. unlinkat never follows a
    // replacement symlink, and AT_REMOVEDIR fails if an unexpected entry remains.
    private static func erase(_ entries: [Entry], in fd: Int32, identity: FileIdentity, removed: inout Int,
                              verifyPath: (FileIdentity) throws -> Void) throws -> FileIdentity {
        var folder = identity
        for entry in entries {
            try Task.checkCancellation()
            let parent = folder
            var target = entry.identity
            if target.isDirectory {
                try verifyPath(parent)
                let child = try openFolder(entry.name, in: fd, matching: target)
                defer { close(child) }
                target = try erase(entry.children, in: child, identity: target, removed: &removed) { current in
                    try verifyPath(parent)
                    guard try childID(entry.name, in: fd, on: identity.device) == current else { throw Failure.changed }
                }
            }
            try Task.checkCancellation()
            try verifyPath(parent)
            guard try childID(entry.name, in: fd, on: identity.device) == target,
                  unlinkat(fd, entry.name, target.isDirectory ? AT_REMOVEDIR : 0) == 0 else { throw Failure.changed }
            removed += 1
            folder = try directoryID(fd, on: identity.device)
            guard folder.sameNode(parent) else { throw Failure.changed }
        }
        return folder
    }
}
