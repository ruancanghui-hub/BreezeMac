import Foundation

/// A short on-device history, recorded only when the user finishes a scan.
/// No individual build hashes or file names are needed to compare weeks.
public struct DeveloperTrends: Codable, Sendable {
    public struct Point: Codable, Sendable {
        public let date: Date
        public let partial: Bool
        public let totals: [String: Int64]
        public var bytes: Int64 { totals.values.reduce(0, +) }

        public init(date: Date, totals: [String: Int64], partial: Bool = false) {
            self.partial = partial
            self.date = date
            self.totals = totals
        }
    }

    public private(set) var days: [Point] = []
    public init() {}

    public mutating func record(_ point: Point, calendar: Calendar = .current) {
        days.removeAll { $0.date >= point.date || calendar.isDate($0.date, inSameDayAs: point.date) }
        days = Array((days + [point]).suffix(35))
    }

    /// Keep the baseline stable even when the user rescans several times today.
    /// Do not extrapolate a week's usage from a single measurement.
    public func week(before date: Date, calendar: Calendar = .current) -> Point? {
        days.last {
            let distance = calendar.dateComponents([.day], from: calendar.startOfDay(for: $0.date),
                                                   to: calendar.startOfDay(for: date)).day ?? 0
            return (7...13).contains(distance)
        }
    }

    public static func delta(from: Point, to: Point) -> [String: Int64] {
        Dictionary(uniqueKeysWithValues: Set(from.totals.keys).union(to.totals.keys).map {
            ($0, to.totals[$0, default: 0] - from.totals[$0, default: 0])
        })
    }
}

public enum DeveloperCapacity {
    /// Query the same volume before and after. Concurrent writes may mask a change.
    public static func available(_ root: URL) -> Int64? {
        var value = statfs()
        guard root.isFileURL, statfs(root.path, &value) == 0 else { return nil }
        return Int64(value.f_bavail) * Int64(value.f_bsize)
    }
}

public enum DeveloperDiskImage {
    /// Docker Desktop's VM image includes application state and volumes. Only
    /// account for allocated blocks; never start a daemon or open a context.
    public static func inspect(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               excluding: [URL]) -> Int64? {
        let scope = DiagnosticScope(home: home, excluding: excluding)
        for ext in ["raw", "qcow2"] {
            let path = "Library/Containers/com.docker.docker/Data/vms/0/data/Docker." + ext
            if let (_, node) = scope.locate(path, file: true) { return Int64(node.st_blocks) * 512 }
        }
        return nil
    }
}
