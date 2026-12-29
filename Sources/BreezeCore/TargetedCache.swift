import AppKit
import Darwin
import Foundation

public enum TargetedCacheKind: String, CaseIterable, Sendable {
    case creative = "创作缓存"
    case development = "开发缓存"
}

public struct TargetedCacheItem: Identifiable, Sendable {
    public let candidate: Candidate
    public var id: String { candidate.id }
    public var url: URL { candidate.url }
    public var bytes: Int64 { candidate.bytes }
    public var detail: String { candidate.detail }
    public var title: String { rule.title }
    public var kind: TargetedCacheKind { rule.kind }
    public let modified: Date

    fileprivate let rule: CacheRule
    fileprivate let parent: FileIdentity
    fileprivate let days: Int
}

public struct TargetedCachePlan: Identifiable, Sendable {
    public let id = UUID()
    public let items: [TargetedCacheItem]
    public let protected: [String: Int]
    public let warnings: [String]
    public let days: Int
    public let mediaFolder: URL?
    fileprivate init(_ reader: TargetedReader, mediaFolder: URL?) {
        items = reader.items.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        protected = reader.protected
        warnings = reader.warnings
        days = reader.days
        self.mediaFolder = mediaFolder
    }
}

/// Only the rules below can create a move capability. Neither a path from a
/// user picker nor a serialized Candidate is sufficient to clean a directory.
public struct TargetedCacheService: Sendable {
    private let home: URL
    private let running: @Sendable () -> Set<String>?
    private let openNodes: @Sendable (dev_t) throws -> Set<ino_t>

    public init() {
        self.home = FileManager.default.homeDirectoryForCurrentUser
        self.running = {
            let live = NSWorkspace.shared.runningApplications
            guard !live.isEmpty else { return nil }
            return try? Self.includingTools(Set(live.compactMap { $0.isTerminated ? nil : $0.bundleIdentifier }))
        }
        self.openNodes = { try WorkspaceActivity.openNodes(on: $0) }
    }

    init(home: URL, running: @escaping @Sendable () -> Set<String>? = { [] },
         openNodes: @escaping @Sendable (dev_t) throws -> Set<ino_t> = { _ in [] }) {
        self.home = home
        self.running = running
        self.openNodes = openNodes
    }

    /// Match process names without reading command lines, paths or environments.
    /// A Gradle daemon must not suppress an unrelated creative cache.
    static func includingTools(_ apps: Set<String>) throws -> Set<String> {
        var names = apps
        var processes = [pid_t](repeating: 0, count: 16384)
        let bytes = processes.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), geteuid(), $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0, bytes < processes.count * MemoryLayout<pid_t>.stride,
              processes.contains(getpid()) else { throw WorkspaceIssue.unknown }
        var buffer = [CChar](repeating: 0, count: 256)
        for pid in processes.prefix(Int(bytes) / MemoryLayout<pid_t>.stride) where pid > 0 {
            try Task.checkCancellation()
            let name: String
            if buffer.withUnsafeMutableBytes({ proc_name(pid, $0.baseAddress, UInt32($0.count)) }) > 0 {
                name = String(cString: buffer)
            } else {
                // A finished child can remain in the PID list until its parent
                // reaps it. kill(pid, 0) can still succeed for such a zombie.
                var info = proc_bsdinfo()
                let size = Int32(MemoryLayout<proc_bsdinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
                    if errno == ESRCH || (kill(pid, 0) == -1 && errno == ESRCH) { continue }
                    throw WorkspaceIssue.unknown
                }
                if info.pbi_status == UInt32(SZOMB) { continue }
                name = withUnsafeBytes(of: &info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                guard !name.isEmpty else { throw WorkspaceIssue.unknown }
            }
            switch name.lowercased() {
            case "brew", "homebrew", "ruby": names.insert("org.homebrew")
            case "java", "gradle", "gradlew", "gradleworkermai": names.insert("org.gradle")
            case "simulator", "simctl", "launchd_sim", "xcodebuild": names.insert("com.apple.iphonesimulator")
            case "aerender", "after effects", "adobe media enc": names.insert("com.adobe.AfterEffects")
            default: break
            }
        }
        return names
    }

