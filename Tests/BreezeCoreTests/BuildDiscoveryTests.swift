import Darwin
import XCTest
@testable import BreezeCore

final class BuildDiscoveryTests: XCTestCase {
    private let fs = FileManager.default
    private var home: URL!
    private var workspace: URL!
    private var project: URL!
    private let token = String(repeating: "1ace", count: 8)
    private let kernel = Data([0x90, 0xab, 0xcd, 0xef, 0x00])
    private var fileName: String { token + ".cache.dill.track.dill" }
    private var locations: BuildCacheLocations {
        .init(workspace: workspace, derived: home.appendingPathComponent("Library/Developer/Xcode/DerivedData"),
              dart: home.appendingPathComponent(".dartServer/.analysis-driver"))
    }

    override func setUpWithError() throws {
        let temp = try XCTUnwrap(realpath(fs.temporaryDirectory.path, nil))
        defer { free(temp) }
        home = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("BreezeDiscovery-" + UUID().uuidString, isDirectory: true)
        workspace = home.appendingPathComponent("work", isDirectory: true)
        project = workspace.appendingPathComponent("演示 App/app", isDirectory: true)
        try makeFlutter(project)
        try git(["init", "-q"], in: workspace)
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("BreezeDiscovery-") { try fs.removeItem(at: home) }
    }

    private func makeFlutter(_ project: URL) throws {
        try write(project.appendingPathComponent("pubspec.yaml"),
                  Data("name: demo\ndependencies:\n  flutter:\n    sdk: flutter # SDK\n".utf8))
        try write(project.appendingPathComponent("lib/main.dart"))
        try write(project.appendingPathComponent(".gitignore"), Data("/build/\n.dart_tool/\n".utf8))
    }

    private func git(_ args: [String], in root: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = ["-C", root.path] + args
        task.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
    }

    private func write(_ url: URL, _ data: Data = Data([42])) throws {
        try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func discover(_ excluded: [URL] = []) throws -> Set<BuildCacheTarget> {
        var found = Set<BuildCacheTarget>()
        try BuildCacheDiscovery.discover(locations: locations, excluded: excluded,
                                         progress: { _ in }, warning: { _ in }, found: { found.insert($0) })
        return found
    }

    func testChecksIndependentGitRootsAndProtectedAncestors() throws {
        let second = workspace.appendingPathComponent("two", isDirectory: true)
        try makeFlutter(second)
        try git(["init", "-q"], in: second)
        let primary = project.appendingPathComponent("build/" + fileName)
        let other = second.appendingPathComponent("build/test_cache/build/" + fileName)
        try write(primary, kernel)
        try write(other, kernel)
        let found = try discover()
        XCTAssertEqual(Set(found.map { $0.url.path }), [primary.path, other.path])
        XCTAssertTrue(found.allSatisfy { $0.kind == .flutterKernel })
        XCTAssertEqual(try discover([project.deletingLastPathComponent(), other]), [])
        try git(["add", "-f", "--", "build/" + fileName], in: second.appendingPathComponent("build/test_cache"))
        XCTAssertEqual(try discover().map { $0.url.path }, [primary.path])
        try fs.removeItem(at: project.appendingPathComponent(".gitignore"))
        XCTAssertTrue(try discover().isEmpty)
        XCTAssertTrue(fs.fileExists(atPath: primary.path))
    }

    func testCaseVariantInIndexIsProtected() throws {
        let build = project.appendingPathComponent("Build/" + fileName)
        try write(build, kernel)
        try git(["add", "-f", "--", "Build/" + fileName], in: project)
        XCTAssertTrue(try discover().isEmpty)
    }

    func testNoCustomGitMonitorIsLaunched() throws {
        let marker = home.appendingPathComponent("invoked")
        let hook = home.appendingPathComponent("monitor")
        try write(hook, Data("#!/bin/sh\n/usr/bin/touch '\(marker.path)'\n".utf8))
        try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hook.path)
        try git(["config", "core.fsmonitor", hook.path], in: workspace)
        try write(project.appendingPathComponent("build/" + fileName), kernel)
        XCTAssertEqual(try discover().count, 1)
        XCTAssertFalse(fs.fileExists(atPath: marker.path))
    }

