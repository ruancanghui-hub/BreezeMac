import XCTest
@testable import BreezeCore

private func quickLink(_ type: NetworkLinkSnapshot.Interface = .wifi,
                       expensive: Bool? = false, constrained: Bool? = false) -> NetworkLinkSnapshot {
    NetworkLinkSnapshot(status: .connected, interface: type, isExpensive: expensive,
                        isConstrained: constrained, supportsDNS: true, proxyEnabled: false)
}

private func quickState(_ selected: String = "A", nodes: [String] = ["A", "B", "C", "D"],
                        mode: String = "global", tunnel: Bool? = true) -> VergeInventory {
    VergeInventory(mode: mode, tun: tunnel, groups: [
        VergeGroup(name: "GLOBAL", current: selected, nodes: nodes)
    ])
}

private func quickReport(_ apple: Double = 330, _ microsoft: Double = 160) -> NetworkAssessment {
    let web = WebCheck((0..<WebCheck.rounds).flatMap { _ in
        [WebReading(target: .apple, responseMS: apple), WebReading(target: .microsoft, responseMS: microsoft)]
    })
    return NetworkAssessment(check: web, start: quickLink(), end: quickLink())
}

/// Keep the web report separate from the live link to simulate a path change
/// between the end of the web sample and the start of a large transfer.
private actor QuickFixture: RouteService {
    private var selection = "A"
    private var speeds: [Double]
    private let trial: NetworkAssessment
    private(set) var active: NetworkLinkSnapshot
    private(set) var downloads: [String] = []
    private(set) var writes: [String] = []

    init(_ speeds: [Double] = [], trial: NetworkAssessment = quickReport(140, 160),
         link: NetworkLinkSnapshot = quickLink()) {
        self.speeds = speeds
        self.trial = trial
        self.active = link
    }

    func inventory() -> VergeInventory { quickState(selection) }
    func moveToHotspot() { active = quickLink(expensive: true) }

    func delay(node: String, target: WebTarget) -> Int {
        if target == .microsoft { return 160 }
        return node == "B" ? 140 : 330
    }

    func select(group: String, node: String) throws {
        guard group == "GLOBAL", ["A", "B"].contains(node) else { throw URLError(.badURL) }
        writes.append(node)
        selection = node
    }

    func check() -> NetworkAssessment {
        // Timestamp the simulated measurement when it is taken, after the baseline.
        if selection == "A" { return quickReport() }
        return NetworkAssessment(check: WebCheck(trial.check.readings), start: trial.link, end: trial.link)
    }

    func download() throws -> Double {
        downloads.append(selection)
        guard !speeds.isEmpty else { throw URLError(.timedOut) }
        return speeds.removeFirst()
    }

    nonisolated var optimizer: RouteOptimizer {
        RouteOptimizer(service: self, link: { await self.active },
                       download: { try await self.download() }, check: { await self.check() })
    }
}

final class QuickVerificationTests: XCTestCase {
    private func choice(_ candidates: [String] = ["B"]) throws -> RouteChoice {
        let state = quickState()
        return try XCTUnwrap(RouteChoice(inventory: state, group: state.groups[0], candidates: candidates))
    }

    private func measure(_ fixture: QuickFixture, _ verification: RouteVerification = .download) async throws -> RoutePlan {
        try await fixture.optimizer.measure(choice(), verification: verification)
    }

    func testGrantPreservesApprovedOrderWhenHistoryAndCurrentChange() throws {
        let grant = QuickRouteGrant(try choice(["C", "B"]))
        let reordered = ["D", "B", "C", "A"]
        XCTAssertEqual(grant.resolve(in: quickState(nodes: reordered))?.candidates, ["C", "B"])
        XCTAssertEqual(grant.resolve(in: quickState("C", nodes: reordered))?.candidates, ["A", "B"])
        XCTAssertEqual(grant.resolve(in: quickState("B"))?.candidates, ["A", "C"])
    }

