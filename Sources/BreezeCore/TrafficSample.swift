import Foundation

/// A single nettop -P snapshot. Retain counters and process identities only.
public struct TrafficSample: Sendable {
    public struct Rate: Equatable, Sendable {
        public var received: Double = 0
        public var sent: Double = 0
        public var total: Double { received + sent }

        public init() {}
    }

    /// External interfaces only, numeric aggregate byte counters per process.
    /// -P suppresses socket details, -n avoids reverse DNS, -x avoids rounded counts.
    @MainActor
    public static func readCounters() async throws -> String {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        child.arguments = ["-n", "-x", "-P", "-t", "external", "-J", "bytes_in,bytes_out", "-L", "1"]
        let data = try await BoundedNetworkProcess(process: child, timeout: .seconds(4)).read()
        return String(decoding: data, as: UTF8.self)
    }

    private struct Counters: Sendable {
        let received, sent: UInt64
    }

    private let counters: [Int32: Counters]
    private let starts: [Int32: UInt64]
    private let family: [Int32: [Int32]]
    private let timestamp: TimeInterval

    /// The -J column order can vary. The process label is immediately before
    /// the two requested counters, sometimes preceded by a timestamp.
    public init?(csv: String, timestamp: TimeInterval, starts: [Int32: UInt64], family: [Int32: [Int32]]) {
        let lines = csv.split(whereSeparator: \.isNewline)
        guard let header = lines.first else { return nil }
        let fields = header.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let rx = fields.firstIndex(of: "bytes_in"), let tx = fields.firstIndex(of: "bytes_out"),
              min(rx, tx) > 0, abs(rx - tx) == 1 else { return nil }
        let label = min(rx, tx) - 1
        let trim = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\""))
        var values: [Int32: Counters] = [:]
        var ambiguous = Set<Int32>()
        for line in lines.dropFirst() {
            let row = line.split(separator: ",", omittingEmptySubsequences: false)
            guard row.indices.contains(max(rx, tx)) else { continue }
            let process = row[label].trimmingCharacters(in: trim)
            guard let dot = process.lastIndex(of: "."), let pid = Int32(process[process.index(after: dot)...]),
                  pid > 1, let received = UInt64(row[rx].trimmingCharacters(in: trim)),
                  let sent = UInt64(row[tx].trimmingCharacters(in: trim)) else { continue }
            if values.updateValue(Counters(received: received, sent: sent), forKey: pid) != nil {
                ambiguous.insert(pid)
            }
        }
        for pid in ambiguous { values.removeValue(forKey: pid) }
        guard !values.isEmpty else { return nil }
        self.counters = values
        self.timestamp = timestamp
        self.starts = starts
        self.family = family
    }

    /// A process must belong to the same app at both ends of the interval.
    /// Vanished sockets may reset cumulative byte counts. Never subtract
    /// a larger baseline or assume a newly visible PID started at zero.
    public func rates(since old: Self) -> [Int32: Rate]? {
        aggregate(old, via: nil)
    }

    /// Require two complete intervals from the same processes. Use the lower
    /// rate per PID and direction before summing, never a family-wide spike.
    public func sustainedRates(since first: Self, via middle: Self) -> [Int32: Rate]? {
        aggregate(first, via: middle)?.filter { $0.value.total > 0 }
    }

    private func aggregate(_ old: Self, via middle: Self?) -> [Int32: Rate]? {
        let boundary = middle ?? self
        let firstInterval = boundary.timestamp - old.timestamp
        let lastInterval = timestamp - (middle ?? old).timestamp
        guard (2.5...8).contains(firstInterval), (2.5...8).contains(lastInterval) else { return nil }

        func stable(_ pid: Int32) -> Bool {
            guard let birth = starts[pid], birth > 0 else { return false }
            return birth == old.starts[pid] && birth == boundary.starts[pid]
        }
        var result: [Int32: Rate] = [:]
        for (root, pids) in family where stable(root) {
            guard let original = old.family[root], let midway = boundary.family[root] else { continue }
            let shared = Set(pids).intersection(original).intersection(midway)
            for pid in shared where stable(pid) {
                guard let now = counters[pid], let before = old.counters[pid], let split = boundary.counters[pid],
                      now.received >= split.received, split.received >= before.received,
                      now.sent >= split.sent, split.sent >= before.sent else { continue }
                let lastStart = middle == nil ? before : split
                result[root, default: Rate()].received += min(
                    Double(split.received - before.received) / firstInterval,
                    Double(now.received - lastStart.received) / lastInterval)
                result[root, default: Rate()].sent += min(
                    Double(split.sent - before.sent) / firstInterval,
                    Double(now.sent - lastStart.sent) / lastInterval)
            }
        }
        return result
    }
}
