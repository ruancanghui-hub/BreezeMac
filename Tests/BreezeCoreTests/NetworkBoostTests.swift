import XCTest
@testable import BreezeCore

final class NetworkBoostTests: XCTestCase {
    let date = Date(timeIntervalSince1970: 5000)
    let path = NetworkLinkSnapshot(status: .connected, interface: .wifi, supportsDNS: true, proxyEnabled: false, rssi: -55)

    private func rate(received: Double = 0, sent: Double = 0) -> TrafficSample.Rate {
        var sample = TrafficSample.Rate()
        sample.received = received
        sample.sent = sent
        return sample
    }

    private func report(_ apple: Double, _ microsoft: Double,
                        failure: WebFailure? = nil, proxy: Bool = false, link: NetworkLinkSnapshot? = nil,
                        offset: TimeInterval = 0, jitter: Double = 0) -> NetworkAssessment {
        var readings: [WebReading] = []
        for adjustment in [-jitter, 0, jitter] {
            readings.append(WebReading(target: .apple, responseMS: apple + adjustment,
                                       viaProxy: proxy, failure: failure))
            readings.append(WebReading(target: .microsoft, responseMS: microsoft + adjustment))
        }
        return NetworkAssessment(check: WebCheck(readings, date: date.addingTimeInterval(offset)),
                                 start: link ?? path, end: link ?? path)
    }

    func testModeSpecificDirectionalPriorities() {
        let call = BoostPolicy(.call, link: path), transfer = BoostPolicy(.download, link: path)
        let upload = rate(sent: 82_000), download = rate(received: 149_000)
        XCTAssertTrue(call.relevant(upload))
        XCTAssertFalse(call.relevant(download))
        XCTAssertTrue(transfer.relevant(download))
        XCTAssertFalse(transfer.relevant(upload))
        XCTAssertGreaterThan(call.priority(upload), call.priority(download))
        XCTAssertFalse(BoostPolicy(.browsing, link: path).relevant(upload))
    }

    func testInvalidRatesNeverRecommended() {
        for mode in NetworkGoal.allCases {
            let policy = BoostPolicy(mode, link: path)
            for invalid in [rate(), rate(received: .nan, sent: 1e9), rate(received: -10), rate(sent: .infinity)] {
                XCTAssertFalse(policy.relevant(invalid))
            }
        }
    }

    func testCapacityCalibrationAndExpiry() throws {
        let reading = try XCTUnwrap(LoadedQuality(json: Data(#"{"dl_throughput":100000000,"ul_throughput":10000000}"#.utf8)))
        let calibration = try XCTUnwrap(LinkCapacity(quality: reading, start: path, end: path, date: date))
        let policy = BoostPolicy(.call, link: path, capacity: calibration, now: date)
        XCTAssertTrue(policy.calibrated)
        XCTAssertFalse(policy.relevant(rate(sent: 99_999)))
        XCTAssertTrue(policy.relevant(rate(sent: 100_000)))
        XCTAssertFalse(policy.relevant(rate(received: 2_000_000)))
        XCTAssertTrue(policy.relevant(rate(received: 2_500_000)))
        for offset in [-1.0, 601.0] {
            XCTAssertFalse(BoostPolicy(.call, link: path, capacity: calibration, now: date.addingTimeInterval(offset)).calibrated)
        }
        let ethernet = NetworkLinkSnapshot(status: .connected, interface: .ethernet)
        XCTAssertNil(LinkCapacity(quality: reading, start: path, end: ethernet))
        XCTAssertFalse(BoostPolicy(.call, link: ethernet, capacity: calibration, now: date).calibrated)
    }

    func testLowBandwidthAndPartialCalibration() throws {
        let slow = try XCTUnwrap(LoadedQuality(json: Data(#"{"ul_throughput":500000}"#.utf8)))
        let capacity = try XCTUnwrap(LinkCapacity(quality: slow, start: path, end: path, date: date))
        let policy = BoostPolicy(.call, link: path, capacity: capacity, now: date)
        XCTAssertTrue(policy.relevant(rate(sent: 18_000)))
        XCTAssertFalse(policy.relevant(rate(sent: 350)))
        XCTAssertFalse(policy.relevant(rate(received: 180_000)))
        let noThroughput = try XCTUnwrap(LoadedQuality(json: Data(#"{"responsiveness":388}"#.utf8)))
        XCTAssertNil(LinkCapacity(quality: noThroughput, start: path, end: path))
    }

    func testBothSitesMustImproveBeyondNoise() {
        let start = report(500, 400)
        XCTAssertEqual(BoostEvidence.compare(before: start, after: report(280, 330)), .improved)
        XCTAssertEqual(BoostEvidence.compare(before: start, after: report(300, 550)), .mixed)
        XCTAssertEqual(BoostEvidence.compare(before: start, after: report(300, 400)), .mixed)
        XCTAssertEqual(BoostEvidence.compare(before: start, after: report(480, 390)), .unchanged)
        XCTAssertEqual(BoostEvidence.compare(before: start, after: report(570, 500)), .slower)
        XCTAssertEqual(BoostEvidence.compare(before: report(500, 400, jitter: 150),
                                             after: report(380, 310)), .unchanged)
    }

    func testRejectsIncompleteAndIncompatibleMeasurements() {
        let start = report(400, 300)
        let weak = NetworkLinkSnapshot(status: .connected, interface: .wifi, supportsDNS: true, proxyEnabled: false, rssi: -85)
        for invalid in [report(150, 170, failure: .dns), report(80, 90, proxy: true),
                        report(10, 100, offset: 901), report(100, 150, link: weak)] {
            XCTAssertEqual(BoostEvidence.compare(before: start, after: invalid), .insufficient)
        }
        var mixed = start.check.readings
        mixed[0] = WebReading(target: .apple, responseMS: 400, viaProxy: true)
        let trial = WebCheck(mixed, date: date)
        XCTAssertNil(trial.difference(from: report(300, 200, proxy: true).check))
    }

    func testStaleChangedAndFaultyCasesAreNeverActionable() {
        let initial = report(600, 800)
        XCTAssertTrue(initial.permitsAction(on: path, now: date))
        for offset in [-1.0, 91.0] {
            XCTAssertFalse(initial.permitsAction(on: path, now: date.addingTimeInterval(offset)))
        }
        XCTAssertFalse(initial.permitsAction(on: .init(status: .connected, interface: .ethernet), now: date))
        XCTAssertFalse(report(200, 300, link: .init()).canRelieveTraffic)
        XCTAssertFalse(report(200, 300, link: .init(status: .connected, interface: .wifi, rssi: -93)).canRelieveTraffic)
        for failure in [WebFailure.offline, .dns, .timeout, .trust, .status] {
            XCTAssertFalse(report(200, 300, failure: failure).canRelieveTraffic)
        }
    }
}