    func testDartOnlyUnknownReleaseNestedAndWrongMagicAreNeverEligible() throws {
        let valid = project.appendingPathComponent("build/" + fileName)
        try write(valid, kernel)
        try write(project.appendingPathComponent("build/custom/" + fileName), kernel)
        try write(project.appendingPathComponent("build/test_cache/build/" + fileName))
        try write(project.appendingPathComponent("build/ios/ipa/App.ipa"))
        let backup = workspace.appendingPathComponent("历史备份")
        try makeFlutter(backup)
        try write(backup.appendingPathComponent("build/" + fileName), kernel)
        XCTAssertEqual(try discover().map { $0.url.path }, [valid.path])
        try write(project.appendingPathComponent("pubspec.yaml"), Data("name: dart_only\n".utf8))
        XCTAssertTrue(try discover().isEmpty)
    }

    func testOnlyKnownDebugGroupsAndAnchoredAppBundles() throws {
        let group = project.appendingPathComponent(".dart_tool/flutter_build/" + token)
        for name in ["debug_unpack_ios.stamp", ".filecache", "outputs.json", "kernel_snapshot_program.d",
                     "App.framework/App"] { try write(group.appendingPathComponent(name)) }
        try write(group.appendingPathComponent("app.dill"), kernel)
        for build in ["Debug-qa-iphonesimulator", "Release-iphoneos", "Profile-iphoneos"] {
            let dir = project.appendingPathComponent("build/ios/" + build)
            for name in [".last_build_id", "Runner.app/Runner", "Runner.app/Frameworks/App.framework/flutter_assets/kernel_blob.bin",
                         "App.framework/App", "App.framework/flutter_assets/kernel_blob.bin", "Flutter.framework/Flutter"] {
                try write(dir.appendingPathComponent(name))
            }
        }
        let result = try discover()
        XCTAssertEqual(result.filter { $0.kind == .flutterDebug }.map { $0.url.path }, [group.path])
        XCTAssertEqual(result.filter { $0.kind == .flutterIOS }.count, 2)
        XCTAssertTrue(result.filter { $0.kind == .flutterIOS }.allSatisfy { $0.url.path.contains("Debug-qa-") })
        XCTAssertEqual(try discover([group.appendingPathComponent("outputs.json")]).count, 2)
        try write(group.appendingPathComponent("release_unpack_ios.stamp"))
        XCTAssertFalse(try BuildCacheDiscovery.targets(for: project).contains { $0.kind == .flutterDebug })
    }

    func testNeverTraversesSymbolicWorkspaceChildrenOrBuildAncestors() throws {
        let elsewhere = home.appendingPathComponent("elsewhere")
        try makeFlutter(elsewhere)
        try git(["init", "-q"], in: elsewhere)
        try write(elsewhere.appendingPathComponent("build/" + fileName), kernel)
        try fs.createSymbolicLink(at: workspace.appendingPathComponent("link"), withDestinationURL: elsewhere)
        try fs.createSymbolicLink(at: project.appendingPathComponent("build"),
                                  withDestinationURL: elsewhere.appendingPathComponent("build"))
        XCTAssertTrue(try discover().isEmpty)
    }

    func testSharedTargetsAreNarrowAndRespectProtectedDescendants() throws {
        let xcode = locations.derived
        let runner = xcode.appendingPathComponent("Runner-" + String(repeating: "a", count: 28))
        let modules = xcode.appendingPathComponent("ModuleCache.noindex/bucket/a.pcm")
        let store = runner.appendingPathComponent("Index.noindex/DataStore/index")
        let db = runner.appendingPathComponent("Build/Intermediates.noindex/XCBuildData/build.db")
        for url in [modules, store, db, locations.dart.appendingPathComponent("01/" + token + ".linked"),
                    runner.appendingPathComponent("SourcePackages/example.pcm"),
                    runner.appendingPathComponent("Build/Products/Runner.app/Runner"),
                    runner.appendingPathComponent("Build/Intermediates.noindex/ArchiveIntermediates/a.pcm"),
                    xcode.appendingPathComponent("Other/Build/Intermediates.noindex/XCBuildData/build.db")] {
            try write(url)
        }
        let found = try BuildCacheDiscovery.sharedTargets(locations: locations)
        XCTAssertEqual(found.count, 4)
        XCTAssertEqual(Set(found.map(\.kind)), [.modules, .intermediates, .index, .dart])
        XCTAssertTrue(found.allSatisfy { $0.project == nil })
        XCTAssertEqual(try discover([runner, modules]).map(\.kind), [.dart])
        XCTAssertEqual(try discover([store, db, modules, locations.dart]), [])
    }
}
