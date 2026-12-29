import BreezeCore
import Foundation
import Darwin

struct SpeedProbe: Sendable {
    let date: Date
    let seconds: TimeInterval
    let last: SystemSample
    let cpuSamples: [Double?]
    let intervals: [SpeedDiagnosis.Traffic?]
    let apps: [pid_t: AppLoad]
    let background: [BackgroundLoad]?

    func diagnosis(fallback: MemoryPressure? = nil) -> SpeedDiagnosis {
        SpeedDiagnosis(cpuSamples: cpuSamples, used: last.hasVM ? last.used : nil,
                       pressure: last.pressure ?? fallback,
                       hot: last.heat == .critical || last.heat == .serious,
                       diskFree: last.disk.available, diskTotal: last.disk.total, intervals: intervals)
    }

    /// The default system-only diagnosis never enumerates background processes.
    static func collect(_ pids: [pid_t] = [], includeBackground: Bool = false,
                        progress: @Sendable (Int) -> Void = { _ in }) async throws -> Self {
        // Users often switch back to the slow app during the measurement.
        // Keep this short, explicit operation out of App Nap without preventing sleep.
        let system = ProcessInfo.processInfo
        let activity = system.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                            reason: "采样 Mac 性能与后台负载")
        defer { system.endActivity(activity) }
        let started = ContinuousClock.now
        var previous = SystemSample.read()
        let roots = includeBackground ? pids + [getpid()] : pids
        var background = includeBackground ? BackgroundProbe() : nil
        var snapshot = UsageSnapshot.collect(roots)
        background?.record(excluding: snapshot, roots: roots)
        let original = snapshot.measurements.mapValues(\.born)
        var readings = [pid_t: [Double?]]()
        var intervals = [SpeedDiagnosis.Traffic?]()
        var cpuSamples = [Double?]()
        for stage in 1...3 {
            try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(40))
            let next = SystemSample.read(stage == 3 ? nil : previous.disk)
            let now = UsageSnapshot.collect(roots)
            background?.record(excluding: now, roots: roots)
            try Task.checkCancellation()
            intervals.append(next.swapCounters?.delta(from: previous.swapCounters))
            cpuSamples.append(next.counters?.load(after: previous.counters))
            for pid in pids {
                readings[pid, default: []].append(now.resources(pid, after: snapshot).cpu)
            }
            previous = next
            snapshot = now
            progress(stage)
        }
        var apps: [pid_t: AppLoad] = [:]
        for pid in pids {
            guard let start = original[pid], snapshot.measurements[pid]?.born == start else { continue }
            apps[pid] = AppLoad(cpuSamples: readings[pid] ?? [], memory: snapshot.resources(pid, after: nil).bytes)
        }
        let duration = started.duration(to: .now).components
        let elapsed = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        // Discard a run interrupted by sleep, debugger suspension or a long scheduling delay.
        guard (5.8...9.0).contains(elapsed) else { throw ProbeError.interrupted }
        return Self(date: Date(), seconds: elapsed, last: previous, cpuSamples: cpuSamples,
                    intervals: intervals, apps: apps, background: background?.result())
    }

    enum ProbeError: Error { case interrupted }

    func printSummary() {
        let report = diagnosis()
        print("BreezeMac · 本机只读检测 · \(String(format: "%.1f", seconds)) 秒")
        print("CPU 均值", report.cpu.map { String(format: "%.1f%%", $0) } ?? "—",
              "· 三段采样", cpuSamples.map { $0.map { String(format: "%.1f%%", $0) } ?? "—" }.joined(separator: " / "))
        print("物理内存", memorySize(last.physical), "· 估算占用", report.used.map(memorySize) ?? "—",
              "· 压缩", last.hasVM ? memorySize(last.compressed) : "—", "· 压力", report.pressure?.rawValue ?? "不可读")
        if let traffic = report.traffic {
            print("本次换入", Units.bytes(Int64(clamping: traffic.incoming)), "· 换出", Units.bytes(Int64(clamping: traffic.outgoing)))
        } else { print("换页计数不可读") }
        let heat: String
        switch last.heat {
        case .nominal: heat = "正常"
        case .fair: heat = "略有升温"
        case .serious: heat = "偏高"
        case .critical: heat = "很高"
        @unknown default: heat = "不可读"
        }
        print("磁盘可用", last.disk.total > 0 ? Units.bytes(last.disk.available) : "—", "· 热状态", heat)
        print(report.headline, report.suggestion)
    }
}
