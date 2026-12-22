import Foundation

/// The modes change review thresholds and ranking, never system network policy.
public enum NetworkGoal: String, CaseIterable, Sendable {
    case browsing = "日常上网"
    case call = "视频会议"
    case download = "大文件下载"

    public var hint: String {
        switch self {
        case .browsing: "排查持续占用上传和下载带宽的应用。"
        case .call: "优先排查持续上传，减少与通话争用带宽的任务。"
        case .download: "优先排查其他下载，请保留正在使用的下载应用。"
        }
    }
}

public struct LinkCapacity: Sendable {
    let measured: Date
    let link: NetworkLinkSnapshot
    let quality: LoadedQuality

    public init?(quality: LoadedQuality, start: NetworkLinkSnapshot, end: NetworkLinkSnapshot, date: Date = Date()) {
        guard start.status == .connected, start.interface != .unknown, start.interface != .other,
              NetworkAssessment.similar(start, end),
              (quality.downloadMbps ?? 0) > 0 || (quality.uploadMbps ?? 0) > 0 else { return nil }
        self.measured = date
        self.link = end
        self.quality = quality
    }
}

/// Relative to recently measured capacity when possible. Absolute thresholds
/// are heuristics for review and say nothing about available ISP bandwidth.
public struct BoostPolicy: Sendable {
    public let goal: NetworkGoal
    public let calibrated: Bool
    private let down, up: Double

    public init(_ goal: NetworkGoal, link: NetworkLinkSnapshot, capacity: LinkCapacity? = nil, now: Date = Date()) {
        self.goal = goal
        let calibration = capacity.flatMap { reading -> LoadedQuality? in
            guard (0...600).contains(now.timeIntervalSince(reading.measured)),
                  NetworkAssessment.similar(link, reading.link) else { return nil }
            return reading.quality
        }
        calibrated = calibration != nil
        let limits: (download: Double, upload: Double, downFraction: Double, upFraction: Double)
        switch goal {
        case .browsing: limits = (256_000, 96_000, 0.20, 0.20)
        case .call: limits = (192_000, 48_000, 0.18, 0.08)
        case .download: limits = (128_000, 192_000, 0.08, 0.35)
        }
        func threshold(_ speed: Double?, _ share: Double, _ fallback: Double) -> Double {
            guard let speed, speed > 0, speed.isFinite else { return fallback }
            return max(16_000, speed * 125_000 * share)
        }
        down = threshold(calibration?.downloadMbps, limits.downFraction, limits.download)
        up = threshold(calibration?.uploadMbps, limits.upFraction, limits.upload)
    }

    /// Dimensionless ranking only. A value of one reaches a directional review threshold.
    public func priority(_ rate: TrafficSample.Rate) -> Double {
        guard rate.received.isFinite, rate.sent.isFinite, rate.received >= 0, rate.sent >= 0 else { return 0 }
        return max(rate.received / down, rate.sent / up)
    }

    public func relevant(_ rate: TrafficSample.Rate) -> Bool { priority(rate) >= 1 }
}

extension NetworkAssessment {
    /// Never propose closing an app when failed requests, signal or a path change
    /// are a more immediate concern. Independent manual checks remain available.
    public var canRelieveTraffic: Bool {
        guard !changed, link.status == .connected, !link.weakSignal, link.supportsDNS != false,
              link.interface != .unknown else { return false }
        switch check.finding {
        case .responsive, .waiting, .variable: return true
        default: return false
        }
    }

    public func permitsAction(on latest: NetworkLinkSnapshot, now: Date = Date()) -> Bool {
        canRelieveTraffic && !latest.weakSignal && Self.similar(link, latest) &&
            (0...90).contains(now.timeIntervalSince(check.date))
    }
}

public enum BoostEvidence: String, Equatable, Sendable {
    case improved = "两个站点响应都更快"
    case unchanged = "响应变化不明显"
    case mixed = "两站变化不一致"
    case slower = "两个站点响应都变慢"
    case insufficient = "本次无法对比"

    public static func compare(before: NetworkAssessment, after: NetworkAssessment) -> Self {
        guard after.difference(from: before) != nil,
              before.link.interface != .other, before.link.weakSignal == after.link.weakSignal else {
            return .insufficient
        }
        var signs: [Int] = []
        for site in WebTarget.allCases {
            let start = before.check.site(site)
            let end = after.check.site(site)
            guard let old = start.response, let new = end.response else { return .insufficient }
            // Robust guard against tiny changes or a wide spread in three samples.
            func deviation(_ test: WebCheck, _ center: Double) -> Double {
                let offsets = test.readings.compactMap(\.responseMS).map { abs($0 - center) }.sorted()
                return offsets.count == WebCheck.rounds ? offsets[offsets.count / 2] : .infinity
            }
            let margin = max(25, old * 0.10, deviation(start, old) + deviation(end, new))
            signs.append(abs(new - old) <= margin ? 0 : (new < old ? -1 : 1))
        }
        if signs.allSatisfy({ $0 == -1 }) { return .improved }
        if signs.allSatisfy({ $0 == 1 }) { return .slower }
        if signs.allSatisfy({ $0 == 0 }) { return .unchanged }
        return .mixed
    }
}
