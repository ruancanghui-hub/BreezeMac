import Foundation
import AppKit
import Darwin

/// A path alone is not proof that the file is still the one shown during a scan.
public struct FileIdentity: Codable, Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    fileprivate let size: off_t
    fileprivate let mode: mode_t
    let links: nlink_t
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

    init?(_ info: stat) {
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

    var isDirectory: Bool { mode & S_IFMT == S_IFDIR }

    func sameNode(_ other: Self) -> Bool {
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
    public fileprivate(set) var batchID: UUID?
    public fileprivate(set) var careID: UUID?
    public fileprivate(set) var targetedID: UUID?
    public fileprivate(set) var uninstallID: UUID?
    public fileprivate(set) var releasedAt: Date?
    public fileprivate(set) var partialRemoval: Bool?
    public var canRestore: Bool { !restored && releasedAt == nil && partialRemoval != true }
    fileprivate var contents: [String: FileIdentity]?
    fileprivate var pending: Bool?
    fileprivate var pendingRestore: Bool?
}

/// Only the workspace scanner can produce these groups. A path passed through
/// the general file-cleaning API never grants access to a project.
public struct DeveloperMove: Sendable {
    public let group: DeveloperGroup
    public let days: Int
    public init(group: DeveloperGroup, days: Int) {
        self.group = group
        self.days = days
    }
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
    // Intentionally never persisted. Editing or replaying a journal cannot grant deletion.
    private var cacheSeals = [UUID: Int]()
    // Never treat an editable history file as authority to install a login job.
    private var agentSeals = [UUID: (app: URL, program: FileIdentity, plist: FileIdentity)]()
    private let currentApps: @Sendable () -> Set<String>?
    private let targetedActivity: @Sendable (Set<String>, dev_t) throws -> (Set<String>, Set<ino_t>)
    public private(set) var unresolvedMoves = 0
    private let checkGroup: @Sendable (DeveloperGroup, Int, [URL], Set<String>) throws -> Void
    private let checkRestoration: @Sendable (URL) throws -> Void

    public init() {
        checkGroup = { try DeveloperWorkspace.validate($0, days: $1, excluding: $2, moved: $3) }
        checkRestoration = { try DeveloperWorkspace.validateRestoredGroup(at: $0) }
        currentApps = { Self.liveApplications() }
        targetedActivity = { apps, volume in
            (try TargetedCacheService.includingTools(apps), try WorkspaceActivity.openNodes(on: volume))
        }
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

    public nonisolated static func liveApplications() -> Set<String>? {
        let apps = NSWorkspace.shared.runningApplications
        guard apps.contains(where: { $0.processIdentifier == getpid() && !$0.isTerminated }) else { return nil }
        return Set(apps.compactMap { $0.isTerminated ? nil : $0.bundleIdentifier })
    }

    /// Path policy for a scanner-confirmed ordinary file. No disk I/O is needed
    /// to mark unsupported results read-only. A move still verifies the live node.
    public nonisolated static func supportsPersonalFile(_ url: URL) -> Bool {
        !url.hasDirectoryPath && isSafeLocation(url) && matchesPersonalPath(url, home: currentHome)
    }

    public nonisolated static func supportsDeveloperProject(_ url: URL) -> Bool {
        isLocalPath(url) && matchesPersonalPath(url, home: currentHome)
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
                  currentApps: @escaping @Sendable () -> Set<String>? = { [] },
                  targetedActivity: @escaping @Sendable (Set<String>, dev_t) throws -> (Set<String>, Set<ino_t>) = { apps, _ in (apps, []) },
                  checkGroup: @escaping @Sendable (DeveloperGroup, Int, [URL], Set<String>) throws -> Void = {
                      try DeveloperWorkspace.validate($0, days: $1, excluding: $2, moved: $3)
                  },
                  checkRestoration: @escaping @Sendable (URL) throws -> Void = { try DeveloperWorkspace.validateRestoredGroup(at: $0) },
                  sendToTrash: @escaping @Sendable (URL) throws -> URL) {
        self.currentApps = currentApps
        self.targetedActivity = targetedActivity
        self.checkGroup = checkGroup
        self.checkRestoration = checkRestoration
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
                    if record.pending == true { reconcile(record) }
                    else if record.pendingRestore == true { reconcileRestoration(record) }
                    else { records?[record.id] = record }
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
        if record.pending != true { records?[record.id] = record }
        let location = historyFolder.appendingPathComponent(record.id.uuidString + ".json")
        let fd = try Self.openDirectory(historyFolder)
        defer { close(fd) }
        try JSONEncoder().encode(record).write(to: location, options: .atomic)
    }

    public func move(_ items: [Candidate], excluding: [URL]) async -> [String] {
        await moveChecked(items, excluding: excluding, grants: [:], batchID: nil, progress: { _ in })
    }

    /// Only a fresh in-memory cache scan can authorize these format-specific paths.
    /// They may be restored, but can never enter Smart Care's permanent release flow.
    public func moveTargeted(_ items: [TargetedCacheItem], excluding: [URL], batchID: UUID,
                             progress: @Sendable (Int) -> Void = { _ in }) async -> [String] {
        var targets: [String: TargetedCacheItem] = [:]
        for item in items {
            let candidate = item.candidate
            guard candidate.kind == .cache || candidate.kind == .developer,
                  candidate.url.path == item.url.path, candidate.id == item.id,
                  candidate.keeper == nil, targets[item.url.path] == nil else {
                return [TrashError.protected.localizedDescription]
            }
            targets[item.url.path] = item
        }
        return await moveChecked(items.map(\.candidate), excluding: excluding, grants: [:],
                                 batchID: nil, targetedID: batchID, targets: targets, progress: progress)
    }

    /// Narrower than manual review. Only freshly scanned, format-checked cache leaves.
    public func moveCaches(_ items: [Candidate], excluding: [URL], careID: UUID,
                           progress: @Sendable (Int) -> Void = { _ in }) async -> [String] {
        await moveChecked(items, excluding: excluding, grants: [:], batchID: nil,
                          careID: careID, progress: progress)
    }

    public func moveDeveloper(_ moves: [DeveloperMove], root: URL, excluding: [URL],
                              batchID: UUID, progress: @escaping @Sendable (Int) -> Void = { _ in }) async -> [String] {
        guard !moves.isEmpty else { return [] }
        var grants: [String: DeveloperMove] = [:]
        for move in moves {
            let group = move.group
            guard group.root.path == root.path,
                  group.project.path == root.path || group.project.path.hasPrefix(root.path + "/"),
                  group.candidate.url.path == group.url.path, group.candidate.kind == .developer,
                  group.url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path == group.project.path,
                  [14, 30].contains(move.days), grants[group.url.path] == nil, debugDestination(group.url)
            else { return [TrashError.protected.localizedDescription] }
            grants[group.url.path] = move
        }
        return await moveChecked(moves.map { $0.group.candidate }, excluding: excluding, grants: grants,
                                 batchID: batchID, progress: progress)
    }

    private func moveChecked(_ items: [Candidate], excluding: [URL], grants: [String: DeveloperMove],
                             batchID: UUID?, careID: UUID? = nil, targetedID: UUID? = nil,
                             targets: [String: TargetedCacheItem] = [:], progress: @Sendable (Int) -> Void) async -> [String] {
        guard !items.isEmpty else { return [] }
        do { try prepareHistory() } catch { return [TrashError.history.localizedDescription] }
        var issues: [String] = []
        var failedApps: Set<String> = []
        var approvedAgents = [String: (app: URL, program: FileIdentity)]()
        var uninstallBatches = [String: UUID]()
        for item in items where item.kind == .application {
            if let owner = item.ownerBundleID { uninstallBatches[owner] = UUID() }
        }
        var attempted: Set<String> = []
        let excluded = Set(excluding.flatMap { [Self.key($0), Self.key($0.standardizedFileURL), Self.key($0.resolvingSymlinksInPath())] })
        func isExcluded(_ key: String) -> Bool {
            excluded.contains { key == $0 || key.hasPrefix($0 + "/") || $0.hasPrefix(key + "/") || $0 == "/" }
        }
        // A keeper explicitly chosen in another category must survive as well.
        let keepers = Set(items.compactMap(\.keeper).flatMap { Self.parents(of: Self.key($0)) })
        let ordered = items.filter { $0.kind == .application } + items.filter { $0.keeper != nil && $0.kind != .application }
            + items.filter { $0.keeper == nil && $0.kind != .application }
        var moved = Set<String>()
        var blocked = Set<String>()
        var refreshAt = ContinuousClock.now
        var openNodes: Set<ino_t> = []
        var liveTools: Set<String> = []
        for (offset, item) in ordered.enumerated() {
            defer { progress(offset + 1) }
            if Task.isCancelled { issues.append("操作已取消，未处理的项目保留在原位。"); break }
            let url = item.url
            let key = Self.key(url)
            let grant = grants[url.path]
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
                if let grant {
                    guard identity.isDirectory, !blocked.contains(grant.group.project.path),
                          identity.device == FileIdentity(url: grant.group.root)?.device,
                          identity.device == FileIdentity(url: home)?.device || url.path.hasPrefix("/Volumes/")
                    else { throw TrashError.stale }
                } else if targetedID != nil {
                    guard targets[url.path] != nil, identity.device == FileIdentity(url: home)?.device,
                          Self.isSafeLocation(url),
                          TargetedCacheService.supportsRestore(url, home: home, owner: item.ownerBundleID,
                                                              isDirectory: identity.isDirectory) else { throw TrashError.protected }
                    // Gather descriptors before opening our own parent directory.
                    if ContinuousClock.now >= refreshAt {
                        guard let apps = currentApps() else { throw TrashError.running }
                        (liveTools, openNodes) = try targetedActivity(apps, identity.device)
                        refreshAt = ContinuousClock.now.advanced(by: .seconds(2))
                    }
                } else {
                    try validateDestination(url, kind: item.kind, owner: item.ownerBundleID, isDirectory: identity.isDirectory)
                }
                let parentURL = url.deletingLastPathComponent()
                let directory = try Self.openDirectory(parentURL)
                defer { close(directory) }
                var parentStats = stat()
                guard fstat(directory, &parentStats) == 0, let parent = FileIdentity(parentStats) else { throw TrashError.stale }
                if item.kind == .application {
                    try validateApplication(url, owner: item.ownerBundleID)
                    guard let owner = item.ownerBundleID, !AppRemoval.running(in: url) else { throw TrashError.running }
                    for row in ordered where row.kind == .leftover && row.ownerBundleID == owner &&
                        AppRemoval.isAgent(row.url, owner: owner, home: home) {
                        guard row.group == url.path, !isExcluded(Self.key(row.url)),
                              row.identity == FileIdentity(url: row.url),
                              let program = AppRemoval.agentExecutable(row.url, owner: owner, app: url, home: home)
                        else { throw TrashError.stale }
                        approvedAgents[row.id] = (url, program)
                    }
                }
                if item.kind == .leftover, let owner = item.ownerBundleID {
                    let copies = AppRemoval.installations(owner, home: home)
                    if let paired = ordered.first(where: { $0.kind == .application && $0.ownerBundleID == owner }) {
                        guard copies.isEmpty, moved.contains(paired.url.path),
                              item.group == nil || item.group == paired.url.path else { throw TrashError.protected }
                    } else if let app = item.group {
                        guard copies == [app], !AppRemoval.running(in: URL(fileURLWithPath: app)) else { throw TrashError.running }
                    } else {
                        guard copies.isEmpty, AppRemoval.category(of: item) == .temporary else { throw TrashError.protected }
                    }
                    if AppRemoval.isAgent(url, owner: owner, home: home), approvedAgents[item.id] == nil {
                        throw TrashError.protected
                    }
                }
                if item.kind == .duplicate || item.kind == .similar {
                    try validateKeeper(item, identity: identity)
                }
                try validateUsage(url, owner: item.ownerBundleID, kind: item.kind)
                let id = UUID()
                let now = Date()
                var seal: Int?
                var snapshot: [String: FileIdentity]?
                if let grant {
                    try checkGroup(grant.group, grant.days, excluding, moved)
                    snapshot = grant.group.scannedChildren
                    guard try Self.groupContents(url) == snapshot else { throw TrashError.stale }
                    // Persist intent before the first irreversible boundary. A later launch
                    // only reconciles the journal, never resumes a partially completed move.
                    let intent = TrashRecord(id: id, original: url, trashed: trashFolder(for: url),
                                             date: now, bytes: item.bytes, restored: false, identity: identity,
                                             parent: parent, kind: item.kind, ownerBundleID: nil, batchID: batchID,
                                             contents: snapshot, pending: true)
                    do { try save(intent) } catch { throw TrashError.history }
                } else if let target = targets[url.path] {
                    try TargetedCacheService.revalidate(target, home: home, excluding: excluding,
                                                       running: liveTools, openNodes: openNodes)
                } else if careID != nil {
                    guard identity.isDirectory, item.kind == .cache || item.kind == .browser,
                          item.inventoryStamp != nil, let owner = item.ownerBundleID,
                          let apps = currentApps(), !SafeCache.isRunning(owner, in: apps) else { throw TrashError.protected }
                    seal = try CacheManifest.read(url, matching: identity).stamp
                    guard SafeCache.revalidate(item, home: home, excluding: excluding, running: apps, now: now),
                          let live = currentApps(), !SafeCache.isRunning(owner, in: live),
                          !running(owner) else { throw TrashError.stale }
                } else {
                    guard DeveloperProtection.allowsMove(item, home: home) else { throw TrashError.protected }
                }
                var leaf = stat()
                guard !Task.isCancelled,
                      fstatat(directory, url.lastPathComponent, &leaf, AT_SYMLINK_NOFOLLOW) == 0,
                      FileIdentity(leaf) == identity,
                      let currentParent = FileIdentity(url: parentURL), parent.sameNode(currentParent)
                else { throw TrashError.stale }

                if let snapshot {
                    guard try Self.groupContents(url) == snapshot, !Task.isCancelled else { throw TrashError.stale }
                }
                let result = try sendToTrash(url)
                moved.insert(url.path)
                // Some macOS versions restrict reading Trash without Full Disk Access.
                // Retain the original node identity for a later, authorized restore.
                let placed = FileIdentity(url: result)
                if grant != nil || careID != nil || targetedID != nil {
                    guard isInTrash(result, original: url),
                          placed.map({ identity.matchesMovedItem($0) }) ?? true else {
                        unresolvedMoves += 1
                        throw TrashError.trashURL
                    }
                }
                let record = TrashRecord(id: id, original: url, trashed: result, date: now,
                                         bytes: item.bytes, restored: false,
                                         identity: placed.flatMap { identity.sameNode($0) ? $0 : nil } ?? identity,
                                         parent: parent, kind: item.kind, ownerBundleID: item.ownerBundleID,
                                         batchID: batchID, careID: careID, targetedID: targetedID,
                                         uninstallID: item.ownerBundleID.flatMap { uninstallBatches[$0] }, contents: snapshot)
                do { try save(record) } catch { throw TrashError.savedManually }
                if let approved = approvedAgents[item.id], let placed, identity.matchesMovedItem(placed) {
                    agentSeals[id] = (approved.app, approved.program, placed)
                }
                if let seal { cacheSeals[id] = seal }
            } catch {
                if let grant { blocked.insert(grant.group.project.path) }
                if item.kind == .application, let owner = item.ownerBundleID { failedApps.insert(owner) }
                issues.append("\(url.lastPathComponent) · \(error.localizedDescription)")
            }
        }
        return issues
    }

    /// Only IDs from this running process qualify, never an arbitrary filesystem URL.
    /// This is a separate, explicitly confirmed action; no schedule can invoke it.
    public func releaseCaches(careID: UUID, ids: Set<UUID>, excluding: [URL],
                              progress: @Sendable (Int) -> Void = { _ in }) -> [String] {
        guard !ids.isEmpty else { return [] }
        do { try prepareHistory() } catch { return [TrashError.history.localizedDescription] }
        let exclusions = excluding.flatMap { [$0, $0.resolvingSymlinksInPath()] }
        var issues = [String]()
        let batch = ids.compactMap { records?[$0] }
        guard batch.count == ids.count, batch.allSatisfy({
            $0.careID == careID && $0.canRestore && cacheSeals[$0.id] != nil
        }) else { return ["本批记录已变化或应用已重启，未删除。请在访达中核对。"] }
        for (offset, entry) in batch.enumerated() {
            guard !Task.isCancelled else { issues.append("已停止，未处理的缓存仍在废纸篓中。"); break }
            defer { progress(offset + 1) }
            var record = entry
            let url = entry.trashed
            do {
                guard isInTrash(url, original: entry.original), entry.kind == .cache || entry.kind == .browser,
                      let seal = cacheSeals[entry.id], let owner = entry.ownerBundleID,
                      !DeveloperProtection.isProtectedPath(entry.original, workspaces: exclusions),
                      !DeveloperProtection.isProtectedPath(url, workspaces: exclusions),
                      let identity = FileIdentity(url: url), entry.identity.matchesMovedItem(identity)
                else { throw TrashError.restore }
                let snapshot = try CacheManifest.read(url, matching: identity)
                let opened = try WorkspaceActivity.openNodes(on: identity.device)
                guard snapshot.stamp == seal, !snapshot.intersects(opened), FileIdentity(url: url) == identity,
                      let apps = currentApps(), !SafeCache.isRunning(owner, in: apps), !running(owner),
                      !Task.isCancelled else { throw TrashError.stale }
                try snapshot.remove(url, matching: identity)
                cacheSeals[entry.id] = nil
                record.releasedAt = Date()
                do { try save(record) }
                catch { issues.append("缓存已删除，但记录更新失败。") }
            } catch let partial as CacheManifest.PartialRemoval {
                record.partialRemoval = true
                cacheSeals[entry.id] = nil
                try? save(record)
                issues.append("已删除 \(partial.removed) 个子项，剩余内容请在访达中核对。")
            } catch {
                issues.append("\(entry.original.lastPathComponent) · 请确认应用已退出、缓存未变化且有权访问废纸篓。")
            }
        }
        return issues
    }

    public func restore(_ entries: [TrashRecord]) async -> [String] {
        guard !entries.isEmpty else { return [] }
        do { try prepareHistory() } catch { return [TrashError.history.localizedDescription] }
        var issues: [String] = []
        // Put the original app back before checking its user launch job.
        var nextActivity = ContinuousClock.now
        var liveTools: Set<String> = [], opened: Set<ino_t> = []
        for entry in entries.filter({ $0.kind == .application }) + entries.filter({ $0.kind != .application }) {
            if Task.isCancelled { issues.append("操作已取消。"); break }
            do {
                // Resolve by journal ID. Never accept caller-provided origin/destination paths.
                guard var record = records?[entry.id], record.canRestore else { throw TrashError.restore }
                let from = record.trashed, to = record.original
                guard isInTrash(from, original: to) else { throw TrashError.restore }
                if record.careID != nil {
                    guard let owner = record.ownerBundleID, let apps = currentApps(),
                          !SafeCache.isRunning(owner, in: apps), let live = FileIdentity(url: from),
                          record.identity.matchesMovedItem(live) else { throw TrashError.restore }
                    if let seal = cacheSeals[entry.id] {
                        guard try CacheManifest.read(from, matching: live).stamp == seal else { throw TrashError.restore }
                    }
                }
                if record.targetedID != nil {
                    guard record.batchID == nil, record.careID == nil,
                          record.kind == .cache || record.kind == .developer, Self.isSafeLocation(to),
                          record.identity.device == FileIdentity(url: home)?.device,
                          let live = FileIdentity(url: from), record.identity.matchesMovedItem(live)
                    else { throw TrashError.restore }
                    if ContinuousClock.now >= nextActivity {
                        guard let apps = currentApps() else { throw TrashError.running }
                        (liveTools, opened) = try targetedActivity(apps, live.device)
                        nextActivity = ContinuousClock.now.advanced(by: .seconds(2))
                    }
                    try TargetedCacheService.checkRestoration(from: from, to: to, owner: record.ownerBundleID,
                                                               home: home, bytes: record.bytes, running: liveTools, opened: opened)
                } else if record.batchID != nil {
                    guard record.kind == .developer, record.identity.isDirectory, debugDestination(to),
                          let saved = record.contents, try Self.groupContents(from) == saved else { throw TrashError.restore }
                    try checkRestoration(from)
                } else {
                    try validateDestination(to, kind: record.kind, owner: record.ownerBundleID,
                                            isDirectory: record.identity.isDirectory)
                }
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
                if record.kind == .leftover, let owner = record.ownerBundleID,
                   AppRemoval.isAgent(to, owner: owner, home: home) {
                    guard let seal = agentSeals[record.id], seal.plist == identity,
                          AppRemoval.installations(owner, home: home) == [seal.app.path],
                          AppRemoval.agentExecutable(to, owner: owner, app: seal.app, home: home, source: from) == seal.program
                    else { throw TrashError.restore }
                }

                if let saved = record.contents, record.batchID != nil {
                    let project = to.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                    try GitState.read(project)?.ensureUntracked(to)
                    guard try Self.groupContents(from) == saved else { throw TrashError.restore }
                    record.pendingRestore = true
                    try save(record)
                }
                guard !Task.isCancelled else { throw CancellationError() }
                // RENAME_EXCL is atomic with respect to competing writes at the destination.
                guard renameatx_np(source, from.lastPathComponent, destination, to.lastPathComponent,
                                   UInt32(RENAME_EXCL)) == 0 else {
                    if errno == EEXIST || errno == ENOTEMPTY { throw TrashError.conflict }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                record.pendingRestore = nil
                record.restored = true
                cacheSeals[record.id] = nil
                agentSeals[record.id] = nil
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

extension FileIdentity {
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
                allowed = AppRemoval.allows(url, owner: owner, home: home, directory: isDirectory)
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

private extension TrashService {
    func debugDestination(_ url: URL) -> Bool {
        let folder = url.deletingLastPathComponent()
        let tools = folder.deletingLastPathComponent()
        let project = tools.deletingLastPathComponent()
        guard Self.isSafeLocation(url), folder.lastPathComponent == "flutter_build",
              tools.lastPathComponent == ".dart_tool",
              url.lastPathComponent.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
              Self.matchesPersonalPath(project, home: home),
              let manifest = FileIdentity(url: project.appendingPathComponent("pubspec.yaml")),
              !manifest.isDirectory, manifest.links == 1 else { return false }
        return true
    }

    static func groupContents(_ url: URL) throws -> [String: FileIdentity] {
        var result: [String: FileIdentity] = [:]
        let directory = try openDirectory(url)
        defer { close(directory) }
        for part in ["", "App.framework"] {
            let root = part.isEmpty ? url : url.appendingPathComponent(part, isDirectory: true)
            let fd = try openDirectory(root)
            defer { close(fd) }
            for name in try FileManager.default.contentsOfDirectory(atPath: root.path) {
                let relative = part.isEmpty ? name : part + "/" + name
                var stats = stat()
                guard DeveloperWorkspace.debugEntries.contains(relative),
                      fstatat(fd, name, &stats, AT_SYMLINK_NOFOLLOW) == 0,
                      let node = FileIdentity(stats),
                      node.isDirectory == (relative == "App.framework"),
                      node.isDirectory || node.links == 1 else { throw TrashError.stale }
                result[relative] = node
            }
        }
        guard result.count == DeveloperWorkspace.debugEntries.count else { throw TrashError.stale }
        return result
    }

    func trashFolder(for url: URL) -> URL {
        if url.path.hasPrefix("/Volumes/"), url.pathComponents.count >= 4 {
            return URL(fileURLWithPath: "/Volumes/\(url.pathComponents[2])/.Trashes/\(geteuid())", isDirectory: true)
        }
        return home.appendingPathComponent(".Trash", isDirectory: true)
    }

    func reconcileRestoration(_ entry: TrashRecord) {
        var record = entry
        record.pendingRestore = nil
        if isInTrash(record.trashed, original: record.original), debugDestination(record.original),
           let saved = record.contents, let present = FileIdentity(url: record.original),
           record.identity.matchesMovedItem(present), (try? Self.groupContents(record.original)) == saved {
            record.restored = true
        }
        do { try save(record) } catch { unresolvedMoves += 1 }
    }

    func reconcile(_ record: TrashRecord) {
        guard record.kind == .developer, record.batchID != nil, debugDestination(record.original),
              let saved = record.contents else { unresolvedMoves += 1; return }
        if let original = FileIdentity(url: record.original), original.sameNode(record.identity) {
            // Nothing left the workspace before termination.
            let path = historyFolder.appendingPathComponent(record.id.uuidString + ".json")
            try? FileManager.default.removeItem(at: path)
            return
        }
        let bin = trashFolder(for: record.original)
        guard let directory = try? Self.openDirectory(bin) else { unresolvedMoves += 1; return }
        defer { close(directory) }
        let urls = (try? FileManager.default.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil)) ?? []
        for url in urls {
            guard let identity = FileIdentity(url: url), record.identity.matchesMovedItem(identity),
                  (try? Self.groupContents(url)) == saved else { continue }
            let recovered = TrashRecord(id: record.id, original: record.original, trashed: url, date: record.date,
                                        bytes: record.bytes, restored: false, identity: identity, parent: record.parent,
                                        kind: .developer, ownerBundleID: nil, batchID: record.batchID, contents: saved)
            do { try save(recovered) } catch { unresolvedMoves += 1 }
            return
        }
        unresolvedMoves += 1
    }
}
