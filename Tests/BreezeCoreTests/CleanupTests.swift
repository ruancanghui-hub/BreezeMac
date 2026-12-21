import Foundation
import XCTest
import Darwin
@testable import BreezeCore

final class CleanupTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Breeze-cleanup-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    @discardableResult
    private func file(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 42, count: 16_384).write(to: url)
        return url
    }

    func testOnlyRecommendOldCachesAndIndividualLogs() async throws {
        let log = try file("Library/Logs/DiagnosticReports/old.ips")
        let cache = try file("Library/Caches/org.example.Editor/old")
        let recent = try file("Library/Caches/org.example.Game/new")
        let unknown = try file("Library/Logs/custom.txt")
        let old = Date().addingTimeInterval(-45 * 86_400)
        for entry in [log, cache, cache.deletingLastPathComponent(), unknown] {
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: entry.path)
        }
        let result = await CleanupScanner.scan(home: home)
        XCTAssertEqual(result.items.count, 4)
        XCTAssertEqual(Set(result.items.filter(\.suggested).map(\.name)), ["old.ips", "org.example.Editor"])
        XCTAssertEqual(result.items.first { $0.name == "org.example.Editor" }?.ownerBundleID, "org.example.Editor")
        XCTAssertTrue(result.items.allSatisfy { $0.identity != nil && !$0.locked })
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
        XCTAssertEqual(try Data(contentsOf: log).count, 16_384)
    }

    func testNoDoubleCountingOrEscapingLinksAndExclusions() async throws {
        let external = try file("documents/important")
        let ignored = try file("Library/Caches/Example/preserve.dat")
        try file("Library/Caches/Example/discard.dat")
        let survivor = try file("Library/Caches/Example2/A")
        let cache = survivor.deletingLastPathComponent()
        try FileManager.default.linkItem(at: survivor, to: cache.appendingPathComponent("B"))
        try FileManager.default.linkItem(at: external, to: cache.appendingPathComponent("C"))
        try FileManager.default.createSymbolicLink(at: cache.appendingPathComponent("link"), withDestinationURL: external)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Library/Caches/top"),
                                                   withDestinationURL: external)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Library/Developer"),
                                                   withDestinationURL: home.appendingPathComponent("documents"))
        try file("documents/Xcode/DerivedData/invisible")
        let result = await CleanupScanner.scan(home: home, excluding: [ignored])
        var metadata = stat()
        XCTAssertEqual(lstat(survivor.path, &metadata), 0)
        XCTAssertEqual(result.items.map(\.name), ["Example2"])
        XCTAssertEqual(result.items.first?.bytes, Int64(metadata.st_blocks) * 512)
    }

    func testProtectedLocationsRequireOptInAndTrashIsReadOnly() async throws {
        try file("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/UUID/attachment.pdf")
        try file("Library/Mail/V10/Attachments/offline.pdf")
        try file("Library/Caches/com.apple.Safari/cache")
        try file(".Trash/document")
        let basic = await CleanupScanner.scan(home: home)
        XCTAssertTrue(basic.items.isEmpty)
        let extra = await CleanupScanner.scan(home: home, includeProtected: true)
        XCTAssertEqual(Set(extra.items.map(\.kind)), [.attachment, .trash, .browser])
        XCTAssertEqual(extra.items.first { $0.kind == .trash }?.locked, true)
        XCTAssertEqual(extra.items.first { $0.kind == .browser }?.ownerBundleID, "com.apple.Safari")
        XCTAssertFalse(extra.items.contains { $0.suggested })
    }

    func testDeveloperModelsAndBrowserKeepUserProjectsAndProfiles() async throws {
        try file("Library/Developer/Xcode/DerivedData/App/Build/compiled")
        try file("Library/Developer/Xcode/DerivedData/App/SourcePackages/checkouts/unpublished")
        try file("Library/Developer/Xcode/Archives/release.xcarchive")
        try file("Library/Developer/CoreSimulator/Devices/data")
        try file("Library/Caches/Google/Chrome/Default/Cache/data")
        try file("Library/Application Support/Google/Chrome/Default/Bookmarks")
        try file("Library/Caches/JetBrains/LocalHistory/history")
        try file("Library/Caches/org.example.Sync/local/.git/refs/heads/main")
        try file("Library/Caches/org.example.Backup/holiday.photoslibrary/data")
        try file(".cache/huggingface/hub/models--sample/weights")
        try file(".ollama/models/blobs/shared")
        try file(".npm/_cacache/index-v5/manifest")
        let result = await CleanupScanner.scan(home: home)
        XCTAssertEqual(Set(result.items.map(\.name)), ["Build", "Chrome", "models--sample", "models", "_cacache"])
        XCTAssertTrue(result.items.allSatisfy { !$0.suggested })
        XCTAssertEqual(result.items.first { $0.name == "models" }?.locked, true)
        XCTAssertEqual(result.items.first { $0.name == "Chrome" }?.ownerBundleID, "com.google.Chrome")
        XCTAssertTrue(result.warnings.first?.contains("2 个") == true)
        XCTAssertGreaterThan(result.visited, 5)
    }

    func testInactiveBuildFilterExcludesSourceDependenciesAndActiveProjects() async throws {
        let root = "Library/Developer/Xcode/DerivedData"
        let old = try file(root + "/Old/Build/products")
        try file(root + "/Old/SourcePackages/checkouts/work.txt")
        try file(root + "/Current/Build/products")
        let device = try file("Library/Developer/Xcode/iOS DeviceSupport/17.0/symbols")
        for entry in [old, old.deletingLastPathComponent(), device, device.deletingLastPathComponent()] {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-40 * 86400)],
                                                  ofItemAtPath: entry.path)
        }
        let report = await CleanupScanner.scan(home: home)
        XCTAssertEqual(report.items.filter { $0.isInactiveBuildCache() }.map(\.url.path), [old.deletingLastPathComponent().path])
        XCTAssertFalse(report.items.contains(where: \.suggested))
    }

    func testCancellationProtectsAgainstPartialResults() async throws {
        try file("Library/Caches/com.example.Sample/file")
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await CleanupScanner.scan(home: home)
        }
        let result = await job.value
        XCTAssertEqual(result.visited, 0)
        XCTAssertTrue(result.items.isEmpty)
    }
}
