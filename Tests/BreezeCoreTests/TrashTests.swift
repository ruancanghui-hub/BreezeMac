import XCTest
@testable import BreezeCore

final class TrashTests: XCTestCase {
    private var home: URL!
    private var bin: URL!
    private let files = FileManager.default

    override func setUpWithError() throws {
        // Foundation may shorten /private/var to /var, a symlink on macOS.
        let temp = try XCTUnwrap(realpath(files.temporaryDirectory.path, nil))
        defer { free(temp) }
        home = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("BreezeTrashTest-" + UUID().uuidString, isDirectory: true)
        bin = home.appendingPathComponent(".Trash", isDirectory: true)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home, home.lastPathComponent.hasPrefix("BreezeTrashTest-") { try files.removeItem(at: home) }
    }

    private func service(running: String? = nil) -> TrashService {
        let trash = bin!
        return TrashService(home: home, running: { $0 == running }) { url in
            guard url.lastPathComponent != "no-access" else { throw CocoaError(.fileWriteNoPermission) }
            // Simulate Finder resolving a filename conflict in the test fixture only.
            let target = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    @discardableResult
    private func make(_ name: String, _ text: String = "Breeze") throws -> URL {
        let url = home.appendingPathComponent(name)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func item(_ file: URL, _ kind: Kind = .large, keeper: URL? = nil, owner: String? = nil) -> Candidate {
        Candidate(url: file, kind: kind, bytes: 6, keeper: keeper, ownerBundleID: owner)
    }

    func testPersonalPathEligibilityForChosenRoots() {
        // Check URL structure only. No file is created or opened in a real user folder.
        let user = FileManager.default.homeDirectoryForCurrentUser
        func eligible(_ path: String) -> Bool {
            TrashService.supportsPersonalFile(URL(fileURLWithPath: path, isDirectory: false))
        }
        XCTAssertTrue(eligible(user.path + "/Downloads/项目 1.zip"))
        XCTAssertTrue(eligible("/Volumes/ExternalDrive/Photos/walk.heic"))
        XCTAssertFalse(eligible(user.path + "/Library/Caches/demo/file.dat"))
        XCTAssertFalse(eligible(user.path + "/Documents/Tool.app/Contents/Info.plist"))
        XCTAssertFalse(eligible(user.path + "/Pictures/Family.photoslibrary/data"))
        XCTAssertFalse(eligible(user.path + "/.ssh/config"))
        XCTAssertFalse(eligible("/Users/Shared/file.dat"))
        XCTAssertFalse(eligible("/Volumes/ExternalDrive/.Trashes/501/trashed"))
        XCTAssertFalse(eligible("/Volumes/ExternalDrive/Library/Preferences/system.plist"))
        XCTAssertFalse(TrashService.supportsPersonalFile(user.appendingPathComponent("Documents", isDirectory: true)))
    }

    func testHistorySurvivesRelaunchAndRestorePreservesFilename() async throws {
        let file = try make("Downloads/照片 1.jpg")
        let failures = await service().move([item(file), item(file)], excluding: [])
        XCTAssertEqual(failures, [])
        XCTAssertFalse(files.fileExists(atPath: file.path))
        let history = await service().history()
        let entry = try XCTUnwrap(history.first)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(entry.original.path, file.path)
        XCTAssertTrue(files.fileExists(atPath: entry.trashed.path))
        XCTAssertFalse(entry.restored)
        let issues = await service().restore(history)
        XCTAssertEqual(issues, [])
        let updated = await service().history()
        XCTAssertEqual(updated.first?.restored, true)
        XCTAssertEqual(try String(contentsOf: file), "Breeze")
    }

    func testRestoreNeverOverwritesOrRestoresSubstitutedItem() async throws {
        let file = try make("Downloads/original.pdf")
        let failures = await service().move([item(file)], excluding: [])
        XCTAssertEqual(failures, [])
        let history = await service().history()
        let entry = try XCTUnwrap(history.first)
        try make("Downloads/original.pdf", "new item")
        let conflict = await service().restore(history)
        XCTAssertEqual(conflict.count, 1)
        XCTAssertEqual(try String(contentsOf: file), "new item")
        try files.moveItem(at: file, to: home.appendingPathComponent("new"))
        try Data("substitution".utf8).write(to: entry.trashed, options: .atomic)
        let substitution = await service().restore(history)
        XCTAssertEqual(substitution.count, 1)
        XCTAssertFalse(files.fileExists(atPath: file.path))
    }

    func testDuplicateKeepsOriginalEvenWhenAlsoMarkedAsLarge() async throws {
        let first = try make("Downloads/original")
        let second = try make("Downloads/duplicate")
        let third = try make("Downloads/different", "breeze")
        let failures = await service().move([item(first), item(second, .duplicate, keeper: first),
                                              item(third, .duplicate, keeper: first)], excluding: [])
        XCTAssertEqual(failures.count, 2)
        XCTAssertTrue(files.fileExists(atPath: first.path))
        XCTAssertTrue(files.fileExists(atPath: third.path))
        XCTAssertFalse(files.fileExists(atPath: second.path))
    }

    func testMissingKeeperAndStaleCandidate() async throws {
        let file = try make("Downloads/changed")
        let missing = home.appendingPathComponent("Downloads/missing")
        let copy = try make("Downloads/copy")
        let selected = [item(file), item(copy, .duplicate, keeper: missing)]
        try make("Downloads/changed", "modified after scan")
        let failures = await service().move(selected, excluding: [])
        XCTAssertEqual(failures.count, 2)
        XCTAssertTrue(files.fileExists(atPath: file.path))
        XCTAssertTrue(files.fileExists(atPath: copy.path))
    }

    func testReplacingSimilarPhotoKeeperRequiresRescan() async throws {
        let original = try make("Pictures/original.jpg")
        let similar = try make("Pictures/neighbor.jpg", "Breeze2")
        let row = item(similar, .similar, keeper: original)
        try Data("another photo".utf8).write(to: original, options: .atomic)
        let changed = await service().move([row], excluding: [])
        XCTAssertEqual(changed.count, 1)
        XCTAssertTrue(files.fileExists(atPath: similar.path))
    }

    func testExcludingKeeperAfterScanAlsoProtectsCopy() async throws {
        let first = try make("Documents/original")
        let second = try make("Downloads/duplicate")
        let selected = [item(second, .duplicate, keeper: first)]
        let failures = await service().move(selected, excluding: [first.deletingLastPathComponent()])
        XCTAssertEqual(failures.count, 1)
        XCTAssertTrue(files.fileExists(atPath: second.path))
        XCTAssertTrue(files.fileExists(atPath: first.path))
    }

    func testRestoreRejectsSubstitutedParent() async throws {
        let file = try make("Library/Caches/Example/project/file")
        let cache = file.deletingLastPathComponent()
        let errors = await service().move([item(cache, .cache)], excluding: [])
        XCTAssertEqual(errors, [])
        let records = await service().history()
        let old = cache.deletingLastPathComponent()
        try files.moveItem(at: old, to: home.appendingPathComponent("old"))
        try files.createDirectory(at: old, withIntermediateDirectories: false)
        let issues = await service().restore(records)
        XCTAssertEqual(issues.count, 1)
        XCTAssertFalse(files.fileExists(atPath: cache.path))
        XCTAssertTrue(files.fileExists(atPath: try XCTUnwrap(records.first).trashed.path))
    }

    func testHistoryParentSymlinkFailsBeforeMovingFiles() async throws {
        let folder = home.appendingPathComponent("Library/Application Support")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: folder.appendingPathComponent("BreezeMac"), withDestinationURL: bin)
        let file = try make("Documents/example")
        let issues = await service().move([item(file)], excluding: [])
        XCTAssertEqual(issues.count, 1)
        XCTAssertTrue(files.fileExists(atPath: file.path))
        XCTAssertTrue(try files.contentsOfDirectory(atPath: bin.path).isEmpty)
    }

    func testDisallowedLocationsAndSymlinkAncestors() async throws {
        let target = try make("Downloads/real/file")
        let shortcut = home.appendingPathComponent("alias")
        try files.createSymbolicLink(at: shortcut, withDestinationURL: target.deletingLastPathComponent())
        let alias = shortcut.appendingPathComponent(target.lastPathComponent)
        let link = home.appendingPathComponent("linked")
        try files.createSymbolicLink(at: link, withDestinationURL: target)
        let login = try make("Library/LaunchAgents/start.plist")
        let secret = try make(".ssh/private")
        let library = try make("Library/Preferences/not-cache")
        let selected = [item(alias), item(link), item(login, .threat), item(secret), item(library, .cache),
                        item(home), item(bin, .trash), item(target, .space)]
        let failures = await service().move(selected, excluding: [])
        XCTAssertEqual(failures.count, selected.count)
        XCTAssertTrue(files.fileExists(atPath: target.path))
        XCTAssertTrue(files.fileExists(atPath: alias.path))
    }

    func testExclusionsProtectBothParentsAndChildrenAndBatchContinues() async throws {
        let protected = try make("Library/Caches/demo/preserve")
        let other = try make("Downloads/skip")
        let blocked = try make("Documents/no-access")
        let ok = try make("Documents/allowed")
        let selected = [item(protected.deletingLastPathComponent(), .cache), item(other), item(blocked), item(ok)]
        let failures = await service().move(selected, excluding: [protected, other.deletingLastPathComponent()])
        XCTAssertEqual(failures.count, 3)
        XCTAssertTrue(files.fileExists(atPath: protected.path))
        XCTAssertTrue(files.fileExists(atPath: blocked.path))
        XCTAssertTrue(files.fileExists(atPath: other.path))
        XCTAssertFalse(files.fileExists(atPath: ok.path))
    }

    func testActiveBrowserOrPendingWritesSkipHistory() async throws {
        let history = "Library/Application Support/Google/Chrome/Default/History"
        let database = try make(history)
        let row = item(database, .privacy, owner: "com.google.Chrome")
        let active = await service(running: "com.google.Chrome").move([row], excluding: [])
        XCTAssertEqual(active.count, 1)
        try make(history + "-wal")
        let pending = await service().move([row], excluding: [])
        XCTAssertEqual(pending.count, 1)
        XCTAssertTrue(files.fileExists(atPath: database.path))
    }

    func testSupportedPrivacyLocationsCanBeRestoredWithoutTouchingPasswords() async throws {
        let prefix = "Library/Application Support/"
        let chrome = try make(prefix + "Google/Chrome/Default/History")
        let brave = try make(prefix + "BraveSoftware/Brave-Browser/Profile 2/Visited Links")
        let edge = try make(prefix + "Microsoft Edge/Profile 12/Top Sites")
        let recent = try make(prefix + "com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments/org.example.Demo.sfl3")
        let secrets = try make(prefix + "Google/Chrome/Default/Login Data")
        let rows = [item(chrome, .privacy, owner: "com.google.Chrome"),
                    item(brave, .privacy, owner: "com.brave.Browser"),
                    item(edge, .privacy, owner: "com.microsoft.edgemac"),
                    item(recent, .privacy, owner: "org.example.Demo"),
                    item(secrets, .privacy, owner: "com.google.Chrome")]
        let errors = await service().move(rows, excluding: [])
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(files.fileExists(atPath: secrets.path))
        let history = await service().history()
        XCTAssertEqual(history.count, 4)
        let issues = await service().restore(history)
        XCTAssertEqual(issues, [])
        XCTAssertTrue(rows.allSatisfy { files.fileExists(atPath: $0.url.path) })
    }

    func testApplicationAndRelatedDataAreProtectedWhenRunning() async throws {
        let id = "org.example.Demo"
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id],
                                                       format: .xml, options: 0)
        let plist = try make("Applications/Demo.app/Contents/Info.plist")
        try data.write(to: plist)
        let app = plist.deletingLastPathComponent().deletingLastPathComponent()
        let prefs = try make("Library/Preferences/" + id + ".plist")
        let selected = [item(prefs, .leftover, owner: id), item(app, .application, owner: id)]
        let active = await service(running: id).move(selected, excluding: [])
        XCTAssertEqual(active.count, 2)
        let blocked = await service().move(selected, excluding: [plist])
        XCTAssertEqual(blocked.count, 2)
        XCTAssertTrue(files.fileExists(atPath: prefs.path))
        let ok = await service().move(selected, excluding: [])
        XCTAssertEqual(ok, [])
        let journal = await service().history()
        XCTAssertEqual(journal.count, 2)
        let restored = await service().restore(journal)
        XCTAssertEqual(restored, [])
        XCTAssertTrue(files.fileExists(atPath: plist.path))
        XCTAssertTrue(files.fileExists(atPath: prefs.path))
    }
}