    func testGrantRejectsUnapprovedSelectionMembershipModeAndTunnelChanges() throws {
        let grant = QuickRouteGrant(try choice(["C", "B"]))
        for changed in [quickState("D"), quickState(nodes: ["A", "C", "B"]),
                        quickState(nodes: ["A", "B", "C", "D", "E"]),
                        quickState(mode: "rule"), quickState(tunnel: false), quickState(tunnel: nil)] {
            XCTAssertNil(grant.resolve(in: changed))
        }
    }

    func testTiedLatencyStillAllowsOneDownloadTrialButNotUnstableOrPartial() {
        let base = RouteTrial(name: "old", apple: [101, 102, 103], microsoft: [84, 85, 86])
        let tied = RouteTrial(name: "tie", apple: [101, 102, 103], microsoft: [84, 85, 86])
        let partial = RouteTrial(name: "lost", apple: [1, 2, nil], microsoft: [40, 50, 45])
        let slow = RouteTrial(name: "slow", apple: [151, 152, 153], microsoft: [84, 85, 86])
        let noisy = RouteTrial(name: "noisy", apple: [10, 10, 250], microsoft: [15, 10, 10])
        XCTAssertNil(RouteTrial.quickRecommendation(current: base, alternatives: [tied]))
        XCTAssertEqual(RouteTrial.downloadCandidate(current: base, alternatives: [tied]), tied)
        XCTAssertNil(RouteTrial.downloadCandidate(current: base, alternatives: [partial, slow, noisy]))
    }

    func testReceiptOnlyMatchesItsVerifiedSelectionAndUnchangedGroup() throws {
        let receipt = RouteReceipt(choice: try choice(), selected: "B")
        XCTAssertTrue(receipt.stillSelected(in: quickState("B")))
        XCTAssertFalse(receipt.stillSelected(in: quickState("A")))
        XCTAssertFalse(receipt.stillSelected(in: quickState("B", nodes: ["B","C"])))
        XCTAssertFalse(receipt.stillSelected(in: quickState("B", mode: "rule")))
    }

    func testOneSiteGainEligibleOnlyForQuickTrialAndNoInteractiveDownload() async throws {
        let service = QuickFixture()
        let manual = try await measure(service, .manual)
        let interactive = try await measure(service, .interactive)
        XCTAssertNil(manual.recommended)
        XCTAssertEqual(interactive.recommended?.name, "B")
        let result = try await service.optimizer.tryRecommended(interactive)
        XCTAssertEqual(result.status, .retained)
        XCTAssertEqual(result.verification, .interactive)
        XCTAssertNil(result.priorMbps)
        XCTAssertNil(result.trialMbps)
        let downloads = await service.downloads
        XCTAssertTrue(downloads.isEmpty)
    }

    func testInteractiveNominationDoesNotKeepUnverifiedGain() async throws {
        let service = QuickFixture(trial: quickReport())
        let plan = try await measure(service, .interactive)
        let result = try await service.optimizer.tryRecommended(plan)
        let writes = await service.writes
        XCTAssertEqual(result.status, .restored)
        XCTAssertEqual(writes, ["B", "A"])
    }

    func testTunnelCanExplainOtherInterfaceOnlyForInteractiveMode() {
        let link = quickLink(.other)
        XCTAssertTrue(RouteVerification.interactive.allows(link, tunnel: true))
        XCTAssertFalse(RouteVerification.interactive.allows(link, tunnel: nil))
        XCTAssertFalse(RouteVerification.manual.allows(link, tunnel: true))
        XCTAssertFalse(RouteVerification.download.allows(link, tunnel: true))
    }

