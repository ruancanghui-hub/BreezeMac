import Darwin
import Foundation

public struct SafeCacheReport: Sendable {
    public let items: [Candidate]
    public let skipped: [String]
    public let visited: Int
}

/// Separate from the manually reviewed cleanup suggestions. A recognizable
/// owner, a specific cache location AND its on-disk format must all agree.
public enum SafeCache {
    public static let minimumDays = 3

    public static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            excluding: [URL] = [], running: Set<String>, now: Date = Date(),
                            progress: @escaping @Sendable (String) -> Void = { _ in }) async -> SafeCacheReport {
        Reader(home: home, excluding: excluding, running: running, now: now, progress: progress).run()
    }

    /// Replay discovery on this one branch. Neither the old suggestion flag nor
    /// a path presented by a caller is sufficient to authorize an operation.
    static func revalidate(_ candidate: Candidate, home: URL, excluding: [URL],
                           running: Set<String>, now: Date) -> Bool {
        guard !Task.isCancelled, candidate.inventoryStamp != nil, candidate.identity != nil,
              candidate.url.isFileURL, !candidate.locked, candidate.keeper == nil else { return false }
        let reader = Reader(home: home, excluding: excluding, running: running, now: now, progress: { _ in })
        let fresh = reader.run(only: candidate.url.path)
        return fresh.items.count == 1 && fresh.items.first == candidate
    }

    static func isRunning(_ owner: String, in running: Set<String>) -> Bool {
        let key = owner.lowercased()
        return running.contains {
            let id = $0.lowercased()
            return id == key || id.hasPrefix(key + ".") || id.hasPrefix(key + "-")
                || key.hasPrefix(id + ".") || (key == "org.mozilla.firefox" && id.hasPrefix("org.mozilla.plugincontainer"))
        }
    }
}

private extension SafeCache {
    enum Reason: String, CaseIterable {
        case running = "应用或后台助手仍在运行"
        case recent = "近 3 天有更新"
        case busy = "文件仍在使用"
        case excluded = "位于排除范围"
        case uncertain = "无法确认格式、权限或文件状态"
    }

    enum Format: String {
        case chromium = "网页资源"
        case code = "脚本编译缓存"
        case gpu = "图形着色缓存"
        case firefox = "网页内容"
        case network = "网络响应缓存"

        /// The only allowed child directories are index-dir and entries,
        /// each with one exact second-level file schema.
        func accepts(_ name: String, level: Int, folder: Bool) -> Bool {
            if level == 0 { return folder }
            if folder {
                guard level == 1 else { return false }
                switch self {
                case .firefox: return name == "entries"
                case .network: return false
                default: return name == "index-dir"
                }
            }
            guard level <= 2 else { return false }
            if self == .network { return level == 1 && name.utf8.count == 36 && UUID(uuidString: name) != nil }
            if level == 2 {
                if self == .firefox { return name.utf8.count == 40 && name.utf8.allSatisfy(Self.hex) }
                return name == "the-real-index"
            }
            if name == "index" { return true }
            if self == .firefox { return false }
            let bytes = name.utf8
            if bytes.count == 18 {
                return bytes.prefix(16).allSatisfy(Self.hex)
                    && (name.hasSuffix("_0") || name.hasSuffix("_1") || name.hasSuffix("_s"))
            }
            return ["data_0", "data_1", "data_2", "data_3"].contains(name)
                || (bytes.count == 8 && name.hasPrefix("f_") && bytes.suffix(6).allSatisfy(Self.hex))
        }

        private static func hex(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
        }
    }

    final class Reader {
        let home: URL
        let exclusions: Set<String>
        let running: Set<String>
        let cutoff: TimeInterval
        let progress: @Sendable (String) -> Void
        var device: dev_t = 0
        var target: String?
        var visited = 0
        var kept = [Reason: Int]()
        var items = [Candidate]()
        lazy var openNodes = try? WorkspaceActivity.openNodes(on: device)

        init(home: URL, excluding: [URL], running: Set<String>, now: Date,
             progress: @escaping @Sendable (String) -> Void) {
            // Keep the physical prefix. Foundation can shorten /private/var to
            // the symlink /var, which O_NOFOLLOW_ANY rightly rejects.
            self.home = home
            self.exclusions = Set(excluding.flatMap { url in
                [url, url.standardizedFileURL, url.resolvingSymlinksInPath()].map { $0.path.lowercased() }
            })
            self.running = running
            self.cutoff = now.timeIntervalSince1970 - Double(minimumDays) * 86_400
            self.progress = progress
        }

