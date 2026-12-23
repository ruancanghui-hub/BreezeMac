import XCTest
@testable import BreezeCore

final class RouteTrialTests: XCTestCase {
    private func steady(_ name: String, _ apple: Int, _ microsoft: Int) -> RouteTrial {
        RouteTrial(name: name, apple: [apple, apple, apple], microsoft: [microsoft, microsoft, microsoft])
    }

    func testSiteBaselinesDoNotCountAsSpread() {
        let route = RouteTrial(name: "A", apple: [102, 100, 99], microsoft: [505, 499, 500])
        XCTAssertEqual(route.medianMS, 301)
        XCTAssertEqual(route.spreadMS, 6)
        XCTAssertEqual(route.successes, 6)
        XCTAssertTrue(route.complete)
    }

    func testMalformedMissingAndExtraSamplesCannotTriggerSwitch() {
        let current = steady("Current", 400, 500)
        let invalid: [[Int?]] = [[], [1, 2], [1, nil, 3], [1, 2, 3, 4],
                                 [0, 1, 2], [Int.min, 1, 2], [Int.max, 2, 3]]
        for readings in invalid {
            let partial = RouteTrial(name: "B", apple: readings, microsoft: [4, 4, 4])
            XCTAssertFalse(partial.complete)
            XCTAssertNil(RouteTrial.recommendation(current: current, alternatives: [partial]))
            XCTAssertNil(RouteTrial.recommendation(current: partial, alternatives: [steady("C", 1, 1)]))
        }
        let failed = RouteTrial(name: "Fail", apple: [0, nil, -1], microsoft: [nil, nil, nil])
        XCTAssertNil(failed.medianMS)
        XCTAssertNil(failed.spreadMS)
        XCTAssertEqual(failed.successes, 0)
        let sparse = RouteTrial(name: "Sparse", apple: [99, nil, nil], microsoft: [nil, nil, 300])
        XCTAssertEqual(sparse.medianMS, 200)
        XCTAssertNil(sparse.spreadMS)
    }

    func testBothSitesMustExceedAbsoluteAndRelativeThresholds() {
        let current = steady("Current", 120, 600)
        let rejected = [steady("Same", 120, 600), steady("Current", 50, 50), steady("", 50, 50),
                        steady("20ms", 100, 100), steady("10%", 70, 540), steady("Mixed", 50, 610)]
        XCTAssertNil(RouteTrial.recommendation(current: current, alternatives: rejected))
        let better = steady("Better", 99, 539)
        XCTAssertEqual(RouteTrial.recommendation(current: current, alternatives: rejected + [better]), better)
    }

    func testRejectsSpikesAndOverlappingNoise() {
        let current = RouteTrial(name: "Current", apple: [180, 200, 190], microsoft: [600, 600, 600])
        let overlap = RouteTrial(name: "Noise", apple: [140, 150, 160], microsoft: [90, 91, 89])
        let spike = RouteTrial(name: "Spike", apple: [50, 51, 52], microsoft: [95, 100, 400])
        XCTAssertNil(RouteTrial.recommendation(current: current, alternatives: [overlap, spike]))
    }

    func testReliabilityThenLatencyAndSpreadBreakTies() {
        let partial = RouteTrial(name: "Partial", apple: [1, 1, nil], microsoft: [1, 1, 1])
        let noisy = RouteTrial(name: "Noisy", apple: [71, 80, 100], microsoft: [79, 80, 81])
        let a = steady("A", 100, 100), b = steady("B", 100, 100)
        let trials = [partial, b, noisy, a]
        XCTAssertEqual(RouteTrial.ranked(trials), [a, b, noisy, partial])
        XCTAssertEqual(RouteTrial.recommendation(current: steady("Current", 300, 400), alternatives: trials), a)
    }
}
