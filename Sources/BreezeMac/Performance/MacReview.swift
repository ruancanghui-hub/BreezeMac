import AppKit
import BreezeCore
import Darwin

/// Metadata captured once per explicit assessment. Neither this list nor
/// application names are written to the load history.
struct MacReview {
    let startup: StartupProfile
    let activity: StartupActivity?
    let background: [BackgroundLoad]?
    let lowPower: Bool
    let reducedMotion: Bool
    let diskFree: Int64?

    @MainActor static func collect(pids: [pid_t], progress: @Sendable (Int) -> Void = { _ in })
        async throws -> (SpeedProbe, Self) {
        async let profile = inspectStartup()
        let probe = try await SpeedProbe.collect(pids, includeBackground: !pids.isEmpty, progress: progress)
        let startup = await profile
        try Task.checkCancellation()
        let activity = await StartupActivity.read(profile: startup, background: probe.background ?? [], lineage: lineage)
        try Task.checkCancellation()
        return (probe, Self(startup: startup, activity: activity, background: probe.background,
                            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                            reducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                            diskFree: probe.last.disk.total > 0 ? probe.last.disk.available : nil))
    }

    private static func inspectStartup() async -> StartupProfile { StartupProfile.inspect() }

    // Re-read before and after the job list. Only keep same-user ancestors
    // which existed when the child started. Never guess by process name.
    private static func lineage(_ row: BackgroundLoad) -> [StartupActivity.Identity] {
        var chain = [StartupActivity.Identity]()
        var pid = row.id
        var latest = row.born
        while pid > 1, chain.count < 8 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_uid == geteuid(), info.pbi_pid == pid,
                  let born = UsageSnapshot.Stats.read(pid)?.born, born > 0, born <= latest,
                  !chain.isEmpty || born == row.born else { break }
            chain.append(.init(pid: pid, born: born))
            latest = born
            pid = pid_t(clamping: info.pbi_ppid)
        }
        return chain
    }

    var startupSummary: String {
        var parts = ["\(startup.total) 项配置", "\(startup.persistentCount) 项声明常驻", "\(startup.periodicCount) 项固定间隔"]
        parts.append(activity.map { "匹配到 \($0.running) 个运行服务" } ?? "运行状态未核实")
        return parts.joined(separator: " · ")
    }

    var settingsSummary: String {
        "低电量模式\(lowPower ? "已开" : "已关") · 减弱动态效果\(reducedMotion ? "已开" : "已关")"
    }

    func previousLoad(for process: BackgroundLoad) -> AppLoad? {
        guard process.born > 0 else { return nil }
        return background?.first { $0.id == process.id && $0.born == process.born && $0.name == process.name }?.load
    }

    static func cpu(_ value: Double?) -> String {
        value.map { String(format: "%.1f%%", $0) } ?? "—"
    }

    @MainActor static func audit() async throws {
        let apps = SpeedController.runningApplications()
        let (probe, review) = try await collect(pids: apps.map(\.processIdentifier))
        probe.printSummary()
        print(review.settingsSummary)
        print(review.startupSummary)
        if review.startup.unreadable > 0 { print("另有 \(review.startup.unreadable) 处无法读取或格式不支持") }
        print("以下进程按单核 100% 计，多核可超过 100%。仅供核对。")
        for app in apps where !app.isTerminated {
            guard let load = probe.apps[app.processIdentifier], load.noteworthy else { continue }
            print("应用", app.localizedName ?? "—", cpu(load.cpu), load.memory.map(memorySize) ?? "—")
        }
        guard let background = review.background else { print("后台读数不可用"); return }
        for process in background {
            print("后台", process.name, cpu(process.load.cpu), process.load.memory.map(memorySize) ?? "—",
                  process.active ? "持续活跃" : "", review.activity?.sources[process.id] ?? "")
        }
        if background.isEmpty { print("没有达到展示条件的后台进程") }
    }
}
