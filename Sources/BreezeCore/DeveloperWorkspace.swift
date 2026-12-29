import Foundation
import Darwin

/// A scan is a read-only estimate. Only an opaque group from that scan can be revalidated.
public struct DeveloperReport: Sendable {
    public let root: URL
    public let projects: [DeveloperProject]
    public let warnings: [String]
    public let complete: Bool
    public let activityWarning: String?
    public let totals: [String: Int64]
}

public struct DeveloperProject: Sendable, Identifiable {
    public var id: String { url.path }
    public var name: String { url.lastPathComponent }
    public let url: URL
    public let modified: Date
    public let totals: [String: Int64]
    public var bytes: Int64 { totals.values.reduce(0, +) }
    public let groupCount: Int
    public var matchedCount: Int { matches.count }
    public let warning: String?
    fileprivate let matches: [DeveloperGroup]
    fileprivate let asOf: Date

    /// Only 14 and 30 are actionable. Seven is a comparison, never a removal policy.
    public func groups(days: Int) -> [DeveloperGroup] {
        guard warning == nil, [7, 14, 30].contains(days),
              asOf.timeIntervalSince(modified) >= Double(days) * 86_400 else { return [] }
        return Array(matches.dropLast(2))
    }
}

public struct DeveloperGroup: Hashable, Sendable, Identifiable {
    public var id: String { url.path }
    public var url: URL { candidate.url }
    public var root: URL { snapshot.root }
    public var project: URL { snapshot.project }
    public var bytes: Int64 { candidate.bytes }
    public let modified: Date
    public let candidate: Candidate
    fileprivate let snapshot: ProjectSnapshot
    fileprivate let entries: [String: FileIdentity]
    var scannedChildren: [String: FileIdentity] { entries.filter { !$0.key.isEmpty } }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.snapshot.id == rhs.snapshot.id && lhs.candidate == rhs.candidate
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(snapshot.id)
        hasher.combine(candidate)
    }
}

public enum DeveloperWorkspace {
    /// Reject unsuitable selections before persisting a general exclusion.
    public static func accepts(root: URL, excluding: [URL] = []) -> Bool {
        WorkspaceReader(root: root, excluding: excluding, progress: { _ in }).selectedNode() != nil
    }

    /// An audited Flutter iOS Debug layout. Any additional file, alternative SDK layout,
    /// release/profile build or embedded dSYM keeps the whole folder out of the move path.
    static let debugEntries: Set<String> = [
        ".filecache", "App.framework", "App.framework/App",
        "IssueLaunchRootViewControllerAccess.stamp", "app.dill", "dart_build.d",
        "dart_build.stamp", "dart_build_result.json", "debug_ios_bundle_flutter_assets.stamp",
        "debug_ios_lldb_init.stamp", "debug_unpack_ios.stamp", "debug_universal_framework.stamp",
        "flutter_assets.d", "gen_dart_plugin_registrant.stamp", "gen_l10n_inputs_and_outputs.json",
        "gen_localizations.d", "gen_localizations.stamp", "install_code_assets.d",
        "install_code_assets.stamp", "kernel_snapshot_program.d", "kernel_snapshot_program.stamp",
        "native_assets.json", "outputs.json"
    ]

    public static func scan(root: URL, excluding: [URL] = [],
                            progress: @escaping @Sendable (String) -> Void = { _ in }) async -> DeveloperReport {
        var reader = WorkspaceReader(root: root, excluding: excluding, progress: progress)
        return reader.scan()
    }

    public static func validate(_ group: DeveloperGroup, days: Int, excluding: [URL] = [],
                                moved: Set<String> = []) throws {
        try validate(group, days: days, excluding: excluding, moved: moved, activity: WorkspaceActivity.requireIdle)
    }

    public static func validateRestoredGroup(at url: URL) throws {
        try validateRestoredGroup(at: url, activity: WorkspaceActivity.requireIdle)
    }

    static func validateRestoredGroup(at url: URL, activity: (URL) throws -> Void) throws {
        try Task.checkCancellation()
        let device = try directoryNode(url).device
        let first = try DebugFolder.read(url, device: device)
        try activity(url)
        guard try DebugFolder.read(url, device: device).entries == first.entries else { throw WorkspaceIssue.changed }
    }

