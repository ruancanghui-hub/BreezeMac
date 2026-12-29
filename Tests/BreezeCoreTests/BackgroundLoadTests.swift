import XCTest
@testable import BreezeCore

final class BackgroundLoadTests: XCTestCase {
    private typealias Window = [[Int32: BackgroundLoad.Sample]]

    private func window() -> Window { Window(repeating: [:], count: 4) }

    private func add(_ pid: Int32, to samples: inout Window, cpu: [UInt64] = [10, 10, 10],
                     bytes: Int64 = 1 << 20) {
        var ticks: UInt64 = 0
        for index in samples.indices {
            if index > 0 { ticks += cpu[index - 1] }
            samples[index][pid] = .init(time: UInt64(index + 1) * 100, born: 42, ticks: ticks,
                                        bytes: index == 3 ? bytes : 0)
        }
    }

    private func ranked(_ samples: Window) -> [BackgroundLoad]? {
        BackgroundLoad.ranked(samples) { pid, start in
            XCTAssertEqual(start, 42)
            return "Helper \(pid)"
        }
    }

    func testActivityRequiresRepeatedUseAndIsSeparateFromSustainedLoad() throws {
        var samples = window()
        add(10, to: &samples, cpu: [10, 10, 1])
        add(11, to: &samples, cpu: [200, 0, 1])
        add(12, to: &samples, cpu: [25, 0, 350])
        add(13, to: &samples, cpu: [0, 0, 0], bytes: 512 << 20)
        let rows = try XCTUnwrap(ranked(samples))
        XCTAssertEqual(rows.map(\.id), [12, 13, 10, 11])
        XCTAssertEqual(rows.map(\.active), [true, false, true, false])
        XCTAssertEqual(rows.map(\.load.sustainedCPU), [true, false, false, false])
        XCTAssertEqual(rows.map(\.load.large), [false, true, false, false])
        XCTAssertEqual(rows.first?.load.cpu, 125)
        XCTAssertEqual(rows.first?.born, 42)
        XCTAssertEqual(rows.last?.name, "Helper 11")
    }

    func testLowActivityAndUnavailableAreDistinct() {
        var samples = window()
        XCTAssertNil(ranked(samples))
        add(10, to: &samples, cpu: [0, 0, 2], bytes: (128 << 20) - 1)
        XCTAssertEqual(ranked(samples), [])
        add(11, to: &samples, cpu: [0, 0, 0], bytes: 128 << 20)
        add(12, to: &samples, cpu: [1, 1, 1])
        XCTAssertEqual(ranked(samples)?.map(\.id), [12, 11])
        XCTAssertNil(ranked(Array(samples.dropFirst())))
        XCTAssertNil(BackgroundLoad.ranked(samples) { _, _ in nil })
    }

    func testDiscardReusedOrExcludedPIDsAndInvalidCounters() {
        var samples = window()
        for pid: Int32 in [0, 1, 10, 11, 12, 13, 14, 15] { add(pid, to: &samples) }
        samples[1][10] = .init(time: 200, born: 43, ticks: 10, bytes: 10)
        samples[2][11] = nil // The PID was attributed to a GUI application for this sample.
        samples[2][12] = .init(time: 300, born: 42, ticks: 9, bytes: 10)
        samples[1][13] = .init(time: 100, born: 42, ticks: 10, bytes: 10)
        samples[3][14] = .init(time: 400, born: 42, ticks: 30, bytes: -1)
        XCTAssertEqual(ranked(samples)?.map(\.id), [15])
    }

    func testBoundedRankingSkipsUnavailableOrUnsafeNames() {
        var samples = window()
        for pid: Int32 in 10...40 { add(pid, to: &samples) }
        var resolved = [Int32]()
        let rows = BackgroundLoad.ranked(samples) { pid, _ in
            resolved.append(pid)
            switch pid {
            case 10: return nil
            case 11: return "/private/some/path"
            case 12: return "line\nbreak"
            default: return "service"
            }
        }
        XCTAssertEqual(rows?.map(\.id), Array(13...20))
        XCTAssertEqual(resolved, Array(10...20))
    }
}