        func run(only target: String? = nil) -> SafeCacheReport {
            self.target = target
            var info = stat(), volume = statfs()
            if !Task.isCancelled, home.isFileURL, home.host?.isEmpty != false, home.path != "/",
               !home.pathComponents.contains(where: { $0 == "." || $0 == ".." }),
               lstat(home.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
               statfs(home.path, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 {
                device = info.st_dev
                progress("正在核对可重建的缓存")
                if let library = folder(home, "Library"), let root = folder(library, "Caches") {
                    browsers(root)
                    applications(root)
                }
            } else { kept[.uncertain, default: 0] += 1 }
            let skipped = Reason.allCases.compactMap { reason in
                kept[reason].map { "\(reason.rawValue) · 已保留 \($0) 处" }
            }
            if Task.isCancelled { return SafeCacheReport(items: [], skipped: ["已停止扫描"], visited: visited) }
            items.sort { $0.bytes == $1.bytes ? $0.url.path < $1.url.path : $0.bytes > $1.bytes }
            return SafeCacheReport(items: items, skipped: skipped, visited: visited)
        }

        func browsers(_ root: URL) {
            let chromium = [
                "Google/Chrome": "com.google.Chrome", "Google/Chrome Canary": "com.google.Chrome.canary",
                "BraveSoftware/Brave-Browser": "com.brave.Browser", "Microsoft Edge": "com.microsoft.edgemac",
                "Vivaldi": "com.vivaldi.Vivaldi", "Arc": "company.thebrowser.Browser",
                "com.operasoftware.Opera": "com.operasoftware.Opera"
            ]
            for (path, owner) in chromium {
                guard !Task.isCancelled else { return }
                let browser = path.split(separator: "/").reduce(Optional(root)) { parent, part in
                    parent.flatMap { folder($0, String(part)) }
                }
                guard let browser, idle(owner) else { continue }
                if path == "com.operasoftware.Opera" { chromiumLeaves(browser, owner, .browser) }
                for name in names(browser) where name == "Default" || matches(name, #"^Profile [0-9]+$"#) {
                    guard let profile = folder(browser, name) else { continue }
                    chromiumLeaves(profile, owner, .browser)
                }
            }
            let owner = "org.mozilla.firefox"
            if let firefox = folder(root, "Firefox"), idle(owner), let profiles = folder(firefox, "Profiles") {
                for name in names(profiles) where matches(name, #"^[A-Za-z0-9]{8}\.default(?:-release)?$"#) {
                    if let profile = folder(profiles, name) { inspect(profile, "cache2", owner, .browser, .firefox) }
                }
            }
        }

        func chromiumLeaves(_ base: URL, _ owner: String, _ kind: Kind) {
            if let cache = folder(base, "Cache") { inspect(cache, "Cache_Data", owner, kind, .chromium) }
            if let cache = folder(base, "Code Cache") {
                for name in ["js", "wasm"] { inspect(cache, name, owner, kind, .code) }
            }
            for name in ["GPUCache", "GrShaderCache", "DawnCache"] { inspect(base, name, owner, kind, .gpu) }
        }

        func applications(_ root: URL) {
            let electron = ["com.microsoft.VSCode", "com.figma.Desktop", "com.postmanlabs.mac",
                            "com.tinyspeck.slackmacgap", "com.hnc.Discord", "notion.id"]
            for name in names(root) {
                guard !Task.isCancelled else { return }
                let key = name.lowercased()
                guard !DeveloperProtection.readOnlyCache(name),
                      !["com.apple.", "com.tencent.", "com.jetbrains."].contains(where: key.hasPrefix),
                      electron.contains(name) || matches(name, #"^[A-Za-z][A-Za-z0-9-]*(?:\.[A-Za-z0-9-]+){2,}$"#),
                      let app = folder(root, name, projectCheck: false) else { continue }
                let index = networkIndex(app)
                guard index != nil || electron.contains(name), idle(name) else { continue }
                guard !DeveloperProtection.isProjectDirectory(app) else { kept[.uncertain, default: 0] += 1; continue }
                if let index { inspect(app, "fsCachedData", name, .cache, .network, index: index) }
                if electron.contains(name) { chromiumLeaves(app, name, .cache) }
            }
        }

        /// A UUID name alone is insufficient. Verify the adjacent URL cache
        /// index and any journals without reading their contents or moving them.
        func networkIndex(_ app: URL) -> Set<ino_t>? {
            var nodes = Set<ino_t>()
            for suffix in ["", "-wal", "-shm", "-journal"] {
                var db = stat()
                if lstat(app.appendingPathComponent("Cache.db" + suffix).path, &db) != 0 {
                    if errno == ENOENT && !suffix.isEmpty { continue }
                    return nil
                }
                guard db.st_dev == device, db.st_uid == geteuid(), db.st_mode & S_IFMT == S_IFREG,
                      db.st_nlink == 1, db.st_flags & CacheManifest.unsupported == 0 else { return nil }
                nodes.insert(db.st_ino)
            }
            return nodes
        }

        func matches(_ name: String, _ pattern: String) -> Bool {
            name.range(of: pattern, options: .regularExpression).map { $0 == name.startIndex..<name.endIndex } ?? false
        }

        func names(_ base: URL) -> [String] {
            if let target { return target.dropFirst(base.path.count + 1).split(separator: "/").prefix(1).map(String.init) }
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: base.path) else {
                kept[.uncertain, default: 0] += 1
                return []
            }
            return entries
        }

        func idle(_ owner: String) -> Bool {
            guard !isRunning(owner, in: running) else { kept[.running, default: 0] += 1; return false }
            return true
        }

        /// Check each parent before looking at children. An exclusion inside
        /// one unit protects that entire unit, without hiding its siblings.
        func folder(_ parent: URL, _ name: String, leaf: Bool = false, projectCheck: Bool = true) -> URL? {
            guard !Task.isCancelled, name != ".", name != "..", !name.contains("/") else { return nil }
            let url = parent.appendingPathComponent(name, isDirectory: true)
            if let target, target != url.path && (leaf || !target.hasPrefix(url.path + "/")) { return nil }
            let path = url.path.lowercased()
            guard !exclusions.contains(where: {
                $0 == "/" || path == $0 || path.hasPrefix($0 + "/") || (leaf && $0.hasPrefix(path + "/"))
            }) else { kept[.excluded, default: 0] += 1; return nil }
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno != ENOENT { kept[.uncertain, default: 0] += 1 }
                return nil
            }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_dev == device, info.st_uid == geteuid(),
                  info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0,
                  !DeveloperProtection.isProtectedPath(url) else { kept[.uncertain, default: 0] += 1; return nil }
            let fd = open(url.path, O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY)
            guard fd >= 0 else { kept[.uncertain, default: 0] += 1; return nil }
            defer { close(fd) }
            if projectCheck && !leaf && DeveloperProtection.isProjectDirectory(url) {
                kept[.uncertain, default: 0] += 1
                return nil
            }
            return url
        }

        func inspect(_ parent: URL, _ name: String, _ owner: String, _ kind: Kind, _ format: Format, index: Set<ino_t> = []) {
            guard let url = folder(parent, name, leaf: true) else { return }
            guard let before = FileIdentity(url: url), let openNodes else {
                kept[.uncertain, default: 0] += 1
                return
            }
            guard index.isDisjoint(with: openNodes) else { kept[.busy, default: 0] += 1; return }
            var reason = Reason.uncertain
            var payload = false
            var budget = CacheManifest.maxEntries
            let result = DeveloperProtection.inventory(url, device: device, readOnly: false, accepting: { [cutoff] name, level, info in
                if level > 0 { budget -= 1 }
                guard budget >= 0, info.st_uid == geteuid(), info.st_flags & CacheManifest.unsupported == 0 else { return false }
                guard !openNodes.contains(info.st_ino) else { reason = .busy; return false }
                guard Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) * 1e-9 <= cutoff
                    else { reason = .recent; return false }
                let directory = info.st_mode & S_IFMT == S_IFDIR
                guard format.accepts(name, level: level, folder: directory) else { return false }
                if !directory && name != "index" && name != "the-real-index" { payload = true }
                return true
            }, visit: {
                visited += 1
                if visited % 10_000 == 0 { progress("正在核对缓存 · \(visited) 项") }
            })
            guard let result, !result.mustKeep else { kept[reason, default: 0] += 1; return }
            guard result.bytes > 0, payload else { return }
            var item = Candidate(url: url, kind: kind, bytes: result.bytes,
                                 detail: "\(owner) · \(format.rawValue) · 至少 \(minimumDays) 天未更新",
                                 suggested: true, modified: result.modified, ownerBundleID: owner)
            guard item.identity == before else { kept[.uncertain, default: 0] += 1; return }
            item.inventoryStamp = result.stamp
            items.append(item)
        }
    }
}
