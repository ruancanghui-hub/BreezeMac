import Foundation
import Darwin

public enum BuildCacheKind: String, CaseIterable, Sendable {
    case flutterDebug = "Flutter 调试编译缓存"
    case flutterKernel = "Flutter 增量与测试缓存"
    case flutterIOS = "Flutter iOS Debug 构建"
    case modules = "Xcode 预编译模块"
    case intermediates = "Xcode 编译中间文件"
    case index = "Xcode 索引"
    case dart = "Dart 分析缓存"
}

struct BuildCacheLocations: Sendable, Equatable {
    let workspace: URL?
    let derived: URL
    let dart: URL
}

struct BuildCacheTarget: Hashable, Sendable {
    let url: URL
    let kind: BuildCacheKind
    let project: URL?
}

public struct BuildCacheItem: Identifiable, Sendable {
    public var id: String { url.path }
    public var url: URL { target.url }
    public var kind: BuildCacheKind { target.kind }
    public var project: URL? { target.project }
    public var bytes: Int64 { tree.bytes }
    fileprivate let target: BuildCacheTarget
    fileprivate let tree: BuildCacheTree
    fileprivate let parent: FileIdentity
    fileprivate let projectNode: FileIdentity?
    fileprivate let git: GitState?
}

public struct BuildCachePlan: Identifiable, Sendable {
    public let id = UUID()
    public let scanned: Date
    public let items: [BuildCacheItem]
    public let protected: [String: Int]
    public let busyProjects: [URL: Int64]
    /// When activity blocks cleaning, retain only sizes by project or shared
    /// location. These estimates never carry the capability to remove a file.
    public let readOnlyUsage: [URL: Int64]?
    public let warnings: [String]
    public let available: Int64?
    public var workspace: URL? { locations.workspace }
    fileprivate let locations: BuildCacheLocations
    fileprivate let excluded: Set<String>
}

public struct BuildCacheResult: Sendable {
    public struct Entry: Sendable {
        public let url: URL
        public let kind: BuildCacheKind
        public let bytes: Int64
        public let issue: String?
    }
    public let before: Int64?
    public let after: Int64?
    public let entries: [Entry]
    public let stopped: Bool
    public var removed: [Entry] { entries.filter { $0.issue == nil } }
    public var bytes: Int64 { removed.reduce(0) { $0 + $1.bytes } }
    public let record: URL?
}

/// A preview is an in-memory capability. User-provided paths, saved reports and
/// new entries discovered after confirmation can never become removal requests.
public struct BuildCacheService: Sendable {
    private let home: URL
    private let activity: @Sendable (dev_t) throws -> Set<ino_t>
    private let live: Bool

    public init() {
        home = FileManager.default.homeDirectoryForCurrentUser
        activity = { try BuildCacheActivity.snapshot(on: $0) }
        live = true
    }

    // Isolated homes are only available to BreezeCore's test target and preview harness.
    init(home: URL, activity: @escaping @Sendable (dev_t) throws -> Set<ino_t>) {
        self.home = home
        self.activity = activity
        live = false
    }

    private func locations(_ workspace: URL?) -> BuildCacheLocations {
        BuildCacheLocations(workspace: workspace,
                            derived: home.appendingPathComponent("Library/Developer/Xcode/DerivedData", isDirectory: true),
                            dart: home.appendingPathComponent(".dartServer/.analysis-driver", isDirectory: true))
    }

    private func exclusions(_ paths: [URL]) -> Set<String> {
        Set(paths.flatMap { [$0, $0.standardizedFileURL, $0.resolvingSymlinksInPath()] }
            .map { $0.path.lowercased().precomposedStringWithCanonicalMapping })
    }

    private func checkWorkspace(_ root: URL?, _ excluded: [URL]) throws {
        guard let root else { return }
        guard root.path.hasPrefix(home.path + "/"), (!live || TrashService.supportsDeveloperProject(root)),
              DeveloperWorkspace.accepts(root: root, excluding: excluded) else { throw WorkspaceIssue.unsupported }
    }

