import Darwin
import Foundation
import XCTest
@testable import BreezeCore

final class TargetedCacheTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private let media = "Library/Application Support/Adobe/Common/Media Cache Files/"
    private let figma = "Library/Application Support/Figma/GPUCache"
    private let brew = "Library/Caches/Homebrew/downloads/" + String(repeating: "a", count: 64) + "--test.tar.gz"
    private let gradle = ".gradle/caches/build-cache-1/" + String(repeating: "c", count: 32)
    private let simulator = "Library/Developer/CoreSimulator/Caches/dyld/24E330/com.apple.CoreSimulator.SimRuntime.iOS-18-4"
    private let bytes = Data(repeating: 0x32, count: 12_288)
    private var service: TargetedCacheService { TargetedCacheService(home: home) }
    private let old = Date(timeIntervalSinceNow: -32 * 86400)

    override func setUpWithError() throws {
        let root = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(root) }
        home = URL(fileURLWithPath: String(cString: root), isDirectory: true)
            .appendingPathComponent("BreezeTargeted-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: home.appendingPathComponent(".Trash"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("BreezeTargeted-") { try fm.removeItem(at: home) }
    }

    @discardableResult
    private func sample(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        let parent = url.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try bytes.write(to: url)
        for path in [url, parent] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: path.path) }
        return url
    }

    private func verify(_ item: TargetedCacheItem, excluded: [URL] = [], running: Set<String> = [],
                        openNodes: Set<ino_t> = []) throws {
        try TargetedCacheService.revalidate(item, home: home, excluding: excluded,
                                           running: running, openNodes: openNodes)
    }

    func testRecognizesOnlyExpectedLocationsAndFormats() async throws {
        try sample(media + "访谈 1.cfa")
        try sample(media + "01.PEK")
        try sample(media + "访谈.wav")
        try sample(media + "原片.mov")
        try sample("Library/Caches/Adobe Camera Raw 2/Cache00000010.dat")
        try sample("Library/Caches/Adobe Camera Raw 2/my-picture.cr2")
        try sample("Library/Caches/Adobe/After Effects/25.2/Adobe After Effects 25.2 Disk Cache - Test/a0/x.aecache")
        try sample("Movies/原片.cfa")
        try sample(figma + "/data_0")
        try sample("Library/Application Support/Figma/Local Storage/data_0")
        try sample("Library/Application Support/Figma/Cache/js/data_0")
        try sample("Library/Application Support/Figma/Code Cache/Cache_Data/data_0")
        try sample("Library/Application Support/Figma/Code Cache/js/data_0")
        try sample("Library/Application Support/Cursor/CachedData/" + String(repeating: "a", count: 40)
                   + "/01234567890123456789.code")
        try sample(brew)
        try sample(brew + ".incomplete")
        try sample("Library/Caches/Homebrew/downloads/project.zip")
        try sample(gradle)
        try sample(".gradle/caches/modules-2/keep.jar")
        try sample(simulator + "/dyld_sim_shared_cache_arm64")
        try sample("Library/Developer/CoreSimulator/Devices/Sample/data/Documents/keep.txt")

        let plan = try await service.scan(excluding: [], days: 30)
        XCTAssertEqual(plan.items.filter { $0.kind == .creative }.count, 6)
        XCTAssertEqual(plan.items.filter { $0.kind == .development }.count, 4)
        XCTAssertTrue(plan.items.allSatisfy { $0.id == $0.candidate.id && $0.bytes > 0 && !$0.candidate.suggested })
        for item in plan.items {
            try verify(item)
            let directory = try XCTUnwrap(item.candidate.identity).isDirectory
            XCTAssertTrue(TargetedCacheService.supportsRestore(item.url, home: home, owner: item.candidate.ownerBundleID,
                                                              isDirectory: directory))
            XCTAssertFalse(TargetedCacheService.supportsRestore(item.url, home: home, owner: "other.app",
                                                               isDirectory: directory))
            XCTAssertFalse(TargetedCacheService.supportsRestore(item.url, home: home, owner: item.candidate.ownerBundleID,
                                                               isDirectory: !directory))
        }
        let keep = try await service.scan(excluding: [], days: 90)
        XCTAssertTrue(keep.items.isEmpty)
    }

    func testOnlyExplicitLocalAdobeMediaCacheFolderCanExtendScope() async throws {
        let data = try sample("Movies/剪辑/Media Cache Files/01.pek")
        try sample("Movies/剪辑/Media Cache Files/01.mp4")
        let folder = data.deletingLastPathComponent()
        let ordinary = try await service.scan(excluding: [])
        XCTAssertTrue(ordinary.items.isEmpty)
        let explicit = try await service.scan(excluding: [], mediaFolder: folder)
        XCTAssertEqual(explicit.items.map(\.url), [data])
        try verify(try XCTUnwrap(explicit.items.first))
        for bad in ["Movies", "Movies/节目.fcpbundle/Media Cache Files", "Library/CloudStorage/Media Cache Files",
                    ".Trash/Media Cache Files", "Documents/../Media Cache Files"] {
            do {
                _ = try await service.scan(excluding: [], mediaFolder: home.appendingPathComponent(bad))
                XCTFail("Unsafe folders must be rejected")
            } catch {}
        }
        try sample("Movies/剪辑/.git/HEAD")
        let underGit = try await service.scan(excluding: [], mediaFolder: folder)
        XCTAssertTrue(underGit.items.isEmpty)
        XCTAssertThrowsError(try verify(explicit.items[0]))
    }

    func testRecentOpenExcludedAndRunningOwnersNeverMove() async throws {
        let audio = try sample(media + "01.cfa")
        let file = try sample(figma + "/data_0")
        let node = try XCTUnwrap(FileIdentity(url: file)).inode
        let original = try await service.scan(excluding: [])
        let design = try XCTUnwrap(original.items.first { $0.title == "Figma" })
        let adobe = try XCTUnwrap(original.items.first { $0.url == audio })
        let busy = TargetedCacheService(home: home, running: { ["com.adobe.AfterEffects"] }, openNodes: { _ in [node] })
        let protected = try await busy.scan(excluding: [])
        XCTAssertTrue(protected.items.isEmpty)
        XCTAssertFalse(protected.protected.isEmpty)
        XCTAssertThrowsError(try verify(design, openNodes: [node]))
        XCTAssertThrowsError(try verify(adobe, running: ["com.adobe.PremierePro.helper"]))
        XCTAssertThrowsError(try verify(design, excluded: [file]))
        let excluded = try await service.scan(excluding: [file, audio.deletingLastPathComponent()])
        XCTAssertTrue(excluded.items.isEmpty)
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: audio.path)
        let recent = try await service.scan(excluding: [])
        XCTAssertTrue(recent.items.isEmpty)
        XCTAssertThrowsError(try verify(design))
    }

    func testRejectsMixedDirectoryLinksAndInnerEditsEvenWhenDatesAreBackdated() async throws {
        let outside = try sample("Movies/track.cfa")
        let file = try sample(figma + "/data_1")
        let original = try await service.scan(excluding: [])
        let item = try XCTUnwrap(original.items.first)
        try Data(repeating: 0x10, count: 43_008).write(to: file)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        XCTAssertThrowsError(try verify(item))
        try sample(figma + "/must-keep.pdf")
        try sample(media + "recent.cfa")
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: home.appendingPathComponent(media + "recent.cfa").path)
        try fm.linkItem(at: outside, to: home.appendingPathComponent(media + "hard.cfa"))
        try fm.createSymbolicLink(at: home.appendingPathComponent(media + "link.cfa"), withDestinationURL: outside)
        let bad = try await service.scan(excluding: [])
        XCTAssertTrue(bad.items.isEmpty)
        XCTAssertEqual(try Data(contentsOf: outside), bytes)
    }

    func testToolActivityIsScopedAndUnknownActivityFailsClosed() async throws {
        try sample(gradle)
        try sample(brew)
        try sample(media + "safe.pek")
        let busy = TargetedCacheService(home: home, running: { ["org.gradle", "com.apple.iphonesimulator"] })
        let plan = try await busy.scan(excluding: [])
        XCTAssertEqual(Set(plan.items.map(\.title)), ["Adobe 影音", "Homebrew"])
        let unknown = TargetedCacheService(home: home, running: { nil })
        do {
            _ = try await unknown.scan(excluding: [])
            XCTFail("Unknown activity must not produce a usable plan")
        } catch WorkspaceIssue.unknown {}
        do {
            _ = try await service.scan(excluding: [], days: 0)
            XCTFail("Zero-day retention is unsafe")
        } catch {}
    }

    func testSelectedCacheMovesToIsolatedTrashAndRestoresFromSavedJournal() async throws {
        let first = try sample(media + "01.cfa")
        let second = try sample(media + "02.pek")
        let original = try sample(media + "原片.mp4")
        let plan = try await service.scan(excluding: [])
        let item = try XCTUnwrap(plan.items.first { $0.url == first })
        let folder = home.appendingPathComponent(".Trash", isDirectory: true)
        func recycler() -> TrashService {
            TrashService(home: home) { url in
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }
        }
        let batch = UUID()
        let issues = await recycler().moveTargeted([item], excluding: [], batchID: batch)
        XCTAssertEqual(issues, [])
        XCTAssertFalse(fm.fileExists(atPath: first.path))
        XCTAssertEqual(try Data(contentsOf: second), bytes)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        let reopened = recycler()
        let history = await reopened.history()
        let record = try XCTUnwrap(history.first)
        XCTAssertEqual(record.original, first)
        XCTAssertEqual(record.targetedID, batch)
        XCTAssertEqual(try Data(contentsOf: record.trashed), bytes)
        let restored = await reopened.restore([record])
        XCTAssertEqual(restored, [])
        XCTAssertEqual(try Data(contentsOf: first), bytes)
    }

    func testSelectionCannotBypassLiveActivityExclusionsOrBatchBoundaries() async throws {
        let original = try sample(media + "01.cfa")
        let plan = try await service.scan(excluding: [])
        let item = try XCTUnwrap(plan.items.first)
        let inode = try XCTUnwrap(item.candidate.identity).inode
        let recycler = TrashService(home: home, targetedActivity: { _, _ in ([], [inode]) }) { _ in
            XCTFail("An open item must remain in place")
            throw CocoaError(.fileWriteNoPermission)
        }
        let attempts = [
            await recycler.moveTargeted([item], excluding: [], batchID: UUID()),
            await recycler.moveTargeted([item, item], excluding: [], batchID: UUID()),
            await recycler.moveTargeted([item], excluding: [original], batchID: UUID()),
            await recycler.move([item.candidate], excluding: [])
        ]
        XCTAssertTrue(attempts.allSatisfy { !$0.isEmpty })
        let records = await recycler.history()
        XCTAssertTrue(records.isEmpty)
        XCTAssertEqual(try Data(contentsOf: original), bytes)
    }

    func testRestoreChecksRelatedAppsAndLeavesNewFileIntact() async throws {
        let original = try sample(media + "01.pek")
        let plan = try await service.scan(excluding: [])
        let destination = home.appendingPathComponent(".Trash/01.pek")
        let worker = TrashService(home: home) { url in
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        let batchID = UUID()
        let moved = await worker.moveTargeted(plan.items, excluding: [], batchID: batchID)
        XCTAssertTrue(moved.isEmpty)
        let records = await worker.history()
        XCTAssertEqual(records.count, 1)
        let active = TrashService(home: home, currentApps: { ["com.adobe.AfterEffects"] }) { $0 }
        let busy = await active.restore(records)
        XCTAssertFalse(busy.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: original.path))
        let updated = Data("new version".utf8)
        try updated.write(to: original)
        let conflict = await worker.restore(records)
        XCTAssertFalse(conflict.isEmpty)
        XCTAssertEqual(try Data(contentsOf: original), updated)
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
    }
}
