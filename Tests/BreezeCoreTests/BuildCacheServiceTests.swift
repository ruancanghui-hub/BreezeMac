import Darwin
import Foundation
import XCTest
@testable import BreezeCore

/// End-to-end preview, approval and removal. All inputs, Git state and logs live
/// in a new disposable home, with deterministic activity snapshots.
final class BuildCacheServiceTests: XCTestCase {
    private let fs = FileManager.default
    private var home: URL!
    private var work: URL { home.appendingPathComponent("Documents/work", isDirectory: true) }
    private var project: URL { work.appendingPathComponent("示例 App", isDirectory: true) }
    private var logs: URL { home.appendingPathComponent("Library/Logs", isDirectory: true) }
    private var first: URL { kernel("a") }
    private var second: URL { kernel("b") }
    private var source: URL { project.appendingPathComponent("lib/main.dart") }
    private let payload = Data([0x90, 0xab, 0xcd, 0xef]) + Data(repeating: 42, count: 8192)
    private var service: BuildCacheService { BuildCacheService(home: home, activity: { _ in [] }) }

    private func kernel(_ token: String) -> URL {
        project.appendingPathComponent("build/" + String(repeating: token, count: 32) + ".cache.dill.track.dill")
    }

    private func git(_ args: [String]) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = ["-C", project.path] + args
        task.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path,
                            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
    }

    private func writeCache(_ url: URL) throws {
        try payload.write(to: url, options: .atomic)
        try fs.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -36_000)], ofItemAtPath: url.path)
    }

    override func setUpWithError() throws {
        let temp = try XCTUnwrap(realpath(fs.temporaryDirectory.path, nil))
        defer { free(temp) }
        home = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("BreezeService-" + UUID().uuidString, isDirectory: true)
        for dir in [logs, first.deletingLastPathComponent(), source.deletingLastPathComponent()] {
            try fs.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try git(["init", "-q"])
        try Data("/build/\n.dart_tool/\n".utf8).write(to: project.appendingPathComponent(".gitignore"))
        try Data("name: demo\ndependencies:\n  flutter:\n    sdk: flutter\n".utf8)
            .write(to: project.appendingPathComponent("pubspec.yaml"))
        try Data("void main() {}".utf8).write(to: source)
        try writeCache(first)
        try writeCache(second)
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("BreezeService-") { try fs.removeItem(at: home) }
    }

    private func preview() async throws -> BuildCachePlan {
        let plan = try await service.scan(workspace: work, excluding: [])
        XCTAssertEqual(Set(plan.items.map(\.id)), [first.path, second.path])
        XCTAssertTrue(plan.items.allSatisfy { $0.kind == .flutterKernel && $0.bytes > 0 })
        XCTAssertEqual(try fs.contentsOfDirectory(atPath: logs.path), [])
        try verifyOriginals()
        return plan
    }

    private func verifyOriginals() throws {
        XCTAssertEqual(try Data(contentsOf: first), payload)
        XCTAssertEqual(try Data(contentsOf: second), payload)
        XCTAssertEqual(try String(contentsOf: source), "void main() {}")
    }

    func testOnlyApprovedItemRemovedAndReceiptMatchesActualRemoval() async throws {
        let plan = try await preview()
        try writeCache(kernel("c"))
        let result = try await service.release(plan, selected: [first.path], excluding: [])
        XCTAssertFalse(result.stopped)
        XCTAssertEqual(result.removed.map { $0.url.path }, [first.path])
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertEqual(result.bytes, try XCTUnwrap(plan.items.first { $0.id == first.path }).bytes)
        XCTAssertFalse(fs.fileExists(atPath: first.path))
        XCTAssertEqual(try Data(contentsOf: second), payload)
        XCTAssertEqual(try Data(contentsOf: kernel("c")), payload)
        XCTAssertEqual(try String(contentsOf: source), "void main() {}")
        let record = try XCTUnwrap(result.record)
        XCTAssertEqual(record.deletingLastPathComponent().path, logs.path)
        let text = try String(contentsOf: record)
        XCTAssertTrue(text.contains(first.path))
        XCTAssertFalse(text.contains(second.path))
        let replay = try await service.release(plan, selected: [first.path], excluding: [])
        XCTAssertTrue(replay.removed.isEmpty)
        XCTAssertNotNil(replay.entries.first?.issue)
        let fresh = try await service.scan(workspace: work, excluding: [])
        XCTAssertEqual(Set(fresh.items.map(\.id)), [second.path, kernel("c").path])
    }

    func testOldApprovalDoesNotDeleteRebuiltFileAtSamePath() async throws {
        let plan = try await preview()
        try writeCache(first)
        let result = try await service.release(plan, selected: [first.path], excluding: [])
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertNotNil(result.entries.first?.issue)
        try verifyOriginals()
    }

    func testEmptyOrInjectedSelectionAndChangedExclusionsRejectWholeRequest() async throws {
        let plan = try await preview()
        let inputs: [(Set<String>, [URL])] = [
            ([], []), ([source.path, first.path], []), ([first.path], [project]), ([first.path], [second])
        ]
        for (selection, excluded) in inputs {
            do {
                _ = try await service.release(plan, selected: selection, excluding: excluded)
                XCTFail("Expected the entire request to be rejected")
            } catch WorkspaceIssue.changed {}
            try verifyOriginals()
        }
        XCTAssertEqual(try fs.contentsOfDirectory(atPath: logs.path), [])
    }

    func testGitIndexChangeAfterApprovalProtectsUntrackedSiblingToo() async throws {
        let plan = try await preview()
        try git(["add", "-f", "--", "build/" + first.lastPathComponent])
        let result = try await service.release(plan, selected: [first.path, second.path], excluding: [])
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertEqual(result.entries.compactMap(\.issue).count, 2)
        try verifyOriginals()
    }

    func testActiveProjectOrOpenItemIsProtectedOnScanAndRecheck() async throws {
        let plan = try await preview()
        for url in [first, first.deletingLastPathComponent(), project] {
            let inode = try XCTUnwrap(FileIdentity(url: url)).inode
            let busy = BuildCacheService(home: home, activity: { _ in [inode] })
            let filtered = try await busy.scan(workspace: work, excluding: [])
            XCTAssertEqual(filtered.items.map(\.id), url == first ? [second.path] : [])
            XCTAssertFalse(filtered.protected.isEmpty)
            if url == project {
                XCTAssertEqual(filtered.busyProjects[project], plan.items.reduce(0) { $0 + $1.bytes })
            }
            let result = try await busy.release(plan, selected: [first.path], excluding: [])
            XCTAssertTrue(result.removed.isEmpty)
            XCTAssertNotNil(result.entries.first?.issue)
            try verifyOriginals()
        }
    }

    func testRunningDartVMOnlyEstimatesVerifiedCachesAndBlocksOldApprovals() async throws {
        let recent = kernel("c")
        try payload.write(to: recent)
        let excluded = [second]
        let approved = try await service.scan(workspace: work, excluding: excluded)
        XCTAssertEqual(approved.items.map(\.id), [first.path])
        let bytes = try XCTUnwrap(approved.items.first).bytes
        XCTAssertGreaterThan(bytes, 0)

        let busy = BuildCacheService(home: home, activity: { _ in
            throw BuildCacheActivity.Running(tool: "dartvm")
        })
        let plan = try await busy.scan(workspace: work, excluding: excluded)
        XCTAssertEqual(try XCTUnwrap(plan.readOnlyUsage), [project: bytes])
        XCTAssertTrue(plan.warnings.contains { $0.contains("dartvm") })
        XCTAssertTrue(plan.items.isEmpty)
        do {
            _ = try await service.release(plan, selected: [first.path], excluding: excluded)
            XCTFail("A read-only estimate cannot authorize removal even after Dart exits")
        } catch WorkspaceIssue.changed {}

        let result = try await busy.release(approved, selected: [first.path], excluding: excluded)
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertTrue(try XCTUnwrap(result.entries.first?.issue).contains("dartvm"))
        try verifyOriginals()
        XCTAssertEqual(try Data(contentsOf: recent), payload)
    }

    func testUnavailableActivityBlocksAllCandidates() async throws {
        let plan = try await preview()
        let unavailable = BuildCacheService(home: home, activity: { _ in throw WorkspaceIssue.unknown })
        let filtered = try await unavailable.scan(workspace: work, excluding: [])
        XCTAssertTrue(filtered.items.isEmpty)
        XCTAssertFalse(filtered.warnings.isEmpty)
        let result = try await unavailable.release(plan, selected: [first.path, second.path], excluding: [])
        XCTAssertEqual(result.entries.compactMap(\.issue).count, 2)
        XCTAssertEqual(result.bytes, 0)
        try verifyOriginals()
    }

    func testCancellationAtFirstProgressStopsEntireBatch() async throws {
        let plan = try await preview()
        let worker = service
        let result = try await Task {
            try await worker.release(plan, selected: Set(plan.items.map(\.id)), excluding: []) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }.value
        XCTAssertTrue(result.stopped)
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertEqual(result.entries.compactMap(\.issue).count, 2)
        try verifyOriginals()
    }
}