    static func validate(_ group: DeveloperGroup, days: Int, excluding: [URL] = [],
                         moved: Set<String> = [], activity: (URL) throws -> Void) throws {
        try Task.checkCancellation()
        let snap = group.snapshot
        let parent = group.url.deletingLastPathComponent()
        guard days == 30 || days == 14, snap.allowed.contains(group.id), !moved.contains(group.id),
              snap.asOf.timeIntervalSince(snap.latest) >= Double(days) * 86_400,
              Date().timeIntervalSince(snap.latest) >= Double(days) * 86_400,
              !Exclusions(excluding).intersects(group.url.path),
              try directoryNode(group.root) == snap.rootNode,
              try directoryNode(parent) == snap.cacheNode else { throw WorkspaceIssue.changed }

        let earlier = moved.intersection(snap.allowed)
        guard try projectKeys(group.project) == snap.keys,
              try GitState.read(group.project) == snap.git else { throw WorkspaceIssue.changed }
        let names = try FileManager.default.contentsOfDirectory(atPath: parent.path)
        let removed = earlier.map { ($0 as NSString).lastPathComponent }
        guard Set(names) == snap.children.subtracting(removed),
              !earlier.isEmpty || FileIdentity(url: parent) == snap.cacheIdentity else { throw WorkspaceIssue.changed }

        // Recheck retained groups and unrelated build output, even between moves.
        // Only subtract identities already committed in this snapshot's batch.
        let sources = try sourceActivity(group.project, device: snap.rootNode.device, excluded: Exclusions(excluding))
        guard sources == snap.sources else { throw WorkspaceIssue.changed }
        var reader = WorkspaceReader(root: group.root, excluding: excluding, progress: { _ in })
        reader.device = snap.rootNode.device
        let live = try reader.flutterActivity(group.project)
        var expected = snap.activity
        for path in earlier {
            guard let prior = snap.contributions[path] else { throw WorkspaceIssue.changed }
            expected.count -= prior.count
            expected.changes ^= prior.changes
        }
        guard live.count == expected.count, live.changes == expected.changes,
              live.newest <= expected.newest else { throw WorkspaceIssue.changed }
        try snap.git?.ensureUntracked(group.url)
        try activity(group.url)
        try Task.checkCancellation()
        guard try directoryNode(parent) == snap.cacheNode,
              try projectKeys(group.project) == snap.keys,
              try GitState.read(group.project) == snap.git,
              try DebugFolder.read(group.url, device: snap.rootNode.device).entries == group.entries else {
            throw WorkspaceIssue.changed
        }
    }
}

enum WorkspaceIssue: String, LocalizedError {
    case changed = "工程、分支、排除范围或缓存内容已改变，请重新扫描。"
    case incomplete = "部分内容不可读取，或存在排除项、占位文件或跨卷路径，已保护此项目。"
    case unsupported = "请选择本地开发目录，避开系统目录、云盘、链接和应用包。"
    case git = "Git 状态无法核实、工作树受保护或存在跟踪文件，已跳过。"
    case active = "检测到编译、文件占用或写入活动，请结束相关任务后再试。"
    case unknown = "无法核实本机编译与文件占用状态，已保留缓存。"
    var errorDescription: String? { rawValue }
}

private struct Node: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    init(_ st: stat) { device = st.st_dev; inode = st.st_ino }
}

private struct Exclusions {
    let paths: Set<String>
    init(_ excluded: [URL]) {
        paths = Set(excluded.flatMap { [$0, $0.standardizedFileURL, $0.resolvingSymlinksInPath()] }
            .map { $0.path.precomposedStringWithCanonicalMapping.lowercased() })
    }
    func intersects(_ path: String, descendants: Bool = true) -> Bool {
        guard !paths.isEmpty else { return false }
        let key = path.precomposedStringWithCanonicalMapping.lowercased()
        return paths.contains { $0 == "/" || key == $0 || key.hasPrefix($0 + "/") ||
            (descendants && $0.hasPrefix(key + "/")) }
    }
}

private let cachePath = ".dart_tool/flutter_build"
private let invalidFlags = UInt32(SF_DATALESS | UF_DATAVAULT)

