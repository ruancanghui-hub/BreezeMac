import Foundation
import XCTest
@testable import BreezeCore

final class AppRemovalTests: XCTestCase {
    private let fs = FileManager.default
    private let owner = "studio.sample.Paint"
    private var home: URL!
    private var app: URL { home.appendingPathComponent("Applications/画版.app", isDirectory: true) }
    private var program: URL { app.appendingPathComponent("Contents/MacOS/Paint") }
    private var cache: URL { home.appendingPathComponent("Library/Caches/" + owner, isDirectory: true) }
    private var sandbox: URL { home.appendingPathComponent("Library/Containers/" + owner + "/Data/Library") }
    private var agent: URL { home.appendingPathComponent("Library/LaunchAgents/" + owner + ".helper.plist") }
    private var data: URL { home.appendingPathComponent("Library/Application Support/" + owner) }
    private var bin: URL { home.appendingPathComponent(".Trash") }
    private var appItem: Candidate { Candidate(url: app, kind: .application, bytes: 30, ownerBundleID: owner) }

    private func write(_ url: URL, _ values: [String: String] = [:]) throws {
        try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        try payload.write(to: url, options: .atomic)
    }

    private func scan(_ excluded: [URL] = []) throws -> AppRemoval.Report {
        try XCTUnwrap(AppRemoval.scan(appItem, home: home, excluding: excluded))
    }

    private func service() -> TrashService {
        let trash = bin
        return TrashService(home: home) { source in
            let dest = trash.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
            try FileManager.default.moveItem(at: source, to: dest)
            return dest
        }
    }

    override func setUpWithError() throws {
        let temp = try XCTUnwrap(realpath(fs.temporaryDirectory.path, nil))
        defer { free(temp) }
        home = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("RemovalTests-" + UUID().uuidString, isDirectory: true)
        try fs.createDirectory(at: bin, withIntermediateDirectories: true)
        try write(app.appendingPathComponent("Contents/Info.plist"), ["CFBundleIdentifier": owner])
        try write(program)
        try fs.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        try write(agent, ["Label": owner + ".helper", "Program": program.path])
        try write(cache.appendingPathComponent("tmp/file.cache"))
        try write(sandbox.appendingPathComponent("Preferences/" + owner + ".plist"))
        try write(data.appendingPathComponent("document.txt"))
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("RemovalTests-") { try fs.removeItem(at: home) }
    }

    func testSelectionRespectsSandboxAndDoesNotSuggestDocumentsOrAgents() throws {
        try write(sandbox.appendingPathComponent("../Documents/user.txt").standardizedFileURL)
        try write(home.appendingPathComponent("Library/Group Containers/" + owner + "/data"))
        try write(home.appendingPathComponent("Library/Caches/" + owner + "2/extra"))
        let report = try scan()
        XCTAssertEqual(report.items.count, 4)
        XCTAssertEqual(Set(report.items.map(AppRemoval.category)), Set(AppRemoval.Category.allCases))
        XCTAssertEqual(report.items.filter(\.suggested).map { $0.url.path }, [cache.path])
        let excluded = try scan([cache.appendingPathComponent("tmp/file.cache"), agent])
        XCTAssertEqual(excluded.items.count, 2)
        XCTAssertFalse(excluded.items.contains(where: \.suggested))
    }

