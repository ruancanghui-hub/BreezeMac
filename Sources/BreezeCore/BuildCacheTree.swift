import Darwin
import Foundation

/// An in-memory, single-target inventory. No path read from a log can authorize deletion.
struct BuildCacheTree: Equatable, Sendable {
    enum Issue: LocalizedError {
        case recent, protected, partial(Int), recovery(String)

        var errorDescription: String? {
            switch self {
            case .recent: return "近 6 小时内有改动，已保留。"
            case .protected: return "包含受保护的文件、链接或无法核实的内容，已保留。"
            case .partial(let count): return "移除 \(count) 个子项后停止，剩余内容已放回原位置。"
            case .recovery(let path): return "未能安全放回，请在访达中核对 \(path)"
            }
        }
    }

    private struct Entry: Equatable, Sendable {
        let name: String
        let id: FileIdentity
        let children: [Entry]

        func overlaps(_ nodes: Set<ino_t>) -> Bool {
            nodes.contains(id.inode) || children.contains { $0.overlaps(nodes) }
        }
    }

    private let target: BuildCacheTarget
    private let parentNode: ino_t
    private let root: Entry
    let bytes: Int64

    func overlaps(_ nodes: Set<ino_t>) -> Bool {
        !nodes.isEmpty && (nodes.contains(parentNode) || root.overlaps(nodes))
    }

    private static let flags = O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY
    private static let protectedSuffixes: Set<String> = [
        "ipa", "apk", "aab", "dsym", "xcarchive", "xcresult", "p8", "p12", "key", "pem",
        "jks", "keystore", "provisionprofile", "mobileprovision", "dart", "swift", "xcodeproj",
        "zip", "sql", "cer", "pfx", "xcworkspace", "entitlements", "xcconfig", "pbxproj"
    ]
    private static let dartFile = try! NSRegularExpression(
        pattern: #"\A[0-9a-f]{32}\.(?:unlinked2|linked|resolved2?)(?:\.digest)?(?:-temp-[0-9]+)?\z"#)

    private static func validate(_ name: String, dart: Bool, directory: Bool, depth: Int) throws {
        if dart && depth > 0 {
            if directory {
                guard depth == 1, name.utf8.count == 2,
                      name.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
                else { throw Issue.protected }
            } else {
                guard dartFile.firstMatch(in: name, range: NSRange(location: 0, length: name.utf16.count)) != nil
                else { throw Issue.protected }
            }
            return
        }
        let lower = name.lowercased()
        guard ![".git", ".env", "pubspec.yaml", "sourcepackages"].contains(lower),
              !lower.hasPrefix(".env."), !lower.hasSuffix(".icloud") else { throw Issue.protected }
        if let dot = lower.lastIndex(of: "."), protectedSuffixes.contains(String(lower[lower.index(after: dot)...])) {
            throw Issue.protected
        }
    }

    private static func checked(_ st: stat, on device: dev_t) throws -> FileIdentity {
        guard st.st_uid == geteuid(), st.st_dev == device,
              st.st_flags & CacheManifest.unsupported == 0,
              let id = FileIdentity(st), id.isDirectory || id.links == 1 else { throw Issue.protected }
        return id
    }

    private static func identity(_ fd: Int32, on device: dev_t) throws -> FileIdentity {
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw WorkspaceIssue.changed }
        return try checked(st, on: device)
    }

    private static func child(_ name: String, in parent: Int32) throws -> stat {
        var st = stat()
        guard fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { throw WorkspaceIssue.changed }
        return st
    }

