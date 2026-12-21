import Foundation
import AppKit
import Darwin

/// A path alone is not proof that the file is still the one shown during a scan.
public struct FileIdentity: Codable, Hashable, Sendable {
    fileprivate let device: dev_t
    fileprivate let inode: ino_t
    fileprivate let size: off_t
    fileprivate let mode: mode_t
    fileprivate let links: nlink_t
    private let modified, changed: TimespecSnapshot

    private struct TimespecSnapshot: Codable, Hashable, Sendable {
        let seconds, nanoseconds: Int
        init(_ value: timespec) {
            seconds = value.tv_sec
            nanoseconds = value.tv_nsec
        }
    }

    public init?(url: URL) {
        guard url.isFileURL else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }

    fileprivate init?(_ info: stat) {
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFDIR, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        mode = info.st_mode
        links = info.st_nlink
        modified = TimespecSnapshot(info.st_mtimespec)
        changed = TimespecSnapshot(info.st_ctimespec)
    }

    fileprivate var isDirectory: Bool { mode & S_IFMT == S_IFDIR }

    fileprivate func sameNode(_ other: Self) -> Bool {
        device == other.device && inode == other.inode
    }
}

public struct TrashRecord: Identifiable, Codable, Sendable {
    public let id: UUID
    public let original, trashed: URL
    public let date: Date
    public let bytes: Int64
    public fileprivate(set) var restored: Bool
    fileprivate let identity: FileIdentity
    fileprivate let parent: FileIdentity
    fileprivate let kind: Kind
    fileprivate let ownerBundleID: String?
}

private enum TrashError: String, LocalizedError {
    case protected = "项目受到保护、位于排除范围内或路径不受支持。"
    case stale = "项目已更改、不可访问或包含链接，请重新扫描。"
    case keeper = "保留的原件缺失、已变化或与副本不符，已跳过。"
    case running = "关联应用正在运行，请先退出并重新扫描。"
    case activeDatabase = "数据文件正在使用中，请关闭浏览器后重新扫描。"
    case app = "主应用移除失败，已保留关联数据。"
    case trashURL = "已移入废纸篓，但系统未返回新位置。请在访达中手动放回。"
    case restore = "无法访问废纸篓中的项目或原目录已变更，请在访达中检查并放回。"
    case conflict = "原位置已有同名项目，未覆盖。"
    case history = "无法写入本地恢复记录，请检查权限和剩余空间。"
    case savedManually = "已移入废纸篓，恢复记录保存失败。请在访达中手动放回。"
    case restoredManually = "已放回原位置，恢复记录未能更新。"
    var errorDescription: String? { rawValue }
}

