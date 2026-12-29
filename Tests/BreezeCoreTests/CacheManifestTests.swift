import Darwin
import XCTest
@testable import BreezeCore

final class CacheManifestTests: XCTestCase {
    private let files = FileManager.default
    private var home: URL!
    private var bin: URL { home.appendingPathComponent(".Trash", isDirectory: true) }
    private var root: URL { bin.appendingPathComponent("GPUCache 2", isDirectory: true) }

    override func setUpWithError() throws {
        let temporary = try XCTUnwrap(realpath(files.temporaryDirectory.path, nil))
        defer { free(temporary) }
        home = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
            .appendingPathComponent("BreezeManifest-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("BreezeManifest-") { try files.removeItem(at: home) }
    }

    private func make(_ url: URL, _ text: String = "cache") throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func snapshot(_ folder: URL) throws -> CacheManifest {
        try CacheManifest.read(folder, matching: XCTUnwrap(FileIdentity(url: folder)))
    }

    func testRenamePreservesStampButOnlyFreshTrashSnapshotCanRemove() throws {
        let source = home.appendingPathComponent("Library/Caches/org.example.app/GPUCache", isDirectory: true)
        for name in ["index-dir/the-real-index", "index", "f_000abc", "data_2"] {
            try make(source.appendingPathComponent(name))
        }
        let untouched = bin.appendingPathComponent("other/important.txt")
        try make(untouched, "keep")
        let original = try snapshot(source)
        let sourceID = try XCTUnwrap(FileIdentity(url: source))
        XCTAssertThrowsError(try original.remove(source, matching: sourceID))
        try files.moveItem(at: source, to: root)
        let current = try snapshot(root)
        let rootID = try XCTUnwrap(FileIdentity(url: root))
        XCTAssertEqual(original.stamp, current.stamp)
        XCTAssertEqual(try snapshot(root).stamp, current.stamp)
        XCTAssertThrowsError(try original.remove(root, matching: rootID))
        try current.remove(root, matching: rootID)
        XCTAssertFalse(files.fileExists(atPath: root.path))
        XCTAssertEqual(try String(contentsOf: untouched), "keep")
    }

    func testDeepEditAbortsBeforeFirstUnlinkEvenWithUnchangedRoot() throws {
        let before = root.appendingPathComponent("data_0")
        let nested = root.appendingPathComponent("index-dir/the-real-index")
        try make(before)
        try make(nested)
        let initial = try snapshot(root)
        let id = try XCTUnwrap(FileIdentity(url: root))
        try make(nested, "edited")
        XCTAssertEqual(FileIdentity(url: root), id)
        XCTAssertNotEqual(try snapshot(root).stamp, initial.stamp)
        XCTAssertThrowsError(try initial.remove(root, matching: id)) { error in
            XCTAssertFalse(error is CacheManifest.PartialRemoval)
        }
        XCTAssertEqual(try String(contentsOf: before), "cache")
        XCTAssertEqual(try String(contentsOf: nested), "edited")
    }

    func testAddedAndReplacedItemsCannotBecomeNewTargets() throws {
        let first = root.appendingPathComponent("data_1")
        let old = root.appendingPathComponent("index-dir/the-real-index")
        let added = root.appendingPathComponent("index-dir/new")
        try make(first)
        try make(old)
        let id = try XCTUnwrap(FileIdentity(url: root))
        let initial = try snapshot(root)
        try make(added)
        XCTAssertThrowsError(try initial.remove(root, matching: id))
        let next = try snapshot(root)
        try Data("cache".utf8).write(to: old, options: .atomic)
        XCTAssertThrowsError(try next.remove(root, matching: id))
        for file in [first, old, added] { XCTAssertEqual(try String(contentsOf: file), "cache") }
    }

    func testSymlinkHardlinkSpecialAndOverdeepTreesFailClosed() throws {
        let outside = home.appendingPathComponent("work/data")
        try make(outside, "work")
        try make(root.appendingPathComponent("index"))
        let leaf = root.appendingPathComponent("data_0")
        try files.createSymbolicLink(at: leaf, withDestinationURL: outside)
        XCTAssertThrowsError(try snapshot(root))
        try files.removeItem(at: leaf)
        try files.linkItem(at: outside, to: leaf)
        XCTAssertThrowsError(try snapshot(root))
        try files.removeItem(at: leaf)
        XCTAssertEqual(mkfifo(leaf.path, 0o600), 0)
        XCTAssertThrowsError(try snapshot(root))
        try files.removeItem(at: leaf)
        try make(root.appendingPathComponent(".hidden"))
        XCTAssertThrowsError(try snapshot(root))
        try files.removeItem(at: root.appendingPathComponent(".hidden"))
        try make(root.appendingPathComponent("one/two/three"))
        XCTAssertThrowsError(try snapshot(root))
        XCTAssertEqual(try String(contentsOf: outside), "work")
    }

    func testChangedTrashAnchorCannotAuthorizeTheSameRoot() throws {
        try make(root.appendingPathComponent("data_0"))
        let plan = try snapshot(root)
        let id = try XCTUnwrap(FileIdentity(url: root))
        let moved = home.appendingPathComponent("previous", isDirectory: true)
        try files.moveItem(at: bin, to: moved)
        try files.createSymbolicLink(at: bin, withDestinationURL: moved)
        XCTAssertThrowsError(try snapshot(root))
        XCTAssertThrowsError(try plan.remove(root, matching: id))
        try files.removeItem(at: bin)
        try files.createDirectory(at: bin, withIntermediateDirectories: false)
        try files.moveItem(at: moved.appendingPathComponent(root.lastPathComponent), to: root)
        XCTAssertThrowsError(try plan.remove(root, matching: id))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("data_0")), "cache")
    }

    func testCancelledTaskRetainsAllFiles() async throws {
        let file = root.appendingPathComponent("data_0")
        try make(file)
        let plan = try snapshot(root)
        let folder = root
        let id = try XCTUnwrap(FileIdentity(url: folder))
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try plan.remove(folder, matching: id)
        }
        do { try await attempt.value; XCTFail("Cancelled removal unexpectedly succeeded") }
        catch is CancellationError {}
        XCTAssertEqual(try String(contentsOf: file), "cache")
    }
}
