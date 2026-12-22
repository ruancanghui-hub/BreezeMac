import AppKit
import BreezeCore
import Darwin
import Foundation

struct AppUsage: Identifiable {
    let app: NSRunningApplication
    let name: String
    let cpu: Double?
    let bytes: Int64?
    let launch: Date?
    let canQuit: Bool
    let id: pid_t

    @MainActor func requestQuit() -> Bool {
        guard canQuit, let launch, !app.isTerminated,
              let current = NSRunningApplication(processIdentifier: id),
              current == app, current.launchDate == launch, current.bundleURL == app.bundleURL,
              Self.isUserApplication(current) else { return false }
        return current.terminate()
    }

    @MainActor static func isUserApplication(_ app: NSRunningApplication) -> Bool {
        guard app.activationPolicy == .regular, app.processIdentifier != getpid(),
              app.processIdentifier > 1, app.launchDate != nil, !app.isTerminated,
              let url = app.bundleURL?.resolvingSymlinksInPath(), url.pathExtension.lowercased() == "app",
              url.path.hasPrefix("/Applications/") ||
              url.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/Applications/"),
              !(app.bundleIdentifier ?? "").hasPrefix("com.apple.") else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        return proc_pidinfo(app.processIdentifier, PROC_PIDTBSDINFO, 0, &info, size) == size
            && info.pbi_uid == getuid()
    }
}

/// Measures application families by Mach time, including readable child processes.
/// No process command lines, document names or network addresses are collected.
struct UsageSnapshot: Sendable {
    struct Stats: Sendable {
        let born: UInt64
        let ticks: UInt64
        let bytes: Int64

        static func read(_ pid: pid_t) -> Stats? {
            var usage = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            guard status == 0 else { return nil }
            return Stats(born: usage.ri_proc_start_abstime, ticks: usage.ri_user_time + usage.ri_system_time,
                         bytes: Int64(clamping: usage.ri_phys_footprint))
        }
    }
    let time: UInt64
    var measurements: [pid_t: Stats] = [:]
    var family: [pid_t: [pid_t]] = [:]

    static func collect(_ pids: [pid_t]) -> UsageSnapshot {
        var result = UsageSnapshot(time: mach_absolute_time())
        var visited = Set(pids)
        for root in pids {
            var stack = [root]
            while let pid = stack.popLast(), !Task.isCancelled, result.measurements.count < 4096 {
                guard let info = Stats.read(pid) else { continue }
                result.measurements[pid] = info
                result.family[root, default: []].append(pid)
                var children = [pid_t](repeating: 0, count: 512)
                let count = children.withUnsafeMutableBytes {
                    proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
                }
                guard count > 0 else { continue }
                for next in children.prefix(Int(count)) where next > 1 && visited.insert(next).inserted {
                    stack.append(next)
                }
            }
        }
        return result
    }

    func resources(_ app: pid_t, after previous: UsageSnapshot?) -> (cpu: Double?, bytes: Int64?) {
        guard let pids = family[app] else { return (nil, nil) }
        var bytes: Int64 = 0
        var cpu: Double?
        for pid in pids {
            guard let now = measurements[pid] else { continue }
            bytes += now.bytes
            guard let previous, let old = previous.measurements[pid], old.born == now.born,
                  now.ticks >= old.ticks, time > previous.time else { continue }
            cpu = (cpu ?? 0) + 100 * Double(now.ticks - old.ticks) / Double(time - previous.time)
        }
        return (cpu, bytes)
    }
}

struct BackgroundEntry: Identifiable, Sendable {
    let id: URL
    let label: String
    let scope: String

    static func inspect() -> (items: [BackgroundEntry], unreadable: Int) {
        let fm = FileManager.default
        let roots = [
            (fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents"), "当前用户"),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), "所有用户"),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), "系统服务")
        ]
        var items = [BackgroundEntry]()
        var unreadable = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        for (root, scope) in roots {
            guard fm.fileExists(atPath: root.path) else { continue }
            guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                  let files = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            else { unreadable += 1; continue }
            for file in files where file.pathExtension == "plist" {
                guard let attrs = try? file.resourceValues(forKeys: keys), attrs.isRegularFile == true,
                      attrs.isSymbolicLink == false, let size = attrs.fileSize, size <= 1_048_576,
                      let data = try? Data(contentsOf: file),
                      let dictionary = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let label = dictionary["Label"] as? String, !label.isEmpty
                else { unreadable += 1; continue }
                items.append(BackgroundEntry(id: file, label: String(label.prefix(250)), scope: scope))
            }
        }
        return (items.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }, unreadable)
    }
}

