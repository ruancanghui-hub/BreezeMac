import XCTest
@testable import BreezeCore

private let trialLink = NetworkLinkSnapshot(status: .connected, interface: .wifi,
                                            supportsDNS: true, proxyEnabled: false, rssi: -53)

private func webReport(_ apple: Double, _ microsoft: Double, partial: Bool = false) -> NetworkAssessment {
    var readings: [WebReading] = []
    for round in 0..<WebCheck.rounds {
        readings.append(WebReading(target: .apple, responseMS: apple))
        readings.append(WebReading(target: .microsoft, responseMS: microsoft,
                                   failure: partial && round == 1 ? .timeout : nil))
    }
    return NetworkAssessment(check: WebCheck(readings, date: Date(timeIntervalSince1970: 5000)),
                             start: trialLink, end: trialLink)
}

/// The node's delay endpoint and the Mac's actual web responses are independent.
private actor TrialService: RouteService {
    static let group = VergeGroup(name: "GLOBAL", current: "A", nodes: ["A", "B", "C", "D", "E"])
    private var current = "A"
    private var reports: [NetworkAssessment]
    private let loseReply: Bool
    private var cancelRead = false
    private(set) var requests: [String: [WebTarget]] = [:]
    private(set) var writes: [String] = []
    private(set) var checks = 0

    init(_ reports: [NetworkAssessment] = [], loseReply: Bool = false) {
        self.reports = reports
        self.loseReply = loseReply
    }

    func manuallySelect(_ node: String) { current = node }
    func cancelNextRead() { cancelRead = true }

    func inventory() -> VergeInventory {
        if cancelRead {
            cancelRead = false
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let group = VergeGroup(name: Self.group.name, current: current, nodes: Self.group.nodes)
        return VergeInventory(mode: "global", tun: true, groups: [group])
    }

    func delay(node: String, target: WebTarget) throws -> Int {
        requests[node, default: []].append(target)
        if node == "C", target == .microsoft, requests[node]?.count == 2 { throw URLError(.timedOut) }
        switch node {
        case "A": return target == .apple ? 400 : 350
        case "B": return target == .apple ? 120 : 110
        case "C": return 45
        default: return 500
        }
    }

    func select(group: String, node: String) throws {
        guard group == Self.group.name, Self.group.nodes.contains(node) else { throw URLError(.badURL) }
        writes.append(node)
        current = node
        if loseReply && writes.count == 1 { throw URLError(.timedOut) }
    }

    func check() throws -> NetworkAssessment {
        try Task.checkCancellation()
        checks += 1
        guard !reports.isEmpty else { throw URLError(.cannotConnectToHost) }
        return reports.removeFirst()
    }

    nonisolated var optimizer: RouteOptimizer {
        RouteOptimizer(service: self, link: { trialLink }, check: { try await self.check() })
    }
}

final class RouteOptimizerTests: XCTestCase {
    private func plan(_ service: TrialService, nodes: [String] = ["B"]) async throws -> RoutePlan {
        let state = await service.inventory()
        let choice = try XCTUnwrap(RouteChoice(inventory: state, group: TrialService.group, candidates: nodes))
        return try await service.optimizer.measure(choice)
    }

    func testCandidateLimitsAndModes() {
        let group = TrialService.group
        let state = VergeInventory(mode: "rule", tun: true, groups: [group])
        for nodes in [[], ["A"], ["B", "B"], ["B", "F"], ["B", "C", "D", "E"]] {
            XCTAssertNil(RouteChoice(inventory: state, group: group, candidates: nodes))
        }
        XCTAssertNotNil(RouteChoice(inventory: state, group: group, candidates: ["B", "C", "D"]))
        let direct = VergeInventory(mode: "direct", tun: true, groups: [group])
        XCTAssertNil(RouteChoice(inventory: direct, group: group, candidates: ["B"]))
        let absent = VergeInventory(mode: "global", tun: true, groups: [])
        XCTAssertNil(RouteChoice(inventory: absent, group: group, candidates: ["B"]))
    }

    func testMeasurementNeverSwitchesAndPartialNodeCannotWin() async throws {
        let service = TrialService()
        let measured = try await plan(service, nodes: ["B", "C", "D"])
        let requests = await service.requests
        XCTAssertEqual(Set(requests.keys), ["A", "B", "C", "D"])
        for sites in requests.values {
            XCTAssertEqual(sites, [.apple, .microsoft, .microsoft, .apple, .apple, .microsoft])
        }
        XCTAssertEqual(measured.trials.first { $0.name == "C" }?.successes, 5)
        XCTAssertEqual(measured.recommended?.name, "B")
        XCTAssertTrue(measured.canTry)
        let writes = await service.writes, checks = await service.checks
        XCTAssertEqual(writes, [])
        XCTAssertEqual(checks, 0)
    }

    func testExpiredPlanAndIncompleteBaselineBlockWrites() async throws {
        let service = TrialService([webReport(450, 390, partial: true)])
        let measured = try await plan(service)
        let expired = RoutePlan(choice: measured.choice, trials: measured.trials, link: measured.link,
                                completed: Date(timeIntervalSinceNow: -121))
        do {
            _ = try await service.optimizer.tryRecommended(expired)
            XCTFail("Expired plan accepted")
        } catch RouteOptimizer.Failure.expired {}
        do {
            _ = try await service.optimizer.tryRecommended(measured)
            XCTFail("Incomplete baseline accepted")
        } catch RouteOptimizer.Failure.unreliable {}
        let writes = await service.writes, checks = await service.checks
        XCTAssertEqual(writes, [])
        XCTAssertEqual(checks, 1)
    }

    func testManualChangeAtSwitchBoundaryPreventsWrite() async throws {
        let service = TrialService([webReport(450, 390)])
        let measured = try await plan(service)
        do {
            _ = try await service.optimizer.tryRecommended(measured) { phase in
                if case .switching = phase { await service.manuallySelect("C") }
            }
            XCTFail("Manual choice overwritten")
        } catch RouteOptimizer.Failure.changed {}
        let writes = await service.writes
        XCTAssertEqual(writes, [])
    }

    func testVerifiedTwoSiteGainCanBeUndoneOnce() async throws {
        let service = TrialService([webReport(450, 390), webReport(220, 150)])
        let measured = try await plan(service)
        let result = try await service.optimizer.tryRecommended(measured)
        XCTAssertEqual(result.status, .retained)
        XCTAssertEqual(result.receipt.selected, "B")
        let retained = await service.writes
        XCTAssertEqual(retained, ["B"])
        try await service.optimizer.restore(result.receipt)
        try await service.optimizer.restore(result.receipt)
        let writes = await service.writes
        XCTAssertEqual(writes, ["B", "A"])
    }

    func testOneSiteGainSmallChangesAndTimeoutAllRestore() async throws {
        for after in [webReport(100, 410), webReport(448, 380), webReport(120, 110, partial: true)] {
            let service = TrialService([webReport(450, 390), after])
            let measured = try await plan(service)
            let result = try await service.optimizer.tryRecommended(measured)
            XCTAssertEqual(result.status, .restored)
            let writes = await service.writes
            XCTAssertEqual(writes, ["B", "A"])
        }
    }

    func testLostUpdateReplyStillRestoresAppliedChange() async throws {
        let service = TrialService([webReport(450, 390)], loseReply: true)
        let measured = try await plan(service)
        let result = try await service.optimizer.tryRecommended(measured)
        XCTAssertEqual(result.status, .restored)
        XCTAssertNil(result.after)
        let writes = await service.writes
        XCTAssertEqual(writes, ["B", "A"])
    }

    func testManualChangeDuringFailedRecheckSurvivesRecovery() async throws {
        let service = TrialService([webReport(450, 390)])
        let measured = try await plan(service)
        let result = try await service.optimizer.tryRecommended(measured) { phase in
            if case .restoring = phase { await service.manuallySelect("C") }
        }
        XCTAssertEqual(result.status, .unconfirmed)
        let writes = await service.writes, inventory = await service.inventory()
        XCTAssertEqual(writes, ["B"])
        XCTAssertEqual(inventory.groups.first?.current, "C")
    }

    func testCancellationBeforeSwitchLeavesSelectionUntouched() async throws {
        let service = TrialService([webReport(450, 390)])
        let measured = try await plan(service)
        let attempt = Task {
            try await service.optimizer.tryRecommended(measured) { phase in
                if case .switching = phase { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await attempt.value
            XCTFail("Cancelled operation proceeded")
        } catch is CancellationError {}
        let writes = await service.writes
        XCTAssertEqual(writes, [])
    }

    func testCancellationDuringFinalReadBackStillRestores() async throws {
        let service = TrialService([webReport(450, 390), webReport(100, 120)])
        let measured = try await plan(service)
        let result = try await Task {
            try await service.optimizer.tryRecommended(measured) { phase in
                if case .checking = phase { await service.cancelNextRead() }
            }
        }.value
        XCTAssertEqual(result.status, .restored)
        let writes = await service.writes
        XCTAssertEqual(writes, ["B", "A"])
    }
}