    public func scan(excluding: [URL], days: Int = 7, mediaFolder: URL? = nil,
                     progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> TargetedCachePlan {
        try Task.checkCancellation()
        guard [7, 14, 30, 90].contains(days) else { throw TargetedIssue.period }
        if let mediaFolder, !CacheRule.permitsCustom(mediaFolder, home: home) { throw TargetedIssue.location }
        let device = try Self.device(home)
        progress("正在检查应用和文件占用")
        guard let apps = running() else { try Task.checkCancellation(); throw WorkspaceIssue.unknown }
        let reader = TargetedReader(home: home, device: device, days: days, excluding: excluding,
                                    apps: apps, opened: try openNodes(device))
        var lastTitle = ""
        for rule in CacheRule.catalog(custom: mediaFolder, home: home) {
            try Task.checkCancellation()
            if rule.title != lastTitle {
                lastTitle = rule.title
                progress("正在核对 " + lastTitle)
            }
            reader.scan(rule)
        }
        try Task.checkCancellation()
        return TargetedCachePlan(reader, mediaFolder: mediaFolder)
    }

    static func revalidate(_ item: TargetedCacheItem, home: URL, excluding: [URL],
                           running: Set<String>, openNodes: Set<ino_t>) throws {
        try Task.checkCancellation()
        let reader = TargetedReader(home: home, device: try device(home), days: item.days,
                                    excluding: excluding, apps: running, opened: openNodes)
        guard let identity = item.candidate.identity, item.url.path.hasPrefix(home.path + "/"),
              item.rule.matches(item.url, isDirectory: identity.isDirectory, home: home)
        else { throw TargetedIssue.changed }
        let parent = item.url.deletingLastPathComponent()
        let parentID = try reader.validatePath(parent)
        guard parentID.sameNode(item.parent) else { throw TargetedIssue.changed }
        let current = try reader.inspect(item.url, rule: item.rule, parent: parentID)
        guard current.candidate == item.candidate else { throw TargetedIssue.changed }
    }

    /// Used for restoration only. The journal must separately match the original
    /// parent and trashed inode, and must never replace a newly created item.
    static func supportsRestore(_ url: URL, home: URL, owner: String?, isDirectory: Bool) -> Bool {
        restoreRule(url, home: home, owner: owner, isDirectory: isDirectory) != nil
    }

    private static func restoreRule(_ url: URL, home: URL, owner: String?, isDirectory: Bool) -> CacheRule? {
        guard let owner, CacheRule.validPath(url, home: home) else { return nil }
        let folder = url.deletingLastPathComponent()
        let custom = CacheRule.permitsCustom(folder, home: home) ? folder : nil
        return CacheRule.catalog(custom: custom, home: home).first {
            $0.owner == owner && $0.matches(url, isDirectory: isDirectory, home: home)
        }
    }

    static func checkRestoration(from source: URL, to url: URL, owner: String?, home: URL,
                                 bytes: Int64, running: Set<String>, opened: Set<ino_t>) throws {
        guard let node = FileIdentity(url: source), let parent = FileIdentity(url: source.deletingLastPathComponent()),
              let rule = restoreRule(url, home: home, owner: owner, isDirectory: node.isDirectory)
        else { throw TargetedIssue.changed }
        let reader = TargetedReader(home: home, device: try device(home), days: 7, excluding: [],
                                    apps: running, opened: opened)
        let checked = try reader.inspect(source, rule: rule, parent: parent)
        guard checked.bytes == bytes else { throw TargetedIssue.changed }
    }

    private static func device(_ home: URL) throws -> dev_t {
        guard geteuid() != 0, home.isFileURL, home.host?.isEmpty != false, home.path != "/" else {
            throw TargetedIssue.location
        }
        let fd = open(home.path, O_RDONLY | O_NOFOLLOW_ANY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw TargetedIssue.location }
        defer { close(fd) }
        var st = stat(), volume = statfs()
        guard fstat(fd, &st) == 0, st.st_uid == geteuid(), fstatfs(fd, &volume) == 0,
              volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw TargetedIssue.location }
        return st.st_dev
    }
}

