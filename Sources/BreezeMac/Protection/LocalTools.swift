import Foundation
import Darwin
import BreezeCore

/// Only invokes the fixed system binaries below or a user-requested local ClamAV.
/// The process never receives shell commands, deletion switches or privileges.
struct LocalTool {
    let status: Int32
    let output: String
    let truncated: Bool

    private final class Buffer: @unchecked Sendable {
        var bytes = Data()
        var truncated = false
        let done = DispatchSemaphore(value: 0)
        func collect(_ pipe: FileHandle) {
            defer { done.signal() }
            while let chunk = try? pipe.read(upToCount: 16384), !chunk.isEmpty {
                let room = 1024 * 1024 - bytes.count
                if chunk.count > room { truncated = true }
                bytes.append(chunk.prefix(room))
            }
        }
    }

    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 6) -> LocalTool? {
        guard !Task.isCancelled else { return nil }
        let process = Process(), pipe = Pipe(), result = Buffer()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["LANG": "C", "LC_ALL": "C", "PATH": "/usr/bin:/usr/sbin:/bin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return nil }
        DispatchQueue.global(qos: .utility).async { result.collect(pipe.fileHandleForReading) }
        let limit = ProcessInfo.processInfo.systemUptime + timeout
        while process.isRunning {
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime > limit {
                process.terminate()
                return nil
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        guard result.done.wait(timeout: .now() + 1) == .success else { return nil }
        return LocalTool(status: process.terminationStatus,
                         output: String(decoding: result.bytes, as: UTF8.self), truncated: result.truncated)
    }
}

struct ProtectionStatus: Identifiable {
    let name: String
    let icon: String
    let label: String
    let active: Bool?
    var id: String { name }

    static func read() -> [Self] {
        func check(_ name: String, _ icon: String, _ binary: String, _ arguments: [String],
                   enabled: String, disabled: String) -> Self {
            let data = LocalTool.run(binary, arguments)?.output.lowercased() ?? ""
            let state: Bool? = data.contains(enabled) ? true : data.contains(disabled) ? false : nil
            return Self(name: name, icon: icon, label: state.map { $0 ? "已开启" : "未开启" } ?? "未能读取", active: state)
        }
        let version = ["/Library/Apple/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist",
                       "/System/Library/CoreServices/XProtect.bundle/Contents/Info.plist"].lazy.compactMap {
            guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: $0)),
                  let values = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String:Any]
            else { return nil as String? }
            return values["CFBundleShortVersionString"] as? String
        }.first
        return [
            check("应用验证", "checkmark.seal", "/usr/sbin/spctl", ["--status"],
                  enabled: "assessments enabled", disabled: "assessments disabled"),
            check("系统完整性", "shield.lefthalf.filled", "/usr/bin/csrutil", ["status"],
                  enabled: "status: enabled.", disabled: "status: disabled."),
            check("磁盘加密", "lock", "/usr/bin/fdesetup", ["status"],
                  enabled: "filevault is on", disabled: "filevault is off"),
            check("防火墙", "network", "/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"],
                  enabled: "firewall is enabled", disabled: "firewall is disabled"),
            Self(name: "XProtect", icon: "shield.checkered", label: version.map { "版本 " + $0 } ?? "未能读取", active: nil)
        ]
    }
}

enum LocalAV {
    static var executable: String? {
        ["/opt/homebrew/bin/clamscan", "/usr/local/bin/clamscan", "/opt/local/bin/clamscan"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    /// Use an explicit allow-list to keep exclusions effective for the external engine too.
    /// Skip names that cannot be safely serialized as a single line.
    static func inspect(_ files: [URL], report: inout ProtectionReport) {
        guard let executable else { report.notes.append("未找到 clamscan，未运行病毒库检测。"); return }
        var identities = [String: FileIdentity]()
        let targets = files.filter {
            guard !Task.isCancelled, !$0.path.contains(where: { $0.isNewline }),
                  let identity = FileIdentity(url: $0) else { return false }
            identities[$0.path] = identity
            return true
        }
        if targets.count < files.count {
            report.notes.append("ClamAV 跳过了含换行符或无法读取的文件。")
        }
        guard !targets.isEmpty else { report.notes.append("没有可交给 ClamAV 检查的普通文件。"); return }
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: directory) }
            let list = directory.appendingPathComponent("targets")
            try (targets.map(\.path).joined(separator: "\n") + "\n").write(to: list, atomically: false, encoding: .utf8)
            guard let result = LocalTool.run(executable, ["--infected", "--stdout", "--follow-dir-symlinks=0",
                                                          "--follow-file-symlinks=0", "--file-list=\(list.path)"],
                                              timeout: 1800) else {
                report.notes.append("ClamAV 未完成检查，可能已超时。")
                return
            }
            apply(result, targets: targets, identities: identities, report: &report)
        } catch {
            report.notes.append("无法为 ClamAV 创建临时检查列表。")
        }
    }

    static func apply(_ result: LocalTool, targets: [URL],
                      identities: [String: FileIdentity]? = nil, report: inout ProtectionReport) {
        // A diagnostic line is never authority to manipulate an arbitrary filesystem path.
        let allowed = Set(targets.map(\.path))
        var detected = Set<String>(), scanned: Int?, changed = 0
        for line in result.output.components(separatedBy: .newlines) {
            if line.hasPrefix("Scanned files:") {
                scanned = Int(line.dropFirst("Scanned files:".count).trimmingCharacters(in: .whitespaces))
            }
            guard result.status != 0, line.hasSuffix(" FOUND"),
                  let separator = line.range(of: ": ", options: .backwards) else { continue }
            let path = String(line[..<separator.lowerBound])
            guard allowed.contains(path), !detected.contains(path) else { continue }
            let rule = String(line[separator.upperBound...].dropLast(" FOUND".count).prefix(160))
            let url = URL(fileURLWithPath: path)
            if let identities, identities[path] != FileIdentity(url: url) {
                changed += 1
                continue
            }
            detected.insert(path)
            report.findings.removeAll { $0.url == url }
            report.record(url, reason: "ClamAV 命中 · \(rule)", positive: true)
        }
        if changed > 0 { report.notes.append("有 \(changed) 个命中文件在扫描中发生变化，请重新检查。") }
        if result.truncated || ![0,1].contains(result.status) || (result.status == 1 && detected.isEmpty)
            || scanned == nil || scanned == 0 {
            report.notes.append("ClamAV 检查结果不完整，请确认本机病毒库可用且已更新。")
        } else if let scanned {
            report.notes.append("ClamAV 报告检查 \(scanned) 个文件，命中 \(detected.count) 项。受本机病毒库和引擎限制。")
        }
    }
}