    func testDownloadRejectsMeteredConstrainedUnknownAndCellularWithoutTransfers() async throws {
        for link in [quickLink(expensive: true), quickLink(constrained: true), quickLink(expensive: nil),
                     quickLink(constrained: nil), quickLink(.unknown), quickLink(.cellular)] {
            let service = QuickFixture(link: link)
            let plan = try await measure(service)
            XCTAssertFalse(plan.canTry)
            do {
                _ = try await service.optimizer.tryRecommended(plan)
                XCTFail("Should not start a transfer")
            } catch RouteOptimizer.Failure.unavailable {}
            let downloads = await service.downloads, writes = await service.writes
            XCTAssertTrue(downloads.isEmpty && writes.isEmpty)
        }
        XCTAssertTrue(RouteVerification.download.allows(quickLink(.ethernet), tunnel: true))
    }

    func testDownloadNeedsRealFiniteImprovementAndAbsoluteMinimum() {
        let before = quickReport(), after = quickReport(140, 160)
        func accepts(_ old: Double?, _ new: Double?) -> Bool {
            RouteVerification.download.accepts(before, after, tunnel: true, oldMbps: old, newMbps: new)
        }
        XCTAssertFalse(accepts(nil, 120))
        XCTAssertFalse(accepts(100, nil))
        XCTAssertFalse(accepts(0, 100))
        XCTAssertFalse(accepts(100, .infinity))
        XCTAssertFalse(accepts(.nan, 100))
        XCTAssertFalse(accepts(100, 111.9))
        XCTAssertTrue(accepts(100, 112))
        XCTAssertFalse(accepts(2, 2.9))
        XCTAssertTrue(accepts(2, 3))
    }

    func testDownloadKeepsVerifiedGainAndRecordsBothSpeeds() async throws {
        let service = QuickFixture([100, 127], trial: quickReport())
        let plan = try await measure(service)
        let initial = await service.downloads
        XCTAssertTrue(initial.isEmpty)
        let result = try await service.optimizer.tryRecommended(plan)
        XCTAssertEqual(result.status, .retained)
        XCTAssertEqual(result.verification, .download)
        XCTAssertEqual(result.priorMbps, 100)
        XCTAssertEqual(result.trialMbps, 127)
        let downloads = await service.downloads, writes = await service.writes
        XCTAssertEqual(downloads, ["A", "B"])
        XCTAssertEqual(writes, ["B"])
    }

    func testFailedOrInvalidBaselineNeverSwitches() async throws {
        for speeds: [Double] in [[], [0], [.infinity], [.nan]] {
            let service = QuickFixture(speeds)
            let plan = try await measure(service)
            do {
                _ = try await service.optimizer.tryRecommended(plan)
                XCTFail("Invalid baseline accepted")
            } catch RouteOptimizer.Failure.unreliable {}
              catch let error as URLError { XCTAssertEqual(error.code, .timedOut) }
            let downloads = await service.downloads, writes = await service.writes
            XCTAssertEqual(downloads, ["A"])
            XCTAssertTrue(writes.isEmpty)
        }
    }

    func testMissingTrialInsufficientImprovementAndWebRegressionRollBack() async throws {
        for service in [QuickFixture([100]), QuickFixture([100, 108]), QuickFixture([100, .nan]),
                        QuickFixture([100, 200], trial: quickReport(100, 260))] {
            let plan = try await measure(service)
            let result = try await service.optimizer.tryRecommended(plan)
            XCTAssertEqual(result.status, .restored)
            let writes = await service.writes
            XCTAssertEqual(writes, ["B", "A"])
        }
    }

    func testSwitchToHotspotSkipsSecondTransferAndRestoresSelector() async throws {
        let service = QuickFixture([100, 200])
        let plan = try await measure(service)
        let result = try await service.optimizer.tryRecommended(plan) { phase in
            if case .checking = phase { await service.moveToHotspot() }
        }
        let downloads = await service.downloads, writes = await service.writes
        XCTAssertEqual(downloads, ["A"])
        XCTAssertNil(result.trialMbps)
        XCTAssertEqual(result.status, .restored)
        XCTAssertEqual(writes, ["B", "A"])
    }
}