    public func scan(workspace: URL?, excluding excluded: [URL],
                     progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> BuildCachePlan {
        let scope = locations(workspace), asOf = Date()
        try checkWorkspace(workspace, excluded)
        guard let device = FileIdentity(url: home)?.device else { throw WorkspaceIssue.incomplete }
        let blocked = exclusions(excluded)
        var items: [BuildCacheItem] = [], warnings: [String] = []
        var protected: [String: Int] = [:], seen = Set<String>()
        var busyProjects: [URL: Int64] = [:]
        var openNodes = Set<ino_t>()
        var readOnlyUsage: [URL: Int64]?
        progress("正在核对编译进程与打开的文件")
        do { openNodes = try activity(device) }
        catch {
            try Task.checkCancellation()
            warnings.append(error.localizedDescription)
            readOnlyUsage = [:]
        }
        try BuildCacheDiscovery.discover(locations: scope, excluded: excluded, progress: progress, warning: {
            if !warnings.contains($0) { warnings.append($0) }
        }, found: { target in
            guard !Task.isCancelled, seen.insert(target.url.path).inserted else { return }
            let path = target.url.path.lowercased().precomposedStringWithCanonicalMapping
            if blocked.contains(where: { $0 == "/" || path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }) {
                protected["排除或保护范围", default: 0] += 1
                return
            }
            do {
                let project = target.project.flatMap { FileIdentity(url: $0) }
                guard let parent = FileIdentity(url: target.url.deletingLastPathComponent()),
                      parent.device == device, target.project == nil || project?.device == device else {
                    throw WorkspaceIssue.changed
                }
                if let url = target.project, let project, openNodes.contains(project.inode) {
                    // Read-only estimate for an occupied project, never a selectable item.
                    let bytes = try BuildCacheTree.read(target, asOf: asOf, openNodes: openNodes).bytes
                    busyProjects[url, default: 0] += bytes
                    throw WorkspaceIssue.active
                }
                guard !openNodes.contains(parent.inode) else { throw WorkspaceIssue.active }
                let git = try target.project.flatMap { try GitState.read($0) }
                guard target.project == nil || git != nil else { throw WorkspaceIssue.git }
                let tree = try BuildCacheTree.read(target, asOf: asOf, openNodes: openNodes)
                guard tree.bytes > 0 else { return }
                if readOnlyUsage != nil {
                    readOnlyUsage?[target.project ?? target.url, default: 0] += tree.bytes
                    protected["仅统计占用，清理已暂停", default: 0] += 1
                    return
                }
                items.append(BuildCacheItem(target: target, tree: tree, parent: parent, projectNode: project, git: git))
            } catch {
                protected[error.localizedDescription, default: 0] += 1
            }
        })
        try Task.checkCancellation()
        items.sort { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        return BuildCachePlan(scanned: asOf, items: items, protected: protected, busyProjects: busyProjects,
                              readOnlyUsage: readOnlyUsage, warnings: warnings, available: DeveloperCapacity.available(home),
                              locations: scope, excluded: blocked)
    }

    public func release(_ plan: BuildCachePlan, selected: Set<String>, excluding excluded: [URL],
                        progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> BuildCacheResult {
        try Task.checkCancellation()
        let scope = locations(plan.workspace)
        guard geteuid() != 0, plan.readOnlyUsage == nil, scope == plan.locations, exclusions(excluded) == plan.excluded,
              let device = FileIdentity(url: home)?.device, !selected.isEmpty,
              selected.isSubset(of: Set(plan.items.map(\.id))) else { throw WorkspaceIssue.changed }
        try checkWorkspace(plan.workspace, excluded)
        // Xcode recognizes UniDB only while its DataStore sibling still exists.
        let batch = plan.items.filter { selected.contains($0.id) }.sorted {
            $0.kind == .index && $0.url.lastPathComponent == "UniDB"
                && !($1.kind == .index && $1.url.lastPathComponent == "UniDB")
        }
        let before = DeveloperCapacity.available(home)
        var entries: [BuildCacheResult.Entry] = []
        var opened = Set<ino_t>()
        var shared: Set<BuildCacheTarget>?
        var projects: [URL: Set<BuildCacheTarget>] = [:]
        var refresh = Date.distantPast
        var halted: String?
        func validate(_ item: BuildCacheItem) throws {
            try Task.checkCancellation()
            if Date() >= refresh {
                do { opened = try activity(device) }
                catch { halted = error.localizedDescription; throw error }
                projects.removeAll()
                shared = nil
                refresh = Date().addingTimeInterval(2)
            }
            guard let parent = FileIdentity(url: item.url.deletingLastPathComponent()),
                  item.parent.sameNode(parent) else { throw WorkspaceIssue.changed }
            if opened.contains(parent.inode) || item.tree.overlaps(opened) { throw WorkspaceIssue.active }
            if let project = item.project {
                guard let node = FileIdentity(url: project), item.projectNode?.sameNode(node) == true
                else { throw WorkspaceIssue.changed }
                guard !opened.contains(node.inode) else { throw WorkspaceIssue.active }
                guard try GitState.read(project) == item.git else { throw WorkspaceIssue.git }
                if projects[project] == nil { projects[project] = try BuildCacheDiscovery.targets(for: project) }
                guard projects[project]?.contains(item.target) == true else { throw WorkspaceIssue.git }
            } else {
                if shared == nil { shared = try BuildCacheDiscovery.sharedTargets(locations: scope) }
                guard shared?.contains(item.target) == true else { throw WorkspaceIssue.changed }
            }
        }
        for (i, item) in batch.enumerated() {
            var issue: String?
            if Task.isCancelled { issue = "已停止，未处理" }
            else if let halted { issue = halted }
            else {
                if i % 10 == 0 || i == batch.count - 1 || item.bytes > 1_000_000_000 {
                    progress("正在复核 \(i + 1) / \(batch.count) 项")
                }
                do {
                    try validate(item)
                    try item.tree.remove(item.target, asOf: plan.scanned, openNodes: opened) {
                        try validate(item)
                    }
                } catch is CancellationError { issue = "已停止，未处理" }
                catch { issue = error.localizedDescription }
            }
            entries.append(.init(url: item.url, kind: item.kind, bytes: item.bytes, issue: issue))
        }
        let after = DeveloperCapacity.available(home)
        return BuildCacheResult(before: before, after: after, entries: entries, stopped: Task.isCancelled,
                                record: try? writeRecord(entries, before: before, after: after))
    }

    private func writeRecord(_ entries: [BuildCacheResult.Entry], before: Int64?, after: Int64?) throws -> URL {
        let logs = home.appendingPathComponent("Library/Logs", isDirectory: true)
        let parent = open(logs.path, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_RDONLY)
        guard parent >= 0 else { throw WorkspaceIssue.incomplete }
        defer { close(parent) }
        let name = "BreezeMac-Build-" + UUID().uuidString + ".tsv"
        let fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw WorkspaceIssue.incomplete }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var lines = ["状态\t分类\t估算字节\t路径\t原因"]
        for entry in entries {
            let values = [entry.issue == nil ? "已删除" : "未完成", entry.kind.rawValue,
                          String(entry.bytes), entry.url.path, entry.issue ?? ""]
            lines.append(values.map { $0.components(separatedBy: .controlCharacters).joined(separator: " ") }.joined(separator: "\t"))
        }
        if let before, let after { lines.append("可用空间变化\t字节\t\(after - before)") }
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try handle.close()
        return logs.appendingPathComponent(name)
    }
}
