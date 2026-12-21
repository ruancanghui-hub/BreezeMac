import AppKit
import Security
import BreezeCore

struct ProtectionFinding: Identifiable {
    let url: URL
    let reason: String
    let positive: Bool
    let candidate: Candidate?
    var id: String { url.path }
}

struct ProtectionReport {
    let location: URL?
    var findings: [ProtectionFinding] = []
    var notes: [String] = []
    var unresolved: [URL] = []
    var applications = 0, startups = 0, scripts = 0, skipped = 0
    var checked: Int { applications + startups + scripts }
    var stats: String {
        var counts = ["签名 \(applications) 项", "启动配置 \(startups) 项"]
        if location != nil { counts.append("脚本 \(scripts) 项") }
        if skipped > 0 { counts.append("跳过 \(skipped) 项") }
        return counts.joined(separator: "  ·  ")
    }

    mutating func record(_ url: URL, reason: String, positive: Bool = false) {
        var candidate: Candidate?
        // Only ordinary files in a user-selected location can be sent to review.
        // Never dismantle installed apps, modify launch services or touch system files.
        if location != nil, let meta = ProtectionScan.localInfo(url), meta.st_mode & S_IFMT == S_IFREG,
           meta.st_nlink == 1, meta.st_uid == getuid(), url.path.hasPrefix(NSHomeDirectory() + "/"),
           !url.path.lowercased().hasPrefix(NSHomeDirectory().lowercased() + "/library/"),
           !url.path.lowercased().hasPrefix(NSHomeDirectory().lowercased() + "/applications/"),
           !url.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") || $0.hasPrefix(".") }) {
            candidate = Candidate(url: url, kind: .threat, bytes: meta.st_size, detail: reason)
        }
        findings.append(ProtectionFinding(url: url, reason: reason, positive: positive, candidate: candidate))
    }
}

struct ProtectionScan {
    let excluded: [URL]

    func ignores(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return excluded.contains {
            let root = $0.path.lowercased()
            return root == "/" || path == root || path.hasPrefix(root + "/")
        }
    }

    static func localInfo(_ url: URL) -> stat? {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0,
              metadata.st_flags & UInt32(SF_DATALESS) == 0,
              [S_IFDIR, S_IFREG].contains(metadata.st_mode & S_IFMT) else { return nil }
        return metadata
    }

