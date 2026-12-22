import Foundation
import CoreFoundation

/// The only fields retained from networkQuality's concurrent upload/download test.
/// The system reports capacity in bits per second, idle latency in milliseconds and
/// responsiveness in round trips per minute (RPM). It may omit individual metrics.
public struct LoadedQuality: Equatable, Sendable {
    public let downloadMbps: Double?
    public let uploadMbps: Double?
    public let rpm: Double?
    public let idleMilliseconds: Double?

    public init?(json: Data) {
        guard !json.isEmpty, json.count <= Self.maxBytes,
              let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
        else { return nil }

        func value(_ key: String) -> Double? {
            let number: Double?
            if let n = object[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                number = n.doubleValue
            } else if let s = object[key] as? String {
                number = Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                number = nil
            }
            guard let number, number.isFinite, number >= 0 else { return nil }
            return number
        }

        // A failed run can include partial counters. Never present them as a result.
        if let code = object["error_code"], !(code is NSNull), value("error_code") != 0 { return nil }
        if let domain = object["error_domain"] as? String, !domain.isEmpty { return nil }
        downloadMbps = value("dl_throughput").map { $0 / 1_000_000 }
        uploadMbps = value("ul_throughput").map { $0 / 1_000_000 }
        rpm = value("responsiveness").flatMap { $0 > 0 ? $0 : nil }
        idleMilliseconds = value("base_rtt") ?? value("base_rt")
        guard downloadMbps != nil || uploadMbps != nil || rpm != nil || idleMilliseconds != nil else {
            return nil
        }
    }

    static let maxBytes = 1_048_576

    /// Suggestions only. One test to one server cannot establish the cause of a delay.
    public var suggestion: String {
        if let idleMilliseconds, idleMilliseconds >= 100 {
            return "空闲时延也较长。试着靠近路由器或改用网线，再复测同一网络。"
        }
        guard let rpm else { return "本次未取得负载响应数据，单看下载速度无法判断通话是否顺畅。" }
        if rpm < 200 {
            return "网络繁忙时响应较慢。先暂停云盘同步、大文件下载，再复测负载响应。"
        }
        return "负载响应越高越好。若仅部分网站打开慢，可对照其他网站的访问耗时。"
    }
}
