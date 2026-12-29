import Darwin
import XCTest
@testable import BreezeCore

final class CareFlowTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!
    private var bin: URL { home.appendingPathComponent(".Trash", isDirectory: true) }
    private var cache: URL {
        home.appendingPathComponent("Library/Caches/Google/Chrome/Default/Cache/Cache_Data", isDirectory: true)
    }
    private let batch = UUID()

    override func setUpWithError() throws {
        let path = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(path) }
        home = URL(fileURLWithPath: String(cString: path), isDirectory: true)
            .appendingPathComponent("BreezeCareTest-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createDirectory(at: cache.appendingPathComponent("index-dir"), withIntermediateDirectories: true)
        try Data("keep this".utf8).write(to: bin.appendingPathComponent("other.txt"))
        let old = Date().addingTimeInterval(-4 * 86_400)
        for key in ["0123456789abcdef_1", "index-dir/the-real-index", "index-dir", ""] {
            let url = key.isEmpty ? cache : cache.appendingPathComponent(key)
            if key != "index-dir" && !key.isEmpty { try Data(repeating: 0x5a, count: 8192).write(to: url) }
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("BreezeCareTest-") { try fm.removeItem(at: home) }
    }

    private func service(_ apps: @escaping @Sendable () -> Set<String>? = { [] }) -> TrashService {
        let bin = self.bin
        return TrashService(home: home, currentApps: apps) { item in
            let destination = bin.appendingPathComponent("Cache_Data 2", isDirectory: true)
            try FileManager.default.moveItem(at: item, to: destination)
            return destination
        }
    }

    private func scanned() async throws -> Candidate {
        let result = await SafeCache.scan(home: home, running: [])
        return try XCTUnwrap(result.items.first, result.skipped.description)
    }

    private func moved(_ service: TrashService) async throws -> TrashRecord {
        let candidate = try await scanned()
        let messages = await service.moveCaches([candidate], excluding: [], careID: batch)
        XCTAssertEqual(messages, [])
        let records = await service.history()
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.careID, batch)
        XCTAssertNil(record.batchID)
        XCTAssertTrue(record.canRestore)
        return record
    }

    func testOnlyExplicitCurrentBatchCanBeReleasedAndOtherTrashIsUntouched() async throws {
        let first = service()
        let item = try await moved(first)
        for (actor, id, excluded) in [(service(), batch, [URL]()), (first, UUID(), []),
                                        (first, batch, [cache]), (first, batch, [bin])] {
            let warnings = await actor.releaseCaches(careID: id, ids: [item.id], excluding: excluded)
            XCTAssertFalse(warnings.isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: item.trashed.path))
        }
        let issues = await first.releaseCaches(careID: batch, ids: [item.id], excluding: [])
        XCTAssertEqual(issues, [])
        XCTAssertFalse(fm.fileExists(atPath: item.trashed.path))
        XCTAssertEqual(try String(contentsOf: bin.appendingPathComponent("other.txt")), "keep this")
        let log = await service().history()
        XCTAssertNotNil(log.first?.releasedAt)
        XCTAssertEqual(log.first?.canRestore, false)
        let restore = await first.restore([item])
        XCTAssertFalse(restore.isEmpty)
    }

    func testRestoreAfterRelaunchAndNewAppFilesNeverOverwritten() async throws {
        let record = try await moved(service())
        try fm.createDirectory(at: cache, withIntermediateDirectories: false)
        let conflict = await service().restore([record])
        XCTAssertFalse(conflict.isEmpty)
        try fm.removeItem(at: cache)
        let result = await service().restore([record])
        XCTAssertEqual(result, [])
        XCTAssertTrue(fm.fileExists(atPath: cache.appendingPathComponent("index-dir/the-real-index").path))
    }

    func testReadingTrashedFileBlocksReleaseAndDoesNotConsumeGrant() async throws {
        let actor = service()
        let record = try await moved(actor)
        let index = record.trashed.appendingPathComponent("index-dir/the-real-index")
        let handle = try FileHandle(forReadingFrom: index)
        let issues = await actor.releaseCaches(careID: batch, ids: [record.id], excluding: [])
        XCTAssertFalse(issues.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: index.path))
        try handle.close()
        let retry = await actor.releaseCaches(careID: batch, ids: [record.id], excluding: [])
        XCTAssertEqual(retry, [])
    }

    func testUnexpectedEditInsideTrashBlocksRelease() async throws {
        let actor = service()
        let record = try await moved(actor)
        let index = record.trashed.appendingPathComponent("index-dir/the-real-index")
        try Data("changed in place".utf8).write(to: index)
        let warnings = await actor.releaseCaches(careID: batch, ids: [record.id], excluding: [])
        XCTAssertFalse(warnings.isEmpty)
        XCTAssertEqual(try String(contentsOf: index), "changed in place")
        XCTAssertTrue(fm.fileExists(atPath: record.trashed.appendingPathComponent("0123456789abcdef_1").path))
    }

    func testLateHelperExclusionsUncertainStateAndFalseClaimsProtectOriginal() async throws {
        let item = try await scanned()
        var unstamped = item
        unstamped.inventoryStamp = nil
        for (actor, candidate, skip) in [(service { ["com.google.Chrome.helper"] }, item, [URL]()),
                                          (service { nil }, item, []), (service(), unstamped, []),
                                          (service(), item, [item.url.appendingPathComponent("index-dir")])] {
            let issues = await actor.moveCaches([candidate], excluding: skip, careID: batch)
            XCTAssertFalse(issues.isEmpty)
            XCTAssertTrue(fm.fileExists(atPath: cache.path))
        }
        try Data([1]).write(to: cache.appendingPathComponent("index-dir/the-real-index"))
        let issues = await service().moveCaches([item], excluding: [], careID: batch)
        XCTAssertFalse(issues.isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: cache.path))
    }

    func testScheduleRequiresQuietWeekAndReliableReadings() {
        let now = Date()
        func due(last: Date? = nil, idle: TimeInterval = 300, cpu: Double? = 20,
                 pressure: SpeedDiagnosis.Pressure? = .normal, constrained: Bool = false) -> Bool {
            CareSchedule.due(last: last, now: now, idle: idle, cpu: cpu, pressure: pressure, constrained: constrained)
        }
        XCTAssertTrue(due())
        XCTAssertTrue(due(last: now.addingTimeInterval(-604_800)))
        XCTAssertFalse(due(last: now.addingTimeInterval(-604_799)))
        XCTAssertFalse(due(last: now.addingTimeInterval(900)))
        XCTAssertFalse(due(idle: 299))
        XCTAssertFalse(due(idle: .infinity))
        XCTAssertFalse(due(cpu: 40))
        XCTAssertFalse(due(cpu: nil))
        XCTAssertFalse(due(pressure: .critical))
        XCTAssertFalse(due(pressure: nil))
        XCTAssertFalse(due(constrained: true))
    }
}