private func directoryNode(_ url: URL) throws -> Node {
    guard url.isFileURL, url.host?.isEmpty != false, !url.path.utf8.contains(0),
          !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
        throw WorkspaceIssue.unsupported
    }
    let fd = open(url.path, O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_RDONLY)
    guard fd >= 0 else { throw WorkspaceIssue.incomplete }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_flags & invalidFlags == 0 else { throw WorkspaceIssue.incomplete }
    return Node(st)
}

private func inspect(_ url: URL) throws -> stat? {
    var st = stat()
    guard lstat(url.path, &st) == 0 else {
        if errno == ENOENT { return nil }
        throw WorkspaceIssue.incomplete
    }
    guard st.st_flags & invalidFlags == 0 else { throw WorkspaceIssue.incomplete }
    return st
}

private func date(_ st: stat) -> Date {
    Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
}

private func projectKeys(_ project: URL) throws -> [String: FileIdentity] {
    var keys: [String: FileIdentity] = [:]
    for name in ["", "pubspec.yaml", "pubspec.lock", ".dart_tool", "lib", "test", "ios", "android",
                 "build", "macos", "web", "windows", "linux", ".metadata"] {
        let file = name.isEmpty ? project : project.appendingPathComponent(name)
        guard let st = try inspect(file) else { continue }
        guard let key = FileIdentity(url: file),
              name != "pubspec.yaml" || (st.st_mode & S_IFMT == S_IFREG && st.st_nlink == 1) else {
            throw WorkspaceIssue.incomplete
        }
        keys[name] = key
    }
    guard keys["pubspec.yaml"] != nil else { throw WorkspaceIssue.changed }
    return keys
}

private struct DebugFolder {
    let url: URL
    let entries: [String: FileIdentity]
    let bytes: Int64
    let modified: Date
    let activity: Activity

    static func read(_ url: URL, device: dev_t) throws -> Self {
        guard try directoryNode(url).device == device else { throw WorkspaceIssue.incomplete }
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
        guard names.count + 1 == DeveloperWorkspace.debugEntries.count,
              Set(names).union(["App.framework/App"]) == DeveloperWorkspace.debugEntries,
              let initial = FileIdentity(url: url) else { throw WorkspaceIssue.changed }
        var newest = Date.distantPast, bytes: Int64 = 0
        var entries: [String: FileIdentity] = [:]
        var activity = Activity()
        for name in ["", "App.framework"] + DeveloperWorkspace.debugEntries.filter({ $0 != "App.framework" }) {
            let path = name.isEmpty ? url : url.appendingPathComponent(name)
            let dir = name == "" || name == "App.framework"
            guard let st = try inspect(path), st.st_dev == device, st.st_uid == geteuid(),
                  st.st_mode & S_IFMT == (dir ? S_IFDIR : S_IFREG), dir || st.st_nlink == 1,
                  let key = FileIdentity(url: path) else { throw WorkspaceIssue.changed }
            if name == "App.framework" {
                guard try directoryNode(path).device == device,
                      try FileManager.default.contentsOfDirectory(atPath: path.path) == ["App"] else {
                    throw WorkspaceIssue.changed
                }
            }
            newest = max(newest, date(st))
            entries[name] = key
            activity.add(st)
            bytes += Int64(st.st_blocks) * 512
        }
        guard entries[""] == initial, initial == FileIdentity(url: url), bytes > 0 else { throw WorkspaceIssue.changed }
        return Self(url: url, entries: entries, bytes: bytes, modified: newest, activity: activity)
    }
}

private struct ProjectSnapshot: Sendable {
    let id = UUID()
    let root: URL
    let rootNode: Node
    let project: URL
    let cacheNode: Node
    let cacheIdentity: FileIdentity
    let keys: [String: FileIdentity]
    let git: GitState?
    let children: Set<String>
    let allowed: Set<String>
    let contributions: [String: Activity]
    let sources: Activity
    let activity: Activity
    let asOf: Date
    let latest: Date
}


private struct Activity: Equatable, Sendable {
    var newest = Date.distantPast
    var count = 0
    var changes = 0

