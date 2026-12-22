import XCTest
@testable import BreezeCore

final class TrafficSampleTests: XCTestCase {
    private func sample(_ csv: String, at time: Double = 0,
                        starts: [Int32: UInt64] = [10: 1, 11: 1, 12: 1],
                        family: [Int32: [Int32]] = [10: [10, 11, 12]]) -> TrafficSample? {
        TrafficSample(csv: csv, timestamp: time, starts: starts, family: family)
    }

    func testColumnOrderTimestampAndStableChildAggregation() throws {
        let before = try XCTUnwrap(sample("""
        ,bytes_in,bytes_out,
        App.10,500,400,
        com.example.helper.11,120,50,
        """))
        let after = try XCTUnwrap(sample("""
        time,,bytes_out,bytes_in,
        12:20:15.032,App.10,430,800,
        12:20:15.032,com.example.helper.11,110,180,
        12:20:15.032,App.12,5000000,100000,
        """, at: 3))
        let rate = try XCTUnwrap(after.rates(since: before)?[10])
        XCTAssertEqual(rate.received, 120)
        XCTAssertEqual(rate.sent, 30)
    }

    func testIgnoreCounterResetsDuplicatePIDsAndUnknownUnits() throws {
        let before = try XCTUnwrap(sample(",bytes_in,bytes_out\nA.10,12,4\nB.11,0,0\nC.12,50,50"))
        let after = try XCTUnwrap(sample("""
        ,bytes_in,bytes_out
        A.10,13,1
        B.11,800,200
        B.11,600,100
        C.12,4 MiB,150
        """, at: 3))
        XCTAssertEqual(after.rates(since: before), [:])
    }

    func testReusedPIDAndReparenting() throws {
        let csv = ",bytes_in,bytes_out\nHelper.11,6,8"
        let before = try XCTUnwrap(sample(csv))
        for identities: [Int32: UInt64] in [[10: 2, 11: 1], [10: 1, 11: 2], [10: 1]] {
            let after = try XCTUnwrap(sample(csv, at: 3, starts: identities))
            XCTAssertEqual(after.rates(since: before), [:])
        }
        let changed = try XCTUnwrap(sample(csv, at: 3, family: [10: [10], 12: [12, 11]]))
        XCTAssertEqual(changed.rates(since: before), [:])
    }

    func testMissingDataDoesNotMasqueradeAsIdleOrValidTiming() throws {
        XCTAssertNil(sample("nettop: NStatManagerCreate failed"))
        XCTAssertNil(sample(",bytes_in,bytes_out\n"))
        XCTAssertNil(sample(",bytes_out,bytes_in\nApp.10,-5,8"))
        let csv = ",bytes_in,bytes_out\nApp.10,12,8"
        let before = try XCTUnwrap(sample(csv))
        XCTAssertNil(before.rates(since: before))
        XCTAssertNil(sample(csv, at: 14)?.rates(since: before))
        let idle = try XCTUnwrap(sample(csv, at: 3))
        XCTAssertEqual(idle.rates(since: before)?[10]?.total, 0)
    }

    func testSustainedUsesDirectionalFloorPerProcessAndActualElapsedTime() throws {
        let first = try XCTUnwrap(sample(",bytes_in,bytes_out\nA.10,0,0\nB.11,0,0"))
        let middle = try XCTUnwrap(sample(",bytes_in,bytes_out\nA.10,600,30\nB.11,60,600", at: 3))
        let last = try XCTUnwrap(sample(",bytes_in,bytes_out\nA.10,720,110\nB.11,860,640", at: 7))
        let rates = try XCTUnwrap(last.sustainedRates(since: first, via: middle))
        XCTAssertEqual(rates[10]?.received, 50)
        XCTAssertEqual(rates[10]?.sent, 20)
    }

    func testSustainedRejectsAlternatingSpikesAndOneOffTransfers() throws {
        let first = try XCTUnwrap(sample(",bytes_in,bytes_out\nA.10,0,0\nB.11,0,0"))
        let middle = try XCTUnwrap(sample(",bytes_in,bytes_out\nA.10,90000,0\nB.11,0,90000", at: 3))
        let last = try XCTUnwrap(sample(",bytes_in,bytes_out\nA.10,90000,90000\nB.11,90000,90000", at: 6))
        XCTAssertEqual(last.sustainedRates(since: first, via: middle), [:])
    }

    func testSustainedRejectsTransientIdentityChangesMissingCountersAndReset() throws {
        let csv = ",bytes_in,bytes_out\nB.11,200,300"
        let first = try XCTUnwrap(sample(",bytes_in,bytes_out\nB.11,100,100"))
        let last = try XCTUnwrap(sample(",bytes_in,bytes_out\nB.11,400,500", at: 6))
        for middle in [
            sample(csv, at: 3, starts: [10: 2, 11: 1]),
            sample(csv, at: 3, starts: [10: 1, 11: 2]),
            sample(csv, at: 3, family: [10: [10], 12: [12, 11]]),
            sample(",bytes_in,bytes_out\nA.10,200,300", at: 3),
            sample(",bytes_in,bytes_out\nB.11,90,300", at: 3),
            sample(",bytes_in,bytes_out\nB.11,200,800", at: 3)
        ] {
            XCTAssertEqual(last.sustainedRates(since: first, via: try XCTUnwrap(middle)), [:])
        }
        XCTAssertNil(last.sustainedRates(since: first, via: try XCTUnwrap(sample(csv, at: 1))))
        XCTAssertNil(last.sustainedRates(since: first, via: try XCTUnwrap(sample(csv, at: 5))))
    }
}