enum Maintenance: String, Identifiable, CaseIterable, Sendable {
    case snapshots = "Time Machine 本地快照"
    case dns = "刷新 DNS 缓存"
    case spotlight = "重建 Spotlight 索引"
    case periodic = "系统定期维护"
    var id: Self { self }
    var icon: String {
        switch self {
        case .snapshots: return "clock.arrow.circlepath"
        case .dns: return "network"
        case .spotlight: return "magnifyingglass"
        case .periodic: return "calendar.badge.clock"
        }
    }
    var detail: String {
        switch self {
        case .snapshots: return "查看本地恢复点。空间紧张时，macOS 会自动回收。"
        case .dns: return "适用于域名解析异常、网站更新后仍无法访问的情况。"
        case .spotlight: return "仅在搜索结果缺失时使用。重建期间耗电及 CPU 占用会上升。"
        case .periodic: return "使用此 Mac 自带的日、周、月维护脚本轮转日志并整理临时项。"
        }
    }
    var button: String {
        switch self {
        case .snapshots: return "查看"
        case .dns: return "刷新"
        case .spotlight: return "重建"
        case .periodic: return "运行"
        }
    }
    var available: Bool {
        self != .periodic || FileManager.default.isExecutableFile(atPath: "/usr/sbin/periodic")
    }

    // Fixed, user-confirmed commands only. No path, argument, or string from the UI
    // is interpolated into the administrator prompt or its command.
    private var command: (String, [String]) {
        switch self {
        case .snapshots: return ("/usr/bin/tmutil", ["listlocalsnapshotdates", "/"])
        case .dns: return ("/usr/bin/osascript", ["-e", #"do shell script "/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder" with administrator privileges"#])
        case .spotlight: return ("/usr/bin/osascript", ["-e", #"do shell script "/usr/bin/mdutil -E /" with administrator privileges"#])
        case .periodic: return ("/usr/bin/osascript", ["-e", #"do shell script "/usr/sbin/periodic daily weekly monthly" with administrator privileges"#])
        }
    }

    struct Result: Sendable {
        let message: String
        var error = false
        var dates: [String] = []
    }

    func run() -> Result {
        let process = Process()
        let (path, arguments) = command
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do { try process.run() }
        catch { return Result(message: "无法启动系统工具。请检查访问权限。", error: true) }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            if text.contains("(-128)") { return Result(message: "已取消授权。", error: true) }
            let hint = self == .snapshots ? "无法读取本地快照" : "任务未完成"
            return Result(message: text.isEmpty ? hint : "\(hint) · \(text.suffix(240))", error: true)
        }
        switch self {
        case .snapshots:
            let dates = Self.snapshotDates(text)
            return Result(message: dates.isEmpty ? "未发现本地快照。" : "启动卷共有 \(dates.count) 个本地快照", dates: dates)
        case .dns: return Result(message: "已刷新 DNS 缓存，可以重新访问网站。")
        case .spotlight:
            if text.localizedCaseInsensitiveContains("disabled") || text.localizedCaseInsensitiveContains("error") {
                return Result(message: "索引状态异常 · \(text.prefix(160))", error: true)
            }
            return Result(message: "已提交重建请求，Spotlight 会在后台处理。")
        case .periodic: return Result(message: "系统维护脚本已执行。")
        }
    }

    static func snapshotDates(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isNewline }).compactMap { line -> String? in
            let value = line.trimmingCharacters(in: .whitespaces)
            guard value.range(of: #"^\d{4}-\d{2}-\d{2}-\d{6}$"#, options: .regularExpression) != nil else { return nil }
            return "\(value.prefix(10))   \(value.dropFirst(11).prefix(2)):\(value.dropFirst(13).prefix(2)):\(value.suffix(2))"
        }.sorted(by: >)
    }
}
