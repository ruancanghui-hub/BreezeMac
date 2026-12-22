import XCTest
@testable import BreezeCore

final class WebCheckTests: XCTestCase {
    private let wifi = NetworkLinkSnapshot(status: .connected, interface: .wifi,
                                           supportsDNS: true, proxyEnabled: false, rssi: -54)
    private let now = Date(timeIntervalSince1970: 5000)
    private func check(_ failure: WebFailure? = nil, ms: Double = 400, proxy: Bool = false,
                       dns: Double = 20, date: Date? = nil) -> WebCheck {
        WebCheck(WebTarget.allCases.flatMap { target in
            (0..<WebCheck.rounds).map { _ in
                WebReading(target: target, responseMS: ms, dnsMS: dns, connectMS: 80,
                           viaProxy: proxy, failure: failure)
            }
        }, date: date ?? now)
    }

    func testNoCookiesStorageOrCustomTargets() {
        let config = WebProbe.configuration()
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertFalse(config.waitsForConnectivity)
        XCTAssertLessThanOrEqual(config.timeoutIntervalForResource, 6)
        XCTAssertEqual(WebTarget.allCases.map(\.rawValue), ["www.apple.com", "www.microsoft.com"])
        for site in WebTarget.allCases {
            let request = WebProbe.request(site)
            XCTAssertEqual(request.httpMethod, "HEAD")
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertNil(request.httpBody)
            XCTAssertFalse(request.httpShouldHandleCookies)
        }
    }

    func testInvalidTimesAndProxies() {
        let check = WebCheck([WebReading(target: .apple, responseMS: .infinity),
                              WebReading(target: .apple, responseMS: 0),
                              WebReading(target: .apple, responseMS: 100, dnsMS: -1, connectMS: .nan),
                              WebReading(target: .apple, responseMS: 200, dnsMS: 201, connectMS: 202),
                              WebReading(target: .microsoft, responseMS: 300, dnsMS: 70, connectMS: 125, viaProxy: true)])
        XCTAssertEqual(check.successful, 3)
        XCTAssertEqual(check.response, 200)
        XCTAssertNil(check.lookup)
        XCTAssertNil(check.connection)
        XCTAssertEqual(check.finding, .insufficient)
    }

    func testMedianAndFailureCannotCreateSpeedup() {
        var values = check().readings
        values[0] = WebReading(target: .apple, responseMS: 4700)
        values[1] = WebReading(target: .apple, responseMS: 100)
        let complete = WebCheck(values)
        XCTAssertEqual(complete.response, 400)
        XCTAssertEqual(complete.finding, .variable)
        values[0] = WebReading(target: .apple, failure: .timeout)
        let partial = WebCheck(values)
        XCTAssertNil(partial.difference(from: complete))
        XCTAssertNil(complete.difference(from: partial))
        XCTAssertEqual(partial.finding, .partial)
        XCTAssertNil(check(proxy: true).difference(from: complete))
        XCTAssertNil(check(.offline).response)
    }

    func testOnlyRepeatedCrossSiteDNSFailuresOfferRefresh() {
        let good = NetworkAssessment(check: check(.dns), start: wifi, end: wifi)
        XCTAssertTrue(good.canRefreshDNS(on: wifi, now: now))
        XCTAssertFalse(good.canRefreshDNS(on: wifi, now: now.addingTimeInterval(181)))
        XCTAssertFalse(good.canRefreshDNS(on: wifi, now: now.addingTimeInterval(-1)))
        var single = check().readings
        single = single.map { $0.target == .apple ? WebReading(target: .apple, failure: .dns) : $0 }
        let mixed = WebCheck(single, date: now)
        XCTAssertEqual(mixed.finding, .partial)
        for trial in [mixed, check(.trust), check(.status), check(.offline), check(.timeout),
                      check(.dns, proxy: true), check(dns: 180), check()] {
            XCTAssertFalse(NetworkAssessment(check: trial, start: wifi, end: wifi).canRefreshDNS(on: wifi, now: now))
        }
        XCTAssertEqual(check(dns: 180).finding, .slowLookup)
        XCTAssertEqual(check(ms: 1500).finding, .waiting)
        XCTAssertEqual(check().finding, .responsive)
    }

    func testLinkAndComparisonGuards() {
        let before = NetworkAssessment(check: check(ms: 800), start: wifi, end: wifi)
        let after = NetworkAssessment(check: check(), start: wifi, end: wifi)
        XCTAssertEqual(after.difference(from: before), -400)
        let old = NetworkAssessment(check: check(date: now.addingTimeInterval(-901)), start: wifi, end: wifi)
        XCTAssertNil(after.difference(from: old))
        for link in [NetworkLinkSnapshot(), .init(status: .offline),
                     .init(status: .connected, interface: .wifi, supportsDNS: true, proxyEnabled: true),
                     .init(status: .connected, interface: .ethernet, supportsDNS: true, proxyEnabled: false),
                     .init(status: .connected, interface: .wifi, supportsDNS: false, proxyEnabled: false)] {
            let changed = NetworkAssessment(check: check(.dns), start: wifi, end: link)
            XCTAssertTrue(changed.changed)
            XCTAssertFalse(changed.canRefreshDNS(on: link, now: now))
            XCTAssertFalse(NetworkAssessment(check: check(.dns), start: wifi, end: wifi).canRefreshDNS(on: link, now: now))
            XCTAssertNil(NetworkAssessment(check: check(), start: link, end: link).difference(from: before))
        }
        let weak = NetworkLinkSnapshot(status: .connected, interface: .wifi, supportsDNS: true, proxyEnabled: false, rssi: -86)
        XCTAssertFalse(NetworkAssessment(check: check(.dns), start: weak, end: weak).canRefreshDNS(on: wifi, now: now))
    }

    func testSandboxRestrictionsDoNotImplyBrokenDNS() {
        let restricted = NetworkLinkSnapshot(status: .connected, interface: .wifi, supportsDNS: true)
        let summary = NetworkAssessment(check: check(.dns), start: restricted, end: restricted)
        XCTAssertFalse(summary.canRefreshDNS(on: restricted, now: now))
        XCTAssertFalse(summary.advice.contains("刷新"))
        XCTAssertEqual(summary.title, "无法确认网络状态")
    }

    func testURLFailuresAreDistinct() {
        XCTAssertEqual(WebFailure.from(.notConnectedToInternet), .offline)
        XCTAssertEqual(WebFailure.from(.cannotFindHost), .dns)
        XCTAssertEqual(WebFailure.from(.serverCertificateUntrusted), .trust)
        XCTAssertEqual(WebFailure.from(.timedOut), .timeout)
        XCTAssertEqual(WebFailure.from(.cannotConnectToHost), .other)
    }

    func testThreePairedRoundsWithoutNetwork() async throws {
        let result = try await WebProbe.collect(probe: { .init(target: $0, responseMS: 120) }, progress: { _ in })
        XCTAssertEqual(result.readings.map(\.target), [.apple, .microsoft, .apple, .microsoft, .apple, .microsoft])
        XCTAssertEqual(result.finding, .responsive)
    }

    func testCancellationAvoidsNextRequest() async {
        let job = Task {
            try await WebProbe.collect(probe: { _ in
                XCTFail("must stop before first request")
                throw CancellationError()
            }, progress: { _ in withUnsafeCurrentTask { $0?.cancel() } })
        }
        do { _ = try await job.value; XCTFail("ignored cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
}