/// Serialize moves and restores. Each successful move has its own atomic journal
/// entry, so a later failed item cannot invalidate the rest of the batch.
public actor TrashService {
    private static let currentHome = FileManager.default.homeDirectoryForCurrentUser
    private static let hostPath = key(Bundle.main.bundleURL)
    private static let protectedRoots: Set<String> = [
        "library", "applications", "system", "users", "private", "bin", "sbin", "usr",
        "backups.backupdb", "opt", "etc", "var", "cores", "volumes"
    ]
    private static let packageSuffixes = [".app", ".photoslibrary", ".bundle", ".framework", ".sparsebundle", ".xcodeproj"]
    private let home: URL
    private let historyFolder: URL
    private let sendToTrash: @Sendable (URL) throws -> URL
    private let running: @Sendable (String) -> Bool
    private var records: [UUID: TrashRecord]?

    public init() {
        home = Self.currentHome
        historyFolder = home.appendingPathComponent("Library/Application Support/BreezeMac/TrashHistory")
        running = { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
        sendToTrash = { url in
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            guard let result else { throw TrashError.trashURL }
            return result as URL
        }
    }

    /// Path policy for a scanner-confirmed ordinary file. No disk I/O is needed
    /// to mark unsupported results read-only. A move still verifies the live node.
    public nonisolated static func supportsPersonalFile(_ url: URL) -> Bool {
        !url.hasDirectoryPath && isSafeLocation(url) && matchesPersonalPath(url, home: currentHome)
    }

    private static func matchesPersonalPath(_ url: URL, home: URL) -> Bool {
        let components = url.pathComponents
        let external = url.path.hasPrefix("/Volumes/") && components.count >= 4
        guard url.path.hasPrefix(home.path + "/") || external else { return false }
        let parts = components.dropFirst(external ? 3 : home.pathComponents.count)
        guard let root = parts.first, !protectedRoots.contains(root.lowercased()) else { return false }
        return !parts.contains { $0.hasPrefix(".") || packageSuffixes.contains(where: $0.lowercased().hasSuffix) }
    }

    /// For tests, use an isolated home with a local stand-in for the Finder Trash.
    internal init(home: URL, running: @escaping @Sendable (String) -> Bool = { _ in false },
                  sendToTrash: @escaping @Sendable (URL) throws -> URL) {
        self.home = home
        historyFolder = home.appendingPathComponent("Library/Application Support/BreezeMac/TrashHistory")
        self.running = running
        self.sendToTrash = sendToTrash
    }

    public func history() -> [TrashRecord] {
        if records == nil {
            records = [:]
            if let directory = try? Self.openDirectory(historyFolder) {
                defer { close(directory) }
                let entries = (try? FileManager.default.contentsOfDirectory(at: historyFolder, includingPropertiesForKeys: nil)) ?? []
                for entry in entries where entry.pathExtension == "json" {
                    guard let file = FileIdentity(url: entry), !file.isDirectory, file.links == 1, file.size <= 128_000,
                          let handle = try? openFile(entry, matching: file) else { continue }
                    defer { try? handle.close() }
                    guard let data = try? handle.read(upToCount: 128_000),
                          let record = try? JSONDecoder().decode(TrashRecord.self, from: data),
                          record.id.uuidString == entry.deletingPathExtension().lastPathComponent else { continue }
                    records?[record.id] = record
                }
            }
        }
        return records?.values.sorted { $0.date > $1.date } ?? []
    }

    // Reject symlinks in every path component, not just the file at the end.
    private static func openDirectory(_ url: URL) throws -> Int32 {
        let fd = open(url.path, O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY)
        guard fd >= 0 else { throw TrashError.stale }
        return fd
    }

    private func prepareHistory() throws {
        // Never create directories through a substituted symlink.
        var fd = try Self.openDirectory(home)
        defer { close(fd) }
        for component in historyFolder.pathComponents.dropFirst(home.pathComponents.count) {
            guard mkdirat(fd, component, 0o700) == 0 || errno == EEXIST else { throw TrashError.history }
            let child = openat(fd, component, O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW | O_RDONLY)
            guard child >= 0 else { throw TrashError.history }
            close(fd)
            fd = child
        }
        var details = stat()
        guard fstat(fd, &details) == 0, details.st_uid == geteuid(), access(historyFolder.path, W_OK) == 0
        else { throw TrashError.history }
        if records == nil { _ = history() }
    }

    private func save(_ record: TrashRecord) throws {
        records?[record.id] = record
        let location = historyFolder.appendingPathComponent(record.id.uuidString + ".json")
        let fd = try Self.openDirectory(historyFolder)
        defer { close(fd) }
        try JSONEncoder().encode(record).write(to: location, options: .atomic)
    }

    public func move(_ items: [Candidate], excluding: [URL]) async -> [String] {
        guard !items.isEmpty else { return [] }
        do { try prepareHistory() } catch { return [TrashError.history.localizedDescription] }
        var issues: [String] = []
        var failedApps: Set<String> = []
        var attempted: Set<String> = []
        let excluded = Set(excluding.flatMap { [Self.key($0), Self.key($0.standardizedFileURL), Self.key($0.resolvingSymlinksInPath())] })
        func isExcluded(_ key: String) -> Bool {
            excluded.contains { key == $0 || key.hasPrefix($0 + "/") || $0.hasPrefix(key + "/") || $0 == "/" }
        }
        // A keeper explicitly chosen in another category must survive as well.
        let keepers = Set(items.compactMap(\.keeper).flatMap { Self.parents(of: Self.key($0)) })
        let ordered = items.filter { $0.kind == .application } + items.filter { $0.keeper != nil && $0.kind != .application }
            + items.filter { $0.keeper == nil && $0.kind != .application }
        for item in ordered {
            if Task.isCancelled { issues.append("操作已取消，未处理的项目保留在原位。"); break }
            let url = item.url
            let key = Self.key(url)
            guard attempted.insert(url.path).inserted else { continue }
            do {
                if item.kind == .leftover, let owner = item.ownerBundleID, failedApps.contains(owner) {
                    throw TrashError.app
                }
                // A keeper may have been excluded since the scan. Don't open it again.
                guard !item.locked, !keepers.contains(key), !isExcluded(key),
                      item.keeper.map({ !isExcluded(Self.key($0)) }) ?? true
                else { throw TrashError.protected }
                guard let identity = item.identity, FileIdentity(url: url) == identity else { throw TrashError.stale }
                try validateDestination(url, kind: item.kind, owner: item.ownerBundleID, isDirectory: identity.isDirectory)
                let parentURL = url.deletingLastPathComponent()
                let directory = try Self.openDirectory(parentURL)
                defer { close(directory) }
                var parentStats = stat()
                guard fstat(directory, &parentStats) == 0, let parent = FileIdentity(parentStats) else { throw TrashError.stale }
                if item.kind == .application { try validateApplication(url, owner: item.ownerBundleID) }
                if item.kind == .duplicate || item.kind == .similar {
                    try validateKeeper(item, identity: identity)
                }
                try validateUsage(url, owner: item.ownerBundleID, kind: item.kind)
                var leaf = stat()
                guard !Task.isCancelled,
                      fstatat(directory, url.lastPathComponent, &leaf, AT_SYMLINK_NOFOLLOW) == 0,
                      FileIdentity(leaf) == identity,
                      let currentParent = FileIdentity(url: parentURL), parent.sameNode(currentParent)
                else { throw TrashError.stale }

                let result = try sendToTrash(url)
                // Some macOS versions restrict reading Trash without Full Disk Access.
                // Retain the original node identity for a later, authorized restore.
                let placed = FileIdentity(url: result)
                let record = TrashRecord(id: UUID(), original: url, trashed: result, date: Date(),
                                         bytes: item.bytes, restored: false,
                                         identity: placed.flatMap { identity.sameNode($0) ? $0 : nil } ?? identity,
                                         parent: parent, kind: item.kind, ownerBundleID: item.ownerBundleID)
                do { try save(record) } catch { throw TrashError.savedManually }
            } catch {
                if item.kind == .application, let owner = item.ownerBundleID { failedApps.insert(owner) }
                issues.append("\(url.lastPathComponent) · \(error.localizedDescription)")
            }
        }
        return issues
    }

    public func restore(_ entries: [TrashRecord]) async -> [String] {
        guard !entries.isEmpty else { return [] }
        do { try prepareHistory() } catch { return [TrashError.history.localizedDescription] }
        var issues: [String] = []
        for entry in entries {
            if Task.isCancelled { issues.append("操作已取消。"); break }
            do {
                // Resolve by journal ID. Never accept caller-provided origin/destination paths.
                guard var record = records?[entry.id], !record.restored else { throw TrashError.restore }
                let from = record.trashed, to = record.original
                guard isInTrash(from, original: to) else { throw TrashError.restore }
                try validateDestination(to, kind: record.kind, owner: record.ownerBundleID,
                                        isDirectory: record.identity.isDirectory)
                try validateUsage(to, owner: record.ownerBundleID, kind: record.kind)
                guard let source = try? Self.openDirectory(from.deletingLastPathComponent()) else { throw TrashError.restore }
                defer { close(source) }
                guard let destination = try? Self.openDirectory(to.deletingLastPathComponent()) else { throw TrashError.restore }
                defer { close(destination) }
                var directoryInfo = stat(), sourceInfo = stat()
                guard fstat(destination, &directoryInfo) == 0, let directory = FileIdentity(directoryInfo),
                      record.parent.sameNode(directory),
                      fstatat(source, from.lastPathComponent, &sourceInfo, AT_SYMLINK_NOFOLLOW) == 0,
                      let identity = FileIdentity(sourceInfo), record.identity.matchesMovedItem(identity)
                else { throw TrashError.restore }
                if record.kind == .application { try validateApplication(from, owner: record.ownerBundleID) }

                // RENAME_EXCL is atomic with respect to competing writes at the destination.
                guard renameatx_np(source, from.lastPathComponent, destination, to.lastPathComponent,
                                   UInt32(RENAME_EXCL)) == 0 else {
                    if errno == EEXIST || errno == ENOTEMPTY { throw TrashError.conflict }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                record.restored = true
                do { try save(record) } catch { throw TrashError.restoredManually }
            } catch {
                issues.append("\(entry.original.lastPathComponent) · \(error.localizedDescription)")
            }
        }
        return issues
    }

    private static func key(_ url: URL) -> String {
        url.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func parents(of path: String) -> [String] {
        var current = path, result: [String] = []
        while current != "/" && !current.isEmpty {
            result.append(current)
            current = (current as NSString).deletingLastPathComponent
        }
        return result
    }

    private static func isLocalPath(_ url: URL) -> Bool {
        let path = url.path
        return url.isFileURL && url.host?.isEmpty != false && path.hasPrefix("/") && !path.contains("//")
            && !path.utf8.contains(0) && !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
            && path.hasSuffix("/" + url.lastPathComponent)
    }

    private static func isSafeLocation(_ url: URL) -> Bool {
        guard isLocalPath(url), !url.lastPathComponent.hasPrefix(".") else { return false }
        let path = key(url)
        return path != hostPath && !path.hasPrefix(hostPath + "/") && !hostPath.hasPrefix(path + "/")
    }

    private func isInTrash(_ url: URL, original: URL) -> Bool {
        guard Self.isLocalPath(url) else { return false }
        let folder = url.deletingLastPathComponent().path
        if folder == home.path + "/.Trash" { return true }
        guard original.path.hasPrefix("/Volumes/"), original.pathComponents.count >= 4 else { return false }
        return folder == "/Volumes/\(original.pathComponents[2])/.Trashes/\(geteuid())"
    }
}

private extension FileIdentity {
    // Moving a file can update its change time. Its contents, object and type must be unchanged.
    func matchesMovedItem(_ other: Self) -> Bool {
        sameNode(other) && modified == other.modified && size == other.size && mode == other.mode && links == other.links
    }
}

private extension TrashService {
    func validateDestination(_ url: URL, kind: Kind, owner: String?, isDirectory: Bool) throws {
        guard Self.isSafeLocation(url) else { throw TrashError.protected }
        let inHome = url.path.hasPrefix(home.path + "/")
        let relative = inHome ? String(url.path.dropFirst(home.path.count + 1)) : ""
        func child(_ roots: [String]) -> Bool { roots.contains { relative.hasPrefix($0 + "/") } }
        var allowed = false
        switch kind {
        case .cache, .browser:
            allowed = child(["Library/Caches"])
        case .log:
            allowed = child(["Library/Logs"])
        case .developer:
            allowed = relative == ".npm/_cacache" || child([
                "Library/Caches", "Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/DocumentationCache",
                "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/watchOS DeviceSupport",
                "Library/Developer/Xcode/tvOS DeviceSupport", ".gradle/caches", ".cache/pip", ".cache/uv",
                ".cache/go-build", ".cargo/registry/cache"
            ])
        case .ai:
            allowed = child([".cache/huggingface/hub", ".cache/torch/hub/checkpoints",
                             ".cache/whisper", ".lmstudio/models", ".cache/lm-studio/models"])
        case .attachment:
            allowed = child(["Library/Mail Downloads", "Library/Containers/com.apple.mail/Data/Library/Mail Downloads"])
        case .download, .large, .old, .similar, .duplicate, .threat:
            allowed = !isDirectory && Self.matchesPersonalPath(url, home: home)
        case .application, .leftover:
            guard let owner, !owner.lowercased().hasPrefix("com.apple."),
                  owner.lowercased() != Bundle.main.bundleIdentifier?.lowercased(),
                  owner.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil
            else { throw TrashError.protected }
            if kind == .application {
                let apps = inHome ? home.path + "/Applications/" : "/Applications/"
                let parts = url.path.dropFirst(apps.count).split(separator: "/")
                allowed = isDirectory && url.path.hasPrefix(apps) && url.pathExtension.lowercased() == "app"
                    && (1...3).contains(parts.count)
                    && !parts.dropLast().contains { $0.hasPrefix(".") || $0.lowercased().hasSuffix(".app") }
            } else {
                allowed = ["Caches", "Logs", "HTTPStorages", "WebKit", "Application Support"].contains {
                    relative == "Library/\($0)/\(owner)"
                } || relative == "Library/Preferences/\(owner).plist"
                    || relative == "Library/Saved Application State/\(owner).savedState"
            }
        case .privacy:
            let recent = "Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"
            let browsers = ["Google/Chrome": "com.google.Chrome",
                            "BraveSoftware/Brave-Browser": "com.brave.Browser",
                            "Microsoft Edge": "com.microsoft.edgemac"]
            let profile = url.deletingLastPathComponent().lastPathComponent
            let browserData = browsers.contains { name, id in
                owner == id && relative == "Library/Application Support/\(name)/\(profile)/\(url.lastPathComponent)"
                    && (profile == "Default" || profile.range(of: #"^Profile [0-9]+$"#, options: .regularExpression) != nil)
                    && ["History", "Top Sites", "Visited Links"].contains(url.lastPathComponent)
            }
            allowed = !isDirectory && (browserData || (relative == recent + "/" + url.lastPathComponent
                    && ["sfl2", "sfl3", "sfl4"].contains(url.pathExtension)))
        case .cloud, .space, .trash:
            break
        }
        guard allowed else { throw TrashError.protected }
    }

    func validateApplication(_ url: URL, owner: String?) throws {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let owner, let identity = FileIdentity(url: plist), !identity.isDirectory, identity.size < 16 << 20
        else { throw TrashError.stale }
        let file = try openFile(plist, matching: identity)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: 16 << 20),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              values["CFBundleIdentifier"] as? String == owner else { throw TrashError.stale }
    }

    func validateUsage(_ url: URL, owner: String?, kind: Kind) throws {
        if let owner, running(owner) { throw TrashError.running }
        if kind == .privacy {
            for suffix in ["-wal", "-shm", "-journal"] {
                var stats = stat()
                guard lstat(url.path + suffix, &stats) != 0 && errno == ENOENT else { throw TrashError.activeDatabase }
            }
        }
    }

    func validateKeeper(_ item: Candidate, identity: FileIdentity) throws {
        guard let keeper = item.keeper, keeper.isFileURL, let original = item.keeperIdentity,
              original == FileIdentity(url: keeper),
              !original.isDirectory, !original.sameNode(identity),
              identity.links == 1, original.links == 1 else { throw TrashError.keeper }
        try validateDestination(keeper, kind: item.kind, owner: nil, isDirectory: false)
        let first = try openFile(keeper, matching: original)
        defer { try? first.close() }
        guard item.kind == .duplicate else { return }

        guard identity.size == original.size else { throw TrashError.keeper }
        let second = try openFile(item.url, matching: identity)
        defer { try? second.close() }
        var remaining = identity.size
        while remaining > 0 {
            guard !Task.isCancelled, let bytes = try first.read(upToCount: Int(min(remaining, 1 << 20))),
                  !bytes.isEmpty, try second.read(upToCount: bytes.count) == bytes else { throw TrashError.keeper }
            remaining -= Int64(bytes.count)
        }
        guard original == FileIdentity(url: keeper) else { throw TrashError.keeper }
    }

    func openFile(_ url: URL, matching identity: FileIdentity) throws -> FileHandle {
        let fd = open(url.path, O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY | O_RDONLY)
        guard fd >= 0 else { throw TrashError.stale }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0,
              FileIdentity(info) == identity else { close(fd); throw TrashError.stale }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}
