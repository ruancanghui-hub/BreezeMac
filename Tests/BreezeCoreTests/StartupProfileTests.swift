import XCTest
@testable import BreezeCore

final class StartupProfileTests: XCTestCase {
    private var root: URL!
    private var user: URL { root.appendingPathComponent("Library/LaunchAgents") }
    private var shared: URL { root.appendingPathComponent("Shared") }
    private var report: StartupProfile { StartupProfile.inspect(home: root, library: shared) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func write(_ label: String, _ fields: [String: Any], directory: URL? = nil) throws {
        var values = fields
        values["Label"] = label
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        try data.write(to: (directory ?? user).appendingPathComponent(label + ".plist"))
    }

    func testOverlappingRulesAreNotExtraJobs() throws {
        try write("sample", ["KeepAlive": true, "RunAtLoad": true, "StartInterval": 180,
                             "ProgramArguments": ["/does/not/exist", "not displayed"]])
        try write("conditional", ["KeepAlive": ["SuccessfulExit": false]])
        try write("launch", ["RunAtLoad": true, "KeepAlive": false])
        try write("other", ["RunAtLoad": false])
        let profile = report
        XCTAssertEqual(profile.unreadable, 0)
        XCTAssertEqual(profile.total, 4)
        XCTAssertEqual(profile.persistentCount, 1)
        XCTAssertEqual(profile.conditionalCount, 1)
        XCTAssertEqual(profile.periodicCount, 1)
        XCTAssertEqual(profile.items.map(\.label), ["sample", "conditional", "launch", "other"])
        let first = try XCTUnwrap(profile.items.first)
        XCTAssertTrue(first.runAtLoad)
        XCTAssertEqual(first.interval, 180)
        XCTAssertEqual(first.scope, "当前用户")
    }

    func testIntervalsSortedByDurationAcrossScopes() throws {
        let agents = shared.appendingPathComponent("LaunchAgents")
        let daemons = shared.appendingPathComponent("LaunchDaemons")
        for folder in [agents, daemons] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        try write("slow", ["StartInterval": 3600], directory: agents)
        try write("fast", ["StartInterval": 3], directory: daemons)
        try write("other", ["StartCalendarInterval": ["Hour": 2]])
        let profile = report
        XCTAssertEqual(profile.periodicCount, 2)
        XCTAssertEqual(profile.items.map(\.label), ["fast", "slow", "other"])
        XCTAssertEqual(profile.items.map(\.scope), ["系统服务", "所有用户", "当前用户"])
    }

    func testMalformedRulesAreNotMistakenForValidDeclarations() throws {
        try write("numeric", ["KeepAlive": 1])
        try write("string", ["RunAtLoad": "true"])
        try write("empty", ["KeepAlive": [String: Any]()])
        for (index, value) in ([true, 0, -1, 3.25, "30"] as [Any]).enumerated() {
            try write("bad-\(index)", ["StartInterval": value])
        }
        try Data("not a plist".utf8).write(to: user.appendingPathComponent("invalid.plist"))
        let profile = report
        XCTAssertEqual(profile.total, 0)
        XCTAssertEqual(profile.unreadable, 9)
    }

    func testIdentifiersCannotMatchByTrimmingOrTruncation() throws {
        let valid = String(repeating: "a", count: 250)
        for (index, label) in [valid, "", valid + "x", " item", "item ", "item\tname"].enumerated() {
            let data = try PropertyListSerialization.data(fromPropertyList: ["Label": label], format: .xml, options: 0)
            try data.write(to: user.appendingPathComponent("job-\(index).plist"))
        }
        let profile = report
        XCTAssertEqual(profile.unreadable, 5)
        XCTAssertEqual(profile.items.map(\.label), [valid])
        XCTAssertEqual(profile.items.first?.id.lastPathComponent, "job-0.plist")
    }

    func testUnavailableItemsCountSeparatelyFromMissingDirectories() throws {
        XCTAssertEqual(report.unreadable, 0)
        let outside = root.appendingPathComponent("target.plist")
        try write("target", ["KeepAlive": true], directory: root)
        try FileManager.default.createSymbolicLink(at: user.appendingPathComponent("linked.plist"),
                                                   withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: shared.appendingPathComponent("LaunchAgents"),
                                                   withDestinationURL: root)
        try Data(repeating: 0, count: 1_048_577).write(to: user.appendingPathComponent("oversize.plist"))
        try Data().write(to: user.appendingPathComponent("ignored.txt"))
        let profile = report
        XCTAssertEqual(profile.total, 0)
        XCTAssertEqual(profile.unreadable, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }
}
