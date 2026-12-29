import XCTest
@testable import BreezeCore

final class IdleAppSelectionTests: XCTestCase {
    private let launched = Date(timeIntervalSinceReferenceDate: 1234)
    private let word = "com.microsoft.Word"
    private let normal = AppLoad(cpuSamples: [0, 0, 0], memory: 1024 << 20)

    private func allows(_ selection: IdleAppSelection, bundle: String? = nil, date: Date? = nil,
                        uptime: TimeInterval = 400, age: TimeInterval = 0,
                        load: AppLoad? = nil, pressure: Bool = false) -> Bool {
        selection.permits(10, bundle: bundle ?? word, launch: date ?? launched, load: load ?? normal,
                          uptime: uptime, sampleAge: age, pressure: pressure)
    }

    func testOnlyObservedBackgroundTimeForSameInstanceCounts() {
        var selection = IdleAppSelection()
        XCTAssertFalse(allows(selection))
        selection.background(10, bundle: word, launch: launched, uptime: 100)
        XCTAssertFalse(allows(selection, uptime: 399.99))
        XCTAssertTrue(allows(selection))
        XCTAssertFalse(allows(selection, bundle: "com.microsoft.Excel"))
        XCTAssertFalse(allows(selection, date: launched.addingTimeInterval(1)))
        selection.forget(10)
        XCTAssertFalse(allows(selection))
        selection.background(10, bundle: word, launch: launched, uptime: 310)
        XCTAssertFalse(allows(selection))
        selection.background(10, bundle: word, launch: nil, uptime: 100)
        XCTAssertFalse(allows(selection))
    }

    func testCommunicationsDevelopmentNetworkAndUnknownAppsStayManual() {
        var selection = IdleAppSelection()
        for id in ["us.zoom.xos", "com.microsoft.teams2", "com.tencent.xinWeChat", "com.google.Chrome",
                   "com.apple.Safari", "com.microsoft.VSCode", "com.openai.codex", "com.network.vpn",
                   "com.microsoft.Word.helper", "com.example.Unknown"] {
            selection.background(10, bundle: id, launch: launched, uptime: 100)
            XCTAssertFalse(allows(selection, bundle: id, pressure: true), id)
        }
    }

    func testCompleteFreshSamplesAndPressureSensitiveFootprint() {
        var selection = IdleAppSelection()
        selection.background(10, bundle: word, launch: launched, uptime: 100)
        for age in [Double.nan, .infinity, -1, 90] {
            XCTAssertFalse(allows(selection, age: age))
        }
        for value in [nil, Double.nan, .infinity, -1, 3.01] as [Double?] {
            let load = AppLoad(cpuSamples: [0, 0, value], memory: 1024 << 20)
            XCTAssertFalse(allows(selection, load: load, pressure: true))
        }
        for bytes in [nil, (512 << 20) - 1] as [Int64?] {
            let load = AppLoad(cpuSamples: [0, 0, 0], memory: bytes)
            XCTAssertFalse(allows(selection, load: load, pressure: true))
        }
        let small = AppLoad(cpuSamples: [1, 1, 1], memory: 512 << 20)
        XCTAssertFalse(allows(selection, load: small))
        XCTAssertTrue(allows(selection, age: 89, load: small, pressure: true))
    }
}
