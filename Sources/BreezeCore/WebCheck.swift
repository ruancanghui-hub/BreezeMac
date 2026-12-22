import Foundation

/// The probe deliberately has no user-supplied destination or access to browser history.
public enum WebTarget: String, CaseIterable, Sendable, Identifiable {
    case apple = "www.apple.com"
    case microsoft = "www.microsoft.com"
    public var id: String { rawValue }
    public var url: URL { URL(string: "https://\(rawValue)/")! }
}

public enum WebFailure: String, Sendable {
    case offline = "未联网", dns = "解析失败", timeout = "超时", trust = "安全连接失败"
    case status = "站点未接受请求", other = "连接失败"

    static func from(_ code: URLError.Code) -> Self {
        switch code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: .offline
        case .cannotFindHost, .dnsLookupFailed: .dns
        case .timedOut: .timeout
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRequired, .clientCertificateRejected: .trust
        default: .other
        }
    }
}

public struct WebReading: Sendable {
    public let target: WebTarget
    public let responseMS: Double?
    public let dnsMS: Double?
    public let connectMS: Double?
    public let failure: WebFailure?
    public let viaProxy: Bool

    public init(target: WebTarget, responseMS: Double? = nil, dnsMS: Double? = nil,
                connectMS: Double? = nil, viaProxy: Bool = false, failure: WebFailure? = nil) {
        self.target = target
        self.viaProxy = viaProxy
        if failure == nil, let responseMS, responseMS.isFinite, responseMS > 0 {
            self.failure = nil
            self.responseMS = responseMS
            // A proxy may resolve the destination itself. Its local setup timings
            // cannot be interpreted as resolution or connection to the destination.
            self.dnsMS = viaProxy ? nil : dnsMS.flatMap { $0.isFinite && $0 >= 0 && $0 <= responseMS ? $0 : nil }
            self.connectMS = viaProxy ? nil : connectMS.flatMap { $0.isFinite && $0 >= 0 && $0 <= responseMS ? $0 : nil }
        } else {
            self.failure = failure ?? .other
            self.responseMS = nil
            self.dnsMS = nil
            self.connectMS = nil
        }
    }
}

public struct WebCheck: Sendable {
    public static let rounds = 3
    public let readings: [WebReading]
    public let date: Date
    public init(_ readings: [WebReading], date: Date = Date()) {
        self.readings = readings
        self.date = date
    }

    public var successful: Int { readings.filter { $0.failure == nil }.count }
    public var response: Double? { Self.median(readings.compactMap(\.responseMS)) }
    public var lookup: Double? { Self.median(readings.compactMap(\.dnsMS)) }
    public var connection: Double? { Self.median(readings.compactMap(\.connectMS)) }
    public var hasProxy: Bool { readings.contains(where: \.viaProxy) }

    public func site(_ target: WebTarget) -> WebCheck {
        WebCheck(readings.filter { $0.target == target }, date: date)
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    public enum Finding: Equatable {
        case insufficient, offline, trust, resolution, unreachable, partial, slowLookup, waiting, variable, responsive
    }
    // These are triage cues for two specific sites, not universal network grades.
    public var finding: Finding {
        let sites = WebTarget.allCases.map(site)
        guard sites.allSatisfy({ $0.readings.count == Self.rounds }) else { return .insufficient }
        let failures = readings.compactMap(\.failure)
        if failures.contains(.trust) { return .trust }
        if failures.allSatisfy({ $0 == .offline }) && successful == 0 { return .offline }
        if !hasProxy && sites.allSatisfy({ $0.readings.filter { $0.failure == .dns }.count >= 2 }) {
            return .resolution
        }
        guard let response else { return .unreachable }
        if !failures.isEmpty { return .partial }
        if !hasProxy && sites.allSatisfy({ $0.readings.compactMap(\.dnsMS).filter { $0 >= 150 }.count >= 2 }) {
            return .slowLookup
        }
        if sites.allSatisfy({ ($0.response ?? 0) >= 800 }) { return .waiting }
        if sites.contains(where: { site in
            let times = site.readings.compactMap(\.responseMS)
            guard let high = times.max(), let low = times.min() else { return false }
            return high - low > 350 && high > 2 * low
        }) { return .variable }
        if response >= 800 || sites.contains(where: { ($0.response ?? 0) >= 800 }) { return .waiting }
        return .responsive
    }

    /// Compare like-for-like sets only. Missing requests must not look like a speedup.
    public func difference(from previous: WebCheck) -> Double? {
        guard let now = response, let before = previous.response,
              WebTarget.allCases.allSatisfy({ target in
                  let a = site(target), b = previous.site(target)
                  return a.readings.count == Self.rounds && b.readings.count == Self.rounds &&
                      a.successful == Self.rounds && b.successful == Self.rounds &&
                      Set((a.readings + b.readings).map(\.viaProxy)).count == 1
              }) else { return nil }
        return now - before
    }
}
