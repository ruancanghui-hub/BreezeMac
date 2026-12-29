import Darwin
import XCTest
@testable import BreezeCore

final class BuildCacheTreeTests: XCTestCase {
    private var sandbox: URL!
    private let fm = FileManager.default
    private let now = Date()
    private var parent: URL { sandbox.appendingPathComponent("示例 工程/build", isDirectory: true) }
    private var folder: URL { parent.appendingPathComponent("Runner.app", isDirectory: true) }
    private var asset: URL { folder.appendingPathComponent("Frameworks/App.framework/flutter_assets/kernel_blob.bin") }
    private var target: BuildCacheTarget { .init(url: folder, kind: .flutterIOS, project: sandbox) }

    override func setUpWithError() throws {
        let temporary = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(temporary) }
        sandbox = URL(fileURLWithPath: String(cString: temporary), isDirectory: true)
            .appendingPathComponent("BreezeTree-" + UUID().uuidString, isDirectory: true)
        try make(asset)
        try age(folder)
    }

    override func tearDownWithError() throws {
        if let sandbox, sandbox.lastPathComponent.hasPrefix("BreezeTree-") { try fm.removeItem(at: sandbox) }
    }

    private func make(_ url: URL, _ text: String = "compiled") throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func age(_ url: URL) throws {
        let date = now.addingTimeInterval(-30_000)
        let descendants = fm.enumerator(at: url, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        for path in [url] + descendants {
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: path.path)
        }
    }

    private func read(_ value: BuildCacheTarget? = nil, open: Set<ino_t> = []) throws -> BuildCacheTree {
        try BuildCacheTree.read(value ?? target, asOf: now, openNodes: open)
    }

    func testRemovesOnlyConfirmedTreeAndLeavesNoStagingDirectory() throws {
        let untouched = parent.appendingPathComponent("release.ipa")
        try make(untouched, "keep")
        let snapshot = try read()
        XCTAssertGreaterThan(snapshot.bytes, 0)
        XCTAssertEqual(try read(), snapshot)
        var checked = false
        try snapshot.remove(target, asOf: now, openNodes: []) { checked = true }
        XCTAssertTrue(checked)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path), ["release.ipa"])
        XCTAssertThrowsError(try snapshot.remove(target, asOf: now, openNodes: []) {})
    }

    func testStandaloneKernelFileAndSameNameReplacement() throws {
        let file = parent.appendingPathComponent("cache.dill")
        try make(file)
        try age(file)
        let item = BuildCacheTarget(url: file, kind: .flutterKernel, project: sandbox)
        let snapshot = try read(item)
        try Data("compiled".utf8).write(to: file, options: .atomic)
        try age(file)
        XCTAssertThrowsError(try snapshot.remove(item, asOf: now, openNodes: []) {})
        try read(item).remove(item, asOf: now, openNodes: []) {}
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertTrue(fm.fileExists(atPath: asset.path))
    }

    func testInnerWriteDuringRecheckRestoresUnchangedSiblings() throws {
        let snapshot = try read()
        let added = asset.deletingLastPathComponent().appendingPathComponent("new.txt")
        XCTAssertThrowsError(try snapshot.remove(target, asOf: now, openNodes: []) {
            try make(added, "new")
        })
        XCTAssertEqual(try String(contentsOf: added), "new")
        XCTAssertEqual(try String(contentsOf: asset), "compiled")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: parent.path), ["Runner.app"])
    }

    func testNoMovementWhenCancelledOrBusy() throws {
        let nodes: Set<ino_t> = [try XCTUnwrap(FileIdentity(url: asset)).inode]
        let snapshot = try read()
        XCTAssertTrue(snapshot.overlaps(nodes))
        XCTAssertThrowsError(try read(open: nodes))
        XCTAssertThrowsError(try snapshot.remove(target, asOf: now, openNodes: nodes) {})
        XCTAssertThrowsError(try snapshot.remove(target, asOf: now, openNodes: []) { throw CancellationError() })
        XCTAssertEqual(try read(), snapshot)
    }

    func testRejectsRecentInnerFileAndSensitiveMaterial() throws {
        try make(asset, "just written")
        XCTAssertThrowsError(try read()) { error in
            guard case BuildCacheTree.Issue.recent = error else { return XCTFail("Recent write not reported") }
        }
        for filename in ["Upload.P12", "code.dart", ".git", "Test.xcarchive", ".env.local", "Runner.app.dSYM"] {
            let sensitive = folder.appendingPathComponent(filename)
            try make(sensitive)
            try age(folder)
            XCTAssertThrowsError(try read(), filename)
            try fm.removeItem(at: sensitive)
        }
    }

    func testRejectsLinksAndParentSwap() throws {
        let external = sandbox.appendingPathComponent("external")
        try make(external)
        let link = folder.appendingPathComponent("alias")
        try fm.linkItem(at: external, to: link)
        try age(folder)
        XCTAssertThrowsError(try read())
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: external)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-30_000)], ofItemAtPath: folder.path)
        XCTAssertThrowsError(try read())
        try fm.removeItem(at: link)
        try age(folder)
        let snapshot = try read()
        let moved = sandbox.appendingPathComponent("moved")
        try fm.moveItem(at: parent, to: moved)
        try fm.createSymbolicLink(at: parent, withDestinationURL: moved)
        XCTAssertThrowsError(try read())
        XCTAssertThrowsError(try snapshot.remove(target, asOf: now, openNodes: []) {})
        XCTAssertTrue(fm.fileExists(atPath: asset.path))
    }

    func testDartDirectoryRequiresAnalysisKeysOnly() throws {
        let cache = parent.appendingPathComponent(".analysis-driver", isDirectory: true)
        let key = cache.appendingPathComponent("ab/" + String(repeating: "ab", count: 16) + ".resolved2.digest")
        let item = BuildCacheTarget(url: cache, kind: .dart, project: nil)
        try make(key)
        try age(cache)
        let snapshot = try read(item)
        try make(cache.appendingPathComponent("ab/notes.txt"))
        try age(cache)
        XCTAssertThrowsError(try read(item))
        XCTAssertThrowsError(try snapshot.remove(item, asOf: now, openNodes: []) {})
        XCTAssertTrue(fm.fileExists(atPath: key.path))
    }
}
