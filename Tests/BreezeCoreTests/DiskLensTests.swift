import XCTest
import Darwin
import Foundation
@testable import BreezeCore

final class DiskLensTests: XCTestCase {
    private var home: URL!
    private let fs = FileManager.default

    override func setUpWithError() throws {
        let temp = try XCTUnwrap(realpath(fs.temporaryDirectory.path, nil))
        defer { free(temp) }
        home = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("DiskLens-" + UUID().uuidString, isDirectory: true)
        try fs.createDirectory(at: home, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("DiskLens-") { try fs.removeItem(at: home) }
    }

    @discardableResult
    private func write(_ path: String, count: Int = 16_384) throws -> URL {
        let url = home.appendingPathComponent(path, isDirectory: false)
        try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: count).write(to: url)
        return url
    }

    private func allocated(_ url: URL) throws -> Int64 {
        var meta = stat()
        XCTAssertEqual(lstat(url.path, &meta), 0)
        return Int64(meta.st_blocks) * 512
    }

    func testSourcesAndNestedBreakdownBalanceWithoutDoubleCounting() async throws {
        let paths: [(String, DiskLens.Kind)] = [
            ("Documents/work/示例项目/build/a", .development),
            (".gradle/caches/b", .development),
            ("Library/Caches/Adobe/Video/c", .creative),
            ("Pictures/Gallery.photoslibrary/Photos/f", .creative),
            ("Library/Containers/com.docker.docker/Data/vms/0/Docker.raw", .virtual),
            ("Library/Application Support/org.demo/My Data", .support),
            ("Applications/Example.app/Contents/binary", .applications),
            ("Downloads/installer.dmg", .downloads),
            ("Documents/report.pdf", .documents),
            ("Library/Logs/activity.log", .caches),
            ("杂项", .other)
        ]
        var expected: [DiskLens.Kind: Int64] = [:]
        for (index, pair) in paths.enumerated() {
            let url = try write(pair.0, count: 8_192 * (index + 1))
            expected[pair.1, default: 0] += try allocated(url)
        }
        let result = try await DiskLens.scan(home: home, additionalRoots: [home, home.appendingPathComponent("Library")])
        XCTAssertEqual(result.files, paths.count)
        XCTAssertEqual(result.bytes, expected.values.reduce(0, +))
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: result.groups.map { ($0.kind, $0.bytes) }), expected)
        let group = try XCTUnwrap(result.groups.first { $0.kind == .development })
        let project = try XCTUnwrap(group.items.first { $0.url.lastPathComponent == "示例项目" })
        XCTAssertEqual(project.children.first?.url.lastPathComponent, "build")
        XCTAssertEqual(project.children.first?.children.first?.url.lastPathComponent, "a")
    }

    func testSkipExcludedSubtreesLinksAndDuplicateHardLinks() async throws {
        let data = try write("Downloads/a.bin")
        let duplicate = data.deletingLastPathComponent().appendingPathComponent("other")
        try fs.linkItem(at: data, to: duplicate)
        let hidden = try write("Library/Caches/Excluded/untouched.dat")
        let excludedFile = try write("Downloads/secret.file")
        let alias = home.appendingPathComponent("shortcut")
        try fs.createSymbolicLink(at: alias, withDestinationURL: hidden.deletingLastPathComponent())
        let report = try await DiskLens.scan(home: home, additionalRoots: [],
                                             excluding: [hidden.deletingLastPathComponent(), excludedFile])
        XCTAssertEqual(report.files, 1)
        XCTAssertEqual(report.bytes, try allocated(data))
        XCTAssertEqual(report.groups.map(\.kind), [.downloads])
        XCTAssertTrue(report.warnings.contains { $0.contains("硬链接") })
        let linked = try await DiskLens.scan(home: alias, additionalRoots: [])
        XCTAssertEqual(linked.bytes, 0)
        XCTAssertFalse(linked.warnings.isEmpty)
    }

    func testSparseContainerImagesReportLocalAllocation() async throws {
        let disk = try write("Library/Containers/com.docker.docker/Data/Docker.raw", count: 1_500_000)
        let file = try FileHandle(forWritingTo: disk)
        try file.truncate(atOffset: 8_000_000_000)
        try file.close()
        let result = try await DiskLens.scan(home: home, additionalRoots: [])
        XCTAssertEqual(result.bytes, try allocated(disk))
        XCTAssertLessThan(result.bytes, 100_000_000)
        XCTAssertEqual(result.groups.first?.largest.first?.url.path, disk.path)
    }

    func testTopLocationsBoundMemoryAndAccountForTail() async throws {
        var expected: Int64 = 0
        for i in 0..<40 {
            expected += try allocated(write("Documents/work/project-\(i)/artifact", count: (i + 1) * 4096))
        }
        let result = try await DiskLens.scan(home: home, additionalRoots: [])
        let items = try XCTUnwrap(result.groups.first?.items)
        XCTAssertEqual(result.files, 40)
        XCTAssertEqual(result.bytes, expected)
        XCTAssertEqual(items.count, 24)
        XCTAssertEqual(items.map(\.bytes), items.map(\.bytes).sorted(by: >))
        XCTAssertLessThan(items.reduce(0) { $0 + $1.bytes }, result.bytes)
    }

    func testCancelledWalkDoesNotPublishPartialSummary() async throws {
        try write("author.md")
        let folder = try XCTUnwrap(home)
        do {
            _ = try await Task {
                try await DiskLens.scan(home: folder, additionalRoots: []) { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }.value
            XCTFail("Cancellation should discard all results")
        } catch is CancellationError {}
    }
}
