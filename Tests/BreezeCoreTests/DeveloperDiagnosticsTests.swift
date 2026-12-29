import Foundation
import XCTest
@testable import BreezeCore

final class DeveloperDiagnosticsTests: XCTestCase {
    private var home: URL!
    private let derived = "Library/Developer/Xcode/DerivedData"
    private let devices = "Library/Developer/CoreSimulator/Devices"
    private let currentLog = "Library/Logs/CoreSimulator/CoreSimulator.log"

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("DeveloperDiagnostics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let home { try FileManager.default.removeItem(at: home) }
    }

    @discardableResult
    private func file(_ path: String, data: Data = Data(repeating: 1, count: 4096)) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }

    private func sample(_ second: Int, extra: Int64, inode: ino_t = 2) -> SimulatorLogSample {
        let date = Date(timeIntervalSinceReferenceDate: Double(second))
        return SimulatorLogSample(url: home, length: 1_000_000_000 + extra,
                                  modified: date, time: date, device: 1, inode: inode)
    }

    func testLogMetadataHonorsExclusionsAndLinks() throws {
        let url = try file(currentLog)
        XCTAssertEqual(SimulatorLogSample.read(home: home)?.length, 4096)
        XCTAssertNil(SimulatorLogSample.read(previous: true, home: home))
        XCTAssertNil(SimulatorLogSample.read(excluding: [url.deletingLastPathComponent()], home: home))
        try FileManager.default.linkItem(at: url, to: home.appendingPathComponent("linked"))
        XCTAssertNil(SimulatorLogSample.read(home: home))
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: home.appendingPathComponent("linked"))
        XCTAssertNil(SimulatorLogSample.read(home: home))
    }

    func testLogConsecutiveGrowthAlertAndCooldown() {
        var tracker = SimulatorLogTrend()
        for i in 0..<4 {
            XCTAssertEqual(tracker.append(sample(i * 10, extra: Int64(i * 30)), alerts: true), i == 3)
        }
        XCTAssertEqual(tracker.growth, 90)
        XCTAssertEqual(tracker.seconds, 30)
        XCTAssertFalse(tracker.append(sample(40, extra: 120), alerts: true))
        var resumed = SimulatorLogTrend(lastAlert: tracker.lastAlert)
        for i in 0..<4 { XCTAssertFalse(resumed.append(sample(100 + i * 10, extra: Int64(i)), alerts: true)) }
        for i in 0..<4 {
            XCTAssertEqual(resumed.append(sample(86_400 + i * 10, extra: Int64(i)), alerts: true), i == 3)
        }
    }

    func testTruncationRotationSleepAndMissingSamplesBreakContinuity() {
        var tracker = SimulatorLogTrend()
        for (index, size) in [0, 40, 40, 50, 100].enumerated() {
            XCTAssertFalse(tracker.append(sample(index * 10, extra: Int64(size)), alerts: true))
        }
        XCTAssertFalse(tracker.append(sample(50, extra: 101, inode: 7), alerts: true))
        XCTAssertNil(tracker.growth)
        XCTAssertFalse(tracker.append(sample(60, extra: 0, inode: 7), alerts: true))
        XCTAssertNil(tracker.growth)
        XCTAssertFalse(tracker.append(sample(600, extra: 50, inode: 7), alerts: true))
        XCTAssertNil(tracker.growth)
        XCTAssertFalse(tracker.append(nil, alerts: true))
        XCTAssertTrue(tracker.samples.isEmpty)
        for i in 0..<4 { XCTAssertFalse(tracker.append(sample(i * 10, extra: Int64(i)), alerts: false)) }
        XCTAssertNil(tracker.lastAlert)
        for i in 0..<4 { XCTAssertFalse(tracker.append(sample(200 + i * 10, extra: Int64(i - 3)), alerts: true)) }
        XCTAssertNil(tracker.lastAlert)
    }

    func testProcessFieldsOnlyAttributeWriteOrUpdateDescriptors() {
        let text = "p1\ncReader\nf3\nar\np3\ncWriter\nf4\naw\nf5\naw\np5\ncApp\nf8\nau\np7\naw\n"
        XCTAssertEqual(SimulatorLogSample.parseWriters(text), ["App", "Writer"])
    }

    func testInventorySeparatesDeviceDataFromRuntimeAndExcludesNestedPaths() async throws {
        let ids = [UUID().uuidString, UUID().uuidString, UUID().uuidString]
        for id in ids {
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "runtime": "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "name": "测试手机",
                "lastBootedAt": Date(timeIntervalSinceReferenceDate: 100)
            ], format: .binary, options: 0)
            try file(devices + "/" + id + "/device.plist", data: data)
        }
        try file(derived + "/A/SourcePackages/checkouts/file")
        let skip = try file(derived + "/A/Build/binary")
        try file(derived + "/A/Build/second")
        try file(derived + "/A/Index.noindex/content")
        try file("Library/Developer/Xcode/Archives/2026/a.xcarchive/binary")
        let target = home.appendingPathComponent(derived + "/A")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(derived + "/Alias"),
                                                withDestinationURL: target)
        let inv = try await DeveloperInventory.inspect(home: home, excluding: [skip, home.appendingPathComponent(devices + "/" + ids[2])])
        XCTAssertEqual(inv.devices.count, 2)
        XCTAssertEqual(inv.runtimeCount, 1)
        XCTAssertEqual(inv.devices.first?.lastBoot, Date(timeIntervalSinceReferenceDate: 100))
        XCTAssertEqual(Set(inv.spaces.map(\.name)), Set(["Swift 包与检出","发布归档","索引","模拟器设备数据"]))
        XCTAssertGreaterThan(inv.skipped, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: skip.path))
    }

    private func manifest() throws -> Data {
        var logs = [String: [String: Any]]()
        for (i, duration) in [18, 10, 11, 15, 92, 9, 6, 8, 7, 5, 2, 1, -1].enumerated() {
            let start = 100 + i * 100
            logs[String(i)] = [
                "timeStartedRecording": Double(start), "timeStoppedRecording": Double(start + duration),
                "schemeIdentifier-schemeName": "Example", "totalNumberOfErrors": i == 9 ? 1 : 0,
                "hasBeenCancelled": i == 10,
                "domainType": i == 11 ? "Index" : "Xcode.IDEActivityLogDomainType.BuildLog"
            ]
        }
        return try PropertyListSerialization.data(fromPropertyList: ["logs": logs], format: .binary, options: 0)
    }

    func testManifestInspectionRespectsRootAndOnlyImportsFinishedBuilds() async throws {
        let path = derived + "/A/Logs/Build/LogStoreManifest.plist"
        let file = try file(path, data: manifest())
        let builds = try await DeveloperInventory.builds(home: home)
        XCTAssertEqual(builds.count, 9)
        XCTAssertEqual(builds.first?.duration, 7)
        let skipped = try await DeveloperInventory.builds(home: home, excluding: [file])
        XCTAssertEqual(skipped.count, 0)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(derived + "/B"),
                                                withDestinationURL: home.appendingPathComponent(derived + "/A"))
        let second = try await DeveloperInventory.builds(home: home)
        XCTAssertEqual(second.count, 9)
    }

    func testColdSampleSeparatedDuplicateFilteredAndGroupsDoNotMix() throws {
        let items = DeveloperBuild.decode(try manifest(), project: home, now: .now).sorted { $0.started < $1.started }
        XCTAssertEqual(items.count, 9)
        var choices: [String: BuildComparison.Phase] = [:]
        for (i, item) in items.enumerated() { choices[item.id] = i < 4 ? .before : (i == 4 ? .cold : .after) }
        let result = BuildComparison(builds: items + items, choices: choices)
        XCTAssertEqual(result.beforeMedian, 13)
        XCTAssertEqual(result.afterMedian, 7.5)
        XCTAssertEqual(result.cold, [92])
        XCTAssertEqual(try XCTUnwrap(result.changePercent), -42.30769, accuracy: 0.001)
        let other = DeveloperBuild.decode(try manifest(), project: home.appendingPathComponent("B"), now: .now)
        choices[other[0].id] = .after
        XCTAssertNil(BuildComparison(builds: items + other, choices: choices).changePercent)
        choices[items[0].id] = .after
        XCTAssertTrue(BuildComparison(builds: items, choices: choices).tooEarly)
        choices[items[0].id] = .skip
        choices[items[1].id] = .skip
        XCTAssertNil(BuildComparison(builds: items, choices: choices).changePercent)
    }
}
