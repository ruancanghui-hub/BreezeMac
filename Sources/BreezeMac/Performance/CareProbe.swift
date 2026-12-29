import BreezeCore
import Foundation

struct CareSnapshot: Sendable {
    let memory: CareAssessment
    let network: CareAssessment
}

/// No external probes, app enumeration, commands or settings changes.
enum CareProbe {
    static func sample(capacity: LinkCapacity? = nil) async -> CareSnapshot {
        async let traffic = LinkTraffic.measure()
        async let link = NetworkLinkProbe.collect()
        let memory = await measureMemory()
        let first = await link
        var reference = capacity
        if capacity != nil {
            let last = await NetworkLinkProbe.collect()
            if !NetworkAssessment.similar(first, last) { reference = nil }
        }
        return await CareSnapshot(memory: memory, network: .network(link: first, traffic: traffic, capacity: reference))
    }

    private static func measureMemory() async -> CareAssessment {
        do {
            try Task.checkCancellation()
            let start = SystemSample.read(.init())
            let time = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(1200))
            let middle = SystemSample.read(.init())
            let split = ContinuousClock.now
            try await Task.sleep(for: .milliseconds(1200))
            let last = SystemSample.read(.init())
            let end = ContinuousClock.now
            return .memory(pressure: last.pressure,
                           first: middle.swapCounters?.delta(from: start.swapCounters),
                           second: last.swapCounters?.delta(from: middle.swapCounters),
                           firstInterval: seconds(time.duration(to: split)),
                           secondInterval: seconds(split.duration(to: end)))
        } catch {
            return CareAssessment(title: "采样中断", detail: "可在「智能提速」重新检测。")
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