private enum TargetedIssue: String, LocalizedError {
    case period = "请使用 7、14、30 或 90 天的保留期。"
    case location = "请选择个人目录下本地的 Adobe「Media Cache Files」文件夹，避开云盘、工程、链接和应用包。"
    case excluded = "排除或保护范围"
    case active = "应用或相关工具仍在运行"
    case open = "缓存或目录正在使用"
    case recent = "保留期内有更新"
    case changed = "缓存已改变或无法核实，请重新扫描。"
    case unsupported = "混合内容、链接或无法确认的项目"
    case empty = "空缓存"
    var errorDescription: String? { rawValue }
}

private final class TargetedReader {
    let home: URL
    let device: dev_t
    let days: Int
    let cutoff: TimeInterval
    let excluded: Set<String>
    let apps: Set<String>
    let opened: Set<ino_t>
    var items: [TargetedCacheItem] = []
    var protected: [String: Int] = [:]
    var warnings: [String] = []
    private var seen = Set<ino_t>()
    private var budget = CacheManifest.maxEntries

    init(home: URL, device: dev_t, days: Int, excluding: [URL], apps: Set<String>, opened: Set<ino_t>) {
        self.home = home
        self.device = device
        self.days = days
        cutoff = Date().timeIntervalSince1970 - Double(days) * 86400
        self.apps = apps
        self.opened = opened
        excluded = Set(excluding.flatMap { [$0, $0.standardizedFileURL, $0.resolvingSymlinksInPath()] }
            .map { Self.key($0) })
    }

    private static func key(_ url: URL) -> String {
        url.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    private func isExcluded(_ url: URL, whole: Bool) -> Bool {
        let path = Self.key(url)
        return excluded.contains { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") ||
            (whole && $0.hasPrefix(path + "/")) }
    }

    private func keep(_ error: Error) {
        if !Task.isCancelled { protected[error.localizedDescription, default: 0] += 1 }
    }

    private func folder(_ url: URL) throws -> FileIdentity? {
        try Task.checkCancellation()
        guard !isExcluded(url, whole: false) else { throw TargetedIssue.excluded }
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            if errno == ENOENT { return nil }
            throw TargetedIssue.unsupported
        }
        guard st.st_uid == geteuid(), st.st_dev == device, st.st_flags & CacheManifest.unsupported == 0,
              let identity = FileIdentity(st), identity.isDirectory else { throw TargetedIssue.unsupported }
        let fd = open(url.path, O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw TargetedIssue.unsupported }
        defer { close(fd) }
        guard fstat(fd, &st) == 0, FileIdentity(st) == identity else { throw TargetedIssue.changed }
        return identity
    }

    /// Check each ancestor independently, stopping at the first absent folder
    /// rather than following links or dereferencing a cloud placeholder.
    private func path(_ url: URL) throws -> FileIdentity? {
        guard CacheRule.validPath(url, home: home) else { throw TargetedIssue.location }
        var current = home
        var last: FileIdentity?
        for part in url.pathComponents.dropFirst(home.pathComponents.count) {
            current.appendPathComponent(part, isDirectory: true)
            guard let id = try folder(current) else { return nil }
            guard !DeveloperProtection.isProjectDirectory(current) else { throw TargetedIssue.unsupported }
            last = id
        }
        return last
    }

    func validatePath(_ url: URL) throws -> FileIdentity {
        guard let result = try path(url) else { throw TargetedIssue.changed }
        return result
    }

    func scan(_ rule: CacheRule) {
        let base = home.appendingPathComponent(rule.base, isDirectory: true)
        do {
            guard let parent = try path(base) else {
                if rule.custom { warnings.append("无法访问所选媒体缓存目录。") }
                return
            }
            guard !rule.running(in: apps) else {
                protected[rule.title + " · " + TargetedIssue.active.rawValue, default: 0] += 1
                return
            }
            try walk(base, rule: rule, parent: parent, depth: 0)
        } catch {
            if rule.custom { warnings.append("所选目录已跳过，可能处于排除范围、项目或不可访问的位置。") }
            keep(error)
        }
    }

