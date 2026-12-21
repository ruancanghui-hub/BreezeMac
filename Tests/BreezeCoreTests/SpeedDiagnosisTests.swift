import XCTest
@testable import BreezeCore

final class SpeedDiagnosisTests: XCTestCase {
    private typealias Traffic = SpeedDiagnosis.Traffic
    private let mib: UInt64 = 1 << 20

    private func swap(_ incoming: UInt64, _ outgoing: UInt64 = 0) -> Traffic {
        Traffic(incoming: incoming * mib, outgoing: outgoing * mib)
    }

    private func report(cpu: [Double?] = [10, 20, 30], used: Int64? = 1 << 30,
                        pressure: SpeedDiagnosis.Pressure? = .normal, hot: Bool = false,
                        free: Int64 = 50_000_000_000, total: Int64 = 500_000_000_000,
                        intervals: [Traffic?] = []) -> SpeedDiagnosis {
        SpeedDiagnosis(cpuSamples: cpu, used: used, pressure: pressure, hot: hot,
                       diskFree: free, diskTotal: total, intervals: intervals)
    }

    func testIncompleteMeasurementsStayUnknown() {
        let partial = report(cpu: [99, nil, 90], used: nil, pressure: nil,
                             intervals: [swap(100), nil, swap(100)])
        XCTAssertNil(partial.cpu)
        XCTAssertNil(partial.traffic)
        XCTAssertNil(partial.used)
        XCTAssertNil(partial.pressure)
        XCTAssertTrue(partial.signals.isEmpty)
        XCTAssertEqual(partial.headline, "部分负载数据不可用")
        for invalid in [Double.nan, .infinity, -1, 101] {
            XCTAssertNil(report(cpu: [99, invalid, 99]).cpu)
        }
    }

    func testOnlyNewSwapTrafficCountsAndResetsAreIgnored() {
        let historical = swap(32_000, 64_000)
        XCTAssertNil(historical.delta(from: nil))
        XCTAssertNil(swap(31_999, 64_100).delta(from: historical))
        XCTAssertNil(swap(32_100, 63_999).delta(from: historical))
        XCTAssertEqual(swap(32_001, 64_002).delta(from: historical), swap(1, 2))
        let idle = historical.delta(from: historical)
        let result = report(pressure: nil, intervals: [idle, idle, idle])
        XCTAssertEqual(result.traffic, swap(0))
        XCTAssertTrue(result.signals.isEmpty)
        XCTAssertEqual(result.headline, "这次采样没有明显瓶颈")
        XCTAssertEqual(Traffic(incoming: .max, outgoing: 1).bytes, Int64.max)
    }

    func testSingleSpikeDoesNotTriggerSustainedLoad() {
        let spike = report(cpu: [100, 79, 79], intervals: [swap(100), swap(7), swap(7)])
        XCTAssertEqual(spike.cpu, 86)
        XCTAssertTrue(spike.signals.isEmpty)
        XCTAssertTrue(report(intervals: [swap(32), swap(31), swap(0)]).signals.isEmpty)
    }

    func testInvalidTrafficSumsStayUnknown() {
        for invalid in [Traffic(incoming: .max, outgoing: 0), Traffic(incoming: 0, outgoing: .max)] {
            let result = report(intervals: [swap(8, 8), invalid, swap(64, 64)])
            XCTAssertNil(result.traffic)
            XCTAssertFalse(result.signals.contains(.swap))
        }
    }

    func testSignalsUseInclusiveThresholdsAndStablePriority() {
        let result = report(cpu: [80, 5, 80], pressure: .critical, hot: true,
                            free: 1, intervals: [swap(4, 4), swap(0), swap(0, 56)])
        XCTAssertEqual(result.cpu, 55)
        XCTAssertEqual(result.traffic, swap(4, 60))
        XCTAssertEqual(result.signals, [.heat, .memory, .swap, .cpu, .disk])
        XCTAssertEqual(result.headline, SpeedDiagnosis.Signal.heat.rawValue)
        XCTAssertEqual(report(cpu: [], pressure: .warning).signals, [.memory])
    }

    func testDiskThresholdHasAbsoluteCapAndRequiresValidCapacity() {
        XCTAssertTrue(report(free: 0, total: 0).signals.isEmpty)
        XCTAssertTrue(report(free: 20_000_000_000).signals.isEmpty)
        XCTAssertTrue(report(free: 8_000_000_000, total: 80_000_000_000).signals.isEmpty)
        XCTAssertEqual(report(free: 7_999_999_999, total: 80_000_000_000).signals, [.disk])
    }

    func testAppUsageAllowsMulticoreValuesAndRequiresRepeatedActivity() {
        let busy = AppLoad(cpuSamples: [350, 25, 0], memory: nil)
        XCTAssertEqual(busy.cpu, 125)
        XCTAssertTrue(busy.sustainedCPU)
        XCTAssertTrue(busy.noteworthy)
        XCTAssertFalse(busy.large)
        let spike = AppLoad(cpuSamples: [350, 24, 24], memory: (512 << 20) - 1)
        XCTAssertFalse(spike.noteworthy)
    }

    func testAppFootprintRemainsUsefulWithoutCPUData() {
        let large = AppLoad(cpuSamples: [25, 25, nil], memory: 512 << 20)
        XCTAssertNil(large.cpu)
        XCTAssertFalse(large.sustainedCPU)
        XCTAssertTrue(large.large)
        XCTAssertTrue(large.noteworthy)
        XCTAssertFalse(AppLoad(cpuSamples: [], memory: nil).noteworthy)
    }
}
