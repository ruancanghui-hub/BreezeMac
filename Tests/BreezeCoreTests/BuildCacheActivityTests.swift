import Darwin
import Foundation
import XCTest
@testable import BreezeCore

final class BuildCacheActivityTests: XCTestCase {
    func testWorkingDirectoryThroughTmpAliasAndOpenDescriptors() throws {
        let fileManager = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("BreezeActivity-" + UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: root) }

        let file = root.appendingPathComponent("read.test")
        try Data([1]).write(to: file)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let directory = root.appendingPathComponent("open", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        let descriptor = open(directory.path, O_DIRECTORY | O_CLOEXEC | O_RDONLY)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { close(descriptor) }

        // Give a child a cwd without opening a directory FD in this process.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        child.currentDirectoryURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent(root.lastPathComponent, isDirectory: true)
        try child.run()
        defer {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        var cwd = stat(), reader = stat(), folder = stat()
        XCTAssertEqual(lstat(root.path, &cwd), 0)
        XCTAssertEqual(fstat(handle.fileDescriptor, &reader), 0)
        XCTAssertEqual(fstat(descriptor, &folder), 0)
        let pids = [getpid(), child.processIdentifier]
        let nodes = try BuildCacheActivity.collect(on: cwd.st_dev, processes: pids)
        XCTAssertTrue(nodes.contains(cwd.st_ino))
        XCTAssertTrue(nodes.contains(reader.st_ino))
        XCTAssertTrue(nodes.contains(folder.st_ino))
        let otherDevice = try BuildCacheActivity.collect(on: -1, processes: pids)
        XCTAssertFalse(otherDevice.contains(cwd.st_ino))
    }

    func testMissingProcessSnapshotIsNotConsideredIdle() {
        XCTAssertThrowsError(try BuildCacheActivity.collect(on: 1, processes: [])) { error in
            XCTAssertEqual(error as? WorkspaceIssue, .unknown)
        }
    }
}
