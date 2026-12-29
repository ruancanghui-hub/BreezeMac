import Darwin
import XCTest
@testable import BreezeCore

final class DeveloperProtectionTests: XCTestCase {
    private var home: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        let base = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(base) }
        home = URL(fileURLWithPath: String(cString: base), isDirectory: true)
            .appendingPathComponent("BreezeProjectSafety-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("BreezeProjectSafety-") {
            try fm.removeItem(at: home)
        }
    }

    @discardableResult
    private func put(_ name: String, old: Bool = false) throws -> URL {
        let file = home.appendingPathComponent(name)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 23, count: 8192).write(to: file)
        if old {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -42 * 86_400)], ofItemAtPath: file.path)
        }
        return file
    }

    private func item(_ file: URL, _ kind: Kind = .large) -> Candidate {
        Candidate(url: file, kind: kind, bytes: 8192)
    }

    func testFileScansExcludeProjectsEvenWhenOpenedFromInside() async throws {
        let work = home.appendingPathComponent("Work")
        try put("Work/A/.git")
        try put("Work/A/src/images/logo.png")
        try put("Work/B/pubspec.yaml")
        try put("Work/B/assets/logo.png")
        try put("Work/C/Studio.xcodeproj/project.pbxproj")
        try put("Work/C/main/logo.png")
        try put("Work/Kit/node_modules/a/icon.png")
        let personal = try put("Work/Other/memories.png")
        let kinds: Set<Kind> = [.duplicate, .similar, .download, .large, .old]
        let report = await ClutterScanner.scan(roots: [work], kinds: kinds, largeBytes: 0)
        XCTAssertEqual(report.items.map(\.url.path), [personal.path])
        XCTAssertTrue(report.warnings.contains { $0.contains("开发目录") })
        let nested = await ClutterScanner.scan(roots: [work.appendingPathComponent("A/src")], kinds: kinds)
        XCTAssertTrue(nested.items.isEmpty)
        let map = await ClutterScanner.scan(roots: [work], kinds: [.space, .duplicate, .download])
        XCTAssertEqual(map.items.filter { !$0.locked }.map(\.url.path), [personal.path])
        XCTAssertTrue(map.items.contains { $0.kind == .space && $0.name == "B" && $0.bytes > 0 })
    }

    func testProtectedAssetsAreNeverHashCandidatesOrManualMoves() async throws {
        for name in ["token.p8", "deploy.mobileprovision", "App.dSYM/symbols", "App.xcarchive/a.png",
                     "debug.APK", "release.aab", "db.sqlite-wal", "data.DB", "Account.keychain-db",
                     "backend.swift", "code.dart", "source.mm", "keystore.jks", "id_ed25519",
                     "app.ipa", "hidden/.env.production", "logs.xcresult/test.png", "package.resolved"] {
            let entry = try put("Personal/" + name)
            XCTAssertFalse(DeveloperProtection.allowsMove(item(entry), home: home), name)
        }
        let result = await ClutterScanner.scan(roots: [home], kinds: [.download, .duplicate, .large], largeBytes: 1)
        XCTAssertTrue(result.items.isEmpty)
    }

    func testNewWorkspaceOrMarkerProtectsExistingFileAndKeeper() throws {
        let root = home.appendingPathComponent("Design")
        let asset = try put("Design/Images/Icon.png")
        let copy = try put("Downloads/copy.png")
        let row = Candidate(url: copy, kind: .duplicate, bytes: 8192, keeper: asset)
        XCTAssertTrue(DeveloperProtection.allowsMove(row, home: home))
        XCTAssertFalse(DeveloperProtection.allowsMove(row, home: home, workspaces: [root]))
        XCTAssertFalse(DeveloperProtection.allowsMove(item(asset), home: home, workspaces: [root]))
        let sibling = try put("Design2/Icon.png")
        XCTAssertTrue(DeveloperProtection.allowsMove(item(sibling), home: home, workspaces: [root]))
        try put("Design/.git")
        XCTAssertFalse(DeveloperProtection.allowsMove(row, home: home))
        XCTAssertFalse(DeveloperProtection.allowsMove(item(asset), home: home))
    }

    func testDirectoryRevalidatedAfterDeepRewriteAndNewCredential() async throws {
        let first = try put("Library/Caches/com.example.Editor/a/b/blob")
        let second = try put("Library/Caches/com.example.Copy/a/b/temp")
        let report = await CleanupScanner.scan(home: home)
        let a = try XCTUnwrap(report.items.first { $0.name == "com.example.Editor" })
        let b = try XCTUnwrap(report.items.first { $0.name == "com.example.Copy" })
        XCTAssertTrue(DeveloperProtection.allowsMove(a, home: home))
        XCTAssertTrue(DeveloperProtection.allowsMove(b, home: home))
        try Data("changed".utf8).write(to: first)
        try put("Library/Caches/com.example.Copy/a/b/Private.p12")
        XCTAssertEqual(a.identity, FileIdentity(url: a.url))
        XCTAssertEqual(b.identity, FileIdentity(url: b.url))
        XCTAssertFalse(DeveloperProtection.allowsMove(a, home: home))
        XCTAssertFalse(DeveloperProtection.allowsMove(b, home: home))
        XCTAssertTrue(fm.fileExists(atPath: second.path))
    }

    func testRelatedAppDataCannotTakeProjectsDatabaseOrLinks() throws {
        let owner = "net.example.Test"
        let path = "Library/Application Support/" + owner
        let root = home.appendingPathComponent(path)
        try put(path + "/a/b/note")
        XCTAssertTrue(DeveloperProtection.allowsMove(item(root, .leftover), home: home))
        for suffix in ["a/b/.git", "a/b/Keep.db", "a/b/Keep.swift", "a/b/LocalHistory/entry"] {
            let secret = try put(path + "/" + suffix)
            XCTAssertFalse(DeveloperProtection.allowsMove(item(root, .leftover), home: home), suffix)
            try fm.removeItem(at: suffix.hasSuffix("entry") ? secret.deletingLastPathComponent() : secret)
        }
        try fm.createSymbolicLink(at: root.appendingPathComponent("redirect"), withDestinationURL: home)
        XCTAssertFalse(DeveloperProtection.allowsMove(item(root, .leftover), home: home))
    }

    func testSimulatorAndSharedCachesAreReadOnlyAcrossCategories() async throws {
        let hidden = try put("Library/Logs/CoreSimulator/CoreSimulator.log", old: true)
        let device = try put("Library/Developer/CoreSimulator/Devices/UID/photos/pic.png")
        try put("Library/Caches/org.swift.swiftpm/data.bin")
        try put(".npm/_cacache/a")
        try put(".pub-cache/packages/a")
        try put("Library/pnpm/store/a")
        try put(".gradle/caches/abc/file")
        try put(".cache/whisper/large.bin")
        let report = await CleanupScanner.scan(home: home, includeProtected: true)
        XCTAssertEqual(report.items.count, 7)
        XCTAssertTrue(report.items.allSatisfy { $0.locked && !$0.suggested })
        for entry in report.items {
            XCTAssertFalse(DeveloperProtection.allowsMove(item(entry.url, entry.kind), home: home), entry.name)
        }
        XCTAssertFalse(DeveloperProtection.allowsMove(item(hidden, .log), home: home))
        XCTAssertFalse(DeveloperProtection.allowsMove(item(device), home: home))
    }

    func testDerivedDataWithoutCheckoutsNeverProposesProjectOrDeliveryRoot() async throws {
        let base = "Library/Developer/Xcode/DerivedData"
        let project = base + "/Example"
        try put(project + "/Build/Intermediates.noindex/temp.o")
        try put(project + "/Build/Products/Release/release.bin")
        try put(project + "/Library/private.txt")
        try put(project + "/LocalSymbols.dSYM/debug")
        try put(project + "/Index.noindex/latest")
        try put(project + "/Logs/Build/old.log")
        try put(base + "/ModuleCache.noindex/shared")
        try put(base + "/Empty/Unknown/custom")
        let report = await CleanupScanner.scan(home: home)
        XCTAssertEqual(Set(report.items.map(\.name)), ["Intermediates.noindex", "Index.noindex", "Logs"])
        XCTAssertTrue(report.items.allSatisfy { $0.locked && !$0.isInactiveBuildCache() })
        for suffix in ["", "/Build/Products", "/Library", "/LocalSymbols.dSYM", "/Logs/Build"] {
            let location = home.appendingPathComponent(project + suffix)
            let row = Candidate(url: location, kind: .developer, bytes: 8192, modified: .distantPast,
                                ownerBundleID: "com.apple.dt.Xcode")
            XCTAssertFalse(row.isInactiveBuildCache())
            XCTAssertFalse(DeveloperProtection.allowsMove(row, home: home))
        }
    }

    func testOldIndividualLogCannotMoveWhileInUse() async throws {
        let old = try put("Library/Logs/Editor/previous.log", old: true)
        try put("Library/Logs/Editor/current.log")
        try put("Library/Logs/Editor/custom.txt", old: true)
        let result = await CleanupScanner.scan(home: home)
        XCTAssertEqual(result.items.filter(\.suggested).map(\.name), ["previous.log"])
        XCTAssertTrue(result.items.filter { $0.name != old.lastPathComponent }.allSatisfy(\.locked))
        let row = try XCTUnwrap(result.items.first { $0.name == "previous.log" })
        XCTAssertTrue(DeveloperProtection.allowsMove(row, home: home))
        let handle = try FileHandle(forWritingTo: old)
        defer { try? handle.close() }
        XCTAssertFalse(DeveloperProtection.allowsMove(row, home: home))
        XCTAssertFalse(DeveloperProtection.allowsMove(item(old.deletingLastPathComponent(), .log), home: home))
    }

    func testMixedApplicationAndBrowserFoldersOfferOnlyIsolatedCacheLeaves() async throws {
        let app = "Library/Caches/org.example.App"
        let browser = "Library/Caches/Google/Chrome/Default"
        try put(app + "/Cache.db")
        try put(app + "/fsCachedData/temp")
        try put(browser + "/Bookmarks")
        try put(browser + "/GPUCache/code")
        try put(browser + "/Cache/cache_data")
        let report = await CleanupScanner.scan(home: home)
        XCTAssertEqual(Set(report.items.map(\.name)), ["fsCachedData", "GPUCache", "Cache"])
        XCTAssertTrue(report.items.allSatisfy { DeveloperProtection.allowsMove($0, home: home) })
        XCTAssertTrue(report.items.allSatisfy { !$0.suggested && $0.ownerBundleID != nil })
    }

    func testAppReviewAttachesMetadataForChangesInsideNestedFolder() throws {
        let root = "Library/Caches/net.example.Editor"
        let original = try put(root + "/backup/nested/original.bin")
        let whole = item(home.appendingPathComponent(root), .leftover)
        let checked = try XCTUnwrap(DeveloperProtection.reviewed(whole, home: home))
        XCTAssertTrue(DeveloperProtection.allowsMove(checked, home: home))
        try put(root + "/backup/nested/new.bin")
        XCTAssertFalse(DeveloperProtection.allowsMove(checked, home: home))
        XCTAssertTrue(fm.fileExists(atPath: original.path))
    }
}
