import BreezeCore
import Darwin
import Foundation

/// On-demand only. The sample is scoped to the current user and excludes
/// every readable member of the regular application trees, including ours.
struct BackgroundProbe {
    private var snapshots = [[pid_t: BackgroundLoad.Sample]]()

    mutating func record(excluding apps: UsageSnapshot, roots: [pid_t]) {
        var pids = [pid_t](repeating: 0, count: 4096)
        let bytes = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), geteuid(), $0.baseAddress, Int32($0.count))
        }
        let stride = MemoryLayout<pid_t>.stride
        guard bytes > 0, Int(bytes) < pids.count * stride, Int(bytes) % stride == 0 else { return }
        let listed = pids.prefix(Int(bytes) / stride)
        guard listed.contains(getpid()) else { return }
        let excluded = Set(roots).union(apps.measurements.keys)
        var sample = [pid_t: BackgroundLoad.Sample]()
        for pid in listed where pid > 1 && !excluded.contains(pid) {
            if Task.isCancelled { return }
            guard let stats = UsageSnapshot.Stats.read(pid) else { continue }
            sample[pid] = .init(time: mach_absolute_time(), born: stats.born,
                                ticks: stats.ticks, bytes: stats.bytes)
        }
        snapshots.append(sample)
    }

    func result() -> [BackgroundLoad]? {
        BackgroundLoad.ranked(snapshots) { pid, born in
            var buffer = [CChar](repeating: 0, count: 256)
            let length = buffer.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
            guard length > 0, length < buffer.count,
                  UsageSnapshot.Stats.read(pid)?.born == born else { return nil }
            return String(validatingUTF8: buffer)
        }
    }
}
