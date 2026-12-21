import Foundation

/// One six-second window. An absent counter must never be interpreted as zero.
public struct SpeedDiagnosis: Equatable, Sendable {
    public enum Pressure: String, Sendable { case normal = "正常", warning = "偏高", critical = "很高" }
    public enum Signal: String, Sendable {
        case heat = "温度偏高", memory = "内存压力偏高", swap = "频繁使用交换空间"
        case cpu = "CPU 持续繁忙", disk = "可用空间不足"
    }
    public struct Traffic: Equatable, Sendable {
        public let incoming, outgoing: UInt64
        public init(incoming: UInt64, outgoing: UInt64) {
            self.incoming = incoming
            self.outgoing = outgoing
        }
        public func delta(from old: Traffic?) -> Traffic? {
            guard let old, incoming >= old.incoming, outgoing >= old.outgoing else { return nil }
            return Traffic(incoming: incoming - old.incoming, outgoing: outgoing - old.outgoing)
        }
        public var bytes: Int64 {
            let sum = incoming.addingReportingOverflow(outgoing)
            return sum.overflow ? .max : Int64(clamping: sum.partialValue)
        }
    }

    public let cpu: Double?
    public let used: Int64?
    public let pressure: Pressure?
    public let traffic: Traffic?
    public let signals: [Signal]
    public var headline: String {
        if let first = signals.first { return first.rawValue }
        return cpu == nil || used == nil || (pressure == nil && traffic == nil)
            ? "部分负载数据不可用" : "这次采样没有明显瓶颈"
    }
    public var suggestion: String {
        switch signals.first {
        case .heat: return "先暂停渲染或编译等重负载任务，等温度回落后再测。"
        case .memory, .swap: return "优先暂存不用的浏览器标签，或退出暂时不用的大型应用。"
        case .cpu: return "核对连续占用 CPU 的应用。若正在编译或导出，可等待任务结束。"
        case .disk: return "在「文件整理」中查看大文件，确认用途后再处理。"
        case nil:
            if cpu == nil || used == nil || (pressure == nil && traffic == nil) {
                return "可在「活动监视器」中核对 CPU 与内存压力。"
            }
            return "暂时无需退出应用。卡顿再现时重新检测，更容易找到原因。"
        }
    }

    /// Heuristics, not macOS pressure thresholds. Require repeated activity to avoid
    /// classifying a short launch spike or historical swap usage as a current problem.
    public init(cpuSamples: [Double?], used: Int64?, pressure: Pressure?, hot: Bool,
                diskFree: Int64, diskTotal: Int64, intervals: [Traffic?]) {
        let readings = cpuSamples.compactMap { $0 }.filter { $0.isFinite && (0...100).contains($0) }
        cpu = readings.count == 3 ? readings.reduce(0, +) / 3 : nil
        self.used = used
        self.pressure = pressure
        let traffic = intervals.compactMap { $0 }
        self.traffic = traffic.count == 3 ? traffic.reduce(Optional(Traffic(incoming: 0, outgoing: 0))) { sum, item in
            guard let sum else { return nil }
            let nextIn = sum.incoming.addingReportingOverflow(item.incoming)
            let nextOut = sum.outgoing.addingReportingOverflow(item.outgoing)
            guard !nextIn.overflow, !nextOut.overflow else { return nil }
            return Traffic(incoming: nextIn.partialValue, outgoing: nextOut.partialValue)
        } : nil
        var reasons = [Signal]()
        if hot { reasons.append(.heat) }
        if pressure == .warning || pressure == .critical { reasons.append(.memory) }
        if let total = self.traffic, total.bytes >= 64 * 1024 * 1024,
           traffic.filter({ $0.bytes >= 8 * 1024 * 1024 }).count >= 2 { reasons.append(.swap) }
        if cpu != nil && readings.filter({ $0 >= 80 }).count >= 2 { reasons.append(.cpu) }
        if diskTotal > 0 && diskFree < min(diskTotal / 10, 20_000_000_000) { reasons.append(.disk) }
        self.signals = reasons
    }
}

public struct AppLoad: Equatable, Sendable {
    public let cpu: Double?
    public let memory: Int64?
    public let sustainedCPU: Bool
    public var large: Bool { (memory ?? 0) >= 512 * 1024 * 1024 }
    public var noteworthy: Bool { sustainedCPU || large }

    public init(cpuSamples: [Double?], memory: Int64?) {
        let valid = cpuSamples.compactMap { $0 }.filter { $0.isFinite && $0 >= 0 }
        self.cpu = valid.count == 3 ? valid.reduce(0, +) / 3 : nil
        sustainedCPU = self.cpu != nil && valid.filter { $0 >= 25 }.count >= 2
        self.memory = memory
    }
}