    /// Session-only, order-independent signal for unrelated project writes.
    /// Actual move authorization compares each of the 24 complete FileIdentity values.
    mutating func add(_ st: stat) {
        newest = max(newest, date(st))
        count += 1
        var hash = Hasher()
        hash.combine(st.st_ino)
        hash.combine(st.st_size)
        hash.combine(st.st_ctimespec.tv_sec)
        hash.combine(st.st_ctimespec.tv_nsec)
        changes ^= hash.finalize()
    }
}

/// Physical FTS traversal includes dotfiles without resolving links or fetching cloud data.
private func walk(_ url: URL, device: dev_t, excluded: Exclusions,
                  visit: (stat, UnsafePointer<CChar>, Bool) -> Void) throws {
    guard !excluded.intersects(url.path), try directoryNode(url).device == device,
          let path = strdup(url.path) else { throw WorkspaceIssue.incomplete }
    defer { free(path) }
    let args: [UnsafeMutablePointer<CChar>?] = [path, nil]
    guard let stream = fts_open(args, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
        throw WorkspaceIssue.incomplete
    }
    defer { fts_close(stream) }
    while !Task.isCancelled {
        errno = 0
        guard let record = fts_read(stream) else {
            if errno != 0 { throw WorkspaceIssue.incomplete }
            return
        }
        let entry = record.pointee
        switch Int32(entry.fts_info) {
        case FTS_F, FTS_D:
            let st = entry.fts_statp.pointee
            guard st.st_dev == device, st.st_flags & invalidFlags == 0 else { throw WorkspaceIssue.incomplete }
            visit(st, entry.fts_path, entry.fts_info == FTS_D)
        case FTS_ERR, FTS_DNR, FTS_NS, FTS_DC:
            throw WorkspaceIssue.incomplete
        default: continue
        }
    }
    throw CancellationError()
}

private func sourceActivity(_ project: URL, device: dev_t, excluded: Exclusions) throws -> Activity {
    var result = Activity()
    for name in ["", "pubspec.yaml", "pubspec.lock", "ios", "android", "lib", "test"] {
        let url = name.isEmpty ? project : project.appendingPathComponent(name)
        guard !excluded.intersects(url.path, descendants: false) else { throw WorkspaceIssue.incomplete }
        guard let st = try inspect(url) else { continue }
        guard st.st_dev == device, st.st_mode & S_IFMT != S_IFLNK else { throw WorkspaceIssue.incomplete }
        if name == "lib" || name == "test" {
            try walk(url, device: device, excluded: excluded) { info, path, dir in
                if dir || String(cString: path).hasSuffix(".dart") { result.add(info) }
            }
        } else {
            result.add(st)
        }
    }
    return result
}

private struct WorkspaceReader {
    let root: URL
    let excluded: Exclusions
    let progress: @Sendable (String) -> Void
    var device: dev_t = 0
    let asOf = Date()
    var projects: [DeveloperProject] = []
    var visited = 0
    var partial = 0
    var unreadable = 0
    var skipped = 0
    var shared: Set<ino_t> = []
    var rootNode: Node?
    var activityWarning: String?
    var nextActivityCheck = Date.distantPast

    init(root: URL, excluding: [URL], progress: @escaping @Sendable (String) -> Void) {
        self.root = root
        self.excluded = Exclusions(excluding)
        self.progress = progress
    }

    private static let artifacts: Set<String> = [
        ".dart_tool", ".build", "build", "node_modules", "Pods", ".gradle", ".next", "target", ".venv"
    ]
    private static let ignored: Set<String> = [
        "DerivedData", "dist", "venv", "vendor", "archives", "out", "Library", "Carthage", "SourcePackages"
    ]
    private static let packages = [
        ".app", ".xcarchive", ".xcodeproj", ".xcworkspace", ".framework", ".bundle",
        ".photoslibrary", ".sparsebundle", ".dsym", ".backupbundle", ".playgroundbook"
    ]

