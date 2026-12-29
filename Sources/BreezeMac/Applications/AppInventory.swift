import AppKit
import BreezeCore
import Combine
import Foundation

/// Runs enumeration away from the UI and forwards cancellation down to the walk.
private func appWorker<Value: Sendable>(_ operation: @Sendable @escaping () -> Value) async -> Value {
    let job = Task.detached(priority: .utility, operation: operation)
    return await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
}

func appSizeLabel(_ size: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
}

@MainActor
final class AppInventory: ObservableObject {
    @Published private(set) var apps: [InstalledApp] = []
    @Published private(set) var reading = false
    @Published private(set) var measured = 0
    @Published private(set) var inspected = false
    @Published private(set) var leftovers: [Candidate]?
    @Published private(set) var checkingLeftovers = false
    @Published private(set) var generation = UUID()
    let updates = VersionChecker()
    private var measurements: Task<Void, Never>?
    private var leftoverScan: Task<Void, Never>?
    private var exclusions = [String]()
    private var inventoryHome = AppDiscovery.home

    var summary: String {
        guard inspected else { return reading ? "正在读取应用…" : "查看应用与更新" }
        if measured < apps.count { return "\(apps.count) 款应用 · 正在统计空间" }
        let sizes = apps.compactMap(\.size)
        guard !sizes.isEmpty else { return "\(apps.count) 款应用" }
        let estimate = sizes.count == apps.count ? "" : "已知 "
        return "\(apps.count) 款应用 · \(estimate)\(appSizeLabel(sizes.reduce(0, +)))"
    }

    func needsRefresh(excluding paths: [URL]) -> Bool {
        (!reading && !inspected) || exclusions != paths.map { $0.standardizedFileURL.path }
    }

    func refresh(excluding paths: [URL] = []) async {
        let request = UUID()
        generation = request
        measurements?.cancel()
        stopLeftovers()
        updates.reset()
        reading = true
        inspected = false
        measured = 0
        leftovers = nil
        apps = []
        let ignored = paths.map { $0.standardizedFileURL.path }
        exclusions = ignored
        let roots = inventoryHome == AppDiscovery.home ? AppDiscovery.roots : [inventoryHome.appendingPathComponent("Applications")]
        let records = await appWorker { AppDiscovery.discover(in: roots, excluding: ignored) }
        guard generation == request else { return }
        reading = false
        guard !Task.isCancelled else { return }
        apps = records
        inspected = true
        measurements = Task { [weak self] in
            // Limit I/O to a single app at a time, even on machines with many cores.
            for (index, record) in records.enumerated() {
                guard !Task.isCancelled else { return }
                let bytes = await appWorker { AppDiscovery.allocatedBytes(at: record.location) }
                guard let self, !Task.isCancelled, generation == request else { return }
                apps[index].size = bytes
                measured = index + 1
            }
        }
    }

    func related(to app: InstalledApp, excluding paths: [URL]) async -> AppRemoval.Report? {
        guard !app.isProtected else { return nil }
        let home = inventoryHome
        let original = Candidate(url: app.location, kind: .application, bytes: app.size ?? 0,
                                 detail: "应用本体 · " + app.version, ownerBundleID: app.identifier)
        return await appWorker { AppRemoval.scan(original, home: home, excluding: paths) }
    }

