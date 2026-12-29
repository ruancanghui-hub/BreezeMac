import XCTest
@testable import BreezeCore

final class DockEffectsTests: XCTestCase {
    private typealias Key = DockEffects.Key

    /// Tests never use the process's preferences or start the Dock.
    private final class Memory: DockEffects.Storage {
        var values = [Key?: AnyObject]()
        var managed = Set<Key?>()
        var writes = [Key?]()
        var beforeWrite: ((Key?) -> Void)?
        var fail = Set<Key?>()
        var ignore = Set<Key?>()

        func blocked(_ key: Key?) -> Bool { managed.contains(key) }
        func value(_ key: Key?) -> AnyObject? { values[key] }

        func set(_ value: AnyObject?, for key: Key?) -> Bool {
            writes.append(key)
            beforeWrite?(key)
            guard !fail.contains(key) else { return false }
            if !ignore.contains(key) { values[key] = value }
            return true
        }

        var service: DockEffects { DockEffects(storage: self) }
        func confirm(_ preview: DockEffects.Preview? = nil, restore: Bool = false) -> DockEffects.Outcome {
            service.perform(preview ?? service.read(), restoring: restore)
        }
    }

    func testPreviewIsReadOnlyAndMissingValuesAreRemovedOnRestoreAfterRelaunch() {
        let memory = Memory()
        let plan = memory.service.read()
        XCTAssertTrue(plan.canApply)
        XCTAssertFalse(plan.canRestore)
        XCTAssertEqual(plan.changes.count, 2)
        XCTAssertFalse(memory.confirm(plan, restore: true).success)
        XCTAssertTrue(memory.writes.isEmpty)
        let result = memory.confirm(plan)
        XCTAssertTrue(result.success)
        XCTAssertEqual(result.changed, 2)
        XCTAssertEqual(memory.writes, [nil, .launchanim, nil, .mineffect])
        XCTAssertEqual(memory.values[.launchanim] as? Bool, false)
        XCTAssertEqual(memory.values[.mineffect] as? String, "scale")
        XCTAssertNil(memory.values[.magnification])
        let restore = DockEffects(storage: memory).read()
        XCTAssertFalse(restore.canApply)
        XCTAssertTrue(restore.canRestore)
        XCTAssertEqual(restore.restoreChanges.count, 2)
        XCTAssertFalse(memory.confirm(plan).success)
        XCTAssertTrue(memory.confirm(restore, restore: true).success)
        XCTAssertTrue(memory.values.isEmpty)
    }

    func testRoundTripPreservesExplicitOriginalsAndOnlyDisablesEnabledMagnification() {
        let memory = Memory()
        memory.values = [.launchanim: true as NSNumber, .mineffect: "genie" as NSString,
                         .magnification: true as NSNumber]
        XCTAssertEqual(memory.confirm().changed, 3)
        XCTAssertEqual(memory.values[.magnification] as? Bool, false)
        XCTAssertEqual(memory.confirm(restore: true).changed, 3)
        XCTAssertEqual(memory.values[.launchanim] as? Bool, true)
        XCTAssertEqual(memory.values[.mineffect] as? String, "genie")
        XCTAssertEqual(memory.values[.magnification] as? Bool, true)
        XCTAssertNil(memory.values[nil])
    }

    func testManagedUnknownOrAlreadyReducedPreferencesAreNeverWritten() {
        let memory = Memory()
        memory.values = [.launchanim: NSNumber(value: 1), .mineffect: "custom" as NSString,
                         .magnification: true as NSNumber]
        memory.managed.insert(.magnification)
        XCTAssertFalse(memory.service.read().canApply)
        memory.values = [.launchanim: false as NSNumber, .mineffect: "scale" as NSString,
                         .magnification: false as NSNumber]
        memory.managed.removeAll()
        XCTAssertFalse(memory.confirm().success)
        XCTAssertTrue(memory.writes.isEmpty)
        memory.values[.mineffect] = nil
        XCTAssertEqual(memory.confirm().changed, 1)
        XCTAssertEqual(memory.writes, [nil, .mineffect])
    }

    func testChangingSettingsBeforeOrDuringConfirmationStopsTheWrite() {
        let memory = Memory()
        let plan = memory.service.read()
        memory.values[.launchanim] = true as NSNumber
        XCTAssertFalse(memory.confirm(plan).success)
        XCTAssertTrue(memory.writes.isEmpty)
        memory.beforeWrite = { [weak memory] key in
            if key == nil { memory?.managed.insert(.launchanim) }
        }
        XCTAssertFalse(memory.confirm().success)
        XCTAssertEqual(memory.writes, [nil, nil])
        XCTAssertFalse(memory.service.read().canRestore)
        XCTAssertEqual(memory.values[.launchanim] as? Bool, true)
    }