    func selectedNode() -> Node? {
        let path = root.path
        guard path.hasPrefix("/"), !["/", "/Volumes", "/Users", "/private", "/private/var",
                                       FileManager.default.homeDirectoryForCurrentUser.path].contains(path),
              !["/Applications", "/System", "/Library", "/usr", "/bin", "/sbin", "/opt", "/cores"].contains(where: {
                  path == $0 || path.hasPrefix($0 + "/")
              }),
              !root.pathComponents.contains(where: { part in
                  part.hasPrefix(".") || part == "Library" || Self.artifacts.contains(part) ||
                      Self.packages.contains(where: part.lowercased().hasSuffix)
              }),
              !excluded.intersects(path, descendants: false),
              let node = try? directoryNode(root),
              (try? root.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { return nil }
        return node
    }

    mutating func scan() -> DeveloperReport {
        guard let node = selectedNode() else {
            return DeveloperReport(root: root, projects: [], warnings: [WorkspaceIssue.unsupported.rawValue], complete: false,
                                   activityWarning: nil, totals: [:])
        }
        device = node.device
        rootNode = node
        checkBuild()
        discover(root, depth: 0)
        checkBuild()
        var warnings = [String]()
        guard !Task.isCancelled, (try? directoryNode(root)) == node else {
            return DeveloperReport(root: root, projects: [],
                warnings: [Task.isCancelled ? "扫描已取消，未保留部分结果。" : WorkspaceIssue.changed.rawValue], complete: false,
                activityWarning: nil, totals: [:])
        }
        if skipped > 0 { warnings.append("已跳过 \(skipped) 个排除项、链接或跨卷位置。") }
        if unreadable > 0 { warnings.append("有 \(unreadable) 个位置无权读取或已变更。") }
        if partial > 0 { warnings.append("有 \(partial) 个项目无法完整核实，已保护这些项目。") }
        var totals = [String: Int64]()
        projects.sort { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        for project in projects { totals.merge(project.totals, uniquingKeysWith: +) }
        return DeveloperReport(root: root, projects: projects, warnings: warnings,
                               complete: unreadable == 0 && partial == 0,
                               activityWarning: activityWarning, totals: totals)
    }

    mutating func checkBuild() {
        guard activityWarning == nil, !Task.isCancelled else { return }
        do { _ = try WorkspaceActivity.checkCompilers() }
        catch { activityWarning = error.localizedDescription }
        nextActivityCheck = Date().addingTimeInterval(3)
    }

    mutating func discover(_ directory: URL, depth: Int) {
        guard !Task.isCancelled else { return }
        guard !excluded.intersects(directory.path, descendants: false) else { skipped += 1; return }
        guard let node = try? directoryNode(directory), node.device == device,
              let paths = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            unreadable += 1
            return
        }
        visited += 1
        if Date() >= nextActivityCheck { checkBuild() }
        if visited % 250 == 0 { progress("已检查 \(visited) 个目录") }
        let names = Set(paths)
        let roots = names.intersection(Self.artifacts)
        if !roots.isEmpty {
            let flutter = names.contains("pubspec.yaml") && (roots.contains("build") || roots.contains(".dart_tool"))
            var readOnly = roots.subtracting(["build", ".dart_tool"])
            if !flutter && roots.contains("build") && !names.isDisjoint(with: ["build.gradle", "build.gradle.kts"]) {
                readOnly.insert("build")
            }
            if flutter || !readOnly.isEmpty {
                progress("正在核对 \(directory.lastPathComponent)")
                inventory(directory, flutter: flutter, extra: readOnly)
            }
        }
        guard depth < 4 else { return }
        for name in paths {
            guard !Task.isCancelled else { return }
            guard !name.hasPrefix("."), !Self.artifacts.contains(name), !Self.ignored.contains(name),
                  !Self.packages.contains(where: name.lowercased().hasSuffix) else { continue }
            let child = directory.appendingPathComponent(name, isDirectory: true)
            if excluded.intersects(child.path, descendants: false) { skipped += 1; continue }
            guard let attr = try? inspect(child) else { unreadable += 1; continue }
            guard attr.st_dev == device, attr.st_mode & S_IFMT != S_IFLNK else {
                skipped += 1
                continue
            }
            if attr.st_mode & S_IFMT == S_IFDIR { discover(child, depth: depth + 1) }
        }
    }

    mutating func inventory(_ directory: URL, flutter: Bool, extra: Set<String>) {
        var totals: [String: Int64] = [:]
        var latest = Date.distantPast
        var matches = [DeveloperGroup]()
        var groupCount = 0
        var warning: String?
        do {
            if flutter {
                let anchors = try projectKeys(directory)
                let git = try GitState.read(directory)
                let sources = try sourceActivity(directory, device: device, excluded: excluded)
                let tree = try flutterActivity(directory, totals: &totals)
                latest = max(tree.newest, sources.newest)
                let cache = directory.appendingPathComponent(cachePath, isDirectory: true)
                if try inspect(cache) != nil {
                    let cacheNode = try directoryNode(cache)
                    guard cacheNode.device == device, let original = FileIdentity(url: cache), let rootNode else {
                        throw WorkspaceIssue.incomplete
                    }
                    let children = try FileManager.default.contentsOfDirectory(atPath: cache.path)
                    var verified: [DebugFolder] = []
                    for name in children {
                        try Task.checkCancellation()
                        guard name.utf8.count == 32, name.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { continue }
                        groupCount += 1
                        let dir = cache.appendingPathComponent(name, isDirectory: true)
                        guard !excluded.intersects(dir.path), let group = try? DebugFolder.read(dir, device: device) else { continue }
                        verified.append(group)
                        latest = max(latest, group.modified)
                    }
                    verified.sort { $0.modified == $1.modified ? $0.url.path < $1.url.path : $0.modified < $1.modified }
                    let snap = ProjectSnapshot(root: root, rootNode: rootNode, project: directory, cacheNode: cacheNode,
                        cacheIdentity: original, keys: anchors, git: git, children: Set(children),
                        allowed: Set(verified.dropLast(2).map { $0.url.path }),
                        contributions: Dictionary(uniqueKeysWithValues: verified.map { ($0.url.path, $0.activity) }),
                        sources: sources, activity: tree,
                        asOf: asOf, latest: latest)
                    matches = verified.map { item in
                        let candidate = Candidate(url: item.url, kind: .developer, bytes: item.bytes,
                            detail: "Flutter · iOS 调试缓存 · \(directory.lastPathComponent)",
                            group: directory.path, modified: item.modified)
                        return DeveloperGroup(modified: item.modified, candidate: candidate, snapshot: snap, entries: item.entries)
                    }
                    guard original == FileIdentity(url: cache), try directoryNode(cache) == cacheNode,
                          try GitState.read(directory) == git, try projectKeys(directory) == anchors else {
                        throw WorkspaceIssue.changed
                    }
                }
            }
            for name in extra.sorted() {
                try Task.checkCancellation()
                let path = directory.appendingPathComponent(name, isDirectory: true)
                var size: Int64 = 0
                try walk(path, device: device, excluded: excluded) { st, _, dir in
                    latest = max(latest, date(st))
                    if dir || st.st_nlink == 1 || shared.insert(st.st_ino).inserted { size += Int64(st.st_blocks) * 512 }
                }
                totals[name] = size
            }
        } catch {
            warning = error.localizedDescription
            partial += 1
        }
        if latest == .distantPast { latest = (try? inspect(directory)).map(date) ?? asOf }
        projects.append(DeveloperProject(url: directory, modified: latest, totals: totals, groupCount: groupCount,
                                         warning: warning, matches: matches, asOf: asOf))
    }

    mutating func flutterActivity(_ project: URL) throws -> Activity {
        var ignored: [String: Int64] = [:]
        return try flutterActivity(project, totals: &ignored)
    }

    mutating func flutterActivity(_ project: URL, totals: inout [String: Int64]) throws -> Activity {
        var snapshot = Activity()
        let container = project.appendingPathComponent(cachePath).path
        let prefix = container + "/"
        for name in [".dart_tool", "build"] {
            let path = project.appendingPathComponent(name, isDirectory: true)
            guard try inspect(path) != nil else { continue }
            try walk(path, device: device, excluded: excluded) { st, cPath, dir in
                // Renaming a group to Trash updates the container. Its identity
                // and child names are checked independently on every move.
                let entry = name == ".dart_tool" ? String(cString: cPath) : ""
                if !dir || entry != container { snapshot.add(st) }
                if !dir && st.st_nlink > 1 && !shared.insert(st.st_ino).inserted { return }
                let key = entry.hasPrefix(prefix) ? cachePath : name
                totals[key, default: 0] += Int64(st.st_blocks) * 512
            }
        }
        return snapshot
    }
}