    private func walk(_ base: URL, rule: CacheRule, parent: FileIdentity, depth: Int) throws {
        try Task.checkCancellation()
        let names = try FileManager.default.contentsOfDirectory(atPath: base.path)
        guard FileIdentity(url: base) == parent else { throw TargetedIssue.changed }
        if names.contains(where: { DeveloperProtection.projectMarker($0.lowercased()) }) {
            throw TargetedIssue.unsupported
        }
        for name in names {
            try Task.checkCancellation()
            if budget <= 0 {
                if warnings.isEmpty || warnings.last != "缓存条目过多，仅显示已核对的部分。" {
                    warnings.append("缓存条目过多，仅显示已核对的部分。")
                }
                return
            }
            budget -= 1
            guard CacheRule.safeName(name) else { continue }
            do {
                if rule.acceptsLeaf(name, depth: depth, parent: base.lastPathComponent) {
                    let url = base.appendingPathComponent(name, isDirectory: rule.directory)
                    let item = try inspect(url, rule: rule, parent: parent)
                    if let id = item.candidate.identity, seen.insert(id.inode).inserted { items.append(item) }
                } else if rule.descend(name, depth: depth) {
                    let next = base.appendingPathComponent(name, isDirectory: true)
                    if let node = try folder(next) { try walk(next, rule: rule, parent: node, depth: depth + 1) }
                }
            } catch { keep(error) }
        }
    }

    func inspect(_ url: URL, rule: CacheRule, parent: FileIdentity) throws -> TargetedCacheItem {
        try Task.checkCancellation()
        guard !isExcluded(url, whole: true) else { throw TargetedIssue.excluded }
        guard !rule.running(in: apps) else { throw TargetedIssue.active }
        guard !opened.contains(parent.inode) else { throw TargetedIssue.open }
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_uid == geteuid(), st.st_dev == device,
              st.st_flags & CacheManifest.unsupported == 0, let identity = FileIdentity(st),
              rule.directory == identity.isDirectory, identity.isDirectory || identity.links == 1
        else { throw TargetedIssue.unsupported }
        guard !opened.contains(identity.inode) else { throw TargetedIssue.open }
        guard Self.time(st) <= cutoff else { throw TargetedIssue.recent }
        var bytes = Int64(st.st_blocks) * 512
        var modified = Date(timeIntervalSince1970: Self.time(st))
        var stamp: Int?
        if identity.isDirectory {
            var reason = TargetedIssue.unsupported
            var payload = false
            let measured = DeveloperProtection.inventory(url, device: device, readOnly: false,
                accepting: { [self] name, depth, info in
                    guard budget > 0, info.st_uid == geteuid(), info.st_flags & CacheManifest.unsupported == 0
                    else { return false }
                    budget -= 1
                    guard !opened.contains(info.st_ino) else { reason = .open; return false }
                    guard Self.time(info) <= cutoff else { reason = .recent; return false }
                    return rule.acceptsChild(name, level: depth, folder: info.st_mode & S_IFMT == S_IFDIR,
                                             payload: &payload)
                })
            guard let measured, !measured.mustKeep else { throw reason }
            guard payload else { throw TargetedIssue.empty }
            bytes = measured.bytes
            modified = measured.modified
            stamp = measured.stamp
        }
        guard bytes > 0 else { throw TargetedIssue.empty }
        var candidate = Candidate(url: url, kind: rule.kind == .creative ? .cache : .developer, bytes: bytes,
                                  detail: rule.caption, modified: modified, ownerBundleID: rule.owner)
        guard candidate.identity == identity, let current = FileIdentity(url: url.deletingLastPathComponent()),
              current.sameNode(parent) else { throw TargetedIssue.changed }
        candidate.inventoryStamp = stamp
        return TargetedCacheItem(candidate: candidate, modified: modified, rule: rule, parent: parent, days: days)
    }

    private static func time(_ st: stat) -> TimeInterval {
        Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
    }
}
