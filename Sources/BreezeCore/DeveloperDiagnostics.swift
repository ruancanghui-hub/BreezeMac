import Darwin
import Foundation

/// Local metadata only. The log's contents are never opened or copied.
public struct SimulatorLogSample: Sendable, Equatable {
    public let url: URL
    public let length: Int64
    public let modified: Date
    public let time: Date
    let device: dev_t
    let inode: ino_t

    public func growth(since earlier: Self?) -> Int64? {
        guard let earlier, url == earlier.url, device == earlier.device, inode == earlier.inode,
              time > earlier.time, length >= earlier.length, modified >= earlier.modified else { return nil }
        return length - earlier.length
    }

    public static func read(previous: Bool = false, excluding: [URL] = [],
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self? {
        let scope = DiagnosticScope(home: home, excluding: excluding)
        let path = "Library/Logs/CoreSimulator/" + (previous ? "CoreSimulator.prev.log" : "CoreSimulator.log")
        guard let (url, info) = scope.locate(path, file: true) else { return nil }
        return Self(url: url, length: info.st_size, modified: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)),
                    time: Date(), device: info.st_dev, inode: info.st_ino)
    }

    /// lsof output is limited to process names and descriptor access. An empty
    /// result isn't proof that a log is idle. Never use it as permission to remove.
    @MainActor public func activeWriters() async -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.environment = [:]
        process.arguments = ["-nP", "-Fpcfa", "--", url.path]
        guard let result = try? await BoundedNetworkProcess(process: process, timeout: .seconds(3)).read(maxBytes: 32_768),
              let raw = String(data: result, encoding: .utf8) else { return [] }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_ino == inode, info.st_dev == device else { return [] }
        return Self.parseWriters(raw)
    }

    static func parseWriters(_ text: String) -> [String] {
        var writers = Set<String>()
        var command: String?
        for line in text.split(separator: "\n") {
            switch line.first {
            case "p": command = nil
            case "c": command = String(line.dropFirst().prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
            case "a" where line == "aw" || line == "au":
                if let command, !command.isEmpty { writers.insert(command) }
            default: break
            }
        }
        return writers.sorted()
    }
}

/// A fixed ten-second sampling interval. Sleep, rotation, truncation and stale
/// observations break the streak so a gap never counts as continuous growth.
public struct SimulatorLogTrend: Sendable {
    public private(set) var samples: [SimulatorLogSample] = []
    public private(set) var lastAlert: Date?
    public var current: SimulatorLogSample? { samples.last }
    public var growth: Int64? { current?.growth(since: samples.first) }
    public var seconds: Double { (current?.time.timeIntervalSince(samples.first?.time ?? .now) ?? 0) }

    public init(lastAlert: Date? = nil) { self.lastAlert = lastAlert }

    @discardableResult
    public mutating func append(_ sample: SimulatorLogSample?, alerts: Bool) -> Bool {
        guard let sample else { samples = []; return false }
        if let old = current, sample.growth(since: old) == nil || !(8...17).contains(sample.time.timeIntervalSince(old.time)) {
            samples = []
        }
        samples.append(sample)
        if samples.count > 4 { samples.removeFirst() }
        guard alerts, samples.count == 4, sample.length > 1_000_000_000,
              zip(samples, samples.dropFirst()).allSatisfy({ $1.length > $0.length }),
              sample.time.timeIntervalSince(lastAlert ?? .distantPast) >= 86_400 else { return false }
        lastAlert = sample.time
        return true
    }
}

/// Only duration and grouping fields from the Xcode build-manifest index are
/// surfaced. The user explicitly chooses comparable samples for one project.
public struct DeveloperBuild: Sendable, Identifiable {
    public let project: URL
    public let scheme: String
    public let started: Date
    public let duration: TimeInterval
    public var id: String { project.path + "/" + key }
    private let key: String

    static func decode(_ data: Data, project: URL, now: Date) -> [Self] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let rows = plist["logs"] as? [String: Any] else { return [] }
        return rows.compactMap { key, value in
            guard let row = value as? [String: Any],
                  let type = row["domainType"] as? String, type == "Xcode.IDEActivityLogDomainType.BuildLog",
                  let start = row["timeStartedRecording"] as? Double,
                  let end = row["timeStoppedRecording"] as? Double,
                  start > 0, end <= now.timeIntervalSinceReferenceDate, end > start, end - start < 86_400,
                  (row["hasBeenCancelled"] as? Bool) != true,
                  (row["totalNumberOfErrors"] as? Int ?? 0) == 0 else { return nil }
            let scheme = (row["schemeIdentifier-schemeName"] as? String) ?? (row["schemeName"] as? String) ?? ""
            return Self(project: project, scheme: scheme, started: Date(timeIntervalSinceReferenceDate: start),
                        duration: end - start, key: key)
        }.sorted { $0.started > $1.started }
    }
}

public struct BuildComparison: Sendable {
    public enum Phase: String, CaseIterable, Sendable { case skip = "未选", cold = "首次重建", before = "调整前", after = "调整后" }
    public let before, after, cold: [Double]
    public let tooEarly: Bool
    public let beforeMedian, afterMedian: Double?
    public var changePercent: Double? {
        guard !tooEarly, let beforeMedian, let afterMedian else { return nil }
        let result = (afterMedian - beforeMedian) * 100 / beforeMedian
        return result.isFinite ? result : nil
    }
    public init(builds: [DeveloperBuild], choices: [String: Phase]) {
        var seen = Set<String>()
        let selected = builds.filter { choices[$0.id, default: .skip] != .skip && seen.insert($0.id).inserted }
        let baseline = selected.filter { choices[$0.id] == .before }
        let comparison = selected.filter { choices[$0.id] == .after }
        let rebuild = selected.filter { choices[$0.id] == .cold }
        let lastBefore = baseline.map { $0.started.addingTimeInterval($0.duration) }.max()
        let firstAfter = comparison.map(\.started).min()
        if let lastBefore, let firstAfter { tooEarly = lastBefore > firstAfter }
        else { tooEarly = false }
        before = baseline.map(\.duration)
        after = comparison.map(\.duration)
        cold = rebuild.map(\.duration)
        let same = selected.allSatisfy { $0.project == selected.first?.project && $0.scheme == selected.first?.scheme }
        beforeMedian = same ? Self.median(before) : nil
        afterMedian = same ? Self.median(after) : nil
    }

    private static func median(_ values: [Double]) -> Double? {
        guard values.count >= 3 else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return (sorted[middle] + sorted[(sorted.count - 1) / 2]) / 2
    }
}
