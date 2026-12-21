import Foundation
import Darwin

/// Read-only inventory. Each result is one unit that can be reviewed in Finder.
/// No files are opened for content and no shell tools or admin rights are used.
public enum CleanupScanner {
    public static func scan(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        includeProtected: Bool = false,
        excluding: [URL] = [],
        progress: @escaping @Sendable (String) -> Void = { _ in }
    ) async -> ScanReport {
        var scan = CleanupInventory(home: home, excluding: excluding, progress: progress)
        return scan.run(includeProtected: includeProtected)
    }
}

private struct CleanupInventory {
    let home: URL
    let exclusions: Set<String>
    let progress: @Sendable (String) -> Void
    let stale = Date().addingTimeInterval(-30 * 86_400)
    var report = ScanReport()
    var skipped = 0

    init(home: URL, excluding: [URL], progress: @escaping @Sendable (String) -> Void) {
        self.home = home.standardizedFileURL.resolvingSymlinksInPath()
        self.progress = progress
        self.exclusions = Set(excluding.flatMap { url in
            [url.standardizedFileURL.path.lowercased(), url.resolvingSymlinksInPath().path.lowercased()]
        })
    }

    mutating func run(includeProtected: Bool) -> ScanReport {
        guard !Task.isCancelled, home.isFileURL, home.path != "/" else { return report }
        progress("检查应用与浏览器缓存")
        caches(includeProtected: includeProtected)
        guard !Task.isCancelled else { return report }
        progress("检查日志与诊断报告")
        for url in children("Library/Logs") {
            guard !Task.isCancelled else { return report }
            if ["DiagnosticReports", "CrashReporter"].contains(url.lastPathComponent) {
                for log in children("Library/Logs/" + url.lastPathComponent) {
                    guard !Task.isCancelled else { return report }
                    add(log, .log, "崩溃与诊断报告", recommendIfOld: Self.isLog(log))
                }
            } else {
                add(url, .log, "应用日志，排查故障时建议保留", recommendIfOld: Self.isLog(url))
            }
        }
        guard !Task.isCancelled else { return report }
        progress("检查开发工具与构建缓存")
        developer()
        guard !Task.isCancelled else { return report }
        progress("检查本地模型与下载缓存")
        models()
        if includeProtected && !Task.isCancelled {
            progress("检查邮件下载副本与废纸篓")
            // Only Mail Downloads. Never scan the message store or its Attachments.
            for root in ["Library/Mail Downloads", "Library/Containers/com.apple.mail/Data/Library/Mail Downloads"] {
                for url in children(root) {
                    guard !Task.isCancelled else { return report }
                    add(url, .attachment, "邮件附件下载副本，请先保存编辑过的内容", owner: "com.apple.mail")
                }
            }
            if let bin = directory(".Trash") {
                add(bin, .trash, "只统计本机用户废纸篓，请在访达中核对", locked: true)
            }
        }
        if skipped > 0 { report.warnings.append("已跳过 \(skipped) 个无法完整读取或受保护的项目。") }
        report.items.sort { $0.bytes == $1.bytes ? $0.url.path < $1.url.path : $0.bytes > $1.bytes }
        return report
    }

    private static func isLog(_ url: URL) -> Bool {
        ["log", "ips", "crash", "diag", "hang", "spin", "panic"].contains(url.pathExtension.lowercased())
    }

