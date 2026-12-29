import Darwin
import XCTest
@testable import BreezeCore

final class SafeCacheTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var root: URL { home.appendingPathComponent("Library/Caches", isDirectory: true) }
    private let chrome = "Google/Chrome/Default/Cache/Cache_Data"
    private let response = "AB737DB2-A24F-4BF3-84F9-BBA25AF7EC22"
    private let now = Date(timeIntervalSinceNow: 5 * 86_400)

    override func setUpWithError() throws {
        let path = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(path) }
        home = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            .appendingPathComponent("BreezeSafeCache-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("BreezeSafeCache-") { try fm.removeItem(at: home) }
    }

    @discardableResult
    private func file(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x93, count: 8192).write(to: url)
        return url
    }

    private func scan(_ running: Set<String> = [], excluding: [URL] = []) async -> SafeCacheReport {
        await SafeCache.scan(home: home, excluding: excluding, running: running, now: now)
    }

    private func check(_ item: Candidate, running: Set<String> = [], excluding: [URL] = []) -> Bool {
        SafeCache.revalidate(item, home: home, excluding: excluding, running: running, now: now)
    }

    func testOnlyKnownCacheLeavesInRecognizedProfiles() async throws {
        try file(chrome + "/index-dir/the-real-index")
        try file(chrome + "/index")
        try file(chrome + "/0123456789abcdef_0")
        try file("Google/Chrome/Default/Cache/No_Vary_Search/untouched.dat")
        try file("Google/Chrome/Default/Bookmarks")
        try file("Google/Chrome/Profile 1/Code Cache/js/0123456789abcdef_1")
        try file("Google/Chrome/Profile Other/Code Cache/js/0123456789abcdef_1")
        try file("Microsoft Edge/Profile 19/GPUCache/data_0")
        try file("com.microsoft.VSCode/GPUCache/f_123456")
        try file("Firefox/Profiles/abcd1234.default-release/cache2/entries/" + String(repeating: "A", count: 40))
        try file("org.example.Editor/Cache.db")
        try file("org.example.Editor/fsCachedData/" + response)
        try file("org.example.Editor/GPUCache/data_0")
        try file("org.example.Other/fsCachedData/" + response)
        try file("com.apple.mail/Cache.db")
        try file("com.apple.mail/fsCachedData/" + response)
        try file("Unidentified/GPUCache/data_0")
        let result = await scan()
        XCTAssertEqual(result.items.map(\.name).sorted(), ["Cache_Data", "GPUCache", "GPUCache", "cache2", "fsCachedData", "js"])
        XCTAssertEqual(result.items.filter { $0.kind == .browser }.count, 4)
        XCTAssertTrue(result.items.allSatisfy { $0.inventoryStamp != nil && !$0.locked && $0.suggested && check($0) })
        XCTAssertTrue(result.items.allSatisfy { DeveloperProtection.allowsMove($0, home: home) })
        XCTAssertGreaterThan(result.visited, result.items.count)
    }

    func testMixedContentsLinksAndProjectsKeepWholeUnit() async throws {
        for (index, name) in ["personal.pdf", "Bookmarks", "data_4", "index-dir/untouched", ".DS_Store",
                              ".git/HEAD", "Cookies", "nested/index", "index-dir/the-real-index/data_0",
                              "0123456789abcdef_0.txt", "workspace.swift"].enumerated() {
            let path = "Google/Chrome/Profile \(index)/GPUCache/"
            try file(path + "data_0")
            try file(path + name)
        }
        let outside = try file("Private/data_1")
        try file("Google/Chrome/Default/GPUCache/data_0")
        try fm.linkItem(at: outside, to: root.appendingPathComponent("Google/Chrome/Default/GPUCache/data_1"))
        try file(chrome + "/0123456789abcdef_0")
        try fm.createSymbolicLink(at: root.appendingPathComponent(chrome + "/0123456789abcdef_1"), withDestinationURL: outside)
        try file("Private/Profile 23/GPUCache/data_0")
        try fm.createSymbolicLink(at: root.appendingPathComponent("Google/Chrome/Profile 23"),
                                  withDestinationURL: root.appendingPathComponent("Private/Profile 23"))
        try file("Microsoft Edge/Default/.git")
        try file("Microsoft Edge/Default/GPUCache/data_0")
        let report = await scan()
        XCTAssertTrue(report.items.isEmpty)
        XCTAssertTrue(report.skipped.contains { $0.contains("无法确认") })
    }

    func testFreshOwnerHelperRecentAndExcludedDescendantAreProtected() async throws {
        let data = try file(chrome + "/0123456789abcdef_0")
        let initial = await scan()
        let candidate = try XCTUnwrap(initial.items.first)
        for app in ["com.google.Chrome", "com.google.chrome.helper.renderer"] {
            let active = await scan([app])
            XCTAssertTrue(active.items.isEmpty)
            XCTAssertTrue(active.skipped.contains { $0.contains("运行") })
            XCTAssertFalse(check(candidate, running: [app]))
        }
        XCTAssertTrue(check(candidate, running: ["com.google.ChromeOther"]))
        let fresh = await SafeCache.scan(home: home, running: [])
        XCTAssertTrue(fresh.items.isEmpty)
        XCTAssertTrue(fresh.skipped.contains { $0.contains("3 天") })
        for exclusion in [data, candidate.url, root, try XCTUnwrap(home)] {
            let report = await scan(excluding: [exclusion])
            XCTAssertTrue(report.items.isEmpty)
            XCTAssertTrue(report.skipped.contains { $0.contains("排除") })
            XCTAssertFalse(check(candidate, excluding: [exclusion]))
        }
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: data.path)
        let changed = await scan()
        XCTAssertTrue(changed.items.isEmpty)
        XCTAssertFalse(check(candidate))
    }

    func testOpenFileOrIndexAndDeepChangesPreventMove() async throws {
        let index = try file("org.example.Editor/Cache.db")
        let journal = try file("org.example.Editor/Cache.db-wal")
        let data = try file("org.example.Editor/fsCachedData/" + response)
        let initial = await scan()
        let candidate = try XCTUnwrap(initial.items.first)
        for file in [data, index, journal] {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let active = await scan()
            XCTAssertTrue(active.items.isEmpty)
            XCTAssertTrue(active.skipped.contains { $0.contains("使用") })
            XCTAssertFalse(check(candidate))
        }
        XCTAssertTrue(check(candidate))
        let oldDate = try XCTUnwrap(fm.attributesOfItem(atPath: data.path)[.modificationDate] as? Date)
        try Data(repeating: 0x25, count: 8192).write(to: data)
        try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: data.path)
        XCTAssertEqual(FileIdentity(url: candidate.url), candidate.identity)
        XCTAssertFalse(check(candidate))
        let again = await scan()
        let updated = try XCTUnwrap(again.items.first)
        try fm.removeItem(at: index)
        XCTAssertFalse(check(updated))
    }

    func testRejectUnstampedOrMisclassifiedAndCancelled() async throws {
        try file(chrome + "/0123456789abcdef_0")
        let result = await scan()
        let candidate = try XCTUnwrap(result.items.first)
        var unstamped = candidate
        unstamped.inventoryStamp = nil
        XCTAssertFalse(check(unstamped))
        var wrong = Candidate(url: candidate.url, kind: .cache, bytes: candidate.bytes, detail: candidate.detail,
                              suggested: true, modified: candidate.modified, ownerBundleID: "com.example.Different")
        wrong.inventoryStamp = candidate.inventoryStamp
        XCTAssertFalse(check(wrong))
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await scan()
        }.value
        XCTAssertEqual(cancelled.visited, 0)
        XCTAssertTrue(cancelled.items.isEmpty)
    }
}