    private static func openParent(_ url: URL) throws -> Int32 {
        let path = url.path
        guard geteuid() != 0, url.isFileURL, url.host?.isEmpty != false, path.hasPrefix("/"),
              !path.contains("//"), !path.utf8.contains(0), !url.lastPathComponent.isEmpty,
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw Issue.protected }
        let fd = open(url.deletingLastPathComponent().path, flags)
        guard fd >= 0 else { throw WorkspaceIssue.changed }
        return fd
    }

    private static func directory(_ name: String, in parent: Int32, matching id: FileIdentity) throws -> Int32 {
        let fd = openat(parent, name, flags)
        guard fd >= 0 else { throw WorkspaceIssue.changed }
        guard (try? identity(fd, on: id.device)) == id else { close(fd); throw WorkspaceIssue.changed }
        return fd
    }

    private static func names(_ fd: Int32, limit: Int) throws -> [String] {
        let handle = openat(fd, ".", flags)
        guard handle >= 0 else { throw WorkspaceIssue.changed }
        guard let stream = fdopendir(handle) else { close(handle); throw WorkspaceIssue.changed }
        defer { closedir(stream) }
        var result = [String]()
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw WorkspaceIssue.incomplete }
                break
            }
            let count = Int(entry.pointee.d_namlen)
            let name = try withUnsafeBytes(of: &entry.pointee.d_name) { bytes -> String in
                guard count > 0, count < bytes.count, bytes[count] == 0,
                      let name = String(bytes: bytes.prefix(count), encoding: .utf8),
                      !name.utf8.contains(where: { $0 < 32 || $0 == 47 || $0 == 127 })
                else { throw Issue.protected }
                return name
            }
            if name == "." || name == ".." { continue }
            guard result.count < limit else { throw Issue.protected }
            result.append(name)
        }
        return result.sorted()
    }

    private struct Inventory {
        let device: dev_t
        let cutoff: TimeInterval
        let dart: Bool
        let openNodes: Set<ino_t>
        var bytes: Int64 = 0
        var budget = CacheManifest.maxEntries

        // Verification compares each entry in place and reuses the original array.
        mutating func inspect(name: String, parent: Int32, depth: Int = 0,
                              expected: Entry? = nil) throws -> Entry {
            try Task.checkCancellation()
            guard budget > 0, depth <= 64 else { throw Issue.protected }
            budget -= 1
            let st = try child(name, in: parent)
            let id = try checked(st, on: device)
            guard !openNodes.contains(id.inode) else { throw WorkspaceIssue.active }
            guard Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 <= cutoff
            else { throw Issue.recent }
            try validate(name, dart: dart, directory: id.isDirectory, depth: depth)
            if let expected {
                guard name.utf8.elementsEqual(expected.name.utf8), id == expected.id
                else { throw WorkspaceIssue.changed }
            }
            bytes += Int64(st.st_blocks) * 512
            var children = [Entry]()
            if id.isDirectory {
                let fd = try directory(name, in: parent, matching: id)
                defer { close(fd) }
                let list = try names(fd, limit: budget)
                if let expected {
                    guard list.count == expected.children.count else { throw WorkspaceIssue.changed }
                } else { children.reserveCapacity(list.count) }
                for (i, item) in list.enumerated() {
                    guard i == 0 || list[i - 1] != item else { throw Issue.protected }
                    let node = try inspect(name: item, parent: fd, depth: depth + 1, expected: expected?.children[i])
                    if expected == nil { children.append(node) }
                }
                guard try identity(fd, on: device) == id else { throw WorkspaceIssue.changed }
            }
            return expected ?? Entry(name: name, id: id, children: children)
        }
    }

    static func read(_ target: BuildCacheTarget, asOf: Date, openNodes: Set<ino_t>) throws -> Self {
        try Task.checkCancellation()
        let parent = try openParent(target.url)
        defer { close(parent) }
        var volume = statfs()
        guard fstatfs(parent, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              let home = FileIdentity(url: FileManager.default.homeDirectoryForCurrentUser)
        else { throw Issue.protected }
        let parentID = try identity(parent, on: home.device)
        guard !openNodes.contains(parentID.inode) else { throw WorkspaceIssue.active }
        var inventory = Inventory(device: home.device, cutoff: asOf.timeIntervalSince1970 - 21_600,
                                  dart: target.kind == .dart, openNodes: openNodes)
        let name = target.url.lastPathComponent
        let root = try inventory.inspect(name: name, parent: parent)
        guard root.id.isDirectory == (target.kind != .flutterKernel),
              try checked(child(name, in: parent), on: home.device) == root.id else { throw Issue.protected }
        return Self(target: target, parentNode: parentID.inode, root: root, bytes: inventory.bytes)
    }

    /// Only unlink names and identities admitted by the preview. Added names are never enumerated
    /// for deletion, and rmdir will fail if a concurrent write leaves anything behind.
    private static func erase(_ node: Entry, in parent: Int32, removed: inout Int,
                              verify: () throws -> Void) throws {
        try Task.checkCancellation()
        let id = node.id
        if id.isDirectory {
            try verify()
            let fd = try directory(node.name, in: parent, matching: id)
            defer { close(fd) }
            for entry in node.children {
                try erase(entry, in: fd, removed: &removed) {
                    try verify()
                    guard id.sameNode(try checked(child(node.name, in: parent), on: id.device))
                    else { throw WorkspaceIssue.changed }
                }
            }
        }
        try Task.checkCancellation()
        try verify()
        let current = try checked(child(node.name, in: parent), on: id.device)
        guard (id.isDirectory ? id.sameNode(current) : id == current),
              unlinkat(parent, node.name, id.isDirectory ? AT_REMOVEDIR : 0) == 0
        else { throw WorkspaceIssue.changed }
        removed += 1
    }

    func remove(_ target: BuildCacheTarget, asOf: Date, openNodes: Set<ino_t>,
                recheck: () throws -> Void) throws {
        try Task.checkCancellation()
        guard self.target == target, self.target.url.path.utf8.elementsEqual(target.url.path.utf8)
        else { throw WorkspaceIssue.changed }
        guard !overlaps(openNodes) else { throw WorkspaceIssue.active }
        let device = root.id.device
        let name = root.name
        // Check the entire hierarchy before moving anything, then close our
        // handles so an activity refresh will not mistake them for an open build.
        do {
            let original = try Self.openParent(target.url)
            defer { close(original) }
            guard try Self.identity(original, on: device).inode == parentNode else { throw WorkspaceIssue.changed }
            var inventory = Inventory(device: device, cutoff: asOf.timeIntervalSince1970 - 21_600,
                                      dart: target.kind == .dart, openNodes: openNodes)
            _ = try inventory.inspect(name: name, parent: original, expected: root)
            guard bytes == inventory.bytes else { throw WorkspaceIssue.changed }
        }
        try recheck()
        try Task.checkCancellation()
        let parent = try Self.openParent(target.url)
        defer { close(parent) }
        guard try Self.identity(parent, on: device).inode == parentNode else { throw WorkspaceIssue.changed }
        let prior = try Self.child(name, in: parent)
        guard try Self.checked(prior, on: device) == root.id else { throw WorkspaceIssue.changed }
        let stageName = ".breeze-build-" + UUID().uuidString
        guard mkdirat(parent, stageName, 0o700) == 0 else { throw WorkspaceIssue.changed }
        defer { _ = unlinkat(parent, stageName, AT_REMOVEDIR) }
        let stageID = try Self.checked(Self.child(stageName, in: parent), on: device)
        let stage = try Self.directory(stageName, in: parent, matching: stageID)
        defer { close(stage) }
        let currentParent = try Self.openParent(target.url)
        defer { close(currentParent) }
        guard try Self.identity(currentParent, on: device).inode == parentNode,
              try Self.checked(Self.child(name, in: parent), on: device) == root.id,
              renameatx_np(parent, name, stage, name, UInt32(RENAME_EXCL)) == 0
        else { throw WorkspaceIssue.changed }

        var removed = 0
        do {
            // rename changes only the root ctime. Keep its new identity for the final erase.
            var moved = try Self.child(name, in: stage)
            let currentID = try Self.checked(moved, on: device)
            moved.st_ctimespec = prior.st_ctimespec
            guard FileIdentity(moved) == root.id else { throw WorkspaceIssue.changed }
            let expected = Entry(name: name, id: currentID, children: root.children)
            var inventory = Inventory(device: device, cutoff: asOf.timeIntervalSince1970 - 21_600,
                                      dart: target.kind == .dart, openNodes: openNodes)
            _ = try inventory.inspect(name: name, parent: stage, expected: expected)
            guard bytes == inventory.bytes else { throw WorkspaceIssue.changed }
            try Self.erase(expected, in: stage, removed: &removed) {
                guard stageID.sameNode(try Self.checked(Self.child(stageName, in: parent), on: device))
                else { throw WorkspaceIssue.changed }
            }
        } catch {
            // Never overwrite a new build that appeared at the old location.
            guard renameatx_np(stage, name, parent, name, UInt32(RENAME_EXCL)) == 0 else {
                throw Issue.recovery(target.url.deletingLastPathComponent().appendingPathComponent(stageName).path)
            }
            if removed > 0 { throw Issue.partial(removed) }
            throw error
        }
    }
}
