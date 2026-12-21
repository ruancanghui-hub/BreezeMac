import Foundation
import BreezeCore

struct PrivacyTrace {
    enum Source: String, CaseIterable, Identifiable {
        case chrome = "Chrome", edge = "Edge", brave = "Brave", recent = "最近文稿"
        var id: String { rawValue }
        var description: String {
            switch self {
            case .chrome, .edge, .brave: "浏览历史、下载记录、常用站点"
            case .recent: "应用打开过的文稿索引"
            }
        }
    }
    var entries: [Candidate] = []
    var notes: [String] = []

    /// Metadata only. Neither browser databases nor the contents of recent documents are opened.
    static func collect(home: URL, excluded: [URL], running: Set<String>,
                        sources: Set<Source> = Set(Source.allCases)) -> Self {
        let support = home.appendingPathComponent("Library/Application Support")
        let filter = ProtectionScan(excluded: excluded)
        let manager = FileManager.default
        var report = Self()
        var inUse = 0
        func children(of directory: URL) -> [URL] {
            guard !filter.ignores(directory), directory.resolvingSymlinksInPath().path == directory.path,
                  let info = ProtectionScan.localInfo(directory), info.st_mode & S_IFMT == S_IFDIR else { return [] }
            do {
                return try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles)
            } catch {
                report.notes.append("无法读取 \(directory.lastPathComponent)，请检查访问权限。")
                return []
            }
        }
        func append(_ url: URL, detail: String, owner: String?) {
            guard !filter.ignores(url), let info = ProtectionScan.localInfo(url), info.st_uid == getuid(),
                  info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_nlink == 1 else { return }
            if ["-journal", "-wal", "-shm"].contains(where: { manager.fileExists(atPath: url.path + $0) }) {
                inUse += 1
                return
            }
            report.entries.append(Candidate(url: url, kind: .privacy, bytes: info.st_size, detail: detail,
                                            ownerBundleID: owner))
        }
        let browsers: [(Source, String, String)] = [
            (.chrome, "com.google.Chrome", "Google/Chrome"),
            (.edge, "com.microsoft.edgemac", "Microsoft Edge"),
            (.brave, "com.brave.Browser", "BraveSoftware/Brave-Browser")
        ]
        for (source, owner, relative) in browsers where sources.contains(source) {
            let name = source.rawValue
            if running.contains(owner) {
                report.notes.append("\(name) 正在运行，退出后可重新检查。")
                continue
            }
            for profile in children(of: support.appendingPathComponent(relative)) {
                let account = profile.lastPathComponent
                guard account == "Default" || account.range(of: #"^Profile [0-9]+$"#, options: .regularExpression) != nil
                else { continue }
                for file in children(of: profile) {
                    let label: String
                    switch file.lastPathComponent {
                    case "History": label = "本机浏览和下载历史"
                    case "Visited Links": label = "已访问链接标记"
                    case "Top Sites": label = "常用站点索引"
                    default: continue
                    }
                    append(file, detail: "\(name) · \(account) · \(label)", owner: owner)
                }
            }
        }
        let recent = support.appendingPathComponent("com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments")
        let active = Set(running.map { $0.lowercased() })
        let indexes = sources.contains(.recent) ? children(of: recent) : []
        for item in indexes where ["sfl2","sfl3","sfl4"].contains(item.pathExtension) {
            let owner = item.deletingPathExtension().lastPathComponent
            if active.contains(owner.lowercased()) { inUse += 1; continue }
            append(item, detail: "最近打开的文稿记录 · " + owner, owner: owner)
        }
        if inUse > 0 { report.notes.append("跳过 \(inUse) 项正在使用或尚未写完的记录。") }
        report.entries.sort { $0.bytes > $1.bytes }
        return report
    }
}
