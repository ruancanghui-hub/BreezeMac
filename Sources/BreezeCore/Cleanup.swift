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
        logs()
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

    private mutating func logs() {
        for root in children("Library/Logs") {
            guard !Task.isCancelled else { return }
            if root.lastPathComponent.caseInsensitiveCompare("CoreSimulator") == .orderedSame {
                add(root, .log, "模拟器日志 · 请在开发者深度清理中查看写入趋势", locked: true)
                continue
            }
            var info = stat()
            guard lstat(root.path, &info) == 0 else { continue }
            let folder = info.st_mode & S_IFMT == S_IFDIR
            let entries = folder ? children("Library/Logs/" + root.lastPathComponent) : [root]
            for log in entries {
                guard !Task.isCancelled else { return }
                var current = stat()
                guard lstat(log.path, &current) == 0, current.st_mode & S_IFMT == S_IFREG else { continue }
                let individual = Self.isLog(log)
                let recent = !DeveloperProtection.logIsOld(current)
                let keep = recent || (folder && !individual)
                let detail = keep ? "近期日志或未知格式 · 已保护" : "单条日志，排查故障时建议保留"
                add(log, .log, detail, locked: keep, recommendIfOld: individual)
            }
        }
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
            if DeveloperProtection.readOnlyCache(name) {
                let dev = tools.contains(name) || ["pnpm", "npm", "node-gyp"].contains(name)
                add(url, dev ? .developer : .cache,
                    dev ? "共享工具缓存 · 通过对应开发工具管理" : "可能含用户数据或迁移副本 · 仅查看", locked: true)
            } else if name == "Google" || name == "BraveSoftware" {
                for child in children("Library/Caches/" + name) {
                    if let owner = browsers[name + "/" + child.lastPathComponent] {
                        appCache(child, kind: .browser, owner: owner)
                    }
                }
            } else if let browser = browsers[name] ?? browsers.values.first(where: { $0 == name }) {
                appCache(url, kind: .browser, owner: browser)
            } else if tools.contains(name) {
                add(url, .developer, "开发工具下载缓存，后续可能需要重新下载")
            } else {
                let isID = name.range(of: #"^[A-Za-z][A-Za-z0-9-]*(?:\.[A-Za-z0-9-]+){2,}$"#, options: .regularExpression) != nil
                let bundle = isID ? name : nil
                appCache(url, kind: .cache, owner: bundle)
            }
        }
    }

    /// Some profiles keep a database or edit history next to the actual cache.
    /// If we cannot safely isolate the whole unit, only offer named cache leaves.
    private mutating func appCache(_ url: URL, kind: Kind, owner: String?) {
        let skippedBefore = skipped
        let detail = kind == .browser ? "浏览器缓存，不涉及密码与书签" : "应用缓存，建议先退出对应应用"
        add(url, kind, detail, owner: owner,
            recommendIfOld: kind == .cache && owner != nil && owner?.hasPrefix("com.apple.") == false)
        guard skipped > skippedBefore, let owner, !Task.isCancelled,
              !DeveloperProtection.isProtectedPath(url) else { return }
        let root = String(url.path.dropFirst(home.path.count + 1))
        guard let base = directory(root), !DeveloperProtection.isProjectDirectory(base) else { return }
        var locations = [root]
        if kind == .browser {
            let profiles = children(root).filter {
                $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ")
            }
            locations += profiles.map { root + "/" + $0.lastPathComponent }
        }
        for location in locations {
            guard !Task.isCancelled, let profile = directory(location),
                  !DeveloperProtection.isProjectDirectory(profile) else { continue }
            for name in ["Cache", "Code Cache", "GPUCache", "fsCachedData", "NetworkCache"] {
                guard let leaf = directory(location + "/" + name) else { continue }
                add(leaf, kind, url.lastPathComponent + " · 独立缓存，保留其余数据", owner: owner)
            }
        }
    }

    private mutating func developer() {
        let derived = "Library/Developer/Xcode/DerivedData"
        for project in children(derived) {
            guard !Task.isCancelled else { return }
            let name = project.lastPathComponent
            guard !name.lowercased().hasSuffix(".noindex") else { continue }
            let root = derived + "/" + name
            // Always split, including older layouts without SourcePackages.
            // A modern Build folder contains both intermediates and deliverables.
            var parts = ["Index.noindex", "Logs"]
            if directory(root + "/Build/Intermediates.noindex") != nil {
                parts.append("Build/Intermediates.noindex")
            } else if directory(root + "/Build/Products") == nil {
                parts.append("Build")
            }
            for part in parts {
                guard let url = directory(root + "/" + part) else { continue }
                add(url, .developer, "Xcode · " + name + " · " + part + "，移除后可能需要重建",
                    owner: "com.apple.dt.Xcode")
            }
        }
        for component in ["DocumentationCache", "iOS DeviceSupport", "watchOS DeviceSupport", "tvOS DeviceSupport"] {
            for url in children("Library/Developer/Xcode/" + component) {
                guard !Task.isCancelled else { return }
                add(url, .developer, "Xcode " + component + "，建议保留在用版本", owner: "com.apple.dt.Xcode", locked: true)
            }
        }
        if let npm = directory(".npm/_cacache") {
            add(npm, .developer, "npm 共享下载缓存 · 请通过 npm 管理", locked: true)
        }
        for shared in [".pub-cache", "Library/pnpm/store"] {
            if let root = directory(shared) {
                add(root, .developer, "共享依赖 · 保留离线构建能力", locked: true)
            }
        }
        for root in [".gradle/caches", ".cache/pip", ".cache/uv", ".cache/go-build", ".cargo/registry/cache"] {
            for url in children(root) where url.pathExtension != "lock" {
                guard !Task.isCancelled else { return }
                add(url, .developer, root + " · 由开发工具管理，保留离线依赖", locked: true)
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
        let guarded = locked || kind == .ai || DeveloperProtection.isProtectedPath(url)
        guard let result = DeveloperProtection.inventory(url, device: initial.st_dev, readOnly: guarded, visit: {
            report.visited += 1
            if report.visited % 25_000 == 0 { progress("正在统计 · \(report.visited) 项") }
        }) else { skipped += 1; return }
        var current = stat()
        guard !Task.isCancelled, result.bytes > 0, lstat(url.path, &current) == 0,
              current.st_dev == initial.st_dev, current.st_ino == initial.st_ino else { return }
        let recentBuild = DeveloperProtection.isBuildSegment(url) && result.modified >= stale
        let keep = result.mustKeep || recentBuild
        let old = recommendIfOld && !keep && result.modified < stale
            && (kind != .log || current.st_mode & S_IFMT == S_IFREG)
            && (kind != .cache || current.st_mode & S_IFMT == S_IFDIR)
        let caption = recentBuild ? detail + " · 近 30 天有更新，已保护"
            : (result.mustKeep && !locked ? detail + " · 仅查看" : detail)
        var candidate = Candidate(url: url, kind: kind, bytes: result.bytes, detail: caption,
                                  suggested: old, locked: keep, modified: result.modified, ownerBundleID: owner)
        candidate.inventoryStamp = result.stamp
        report.items.append(candidate)
    }
}
