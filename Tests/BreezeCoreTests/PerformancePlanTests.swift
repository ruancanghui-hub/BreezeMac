import XCTest
@testable import BreezeCore

final class PerformancePlanTests: XCTestCase {
    private let active = BackgroundLoad(id: 42, name: "Transfer", load: AppLoad(cpuSamples: [16, 10, 2], memory: 500), active: true)
    private let large = BackgroundLoad(id: 45, name: "Renderer", load: AppLoad(cpuSamples: [0, 1, 0], memory: 1 << 30))

    private func plan(cpu: Double? = 9, pressure: SpeedDiagnosis.Pressure? = .normal,
                      hot: Bool = false, free: Int64 = 50_000_000_000, power: Bool = false,
                      swap: UInt64 = 0, hasDisk: Bool = true) -> PerformancePlan {
        let report = SpeedDiagnosis(cpuSamples: [cpu, cpu, cpu], used: 14 << 30, pressure: pressure, hot: hot,
                                    diskFree: free, diskTotal: 100_000_000_000,
                                    intervals: Array(repeating: .init(incoming: swap, outgoing: 0), count: 3))
        return PerformancePlan(report: report, background: [large, active], lowPower: power, hasDisk: hasDisk)
    }

    func testBusyProcessAndHighFootprintAloneDoNotCallForAction() {
        XCTAssertEqual(plan().focus, active)
        XCTAssertEqual(plan().steps, [])
        XCTAssertEqual(plan(power: true).steps, [.power])
    }

    func testPressureAndSwapProduceOneMemoryStepAheadOfDisk() {
        let result = plan(pressure: .warning, free: 10, swap: 32 << 20)
        XCTAssertEqual(result.steps, [.memory, .disk])
        XCTAssertEqual(result.focus, large)
        XCTAssertEqual(plan(swap: 32 << 20).steps, [.memory])
    }

    func testDoNotSuggestIncreasingPowerWhenHot() {
        let result = plan(cpu: 91, pressure: .warning, hot: true, free: 0, power: true)
        XCTAssertEqual(result.steps, [.coolDown, .memory, .cpu, .disk])
        XCTAssertEqual(result.focus, active)
    }

    func testIncompleteSystemReadingsNeedVerification() {
        XCTAssertEqual(plan(cpu: nil).steps, [.checkReadings])
        XCTAssertEqual(plan(hasDisk: false).steps, [.checkReadings])
    }

    func testProtectRemoteAndVPNConnectionsByBundleBoundary() {
        XCTAssertTrue(PerformancePlan.protectsConnection("com.netease.UURemote"))
        XCTAssertTrue(PerformancePlan.protectsConnection("io.github.clash-verge-rev.clash-verge-rev"))
        XCTAssertFalse(PerformancePlan.protectsConnection("com.netease.uuremoteExtra"))
        XCTAssertFalse(PerformancePlan.protectsConnection("com.example.app"))
    }

    func testJobMappingRequiresAnExactLabelAndLiveStableParent() throws {
        typealias Node = StartupActivity.Identity
        let child = Node(pid: 11, born: 150)
        let parent = Node(pid: 22, born: 80)
        let chain = [child, parent]
        let table = "PID\tStatus\tLabel\n22\t0\torg.agent\n-\t0\torg.idle\n33\t0\torg.other"
        func match(_ after: [Node], labels: [String] = ["org.agent", "org.idle"]) throws -> StartupActivity {
            try XCTUnwrap(StartupActivity(output: table, labels: labels, before: [chain], after: [after]))
        }
        XCTAssertEqual(try match(chain).running, 1)
        XCTAssertEqual(try match(chain).sources, [11: "org.agent"])
        XCTAssertTrue(try match([child, Node(pid: 22, born: 83)]).sources.isEmpty)
        XCTAssertTrue(try match([Node(pid: 11, born: 200), parent]).sources.isEmpty)
        XCTAssertTrue(try match(chain, labels: ["org.agen", "org.idle"]).sources.isEmpty)
        XCTAssertTrue(try match(chain, labels: ["org.agent", "org.agent"]).sources.isEmpty)
        XCTAssertNil(StartupActivity(output: "permission denied", labels: [], before: [], after: []))
    }
}