    func searchLeftovers() {
        guard inspected, !checkingLeftovers else { return }
        checkingLeftovers = true
        leftovers = nil
        let ids = Set((apps.map(\.identifier) + NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            .map { $0.lowercased() })
        let ignored = exclusions
        leftoverScan = Task { [weak self] in
            let result = await appWorker { AppDiscovery.orphanCaches(installed: ids, excluding: ignored) }
            guard let self, !Task.isCancelled else { return }
            leftovers = result
            checkingLeftovers = false
        }
    }

    func stopLeftovers() {
        leftoverScan?.cancel()
        checkingLeftovers = false
    }
}

extension AppDiscovery {
    private static func oldCaches(id: String, excluding paths: [String], library: URL,
                                  olderThan cutoff: Date) -> [Candidate] {
        guard accepts(id), !id.lowercased().hasPrefix("com.apple."), id.lowercased() != Bundle.main.bundleIdentifier?.lowercased() else { return [] }
        var rows = [Candidate]()
        for (directory, caption) in [("Caches", "应用缓存"), ("Logs", "运行日志")] {
            if Task.isCancelled { break }
            let target = library.appendingPathComponent(directory).appendingPathComponent(id)
            guard allowed(target, excluding: paths),
                  let metadata = try? target.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey]),
                  let modified = metadata.contentModificationDate, metadata.isDirectory == true,
                  modified < cutoff, let bytes = allocatedBytes(at: target) else { continue }
            let row = Candidate(url: target, kind: .leftover, bytes: bytes, detail: "疑似残留 · " + caption,
                                modified: modified, ownerBundleID: id)
            if let checked = DeveloperProtection.reviewed(row, home: library.deletingLastPathComponent()) { rows.append(checked) }
        }
        return rows
    }

    static func orphanCaches(installed: Set<String>, excluding paths: [String]) -> [Candidate] {
        let library = home.appendingPathComponent("Library")
        let manager = FileManager.default
        let cutoff = Date(timeIntervalSinceNow: -90 * 86_400)
        var active = installed
        for root in [library.appendingPathComponent("LaunchAgents"), URL(fileURLWithPath: "/Library/LaunchAgents"),
                     URL(fileURLWithPath: "/Library/LaunchDaemons")] {
            for item in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
                active.insert(item.deletingPathExtension().lastPathComponent.lowercased())
            }
        }
        var possible = Set<String>()
        for folder in ["Caches", "Logs"] {
            let root = library.appendingPathComponent(folder)
            guard allowed(root, excluding: []) else { continue }
            let entries = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                           options: [.skipsHiddenFiles])) ?? []
            for url in entries {
                if Task.isCancelled { return [] }
                let id = url.lastPathComponent
                let key = id.lowercased()
                guard accepts(id), key.split(separator: ".").count >= 3,
                      !key.hasPrefix("com.apple."), !key.hasPrefix("group."), !key.hasPrefix("system."),
                      !active.contains(where: { key == $0 || key.hasPrefix($0 + ".") || $0.hasPrefix(key + ".") }),
                      allowed(url, excluding: paths),
                      let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      date < cutoff else { continue }
                possible.insert(id)
            }
        }
        var results = [Candidate]()
        for id in possible {
            if Task.isCancelled { return [] }
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) == nil else { continue }
            // A second independent trace of this identifier reduces false positives.
            let preference = library.appendingPathComponent("Preferences/\(id).plist")
            guard allowed(preference, excluding: paths),
                  let updated = try? preference.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  updated < cutoff else { continue }
            results += oldCaches(id: id, excluding: paths, library: library, olderThan: cutoff)
        }
        return results.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
    }
}

#if BREEZE_PREVIEW
extension AppInventory {
    func installRemovalPreview(home: URL, excluding: [URL]) async throws {
        let fs = FileManager.default
        guard home.lastPathComponent.hasPrefix("BreezeCarePreview-"),
              home.deletingLastPathComponent().resolvingSymlinksInPath().path == fs.temporaryDirectory.resolvingSymlinksInPath().path
        else { throw CocoaError(.fileWriteNoPermission) }
        func write(_ relative: String, _ data: Data) throws {
            let url = home.appendingPathComponent(relative)
            try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .withoutOverwriting)
        }
        func plist(_ values: [String: String]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        }
        let id = "studio.sample.film"
        let root = "Applications/光影工坊.app/Contents"
        let executable = root + "/MacOS/Film"
        let program = home.appendingPathComponent(executable).path
        try write(root + "/Info.plist", plist(["CFBundleIdentifier": id, "CFBundleShortVersionString": "3.2.1"]))
        try write(executable, Data(repeating: 0x41, count: 1_200_000))
        try fs.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program)
        try write("Library/Caches/" + id + "/preview.cache", Data(repeating: 1, count: 3_000_000))
        try write("Library/LaunchAgents/" + id + ".helper.plist", plist(["Label": id + ".helper", "Program": program]))
        try write("Library/Preferences/" + id + ".plist", plist(["appearance": "system"]))
        try write("Library/Application Support/" + id + "/drafts.data", Data(repeating: 9, count: 2_000_000))
        inventoryHome = home
        await refresh(excluding: excluding)
    }
}
#endif
