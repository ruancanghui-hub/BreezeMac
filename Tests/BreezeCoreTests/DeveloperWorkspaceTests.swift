import XCTest
import Darwin
@testable import BreezeCore

final class DeveloperWorkspaceTests: XCTestCase {
    private var root: URL!
    private var app: URL!
    private let fs = FileManager.default
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        let temp = try XCTUnwrap(realpath(fs.temporaryDirectory.path, nil))
        defer { free(temp) }
        root = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("BreezeWorkspaceTests-" + UUID().uuidString, isDirectory: true)
        app = root.appendingPathComponent("Example", isDirectory: true)
        try fs.createDirectory(at: app, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root, root.lastPathComponent.hasPrefix("BreezeWorkspaceTests-") { try fs.removeItem(at: root) }
    }

    func testRootPickerHonorsExclusionsAndKeepsPhysicalPaths() throws {
        XCTAssertTrue(DeveloperWorkspace.accepts(root: root))
        XCTAssertFalse(TrashService.supportsDeveloperProject(URL(fileURLWithPath: "/Users/Shared/Example", isDirectory: true)))
        XCTAssertTrue(TrashService.supportsDeveloperProject(fs.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Example", isDirectory: true)))
        XCTAssertFalse(DeveloperWorkspace.accepts(root: root, excluding: [root]))
        XCTAssertFalse(DeveloperWorkspace.accepts(root: URL(fileURLWithPath: "/")))
        XCTAssertFalse(DeveloperWorkspace.accepts(root: fs.homeDirectoryForCurrentUser))
        let alias = root.appendingPathComponent("Alias")
        try fs.createSymbolicLink(at: alias, withDestinationURL: app)
        XCTAssertFalse(DeveloperWorkspace.accepts(root: alias))
    }

    func testDockerDiskOnlyCountsLocalAllocatedBlocks() throws {
        let disk = root.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        XCTAssertNil(DeveloperDiskImage.inspect(home: root, excluding: []))
        try file(disk)
        var node = stat()
        XCTAssertEqual(lstat(disk.path, &node), 0)
        XCTAssertEqual(DeveloperDiskImage.inspect(home: root, excluding: []), Int64(node.st_blocks) * 512)
        XCTAssertNil(DeveloperDiskImage.inspect(home: root, excluding: [disk]))
        try fs.removeItem(at: disk)
        try fs.createSymbolicLink(at: disk, withDestinationURL: app)
        XCTAssertNil(DeveloperDiskImage.inspect(home: root, excluding: []))
    }

    private func file(_ url: URL) throws {
        try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Synthetic test file".utf8).write(to: url)
    }

    private func bucket(_ i: Int, of project: URL? = nil) -> URL {
        (project ?? app).appendingPathComponent(".dart_tool/flutter_build", isDirectory: true)
            .appendingPathComponent(String(format: "%032x", i), isDirectory: true)
    }

    private func setupFlutter(in project: URL? = nil, count: Int = 5) throws {
        let p = project ?? app!
        try file(p.appendingPathComponent("pubspec.yaml"))
        try file(p.appendingPathComponent("lib/main.dart"))
        for i in 0..<count {
            for name in DeveloperWorkspace.debugEntries where name != "App.framework" {
                try file(bucket(i, of: p).appendingPathComponent(name))
            }
        }
    }

    private func age(_ project: URL? = nil, days: Double = 41) throws {
        let p = project ?? app!
        let date = Date().addingTimeInterval(-days * day)
        let entries = try fs.subpathsOfDirectory(atPath: p.path)
        for name in entries + [""] {
            let target = name.isEmpty ? p : p.appendingPathComponent(name)
            var st = stat()
            guard lstat(target.path, &st) == 0, st.st_mode & S_IFMT != S_IFLNK else { continue }
            try fs.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
        }
    }

    private func check(_ g: DeveloperGroup, days: Int = 30, moved: Set<String> = []) throws {
        try DeveloperWorkspace.validate(g, days: days, moved: moved, activity: { _ in })
    }

    private func ready() async throws -> [DeveloperGroup] {
        try setupFlutter()
        try age()
        let scan = await DeveloperWorkspace.scan(root: root)
        return try XCTUnwrap(scan.projects.first).groups(days: 30)
    }

    func testEachProjectHasIndependentAgeAndKeepsTwoNewest() async throws {
        let second = root.appendingPathComponent("另一个工程", isDirectory: true)
        try setupFlutter()
        try setupFlutter(in: second, count: 3)
        try age()
        try age(second, days: 17)
        try fs.setAttributes([.modificationDate: Date().addingTimeInterval(-37 * day)],
                             ofItemAtPath: bucket(0).appendingPathComponent("app.dill").path)
        let report = await DeveloperWorkspace.scan(root: root)
        XCTAssertEqual(report.warnings, [])
        XCTAssertTrue(report.complete)
        XCTAssertEqual(report.projects.count, 2)
        let project = try XCTUnwrap(report.projects.first { $0.url.path == self.app.path })
        XCTAssertEqual(project.groupCount, 5)
        XCTAssertEqual(project.matchedCount, 5)
        XCTAssertEqual(project.groups(days: 30).map(\.id), [bucket(1).path, bucket(2).path, bucket(3).path])
        let recent = try XCTUnwrap(report.projects.first { $0.url.path == second.path })
        XCTAssertTrue(recent.groups(days: 30).isEmpty)
        XCTAssertEqual(recent.groups(days: 14).count, 1)
        XCTAssertEqual(recent.groups(days: 7).count, 1)
        XCTAssertTrue(recent.groups(days: 0).isEmpty)
        let g = try XCTUnwrap(recent.groups(days: 14).first)
        XCTAssertThrowsError(try check(g, days: 7))
        XCTAssertThrowsError(try check(g, days: 30))
        XCTAssertNoThrow(try check(g, days: 14))
        XCTAssertEqual(g.candidate.kind, .developer)
        XCTAssertFalse(g.candidate.suggested)
        XCTAssertGreaterThan(g.bytes, 0)
    }

    func testAuditShapeProtectsUnknownFilesSymbolsArchivesHiddenEntriesAndLinks() async throws {
        try setupFlutter(count: 9)
        try file(bucket(0).appendingPathComponent("Archive.xcarchive/Info.plist"))
        try file(bucket(1).appendingPathComponent("App.framework.dSYM/Symbols"))
        try file(bucket(2).appendingPathComponent("App.framework/.extra"))
        try file(bucket(3).appendingPathComponent(".env"))
        let external = root.appendingPathComponent("copy")
        try fs.linkItem(at: bucket(4).appendingPathComponent("app.dill"), to: external)
        let linked = bucket(5).appendingPathComponent("app.dill")
        try fs.removeItem(at: linked)
        try fs.createSymbolicLink(at: linked, withDestinationURL: external)
        try age()
        let report = await DeveloperWorkspace.scan(root: root)
        let project = try XCTUnwrap(report.projects.first)
        XCTAssertEqual(project.groupCount, 9)
        XCTAssertEqual(project.matchedCount, 3)
        XCTAssertEqual(project.groups(days: 30).map(\.id), [bucket(6).path])
    }

    func testNoMovesForYoungOrInsufficientGroupsOrNonFlutterArtifacts() async throws {
        try setupFlutter(count: 2)
        try age()
        let another = root.appendingPathComponent("other")
        try setupFlutter(in: another)
        try file(another.appendingPathComponent("build/ios/package.ipa"))
        try file(another.appendingPathComponent("node_modules/npm/package.json"))
        try file(root.appendingPathComponent("native/.build/debug/app"))
        try file(root.appendingPathComponent("ios/Pods/Pods.lock"))
        try file(root.appendingPathComponent("source/build/main.dart"))
        let report = await DeveloperWorkspace.scan(root: root)
        XCTAssertTrue(report.projects.allSatisfy { $0.groups(days: 7).isEmpty })
        XCTAssertFalse(report.projects.contains { $0.name == "source" })
        for key in ["build", "node_modules", "Pods", ".build", ".dart_tool/flutter_build"] {
            XCTAssertGreaterThan(report.totals[key] ?? 0, 0)
        }
        XCTAssertEqual(report.projects.reduce(0) { $0 + $1.bytes }, report.totals.values.reduce(0, +))
    }

    func testDeepEditsAndNewlyExcludedChildrenInvalidateReview() async throws {
        let groups = try await ready()
        let g = try XCTUnwrap(groups.first)
        XCTAssertNoThrow(try check(g))
        XCTAssertThrowsError(try DeveloperWorkspace.validate(g, days: 30,
            excluding: [g.url.appendingPathComponent("App.framework/App")], activity: { _ in }))
        XCTAssertThrowsError(try DeveloperWorkspace.validate(g, days: 30) { _ in throw WorkspaceIssue.active })
        try Data(repeating: 9, count: 8192).write(to: g.url.appendingPathComponent("App.framework/App"))
        XCTAssertThrowsError(try check(g))
        let scan = await DeveloperWorkspace.scan(root: root)
        XCTAssertEqual(scan.projects.first?.groups(days: 7).count, 0)
    }

    func testExpectedPriorMoveIsAllowedButSubsequentSourceChangeIsNot() async throws {
        let groups = try await ready()
        let first = try XCTUnwrap(groups.first)
        let last = try XCTUnwrap(groups.last)
        try check(first)
        let trashed = root.appendingPathComponent("stand-in")
        try fs.moveItem(at: first.url, to: trashed)
        XCTAssertThrowsError(try check(last))
        XCTAssertNoThrow(try check(last, moved: [first.id]))
        try DeveloperWorkspace.validateRestoredGroup(at: trashed, activity: { _ in })
        try file(trashed.appendingPathComponent("Certificate.p12"))
        XCTAssertThrowsError(try DeveloperWorkspace.validateRestoredGroup(at: trashed, activity: { _ in }))
        try file(app.appendingPathComponent("lib/main.dart"))
        XCTAssertThrowsError(try check(last, moved: [first.id]))
    }

    func testSwapWhileVerifyingActivityIsDetected() async throws {
        let groups = try await ready()
        let g = try XCTUnwrap(groups.first)
        XCTAssertThrowsError(try DeveloperWorkspace.validate(g, days: 30) { url in
            try self.file(url.appendingPathComponent("new"))
        })
    }

    func testExclusionsRootSymlinksAndDepth() async throws {
        try setupFlutter()
        try age()
        let alias = root.appendingPathComponent("link", isDirectory: true)
        try fs.createSymbolicLink(at: alias, withDestinationURL: app)
        let linked = await DeveloperWorkspace.scan(root: alias)
        XCTAssertTrue(linked.projects.isEmpty)
        XCTAssertFalse(linked.complete)
        let excluded = await DeveloperWorkspace.scan(root: root, excluding: [app])
        XCTAssertTrue(excluded.projects.isEmpty)
        let child = await DeveloperWorkspace.scan(root: root, excluding: [bucket(1).appendingPathComponent("app.dill")])
        XCTAssertTrue(child.projects.flatMap { $0.groups(days: 30) }.isEmpty)
        let deep = root.appendingPathComponent("1/2/3/4/5")
        try setupFlutter(in: deep)
        try age(deep)
        let normal = await DeveloperWorkspace.scan(root: root)
        XCTAssertEqual(normal.projects.map(\.id), [app.path])
    }

    func testOpenWriterBlocksExecutionEvenWhenFilesHaveNotChanged() async throws {
        let groups = try await ready()
        let entry = try XCTUnwrap(groups.first)
        XCTAssertNoThrow(try WorkspaceActivity.requireNoWriter(entry.url, pids: [getpid()]))
        let handle = try FileHandle(forWritingTo: entry.url.appendingPathComponent("app.dill"))
        defer { try? handle.close() }
        XCTAssertThrowsError(try WorkspaceActivity.requireNoWriter(entry.url, pids: [getpid()])) { error in
            XCTAssertEqual(error as? WorkspaceIssue, .active)
        }
    }

    func testWorktreeReferenceAndRepositoryChangesAreProtected() async throws {
        let groups = try await ready()
        let g = try XCTUnwrap(groups.first)
        try file(app.appendingPathComponent(".git"))
        XCTAssertThrowsError(try check(g))
        try age()
        let linked = await DeveloperWorkspace.scan(root: root)
        XCTAssertEqual(linked.projects.first?.groups(days: 14).count, 0)
        XCTAssertFalse(linked.complete)
    }

    func testTrackedGroupIsRejectedAndBranchChangeInvalidatesScan() async throws {
        try setupFlutter()
        func git(_ args: [String]) throws {
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            tool.arguments = ["-C", app.path] + args
            tool.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "PATH": "/usr/bin:/bin"]
            try tool.run()
            tool.waitUntilExit()
            try XCTSkipIf(tool.terminationStatus != 0, "Git not available in this test environment")
        }
        try git(["init", "-q"])
        try git(["add", "--", bucket(0).appendingPathComponent("app.dill").path])
        try age()
        let scan = await DeveloperWorkspace.scan(root: root)
        let groups = try XCTUnwrap(scan.projects.first).groups(days: 30)
        XCTAssertThrowsError(try check(XCTUnwrap(groups.first)))
        let last = try XCTUnwrap(groups.last)
        XCTAssertNoThrow(try check(last))
        try Data("ref: refs/heads/other\n".utf8).write(to: app.appendingPathComponent(".git/HEAD"))
        XCTAssertThrowsError(try check(last))
    }
}