    private mutating func caches(includeProtected: Bool) {
        let browsers = [
            "Google/Chrome": "com.google.Chrome", "Google/Chrome Canary": "com.google.Chrome.canary",
            "BraveSoftware/Brave-Browser": "com.brave.Browser", "Microsoft Edge": "com.microsoft.edgemac",
            "Firefox": "org.mozilla.firefox", "Vivaldi": "com.vivaldi.Vivaldi",
            "Arc": "company.thebrowser.Browser", "com.apple.Safari": "com.apple.Safari",
            "com.operasoftware.Opera": "com.operasoftware.Opera"
        ]
        let tools: Set<String> = ["org.swift.swiftpm", "CocoaPods", "Homebrew", "pip", "go-build", "Yarn", "SwiftPM"]
        let protected = ["com.apple.Safari", "com.apple.mail", "com.apple.MobileSMS", "com.apple.Messages",
                         "com.apple.CloudKit", "com.apple.CloudDocs", "com.apple.Photos"]
        for url in children("Library/Caches") {
            guard !Task.isCancelled else { return }
            let name = url.lastPathComponent
            if !includeProtected && protected.contains(where: name.hasPrefix) { continue }
            // These caches can contain local edit history or recovery data.
            if ["JetBrains", "CloudKit", "com.apple.bird", "com.apple.CloudDocs"].contains(name) { continue }
            if name == "Google" || name == "BraveSoftware" {
                for child in children("Library/Caches/" + name) {
                    if let owner = browsers[name + "/" + child.lastPathComponent] {
                        add(child, .browser, "浏览器缓存，不涉及密码与书签", owner: owner)
                    }
                }
            } else if let browser = browsers[name] ?? browsers.values.first(where: { $0 == name }) {
                add(url, .browser, "浏览器缓存，不涉及密码与书签", owner: browser)
            } else if tools.contains(name) {
                add(url, .developer, "开发工具下载缓存，后续可能需要重新下载")
            } else {
                let isID = name.range(of: #"^[A-Za-z][A-Za-z0-9-]*(?:\.[A-Za-z0-9-]+){2,}$"#, options: .regularExpression) != nil
                let bundle = isID ? name : nil
                add(url, .cache, "应用缓存，建议先退出对应应用", owner: bundle,
                    recommendIfOld: bundle != nil && !name.hasPrefix("com.apple."))
            }
        }
    }

    private mutating func developer() {
        let derived = "Library/Developer/Xcode/DerivedData"
        for project in children(derived) {
            guard !Task.isCancelled else { return }
            let root = derived + "/" + project.lastPathComponent
            if directory(root + "/SourcePackages") != nil {
                // A package checkout may include unpublished source changes.
                for part in ["Build", "Index.noindex", "Logs", "ModuleCache.noindex"] {
                    if let url = directory(root + "/" + part) {
                        add(url, .developer, "Xcode 构建缓存 · " + project.lastPathComponent, owner: "com.apple.dt.Xcode")
                    }
                }
            } else {
                add(project, .developer, "Xcode 构建与索引缓存，首次重建需时", owner: "com.apple.dt.Xcode")
            }
        }
        for component in ["DocumentationCache", "iOS DeviceSupport", "watchOS DeviceSupport", "tvOS DeviceSupport"] {
            for url in children("Library/Developer/Xcode/" + component) {
                guard !Task.isCancelled else { return }
                add(url, .developer, "Xcode " + component + "，建议保留在用版本", owner: "com.apple.dt.Xcode")
            }
        }
        if let npm = directory(".npm/_cacache") {
            add(npm, .developer, "npm 下载缓存，后续可能需要联网")
        }
        for root in [".gradle/caches", ".cache/pip", ".cache/uv", ".cache/go-build", ".cargo/registry/cache"] {
            for url in children(root) where url.pathExtension != "lock" {
                guard !Task.isCancelled else { return }
                add(url, .developer, root + "，请先停止构建任务")
            }
        }
    }

    private mutating func models() {
        for url in children(".cache/huggingface/hub") where url.lastPathComponent.hasPrefix("models--") {
            guard !Task.isCancelled else { return }
            add(url, .ai, "Hugging Face 模型，移除后需重新下载")
        }
        for root in [".cache/torch/hub/checkpoints", ".cache/whisper"] {
            for url in children(root) {
                guard !Task.isCancelled else { return }
                add(url, .ai, "本地模型，请先确认有可用副本")
            }
        }
        for root in [".lmstudio/models", ".cache/lm-studio/models"] {
            for publisher in children(root) {
                for url in children(root + "/" + publisher.lastPathComponent) {
                    guard !Task.isCancelled else { return }
                    add(url, .ai, "LM Studio 模型，请先确认有可用副本")
                }
            }
        }
        if let ollama = directory(".ollama/models") {
            add(ollama, .ai, "Ollama 模型共享数据块，请通过 Ollama 管理", locked: true)
        }
    }

    /// Excluding any descendant also protects the directory that would move it.
    private func excluded(_ url: URL, asUnit: Bool) -> Bool {
        guard !exclusions.isEmpty else { return false }
        let path = url.path.lowercased()
        return exclusions.contains { skip in
            skip == "/" || path == skip || path.hasPrefix(skip + "/") || (asUnit && skip.hasPrefix(path + "/"))
        }
    }

    private mutating func directory(_ relative: String) -> URL? {
        var url = home
        for component in relative.split(separator: "/") {
            guard !Task.isCancelled else { return nil }
            url.appendPathComponent(String(component), isDirectory: true)
            guard !excluded(url, asUnit: false) else { return nil }
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if errno != ENOENT && errno != ENOTDIR { skipped += 1 }
                return nil
            }
            guard info.st_mode & S_IFMT == S_IFDIR else { return nil }
            guard info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0 else { skipped += 1; return nil }
        }
        return url
    }