    /// Local SecStaticCode checks identify signatures requiring review. They neither
    /// run the code nor imply notarization, trustworthiness or an infection.
    func signature(_ url: URL, in report: inout ProtectionReport) {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            report.skipped += 1
            return
        }
        report.applications += 1
        // For installed software, avoid reading every binary and resource on every quick scan.
        let mask = report.location == nil ? kSecCSBasicValidateOnly : kSecCSDoNotValidateResources
        let flags = SecCSFlags(rawValue: mask | kSecCSSingleThreaded)
        switch SecStaticCodeCheckValidity(code, flags.union(.noNetworkAccess), nil) {
        case errSecSuccess:
            var metadata: CFDictionary?
            if SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &metadata) == errSecSuccess,
               let info = metadata as? [String: Any],
               (info[kSecCodeInfoCertificates as String] as? [Any] ?? []).isEmpty {
                report.record(url, reason: "本地签名，无法从证书确认开发者")
            }
        case errSecCSUnsigned: report.record(url, reason: "未签名，请确认来源")
        case OSStatus(CSSMERR_TP_NOT_TRUSTED): report.unresolved.append(url)
        case let status: report.record(url, reason: "无法验证签名（\(status)）")
        }
    }

    func startup(_ file: URL, in report: inout ProtectionReport) {
        guard let info = Self.localInfo(file), info.st_mode & S_IFMT == S_IFREG, info.st_size < 524288 else {
            report.skipped += 1
            return
        }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { report.skipped += 1; return }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        guard let data = try? input.read(upToCount: 524288),
              let config = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { report.skipped += 1; return }
        let arguments = config["ProgramArguments"] as? [String] ?? []
        guard let path = config["Program"] as? String ?? arguments.first else { return }
        report.startups += 1
        let transient = ["/tmp/", "/private/tmp/", "/var/tmp/", "/private/var/tmp/", NSHomeDirectory() + "/Downloads/"]
        if ([path] + arguments).contains(where: { arg in transient.contains { arg.hasPrefix($0) } }) {
            report.record(file, reason: "启动时引用临时目录或下载目录，请核对用途")
        } else if path.hasPrefix("/"), !path.hasPrefix("/Volumes/"), !path.hasPrefix("/Network/"),
                  !ignores(URL(fileURLWithPath: path)), !FileManager.default.fileExists(atPath: path) {
            report.record(file, reason: "启动目标不存在或无法访问")
        }
    }

    func quick() -> ProtectionReport {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var report = ProtectionReport(location: nil)
        let folders = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications"),
                       home.appendingPathComponent("Library/LaunchAgents"), URL(fileURLWithPath: "/Library/LaunchAgents"),
                       URL(fileURLWithPath: "/Library/LaunchDaemons")]
        for root in folders where !Task.isCancelled {
            guard !ignores(root), root.resolvingSymlinksInPath().path == root.path,
                  let info = Self.localInfo(root), info.st_mode & S_IFMT == S_IFDIR else { continue }
            guard let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                          options: [.skipsHiddenFiles]) else {
                report.skipped += 1
                continue
            }
            for file in files {
                if Task.isCancelled { return report }
                guard !ignores(file), file.path != Bundle.main.bundleURL.path,
                      Self.localInfo(file) != nil else { continue }
                if file.pathExtension.lowercased() == "app" { signature(file, in: &report) }
                else if root.lastPathComponent != "Applications", file.pathExtension == "plist" {
                    startup(file, in: &report)
                }
            }
        }
        return report
    }

    func inspect(_ root: URL, antivirus: Bool, progress: @Sendable (String) -> Void) -> ProtectionReport {
        var report = ProtectionReport(location: root), files: [URL] = []
        let selected = root.standardizedFileURL
        guard !ignores(selected), let meta = Self.localInfo(selected),
              selected.resolvingSymlinksInPath().path == selected.path else {
            report.notes.append("此位置无法读取、指向链接，或已加入忽略列表。")
            return report
        }
        if meta.st_mode & S_IFMT == S_IFDIR, selected.pathExtension.lowercased() != "app",
           (try? selected.resourceValues(forKeys: [.isPackageKey]).isPackage) == true {
            report.notes.append("已跳过非应用程序的文件包，请选择普通文件夹或应用。")
            return report
        }
        var visited = 0
        var package: String?
        func check(_ url: URL, _ info: stat) {
            let ext = url.pathExtension.lowercased()
            if ext == "app" && info.st_mode & S_IFMT == S_IFDIR {
                signature(url, in: &report)
            } else if info.st_mode & S_IFMT == S_IFREG {
                if antivirus { files.append(url) }
                if ["command","scpt","applescript","sh","zsh","bash"].contains(ext) {
                    report.scripts += 1
                    report.record(url, reason: "可运行脚本，请在使用前确认来源")
                } else if ext == "plist" {
                    startup(url, in: &report)
                } else if info.st_mode & 0o111 != 0 && ext.isEmpty {
                    signature(url, in: &report)
                }
            }
        }
        if meta.st_mode & S_IFMT == S_IFREG || (selected.pathExtension.lowercased() == "app" && !antivirus) {
            check(selected, meta)
        } else if let walker = FileManager.default.enumerator(at: selected, includingPropertiesForKeys: nil,
                        options: [.skipsHiddenFiles], errorHandler: { _, _ in report.skipped += 1; return true }) {
            if selected.pathExtension.lowercased() == "app" {
                package = selected.path
                signature(selected, in: &report)
            }
            for case let item as URL in walker {
                if Task.isCancelled { return report }
                visited += 1
                if visited > 50000 {
                    report.notes.append("已达到 50,000 项检查上限，请分批选择较小目录。")
                    break
                }
                if visited % 250 == 0 { progress("正在检查第 \(visited) 项…") }
                guard !ignores(item), let info = Self.localInfo(item), info.st_dev == meta.st_dev else {
                    walker.skipDescendants()
                    report.skipped += 1
                    continue
                }
                if let package, item.path.hasPrefix(package + "/") {
                    if antivirus, info.st_mode & S_IFMT == S_IFREG { files.append(item) }
                    continue
                }
                package = nil
                if info.st_mode & S_IFMT == S_IFDIR,
                   (try? item.resourceValues(forKeys: [.isPackageKey]).isPackage) == true {
                    if antivirus && item.pathExtension.lowercased() == "app" {
                        package = item.path
                    } else {
                        walker.skipDescendants()
                    }
                }
                check(item, info)
            }
        } else { report.notes.append("无法访问此文件夹，请检查访问权限。") }
        if antivirus && !Task.isCancelled {
            progress("正在使用 ClamAV 检查 \(files.count) 个本机文件…")
            LocalAV.inspect(files, report: &report)
        }
        return report
    }
}
