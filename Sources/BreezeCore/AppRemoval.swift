import AppKit
import Darwin
import Foundation

/// The same list drives discovery and the final Trash gate. A display name,
/// vendor prefix or shared group identifier is never evidence of ownership.
public enum AppRemoval {
    public enum Category: String, CaseIterable, Sendable {
        case temporary = "缓存与旧日志"
        case agent = "用户启动项"
        case settings = "偏好与窗口状态"
        case data = "本地数据与登录信息"
    }

    public struct Report: Sendable {
        public let app: Candidate
        public let items: [Candidate]
        public let shared: Bool
        public let protectedLocations: [URL]
        public let active: Bool
    }

    private struct Target {
        let url: URL
        let category: Category
        let detail: String
        let directory: Bool
    }

    static func accepts(_ owner: String) -> Bool {
        let key = owner.lowercased()
        return key != "com.apple" && !key.hasPrefix("com.apple.") && !key.hasPrefix("group.") &&
            key != "app.breezemac.cleaner" && key != Bundle.main.bundleIdentifier?.lowercased() &&
            owner.utf8.count <= 255 && owner.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+\z"#,
                                                    options: .regularExpression) != nil
    }

    private static func targets(_ owner: String, home: URL) -> [Target] {
        let library = home.appendingPathComponent("Library")
        let locations: [(String, String, Category, String)] = [
            ("Caches", "", .temporary, "应用缓存"), ("Logs", "", .temporary, "旧日志"),
            ("Saved Application State", ".savedState", .settings, "窗口状态"),
            ("Preferences", ".plist", .settings, "偏好设置"),
            ("HTTPStorages", "", .data, "网络数据，可能包含账号信息"),
            ("WebKit", "", .data, "网页数据，可能包含登录状态"),
            ("Application Support", "", .data, "应用支持，可能包含文档")
        ]
        return ["", "Containers/\(owner)/Data/Library/"].flatMap { prefix in
            locations.map { folder, suffix, category, text in
                Target(url: library.appendingPathComponent(prefix + folder + "/" + owner + suffix,
                                                             isDirectory: folder != "Preferences"),
                       category: category, detail: (prefix.isEmpty ? "" : "沙盒 · ") + text,
                       directory: folder != "Preferences")
            }
        }
    }

    static func isAgent(_ url: URL, owner: String, home: URL) -> Bool {
        let label = url.deletingPathExtension().lastPathComponent
        return accepts(owner) && accepts(label) && (label == owner || label.hasPrefix(owner + ".")) &&
            url.path == home.path + "/Library/LaunchAgents/" + label + ".plist"
    }

    static func allows(_ url: URL, owner: String, home: URL, directory: Bool) -> Bool {
        guard accepts(owner) else { return false }
        return (!directory && isAgent(url, owner: owner, home: home)) ||
            targets(owner, home: home).contains { $0.url.path == url.path && $0.directory == directory }
    }

    private static func metadata(_ url: URL, directory: Bool) -> stat? {
        let fd = open(url.path, O_CLOEXEC | O_EVTONLY | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0 else { return nil }
        return info
    }

    private static func plist(_ url: URL, max: Int) -> [String: Any]? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0, st.st_size < max,
              st.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0,
              let data = try? file.read(upToCount: max), data.count == st.st_size,
              let result = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              FileIdentity(st) == FileIdentity(url: url) else { return nil }
        return result
    }

    /// A user LaunchAgent must name the app and directly execute a regular
    /// file inside that particular bundle. Never evaluate or launch its command.
    static func agentExecutable(_ url: URL, owner: String, app: URL, home: URL, source: URL? = nil) -> FileIdentity? {
        guard isAgent(url, owner: owner, home: home),
              let node = metadata(source ?? url, directory: false), node.st_uid == geteuid(), node.st_nlink == 1,
              node.st_mode & 0o022 == 0, let values = plist(source ?? url, max: 256 * 1024),
              values["Label"] as? String == url.deletingPathExtension().lastPathComponent,
              values["BundleProgram"] == nil else { return nil }
        let program = values["Program"] as? String
        let args = values["ProgramArguments"] as? [String]
        guard values["Program"] == nil || program != nil,
              values["ProgramArguments"] == nil || args?.isEmpty == false,
              let path = program ?? args?.first, args == nil || args?.first == path,
              path.hasPrefix(app.path + "/Contents/"), !path.contains("//"), !path.utf8.contains(0),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              let executable = metadata(URL(fileURLWithPath: path), directory: false),
              executable.st_mode & 0o111 != 0, executable.st_nlink == 1,
              executable.st_mode & 0o002 == 0 else { return nil }
        return FileIdentity(executable)
    }

    /// Detect open non-GUI helpers too. Do not inspect command-line arguments
    /// or retain the executable paths of unrelated processes.
    public static func running(in app: URL) -> Bool {
        var pids = [pid_t](repeating: 0, count: 16384)
        let bytes = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), geteuid(), $0.baseAddress, Int32($0.count))
        }
        let count = Int(bytes) / MemoryLayout<pid_t>.stride
        guard count > 0, count < pids.count, pids.prefix(count).contains(getpid()) else { return true }
        let prefix = app.path.lowercased() + "/"
        var name = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(count) where pid > 0 {
            if Task.isCancelled { return true }
            let n = name.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            if n > 0, String(cString: name).lowercased().hasPrefix(prefix) { return true }
        }
        return false
    }

    /// Recheck independently of search filters and exclusions so a hidden
    /// installation is still counted when deciding whether data is shared.
    static func installations(_ owner: String, home: URL) -> Set<String> {
        var paths = Set<String>()
        let live = home.path == FileManager.default.homeDirectoryForCurrentUser.path
        var roots = [home.appendingPathComponent("Applications")]
        if live {
            roots.append(URL(fileURLWithPath: "/Applications"))
            for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: owner)
                where !url.pathComponents.contains(".Trash") && !url.pathComponents.contains(".Trashes") {
                if FileIdentity(url: url) != nil { paths.insert(url.path) }
            }
        }
        func inspect(_ folder: URL, level: Int) {
            guard level <= 3, metadata(folder, directory: true) != nil,
                  let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            else { return }
            for child in children {
                if Task.isCancelled { return }
                if child.pathExtension.lowercased() == "app" {
                    let info = child.appendingPathComponent("Contents/Info.plist")
                    if let id = plist(info, max: 16 << 20)?["CFBundleIdentifier"] as? String,
                       id.lowercased() == owner.lowercased() { paths.insert(child.path) }
                } else if child.hasDirectoryPath, !child.lastPathComponent.hasPrefix(".") {
                    inspect(child, level: level + 1)
                }
            }
        }
        for root in roots { inspect(root, level: 1) }
        return paths
    }

    public static func scan(_ app: Candidate, home: URL, excluding: [URL]) -> Report? {
        guard app.kind == .application, let owner = app.ownerBundleID, accepts(owner),
              let node = app.identity, FileIdentity(url: app.url) == node,
              !DeveloperProtection.isProtectedPath(app.url, workspaces: excluding),
              plist(app.url.appendingPathComponent("Contents/Info.plist"), max: 16 << 20)?["CFBundleIdentifier"] as? String == owner
        else { return nil }
        let active = running(in: app.url)
        guard installations(owner, home: home) == [app.url.path] else {
            return Report(app: app, items: [], shared: true, protectedLocations: [], active: active)
        }
        var entries = targets(owner, home: home)
        let agents = home.appendingPathComponent("Library/LaunchAgents")
        if metadata(agents, directory: true) != nil, let paths = try? FileManager.default.contentsOfDirectory(at: agents, includingPropertiesForKeys: nil) {
            for path in paths where isAgent(path, owner: owner, home: home) {
                entries.append(Target(url: path, category: .agent, detail: "用户启动项 · 仅随应用卸载", directory: false))
            }
        }
        var items: [Candidate] = []
        var blocked: [URL] = []
        for entry in entries {
            if Task.isCancelled { return nil }
            let url = entry.url
            guard !DeveloperProtection.isProtectedPath(url, workspaces: excluding),
                  let st = metadata(url, directory: entry.directory), st.st_uid == geteuid() else { continue }
            let before = FileIdentity(st)
            if entry.category == .agent, agentExecutable(url, owner: owner, app: app.url, home: home) == nil {
                blocked.append(url)
                continue
            }
            var bytes = Int64(st.st_blocks) * 512
            if entry.directory {
                guard let summary = DeveloperProtection.inventory(url, device: st.st_dev, readOnly: false),
                      !summary.mustKeep else { blocked.append(url); continue }
                bytes = summary.bytes
            }
            let item = Candidate(url: url, kind: .leftover, bytes: bytes, detail: entry.detail,
                                 group: app.url.path, suggested: entry.category == .temporary,
                                 modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)), ownerBundleID: owner)
            guard item.identity == before, let reviewed = DeveloperProtection.reviewed(item, home: home, workspaces: excluding)
            else { blocked.append(url); continue }
            items.append(reviewed)
        }
        guard FileIdentity(url: app.url) == node else { return nil }
        return Report(app: app, items: items.sorted { $0.bytes > $1.bytes }, shared: false,
                      protectedLocations: blocked, active: active)
    }

    public static func category(of candidate: Candidate) -> Category {
        switch candidate.url.deletingLastPathComponent().lastPathComponent {
        case "Caches", "Logs": return .temporary
        case "LaunchAgents": return .agent
        case "Preferences", "Saved Application State": return .settings
        default: return .data
        }
    }
}
