import Foundation
import XCTest
@testable import BreezeCore

/// The home, project, Trash and journals in this suite are all disposable.
final class DeveloperMoveTests: XCTestCase {
    private let fs = FileManager.default
    private var home: URL!
    private var workspace: URL!
    private var bin: URL!

    override func setUpWithError() throws {
        let base = try XCTUnwrap(realpath(fs.temporaryDirectory.path, nil))
        defer { free(base) }
        home = URL(fileURLWithPath: String(cString: base), isDirectory: true)
            .appendingPathComponent("BreezeDev-" + UUID().uuidString, isDirectory: true)
        bin = home.appendingPathComponent(".Trash", isDirectory: true)
        workspace = home.appendingPathComponent("Documents/Work", isDirectory: true)
        try fs.createDirectory(at: bin, withIntermediateDirectories: true)
        let project = workspace.appendingPathComponent("Demo", isDirectory: true)
        for i in 1...6 {
            let root = project.appendingPathComponent(".dart_tool/flutter_build/" + String(format: "%032x", i))
            try fs.createDirectory(at: root.appendingPathComponent("App.framework"), withIntermediateDirectories: true)
            for path in DeveloperWorkspace.debugEntries where path != "App.framework" {
                try Data([1, 2, 3]).write(to: root.appendingPathComponent(path))
            }
        }
        try Data("name: demo".utf8).write(to: project.appendingPathComponent("pubspec.yaml"))
        for part in (try fs.subpathsOfDirectory(atPath: project.path)) + [""] {
            try fs.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -41 * 86400)],
                                 ofItemAtPath: project.appendingPathComponent(part).path)
        }
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("BreezeDev-") { try fs.removeItem(at: home) }
    }

    private func service(interrupt: Bool = false) -> TrashService {
        let folder = bin!
        return TrashService(home: home, checkGroup: {
            try DeveloperWorkspace.validate($0, days: $1, excluding: $2, moved: $3, activity: { _ in })
        }, checkRestoration: {
            try DeveloperWorkspace.validateRestoredGroup(at: $0, activity: { _ in })
        }) { url in
            let target = folder.appendingPathComponent("moved-" + url.lastPathComponent, isDirectory: true)
            try FileManager.default.moveItem(at: url, to: target)
            if interrupt { throw CancellationError() }
            return target
        }
    }

    private func selection() async throws -> [DeveloperMove] {
        let report = await DeveloperWorkspace.scan(root: workspace)
        let project = try XCTUnwrap(report.projects.first)
        let groups = project.groups(days: 30)
        XCTAssertEqual(groups.count, 4)
        return groups.map { DeveloperMove(group: $0, days: 30) }
    }

    func testReopenBatchAndRestoreWithoutTouchingKeepers() async throws {
        let list = try await selection()
        let batch = UUID()
        let issues = await service().moveDeveloper(list, root: workspace, excluding: [], batchID: batch)
        XCTAssertEqual(issues, [])
        let reopened = service()
        let items = await reopened.history()
        XCTAssertEqual(items.count, 4)
        XCTAssertTrue(items.allSatisfy { $0.batchID == batch })
        let dir = list[0].group.url.deletingLastPathComponent()
        XCTAssertEqual(try fs.contentsOfDirectory(atPath: dir.path).count, 2)
        let errors = await reopened.restore(items)
        XCTAssertEqual(errors, [])
        XCTAssertEqual(try fs.contentsOfDirectory(atPath: dir.path).count, 6)
        let history = await service().history()
        XCTAssertEqual(history.filter(\.restored).count, 4)
    }

    func testRescanAfterTrialCanReviewRemainingOldGroup() async throws {
        let list = try await selection()
        let issues = await service().moveDeveloper(Array(list.prefix(3)), root: workspace, excluding: [], batchID: UUID())
        XCTAssertEqual(issues, [])
        let report = await DeveloperWorkspace.scan(root: workspace)
        XCTAssertEqual(report.projects.first?.groups(days: 30).map(\.id), [list[3].group.id])
    }

    func testEditInRetainedGroupStopsNextMove() async throws {
        let list = try await selection()
        let svc = service()
        let other = list[0].group.url.deletingLastPathComponent()
            .appendingPathComponent(String(format: "%032x", 6) + "/app.dill")
        let issues = await svc.moveDeveloper(list, root: workspace, excluding: [], batchID: UUID()) { count in
            if count == 1 { try? Data([7, 8, 9, 10]).write(to: other) }
        }
        XCTAssertEqual(issues.count, 3)
        let history = await svc.history()
        XCTAssertEqual(history.count, 1)
        XCTAssertTrue(list.dropFirst().allSatisfy { fs.fileExists(atPath: $0.group.url.path) })
    }

    func testNoGeneralMoveAndNoShortOrExcludedPolicy() async throws {
        let first = try await selection()[0].group
        let svc = service()
        let generic = await svc.move([first.candidate], excluding: [])
        XCTAssertFalse(generic.isEmpty)
        let seven = await svc.moveDeveloper([.init(group: first, days: 7)], root: workspace, excluding: [], batchID: UUID())
        XCTAssertFalse(seven.isEmpty)
        let denied = await svc.moveDeveloper([.init(group: first, days: 30)], root: workspace, excluding: [first.project], batchID: UUID())
        XCTAssertFalse(denied.isEmpty)
        XCTAssertTrue(fs.fileExists(atPath: first.url.path))
    }

    func testRecoveryAfterMoveButBeforeCommit() async throws {
        let list = try await selection()
        let id = UUID()
        let issues = await service(interrupt: true).moveDeveloper(list, root: workspace, excluding: [], batchID: id)
        XCTAssertFalse(issues.isEmpty)
        let history = await service().history()
        XCTAssertEqual(history.count, 1)
        let record = try XCTUnwrap(history.first)
        XCTAssertEqual(record.batchID, id)
        let result = await service().restore(history)
        XCTAssertTrue(result.isEmpty)
        XCTAssertTrue(fs.fileExists(atPath: record.original.path))
    }

    func testDirectorySwapAndLateEditsSkipEntireProject() async throws {
        let moves = try await selection()
        try Data([1,2,4]).write(to: moves[0].group.url.appendingPathComponent("App.framework/App"))
        let issues = await service().moveDeveloper(moves, root: workspace, excluding: [], batchID: UUID())
        XCTAssertEqual(issues.count, moves.count)
        XCTAssertEqual(try fs.contentsOfDirectory(atPath: bin.path).count, 0)
    }

    func testNoOverwriteOrChildModificationInTrash() async throws {
        let list = try await selection()
        let svc = service()
        let errors = await svc.moveDeveloper(Array(list.prefix(2)), root: workspace, excluding: [], batchID: UUID())
        XCTAssertEqual(errors, [])
        let history = await svc.history()
        guard history.count == 2 else { XCTFail("Expected two journal entries"); return }
        try fs.createDirectory(at: history[0].original, withIntermediateDirectories: false)
        try Data([7]).write(to: history[1].trashed.appendingPathComponent("app.dill"))
        let failures = await svc.restore(history)
        XCTAssertEqual(failures.count, 2)
        XCTAssertTrue(history.allSatisfy { fs.fileExists(atPath: $0.trashed.path) })
    }

    func testCancelStopsAfterFirstCommittedGroup() async throws {
        let list = try await selection()
        let svc = service()
        let root = workspace!
        let task = Task {
            await svc.moveDeveloper(list, root: root, excluding: [], batchID: UUID()) { count in
                if count == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let issues = await task.value
        XCTAssertFalse(issues.isEmpty)
        let history = await svc.history()
        XCTAssertEqual(history.count, 1)
        XCTAssertTrue(list.dropFirst().allSatisfy { fs.fileExists(atPath: $0.group.url.path) })
    }

    func testTrendIgnoresSameDayAndUsesWeeklyBaseline() throws {
        var trend = DeveloperTrends()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = Date(timeIntervalSince1970: 1700000000)
        for i in 0...8 {
            trend.record(.init(date: today.addingTimeInterval(Double(i) * 86400), totals: ["build": Int64(i)]), calendar: calendar)
        }
        let now = today.addingTimeInterval(8 * 86400)
        trend.record(.init(date: now, totals: ["store": 1]), calendar: calendar)
        XCTAssertEqual(trend.days.count, 9)
        let base = try XCTUnwrap(trend.week(before: now, calendar: calendar))
        XCTAssertEqual(DeveloperTrends.delta(from: base, to: try XCTUnwrap(trend.days.last)), ["build": -1, "store": 1])
        XCTAssertNil(trend.week(before: now.addingTimeInterval(15 * 86400), calendar: calendar))
    }
}
