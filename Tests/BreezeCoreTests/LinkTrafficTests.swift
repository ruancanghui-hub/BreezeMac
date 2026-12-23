import Darwin
import XCTest
@testable import BreezeCore

final class LinkTrafficTests: XCTestCase {
    private func counters(_ rx: UInt32, _ tx: UInt32, input: UInt32 = 0, output: UInt32 = 0,
                          index: UInt16 = 1, changed: Int64 = 0) -> LinkTraffic.Counters {
        .init(index: index, lastChange: changed, rx: rx, tx: tx, inputErrors: input, outputErrors: output)
    }

    func testFiltersLinkNamesAndFlags() {
        let up = UInt32(IFF_UP | IFF_RUNNING)
        for name in ["en0", "en23", "utun4"] {
            XCTAssertTrue(LinkTraffic.accepts(name, flags: up))
            XCTAssertFalse(LinkTraffic.accepts(name, flags: UInt32(IFF_UP)))
            XCTAssertFalse(LinkTraffic.accepts(name, flags: UInt32(IFF_RUNNING)))
            XCTAssertFalse(LinkTraffic.accepts(name, flags: up | UInt32(IFF_LOOPBACK)))
        }
        for name in ["en", "utun", "en1.2", "en0a", "en１２", "awdl0", "lo0", "bridge0", "utunX", "vnic0"] {
            XCTAssertFalse(LinkTraffic.accepts(name, flags: up))
        }
    }

    func testCombinedPhysicalRatesUseElapsedTimeWithoutDoubleCountingTunnels() throws {
        let first = ["en1": counters(100, 100, input: 4), "en2": counters(200, 100, index: 2),
                     "utun0": counters(1000, 2000, index: 3)]
        let middle = ["en1": counters(200, 110, input: 5), "en2": counters(400, 300, index: 2),
                      "utun0": counters(1100, 2300, index: 3)]
        let end = ["en1": counters(300, 350, input: 5), "en2": counters(600, 450, output: 2, index: 2),
                   "utun0": counters(1300, 4500, output: 20, index: 3)]
        let rate = try XCTUnwrap(LinkTraffic.aggregate(first, middle, end, firstInterval: 1, lastInterval: 1.5))
        XCTAssertEqual(rate.receivedBps, 240)
        XCTAssertEqual(rate.sentBps, 240)
        XCTAssertEqual(rate.errors, 3)
        XCTAssertTrue(rate.tunnelActive)
    }

    func testCounterWrapsIdentityAndAdministrativeChangesInvalidateWindow() {
        let start = ["en0": counters(100, 100, input: 5)]
        let end = ["en0": counters(200, 200, input: 6)]
        for mid in [
            ["en0": counters(50, 150, input: 5)],
            ["en0": counters(150, .max, input: 5)],
            ["en0": counters(150, 150, input: 1)],
            ["en0": counters(150, 150, input: 5, output: 1)],
            ["en0": counters(150, 150, input: 5, index: 2)],
            ["en0": counters(150, 150, input: 5, changed: 100)],
            ["en0": counters(150, 150, input: 5), "en1": counters(0, 0)],
            [:]
        ] {
            XCTAssertNil(LinkTraffic.aggregate(start, mid, end, firstInterval: 1, lastInterval: 1))
        }
    }

    func testIdlePhysicalInterfaceAndInvalidTiming() throws {
        let idle = ["en1": counters(100, 100), "utun1": counters(1000, 0, index: 2)]
        let reset = ["en1": counters(100, 100), "utun1": counters(0, 0, index: 2)]
        let sample = try XCTUnwrap(LinkTraffic.aggregate(idle, reset, idle, firstInterval: 1, lastInterval: 1))
        XCTAssertEqual(sample.receivedBps, 0)
        XCTAssertEqual(sample.sentBps, 0)
        XCTAssertFalse(sample.tunnelActive)
        let onlyTunnel = ["utun1": counters(0, 0)]
        XCTAssertNil(LinkTraffic.aggregate(onlyTunnel, onlyTunnel, onlyTunnel, firstInterval: 1, lastInterval: 1))
        for interval in [0, -1, 0.2, 8, Double.infinity, Double.nan] {
            XCTAssertNil(LinkTraffic.aggregate(idle, idle, idle, firstInterval: interval, lastInterval: 1))
            XCTAssertNil(LinkTraffic.aggregate(idle, idle, idle, firstInterval: 1, lastInterval: interval))
        }
    }

    func testCancellationBeforeFirstSnapshot() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await LinkTraffic.measure()
        }
        let result = await task.value
        XCTAssertNil(result)
    }
}