    private mutating func children(_ relative: String) -> [URL] {
        guard let url = directory(relative) else { return [] }
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
            return names.compactMap { name in
                guard !name.hasPrefix(".") else { return nil }
                return url.appendingPathComponent(name, isDirectory: false)
            }
        } catch {
            skipped += 1
            return []
        }
    }

    private mutating func add(_ url: URL, _ kind: Kind, _ detail: String,
                              owner: String? = nil, locked: Bool = false, recommendIfOld: Bool = false) {
        guard !Task.isCancelled, !excluded(url, asUnit: true) else { return }
        var initial = stat()
        guard lstat(url.path, &initial) == 0, [S_IFREG, S_IFDIR].contains(initial.st_mode & S_IFMT),
              initial.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0 else { return }
        guard let result = measure(url, device: initial.st_dev, readOnly: locked) else { skipped += 1; return }
        var current = stat()
        guard !Task.isCancelled, result.bytes > 0, lstat(url.path, &current) == 0,
              current.st_dev == initial.st_dev, current.st_ino == initial.st_ino else { return }
        let old = recommendIfOld && !locked && result.modified < stale
            && (kind != .log || current.st_mode & S_IFMT == S_IFREG)
            && (kind != .cache || current.st_mode & S_IFMT == S_IFDIR)
        report.items.append(Candidate(url: url, kind: kind, bytes: result.bytes, detail: detail,
                                     suggested: old, locked: locked, modified: result.modified, ownerBundleID: owner))
    }

    /// Physical traversal skips symbolic links and never descends into another
    /// volume. APFS clones and snapshots can still reduce the actual gain.
    private mutating func measure(_ url: URL, device: dev_t, readOnly: Bool) -> (bytes: Int64, modified: Date)? {
        guard let path = strdup(url.path) else { return nil }
        defer { free(path) }
        let paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(tree) }
        var bytes: Int64 = 0
        var latest = 0
        var linked = [ino_t: Int]()
        while !Task.isCancelled {
            errno = 0
            guard let entry = fts_read(tree) else {
                guard errno == 0 else { return nil }
                return (bytes, Date(timeIntervalSince1970: TimeInterval(latest)))
            }
            let item = entry.pointee
            switch Int32(item.fts_info) {
            case FTS_D, FTS_F:
                let info = item.fts_statp.pointee
                guard info.st_dev == device, info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0 else { return nil }
                report.visited += 1
                if report.visited % 25_000 == 0 { progress("正在统计 · \(report.visited) 项") }
                latest = max(latest, info.st_mtimespec.tv_sec)
                if item.fts_info == FTS_D {
                    // Even a nominal cache can contain a local repository, a
                    // photo library, or other user-created state. Keep the unit.
                    if !readOnly {
                        let start = Int(item.fts_pathlen) - Int(item.fts_namelen)
                        guard start >= 0 else { return nil }
                        let name = String(cString: item.fts_path.advanced(by: start)).lowercased()
                        if name == ".git" || name == ".hg" || name.hasSuffix(".photoslibrary")
                            || name.hasSuffix(".sparsebundle") || name.hasSuffix(".xcarchive") { return nil }
                    }
                    continue
                }
                // A file with links outside this unit won't be freed by moving this unit.
                if info.st_nlink > 1 {
                    linked[info.st_ino, default: 0] += 1
                    guard linked[info.st_ino] == Int(info.st_nlink) else { continue }
                }
                bytes += Int64(info.st_blocks) * 512
            case FTS_ERR, FTS_DNR, FTS_NS, FTS_DC:
                return nil
            default:
                continue
            }
        }
        return nil
    }
}
