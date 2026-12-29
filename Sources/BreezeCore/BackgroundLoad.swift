import Foundation

/// An individual process outside the sampled applications. Its PID is for
/// display and correlation only, never a target for a quit request.
public struct BackgroundLoad: Identifiable, Equatable, Sendable {
    public let id: Int32
    public let name: String
    public let load: AppLoad
    public let born: UInt64
    public let active: Bool

    public init(id: Int32, name: String, load: AppLoad, born: UInt64 = 0, active: Bool = false) {
        self.id = id
        self.name = name
        self.load = load
        self.born = born
        self.active = active
    }

    public struct Sample: Sendable {
        let time, born, ticks: UInt64
        let bytes: Int64

        public init(time: UInt64, born: UInt64, ticks: UInt64, bytes: Int64) {
            self.time = time
            self.born = born
            self.ticks = ticks
            self.bytes = bytes
        }

        /// Elapsed time and CPU counters both use Mach absolute time units.
        fileprivate func cpu(after old: Self) -> Double? {
            guard born > 0, born == old.born, time > old.time, ticks >= old.ticks else { return nil }
            return 100 * Double(ticks - old.ticks) / Double(time - old.time)
        }
    }

    /// All four readings must be present and refer to the same process.
    /// Resolve names only for displayable results, rechecking identity then.
    public static func ranked(_ snapshots: [[Int32: Sample]],
                              name: (Int32, UInt64) -> String?) -> [Self]? {
        guard snapshots.count == 4, let last = snapshots.last else { return nil }
        var candidates = [(pid: Int32, born: UInt64, load: AppLoad, active: Bool)]()
        var measured = false
        for (pid, end) in last where pid > 1 && end.bytes >= 0 {
            let samples = snapshots.compactMap { $0[pid] }
            guard samples.count == 4 else { continue }
            let cpu = zip(samples, samples.dropFirst()).compactMap { $1.cpu(after: $0) }
            guard cpu.count == 3 else { continue }
            measured = true
            let load = AppLoad(cpuSamples: cpu, memory: end.bytes)
            guard (load.cpu ?? 0) >= 1 || end.bytes >= 128 << 20 else { continue }
            candidates.append((pid, end.born, load, cpu.filter { $0 >= 10 }.count >= 2))
        }
        guard measured else { return nil }
        candidates.sort { a, b in
            if a.load.sustainedCPU != b.load.sustainedCPU { return a.load.sustainedCPU }
            if a.load.large != b.load.large { return a.load.large }
            if a.active != b.active { return a.active }
            if a.load.cpu != b.load.cpu { return (a.load.cpu ?? 0) > (b.load.cpu ?? 0) }
            if a.load.memory != b.load.memory { return (a.load.memory ?? 0) > (b.load.memory ?? 0) }
            return a.pid < b.pid
        }
        var results = [Self]()
        for candidate in candidates {
            guard let label = name(candidate.pid, candidate.born), !label.isEmpty,
                  !label.contains("/"), label.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
            results.append(Self(id: candidate.pid, name: label, load: candidate.load,
                                born: candidate.born, active: candidate.active))
            if results.count == 8 { break }
        }
        return results.isEmpty && !candidates.isEmpty ? nil : results
    }
}
