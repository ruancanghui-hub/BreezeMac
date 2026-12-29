import Foundation

/// Match sampled processes to running user jobs. A configuration file alone is
/// never evidence of activity, and an executable name is not a job identifier.
public struct StartupActivity: Equatable, Sendable {
    public struct Identity: Equatable, Sendable {
        let pid: Int32
        let born: UInt64

        public init(pid: Int32, born: UInt64) {
            self.pid = pid
            self.born = born
        }
    }

    public let activeLabels: Set<String>
    public var running: Int { activeLabels.count }
    public let sources: [Int32: String]

    @MainActor public static func read(profile: StartupProfile, background: [BackgroundLoad] = [],
                                       lineage: (BackgroundLoad) -> [Identity] = { _ in [] }) async -> Self? {
        // launchctl list only describes jobs visible to the current session.
        let agents = profile.items.filter(\.isAgent)
        guard !agents.isEmpty else { return nil }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        child.arguments = ["list"]
        let before = background.map(lineage)
        guard let data = try? await BoundedNetworkProcess(process: child, timeout: .seconds(2)).read(maxBytes: 1 << 20),
              let output = String(data: data, encoding: .utf8) else { return nil }
        return Self(output: output, labels: agents.map(\.label), before: before, after: background.map(lineage))
    }

    init?(output: String, labels: [String], before: [[Identity]], after: [[Identity]]) {
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.first?.split(whereSeparator: \.isWhitespace) == ["PID", "Status", "Label"],
              before.count == after.count else { return nil }
        let counts = Dictionary(grouping: labels, by: { $0 })
        var jobs = [Int32: String]()
        var seen = Set<String>()
        for line in lines.dropFirst() {
            let parts = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard parts.count == 3 else { return nil }
            guard let pid = Int32(parts[0]), pid > 1 else { continue }
            let label = String(parts[2])
            guard counts[label]?.count == 1 else { continue }
            guard jobs[pid] == nil, seen.insert(label).inserted else { return nil }
            jobs[pid] = label
        }
        activeLabels = seen
        var matches = [Int32: String]()
        // Only the stable prefix counts. The same PID can belong to a different
        // process by the time launchctl responds.
        for (old, new) in zip(before, after) {
            guard let root = old.first else { continue }
            for (a, b) in zip(old, new) {
                guard a == b, a.pid > 1, a.born > 0 else { break }
                if let label = jobs[a.pid] {
                    matches[root.pid] = label
                    break
                }
            }
        }
        sources = matches
    }
}
