import XCTest
@testable import BreezeCore

final class CareAssessmentTests: XCTestCase {
    private func swap(_ mebibytes: UInt64) -> SpeedDiagnosis.Traffic {
        .init(incoming: mebibytes << 19, outgoing: mebibytes << 19)
    }

    func testSwapRequiresActivityAcrossBothIntervals() {
        let spike = CareAssessment.memory(pressure: .normal, first: swap(64), second: swap(0),
                                          firstInterval: 1.2, secondInterval: 1.2)
        XCTAssertFalse(spike.attention)
        XCTAssertEqual(spike.title, "压力正常")
        let active = CareAssessment.memory(pressure: nil, first: swap(4), second: swap(22),
                                           firstInterval: 1.2, secondInterval: 1.2)
        XCTAssertTrue(active.attention)
        XCTAssertTrue(active.title.contains("MB/s"))
        XCTAssertTrue(active.detail.contains("智能提速"))
        let slow = CareAssessment.memory(pressure: nil, first: swap(4), second: swap(22),
                                         firstInterval: 2, secondInterval: 2)
        XCTAssertFalse(slow.attention)
        XCTAssertTrue(slow.detail.contains("未读到"))
    }

    func testPressureAloneStillMattersAndMissingCountersStayUnknown() {
        for pressure in [SpeedDiagnosis.Pressure.warning, .critical] {
            let report = CareAssessment.memory(pressure: pressure, first: nil, second: swap(0),
                                               firstInterval: 1.2, secondInterval: 1.2)
            XCTAssertTrue(report.attention)
            XCTAssertTrue(report.title.contains(pressure.rawValue))
            XCTAssertFalse(report.detail.contains("0 B/s"))
            let quiet = CareAssessment.memory(pressure: pressure, first: swap(0), second: swap(0),
                                               firstInterval: 1.2, secondInterval: 1.2)
            XCTAssertTrue(quiet.attention)
            XCTAssertTrue(quiet.detail.contains("0 B/s"))
        }
        for duration in [0, -1, 60, .nan, Double.infinity] {
            let interrupted = CareAssessment.memory(pressure: nil, first: swap(100), second: swap(100),
                                                     firstInterval: duration, secondInterval: 1.2)
            XCTAssertFalse(interrupted.attention)
            XCTAssertTrue(interrupted.title.contains("不全"))
            XCTAssertFalse(interrupted.detail.contains("B/s"))
        }
    }

    func testTrafficIsUsageAndErrorsAreIndependentOfThroughput() {
        let link = NetworkLinkSnapshot(status: .connected, interface: .ethernet)
        for errors in [0, 4] {
            let traffic = LinkTraffic(receivedBps: 1_500_000, sentBps: 0.5, errors: errors,
                                      category: "本机网卡", tunnelActive: true)
            let result = CareAssessment.network(link: link, traffic: traffic)
            XCTAssertEqual(result.title, "↓1.5 MB/s  ↑<1 B/s")
            XCTAssertEqual(result.attention, errors > 0)
            XCTAssertTrue(result.detail.contains(errors == 0 ? "无新增错误" : "4 次错误"))
        }
    }

    func testSustainedTrafficUsesRecentMatchingCapacityAndRejectsSpikes() throws {
        let path = NetworkLinkSnapshot(status: .connected, interface: .wifi, rssi: -50)
        let quality = try XCTUnwrap(LoadedQuality(json: Data(#"{"dl_throughput":8000000,"ul_throughput":8000000}"#.utf8)))
        let now = Date()
        let capacity = try XCTUnwrap(LinkCapacity(quality: quality, start: path, end: path, date: now))
        func traffic(_ rx: UInt32, _ tx: UInt32, spike: Bool = false) -> LinkTraffic? {
            func value(_ step: UInt32) -> LinkTraffic.Snapshot {
                ["en0": .init(index: 1, lastChange: 0, rx: rx * step, tx: tx * step, inputErrors: 0, outputErrors: 0)]
            }
            return LinkTraffic.aggregate(value(0), value(spike ? 0 : 1), value(2), firstInterval: 1, lastInterval: 1)
        }
        let high = traffic(0, 750_000)
        XCTAssertTrue(CareAssessment.network(link: path, traffic: high, capacity: capacity, now: now).detail.contains("上传"))
        XCTAssertTrue(CareAssessment.network(link: path, traffic: traffic(780_000, 0), capacity: capacity, now: now).attention)
        XCTAssertFalse(CareAssessment.network(link: path, traffic: traffic(0, 900_000, spike: true), capacity: capacity).attention)
        XCTAssertFalse(CareAssessment.network(link: path, traffic: high, capacity: capacity, now: now.addingTimeInterval(601)).attention)
        XCTAssertFalse(CareAssessment.network(link: .init(status: .connected, interface: .ethernet),
                                              traffic: high, capacity: capacity).attention)
    }

    func testNetworkProblemsAndMissingTelemetryAreDistinct() {
        let offline = CareAssessment.network(link: .init(status: .offline, requiresVPN: true), traffic: nil)
        XCTAssertTrue(offline.attention)
        XCTAssertTrue(offline.title.contains("VPN"))
        let weak = CareAssessment.network(link: .init(status: .connected, interface: .wifi, rssi: -80), traffic: nil)
        XCTAssertTrue(weak.attention)
        XCTAssertTrue(weak.title.contains("信号偏弱"))
        let missing = CareAssessment.network(link: .init(), traffic: nil)
        XCTAssertFalse(missing.attention)
        XCTAssertTrue(missing.title.contains("不全"))
        for value in [Double.nan, .infinity, -1] {
            let invalid = LinkTraffic(receivedBps: value, sentBps: 0, errors: 0,
                                      category: "本机网卡", tunnelActive: false)
            XCTAssertEqual(CareAssessment.network(link: .init(), traffic: invalid), missing)
        }
    }
}
