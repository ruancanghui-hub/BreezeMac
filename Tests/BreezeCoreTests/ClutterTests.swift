import XCTest
import ImageIO
import CoreGraphics
@testable import BreezeCore

final class ClutterTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("BreezeFiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    private func write(_ relative: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func testExactMatchRequiresWholeFileAndPreservesOriginal() async throws {
        let payload = Data(repeating: 10, count: 1_500_123)
        let original = try write("one.bin", payload)
        let copy = try write("nested/copy.bin", payload)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1234)], ofItemAtPath: original.path)
        var changed = payload
        changed[changed.endIndex - 1] = 9
        try write("near.bin", changed)
        try write("empty-a", Data())
        try write("empty-b", Data())

        let scan = await ClutterScanner.scan(roots: [root, copy.deletingLastPathComponent()], kinds: [.duplicate])
        XCTAssertEqual(scan.visited, 5)
        XCTAssertEqual(scan.items.count, 2, scan.warnings.joined())
        XCTAssertEqual(scan.items.first(where: \.locked)?.url.resolvingSymlinksInPath(), original)
        let second = try XCTUnwrap(scan.items.first { !$0.locked })
        XCTAssertEqual(second.keeper?.resolvingSymlinksInPath(), original)
        XCTAssertEqual(second.url.resolvingSymlinksInPath(), copy)
        XCTAssertEqual(second.group, scan.items[0].group)
        XCTAssertEqual(second.bytes, Int64(payload.count))
        XCTAssertFalse(scan.items.contains(where: \.suggested))
        XCTAssertEqual(try Data(contentsOf: copy), payload)
    }

    func testNoDuplicateAcrossLinksPackagesOrExclusions() async throws {
        let bytes = Data("keep".utf8)
        let allowed = try write("folder-long/test.txt", bytes)
        let excluded = try write("folder/test.txt", bytes)
        let hard = try write("other.txt", bytes)
        try FileManager.default.linkItem(at: hard, to: root.appendingPathComponent("hard.txt"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("soft.txt"), withDestinationURL: allowed)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("symlink-dir"),
                                                  withDestinationURL: excluded.deletingLastPathComponent())
        try write("Demo.app/Contents/info.txt", bytes)
        try write(".hidden/file.txt", bytes)
        try write("loading.crdownload", bytes)
        let scan = await ClutterScanner.scan(roots: [root], kinds: [.duplicate, .download],
                                             excluding: [excluded.deletingLastPathComponent()])
        XCTAssertEqual(scan.items.map { $0.url.resolvingSymlinksInPath() }, [allowed])
        XCTAssertEqual(scan.items.first?.kind, .download)
    }

    func testLargeOldDownloadsAndSingleClassification() async throws {
        let older = try write("old.txt", Data([0]))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -400 * 86400)],
                                             ofItemAtPath: older.path)
        try write("large.bin", Data(repeating: 4, count: 100))
        try write("recent.dmg", Data([3, 4, 5]))
        let scan = await ClutterScanner.scan(roots: [root], kinds: [.large, .old, .download], largeBytes: 100)
        XCTAssertEqual(scan.items.count, 3)
        XCTAssertEqual(scan.items.first(where: { $0.kind == .large })?.name, "large.bin")
        XCTAssertEqual(scan.items.first(where: { $0.kind == .old })?.name, "old.txt")
        XCTAssertEqual(scan.items.first(where: { $0.kind == .download })?.name, "recent.dmg")
    }

    func testSpaceRollsUpFirstLevelAndCloudNeverOffersRemoval() async throws {
        let data = Data(repeating: 9, count: 50_000)
        let one = try write("a/subdir/one", data)
        let two = try write("a/two", data)
        try write("b", data)
        let report = await ClutterScanner.scan(roots: [root], kinds: [.space, .cloud])
        let space = report.items.filter { $0.kind == .space }
        XCTAssertEqual(Set(space.map(\.name)), ["a", "b"])
        var left = stat(), right = stat()
        XCTAssertEqual(lstat(one.path, &left), 0)
        XCTAssertEqual(lstat(two.path, &right), 0)
        XCTAssertEqual(space.first { $0.name == "a" }?.bytes, (left.st_blocks + right.st_blocks) * 512)
        XCTAssertEqual(report.items.filter { $0.kind == .cloud }.count, 3)
        XCTAssertTrue(report.items.allSatisfy(\.locked))
    }

    func testSyncedLocationIsNeverComparedWithLocalCopy() async throws {
        let payload = Data("same".utf8)
        try write("Library/CloudStorage/TestProvider/remote.txt", payload)
        try write("local.txt", payload)
        let result = await ClutterScanner.scan(roots: [root], kinds: [.cloud, .duplicate, .download])
        XCTAssertEqual(result.items.first(where: { $0.kind == .download })?.name, "local.txt")
        XCTAssertEqual(result.items.first(where: \.locked)?.name, "remote.txt")
        XCTAssertFalse(result.items.contains { $0.kind == .duplicate })
    }

    func testChangedFileIsDroppedAfterEnumeration() async throws {
        let data = Data(repeating: 4, count: 100)
        let changing = try write("changing.bin", data)
        try write("original.bin", data)
        let result = await ClutterScanner.scan(roots: [root], kinds: [.duplicate, .large], largeBytes: 5) { step in
            if step.contains("相同大小") { try? Data([1]).write(to: changing, options: .atomic) }
        }
        XCTAssertEqual(result.items.map(\.name), ["original.bin"])
        XCTAssertEqual(result.items.first?.kind, .large)
        XCTAssertFalse(result.warnings.isEmpty)
    }

    private func makePhoto(_ red: CGFloat, _ blue: CGFloat) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8,
                                              bytesPerRow: 320, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: 0.2, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        context.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 30))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testPhotoMatchingRequiresSimilarColoursToo() async throws {
        try write("one.png", makePhoto(0.85, 0.05))
        try write("two.png", makePhoto(0.84, 0.05))
        try write("different.png", makePhoto(0.05, 0.85))
        try write("broken.png", Data([0, 1, 2]))
        let report = await ClutterScanner.scan(roots: [root], kinds: [.similar])
        XCTAssertEqual(Set(report.items.map(\.name)), ["one.png", "two.png"])
        XCTAssertEqual(report.items.filter(\.locked).count, 1)
        XCTAssertEqual(report.items.filter { $0.keeper != nil }.count, 1)
        XCTAssertFalse(report.warnings.isEmpty)
    }

    func testCancellationDiscardsPartialResults() async throws {
        try write("a", Data([1]))
        let result = await ClutterScanner.scan(roots: [root], kinds: [.download]) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
        XCTAssertTrue(result.items.isEmpty)
    }
}