    func testAgentRequiresMatchingLabelDirectProgramAndRealExecutable() throws {
        for values in [
            ["Label": owner + ".unrelated", "Program": program.path],
            ["Label": owner + ".helper", "Program": "/bin/sh"],
            ["Label": owner + ".helper", "Program": program.path + "/../../../escape"],
            ["Label": owner + ".helper", "Program": program.path, "BundleProgram": "another"]
        ] {
            try write(agent, values)
            let result = try scan()
            XCTAssertFalse(result.items.contains { $0.url == agent })
            XCTAssertTrue(result.protectedLocations.contains(agent))
        }
        try fs.removeItem(at: program)
        try fs.createSymbolicLink(at: program, withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
        try write(agent, ["Label": owner + ".helper", "Program": program.path])
        XCTAssertFalse(try scan().items.contains { $0.url == agent })
    }

    func testDuplicateCopyDisablesRelatedRemovalAndLateDuplicateProtectsData() async throws {
        let report = try scan()
        let copy = home.appendingPathComponent("Applications/备用.app")
        try fs.copyItem(at: app, to: copy)
        let shared = try scan([copy])
        XCTAssertTrue(shared.shared)
        XCTAssertTrue(shared.items.isEmpty)
        let errors = await service().move(report.items + [report.app], excluding: [])
        XCTAssertFalse(errors.isEmpty)
        XCTAssertTrue(report.items.allSatisfy { fs.fileExists(atPath: $0.url.path) })
        XCTAssertTrue(fs.fileExists(atPath: copy.path))
    }

    func testAgentRequiresAppAndChangedAgentInvalidatesPair() async throws {
        let report = try scan()
        let row = try XCTUnwrap(report.items.first { $0.url == agent })
        let attempt = await service().move([row], excluding: [])
        XCTAssertFalse(attempt.isEmpty)
        try write(agent, ["Label": owner + ".helper", "Program": "/bin/sh"])
        let stale = await service().move([row, report.app], excluding: [])
        XCTAssertEqual(stale.count, 2)
        XCTAssertTrue(fs.fileExists(atPath: app.path))
        XCTAssertTrue(fs.fileExists(atPath: agent.path))
    }

    func testPairedUninstallAndRestorePreserveUnselectedDocument() async throws {
        let report = try scan()
        let worker = service()
        let selected = report.items.filter { AppRemoval.category(of: $0) != .data } + [report.app]
        let errors = await worker.move(selected, excluding: [])
        XCTAssertEqual(errors, [])
        XCTAssertTrue(selected.allSatisfy { !fs.fileExists(atPath: $0.url.path) })
        XCTAssertTrue(fs.fileExists(atPath: data.path))
        let entries = await worker.history()
        XCTAssertEqual(entries.count, selected.count)
        XCTAssertEqual(Set(entries.compactMap(\.uninstallID)).count, 1)
        XCTAssertTrue(entries.allSatisfy { $0.uninstallID != nil && $0.careID == nil })
        let restored = await worker.restore(entries)
        XCTAssertEqual(restored, [])
        XCTAssertTrue(selected.allSatisfy { fs.fileExists(atPath: $0.url.path) })
    }

    func testJournalAloneCannotReinstallLaunchAgent() async throws {
        let report = try scan()
        let worker = service()
        let row = try XCTUnwrap(report.items.first { $0.url == agent })
        let errors = await worker.move([row, report.app], excluding: [])
        XCTAssertEqual(errors, [])
        let restarted = service()
        let entries = await restarted.history()
        let restored = await restarted.restore(entries)
        XCTAssertEqual(restored.count, 1)
        XCTAssertTrue(fs.fileExists(atPath: app.path))
        XCTAssertFalse(fs.fileExists(atPath: agent.path))
    }

    func testResetRequiresOriginalInstallationAndStableTree() async throws {
        let worker = service()
        let candidate = try XCTUnwrap(try scan().items.first(where: \.suggested))
        try write(cache.appendingPathComponent("tmp/file.cache"), ["v": "updated"])
        let changed = await worker.move([candidate], excluding: [])
        XCTAssertFalse(changed.isEmpty)
        let fresh = try XCTUnwrap(try scan().items.first(where: \.suggested))
        let issues = await worker.move([fresh], excluding: [])
        XCTAssertEqual(issues, [])
        XCTAssertTrue(fs.fileExists(atPath: app.path))
        XCTAssertFalse(fs.fileExists(atPath: cache.path))
        XCTAssertTrue(fs.fileExists(atPath: agent.path))
    }
}
