import XCTest
@testable import BreezeCore

final class LoadHistoryTests: XCTestCase {
    private var history = LoadHistory()
    private func record(_ second: Int, cpu: Double? = nil, swap: UInt64? = nil,
                        pressure: SpeedDiagnosis.Pressure? = .normal, hot: Bool = false) {
        history.record(at: Date(timeIntervalSince1970: Double(second)), cpu: cpu, pressure: pressure,
                       hot: hot, swap: swap.map { .init(incoming: $0 << 20, outgoing: 0) })
    }

    func testMergeContinuousLoadAndExpireOldEvents() {
        record(0, cpu: 90)
        record(3, cpu: 87)
        XCTAssertNil(history.active)
        record(6, cpu: 91)
        record(9, cpu: 99)
        XCTAssertEqual(history.events.count, 1)
        XCTAssertEqual(history.events.first?.peakCPU, 99)
        record(12, cpu: 30)
        XCTAssertNil(history.active)
        record(16, pressure: .warning)
        record(19, pressure: .critical, hot: true)
        XCTAssertEqual(history.events.map(\.reason), [.cpu, .pressure, .heat])
        record(610)
        XCTAssertEqual(history.events.count, 2)
        record(620)
        XCTAssertTrue(history.events.isEmpty)
    }

    func testCounterResetSleepAndClockAdjustment() {
        record(1, cpu: 100, swap: 200)
        record(4, cpu: 100, swap: 10)
        record(7, swap: 45)
        XCTAssertNil(history.active)
        record(10, swap: 79)
        XCTAssertEqual(history.active, .swap)
        record(30, swap: 2000)
        record(33, swap: 2050)
        XCTAssertNil(history.active)
        record(15, swap: 1000)
        XCTAssertTrue(history.events.isEmpty)
    }
}
