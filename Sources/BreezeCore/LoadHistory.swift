import Foundation

/// A bounded, in-memory history of system-level signals. No app names or document paths.
public struct LoadHistory: Sendable {
    public enum Reason: String, Sendable {
        case heat = "温度偏高", pressure = "内存压力偏高", swap = "内存交换活跃", cpu = "CPU 持续繁忙"
    }
    public struct Episode: Sendable, Identifiable {
        public let start: Date
        public fileprivate(set) var last: Date
        public let reason: Reason
        public fileprivate(set) var peakCPU: Double?
        public var id: Date { start }
    }

    public private(set) var events: [Episode] = []
    public private(set) var active: Reason?
    private var lastTime: Date?
    private var lastSwap: SpeedDiagnosis.Traffic?
    private var hotCPU = 0
    private var swapBytes: Int64 = 0

    public init() {}

    public mutating func record(at date: Date, cpu: Double?, pressure: SpeedDiagnosis.Pressure?,
                                hot: Bool, swap: SpeedDiagnosis.Traffic?) {
        let elapsed = lastTime.map { date.timeIntervalSince($0) }
        if let elapsed, elapsed <= 0 { self = LoadHistory() }
        if elapsed == nil || (elapsed ?? 0) > 6 {
            hotCPU = 0
            lastSwap = nil
            swapBytes = 0
            active = nil
        }
        events.removeAll { date.timeIntervalSince($0.last) > 600 }
        let incoming = swap?.delta(from: lastSwap)?.bytes ?? 0
        let busySwap = incoming >= 8 << 20 && swapBytes >= 8 << 20 && incoming >= (64 << 20) - swapBytes
        swapBytes = incoming
        lastSwap = swap
        lastTime = date
        hotCPU = (cpu ?? 0) > 80 ? min(3, hotCPU + 1) : 0

        let reason: Reason?
        if hot { reason = .heat }
        else if pressure == .critical || pressure == .warning { reason = .pressure }
        else if busySwap { reason = .swap }
        else if hotCPU == 3 { reason = .cpu }
        else { reason = nil }

        defer { active = reason }
        guard let reason else { return }
        if active == reason, let index = events.indices.last {
            events[index].last = date
            if let cpu { events[index].peakCPU = max(events[index].peakCPU ?? 0, cpu) }
        } else {
            events.append(Episode(start: date, last: date, reason: reason, peakCPU: cpu))
            if events.count > 200 { events.removeFirst() }
        }
    }
}
