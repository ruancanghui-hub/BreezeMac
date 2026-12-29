import Foundation

/// Advice for one short, local observation. Missing counters never imply zero use.
public struct CareAssessment: Equatable, Sendable {
    public let title: String
    public let detail: String
    public let attention: Bool

    public init(title: String, detail: String, attention: Bool = false) {
        self.title = title
        self.detail = detail
        self.attention = attention
    }

    public static func memory(pressure: SpeedDiagnosis.Pressure?,
                              first: SpeedDiagnosis.Traffic?, second: SpeedDiagnosis.Traffic?,
                              firstInterval: Double, secondInterval: Double) -> Self {
        let level = pressure.map { "压力" + $0.rawValue }
        let high = pressure == .warning || pressure == .critical
        let inspect = "点「智能提速」查看高占用应用。"
        guard let first, let second,
              (0.8...3).contains(firstInterval), (0.8...3).contains(secondInterval) else {
            return Self(title: level ?? "内存读数不全",
                        detail: "换页采样不完整，" + inspect, attention: high)
        }
        let a = Double(first.bytes), b = Double(second.bytes)
        let rate = (a + b) / (firstInterval + secondInterval)
        // Match LoadHistory's 8 MiB per 3 s and 64 MiB per 6 s thresholds.
        // A single burst when opening an app should not suggest closing it.
        let active = min(a / firstInterval, b / secondInterval) >= Double(8 << 20) / 3
            && rate >= Double(64 << 20) / 6
        let exchange = "交换 " + formattedRate(rate)
        if high || active {
            return Self(title: high ? (level ?? exchange) : exchange,
                        detail: (high ? exchange : "连续换页") + "，" + inspect, attention: true)
        }
        guard let level else {
            return Self(title: exchange, detail: "未读到系统压力，卡顿时点「智能提速」。")
        }
        return Self(title: level, detail: exchange + "，暂时无需退出应用。")
    }

    public static func network(link: NetworkLinkSnapshot, traffic: LinkTraffic?,
                               capacity: LinkCapacity? = nil, now: Date = Date()) -> Self {
        if link.status == .offline || link.status == .needsConnection {
            return Self(title: link.title, detail: link.advice, attention: true)
        }
        if link.weakSignal || link.supportsDNS == false {
            return Self(title: link.title, detail: link.advice, attention: true)
        }
        guard let traffic, traffic.receivedBps.isFinite, traffic.sentBps.isFinite,
              traffic.receivedBps >= 0, traffic.sentBps >= 0, traffic.errors >= 0 else {
            return Self(title: "网卡读数不全", detail: "连接稳定后，点「网络加速」联网检查。")
        }
        let rates = "↓" + formattedRate(traffic.receivedBps) + "  ↑" + formattedRate(traffic.sentBps)
        if traffic.errors > 0 {
            return Self(title: rates, detail: "网卡新增 \(traffic.errors) 次错误，请检查连接后复测。", attention: true)
        }
        if link.isConstrained == true || link.isExpensive == true {
            return Self(title: rates, detail: "当前网络受限或按流量计费，建议暂缓大文件传输。")
        }
        // Only compare against a recent full-load test that the user initiated.
        // A single spike, a VPN or a different path is not evidence of contention.
        if !traffic.tunnelActive, let lower = traffic.sustained, let capacity,
           (0...600).contains(now.timeIntervalSince(capacity.measured)),
           NetworkAssessment.similar(link, capacity.link) {
            func high(_ bytes: Double, _ mbps: Double?) -> Bool {
                guard let mbps, mbps > 0 else { return false }
                return bytes >= mbps * 125_000 * 0.75
            }
            if high(lower.sent, capacity.quality.uploadMbps) {
                return Self(title: rates, detail: "两段上传均达最近实测的 75% 以上。可先暂停云同步。", attention: true)
            }
            if high(lower.received, capacity.quality.downloadMbps) {
                return Self(title: rates, detail: "两段下载均达最近实测的 75% 以上。可先暂停大文件下载。", attention: true)
            }
        }
        return Self(title: rates, detail: "网卡无新增错误。网页慢时点「网络加速」。")
    }

    private static func formattedRate(_ bytes: Double) -> String {
        if bytes < 1 { return bytes == 0 ? "0 B/s" : "<1 B/s" }
        let (divisor, unit): (Double, String)
        switch bytes {
        case 1e9...: (divisor, unit) = (1e9, "GB/s")
        case 1e6...: (divisor, unit) = (1e6, "MB/s")
        case 1e3...: (divisor, unit) = (1e3, "KB/s")
        default: (divisor, unit) = (1, "B/s")
        }
        let rate = bytes / divisor
        return String(format: rate >= 10 || divisor == 1 ? "%.0f" : "%.1f", rate) + " " + unit
    }
}