    func testRestoreSkipsExternalChangesAndRequiresFreshConfirmation() {
        let memory = Memory()
        XCTAssertTrue(memory.confirm().success)
        let restore = memory.service.read()
        memory.values[.launchanim] = true as NSNumber
        memory.writes = []
        XCTAssertFalse(memory.confirm(restore, restore: true).success)
        XCTAssertTrue(memory.writes.isEmpty)
        XCTAssertEqual(memory.confirm(restore: true).changed, 1)
        XCTAssertEqual(memory.writes, [.mineffect, nil, nil])
        XCTAssertEqual(memory.values[.launchanim] as? Bool, true)
        XCTAssertNil(memory.values[.mineffect])
    }

    func testFailedRestoreDoesNotRetainAlreadyRestoredKeysForAnotherAttempt() {
        let memory = Memory()
        XCTAssertTrue(memory.confirm().success)
        memory.fail.insert(.mineffect)
        let result = memory.confirm(restore: true)
        XCTAssertFalse(result.success)
        XCTAssertEqual(result.changed, 1)
        XCTAssertNil(memory.values[.launchanim])
        memory.values[.launchanim] = false as NSNumber
        memory.fail.removeAll()
        memory.writes = []
        XCTAssertTrue(memory.confirm(restore: true).success)
        XCTAssertEqual(memory.writes, [.mineffect, nil])
        XCTAssertEqual(memory.values[.launchanim] as? Bool, false)
    }

    func testInvalidOrUnverifiedJournalBlocksAllDockWrites() {
        let memory = Memory()
        memory.values[nil] = Data([1, 2, 3]) as NSData
        XCTAssertFalse(memory.confirm().success)
        XCTAssertFalse(memory.confirm(restore: true).success)
        XCTAssertTrue(memory.writes.isEmpty)
        memory.values[nil] = nil
        memory.ignore.insert(nil)
        XCTAssertFalse(memory.confirm().success)
        XCTAssertEqual(memory.writes, [nil])
        XCTAssertTrue(memory.values.isEmpty)
    }

    func testPartialFailureLeavesOnlyVerifiedChangesToRestore() {
        let memory = Memory()
        memory.values[.magnification] = true as NSNumber
        memory.fail.insert(.mineffect)
        let result = memory.confirm()
        XCTAssertFalse(result.success)
        XCTAssertEqual(result.changed, 1)
        XCTAssertFalse(memory.writes.contains(.magnification))
        XCTAssertTrue(memory.service.read().canRestore)
        memory.fail.removeAll()
        memory.ignore.insert(.launchanim)
        XCTAssertFalse(memory.confirm(restore: true).success)
        XCTAssertTrue(memory.service.read().canRestore)
        memory.ignore.removeAll()
        XCTAssertEqual(memory.confirm(restore: true).changed, 1)
        XCTAssertNil(memory.values[nil])
        XCTAssertNil(memory.values[.launchanim])
    }

    func testFailedReadbackDoesNotClaimSuccessOrOverwriteAnExternalValue() {
        let memory = Memory()
        memory.ignore.insert(.launchanim)
        let result = memory.confirm()
        XCTAssertFalse(result.success)
        XCTAssertEqual(result.changed, 0)
        XCTAssertNil(memory.values[nil])
        memory.values[.launchanim] = false as NSNumber
        memory.writes = []
        let cleanup = memory.confirm(restore: true)
        XCTAssertFalse(cleanup.success)
        XCTAssertEqual(cleanup.changed, 0)
        XCTAssertEqual(memory.writes, [])
        XCTAssertEqual(memory.values[.launchanim] as? Bool, false)
    }

    func testPartialWriteNeverTakesOwnershipOfAUserChange() {
        let memory = Memory()
        memory.fail.insert(.mineffect)
        XCTAssertEqual(memory.confirm().changed, 1)
        memory.fail.removeAll()
        memory.values[.mineffect] = "scale" as NSString
        memory.writes = []
        XCTAssertEqual(memory.confirm(restore: true).changed, 1)
        XCTAssertEqual(memory.writes, [.launchanim, nil])
        XCTAssertEqual(memory.values[.mineffect] as? String, "scale")
        XCTAssertNil(memory.values[nil])
    }
}
