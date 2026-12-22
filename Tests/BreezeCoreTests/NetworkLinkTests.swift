import XCTest
@testable import BreezeCore

final class NetworkLinkTests: XCTestCase {
    func testMissingRadioDoesNotMeanWeakSignal() {
        let missing = NetworkLinkSnapshot(status: .connected, interface: .wifi, rssi: 0, noise: 0, transmitMbps: .infinity)
        XCTAssertNil(missing.rssi)
        XCTAssertNil(missing.signalToNoise)
        XCTAssertNil(missing.transmitMbps)
        XCTAssertFalse(missing.weakSignal)
        XCTAssertNil(missing.proxyEnabled)
        XCTAssertNil(missing.isExpensive)
    }

    func testNoStaleWiFiReadingsOnEthernetOrOffline() {
        let wired = NetworkLinkSnapshot(status: .connected, interface: .ethernet, rssi: -87, noise: -92, transmitMbps: 300)
        XCTAssertNil(wired.rssi)
        XCTAssertNil(wired.transmitMbps)
        XCTAssertFalse(wired.weakSignal)
        let offline = NetworkLinkSnapshot(status: .offline, interface: .wifi, isExpensive: true,
                                          supportsDNS: true, requiresVPN: true, rssi: -62)
        XCTAssertEqual(offline.interface, .unknown)
        XCTAssertNil(offline.supportsDNS)
        XCTAssertNil(offline.isExpensive)
        XCTAssertTrue(offline.title.contains("VPN"))
    }

    func testSignalAndInterferenceAreSeparate() {
        let weak = NetworkLinkSnapshot(status: .connected, interface: .wifi, rssi: -78, noise: -99)
        let noisy = NetworkLinkSnapshot(status: .connected, interface: .wifi, rssi: -60, noise: -72)
        let good = NetworkLinkSnapshot(status: .connected, interface: .wifi, rssi: -55, noise: -89, transmitMbps: 500)
        XCTAssertTrue(weak.weakSignal)
        XCTAssertTrue(noisy.weakSignal)
        XCTAssertEqual(noisy.signalToNoise, 12)
        XCTAssertNotEqual(weak.title, noisy.title)
        XCTAssertFalse(good.weakSignal)
        XCTAssertEqual(good.transmitMbps, 500)
    }

    func testCostAndCapabilitySuggestionsAreConditional() {
        let metered = NetworkLinkSnapshot(status: .connected, isExpensive: true)
        let low = NetworkLinkSnapshot(status: .connected, isExpensive: true, isConstrained: true)
        let noDNS = NetworkLinkSnapshot(status: .connected, supportsDNS: false)
        XCTAssertTrue(metered.title.contains("计费"))
        XCTAssertTrue(low.title.contains("低数据"))
        XCTAssertTrue(noDNS.title.contains("DNS"))
        XCTAssertFalse(NetworkLinkSnapshot(status: .connected, interface: .other).requiresVPN)
    }
}
