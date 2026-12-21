import AppKit
import Foundation
import Darwin

struct InstalledApp: Identifiable, Hashable, Sendable {
    let location: URL
    let name: String
    let version: String
    let identifier: String
    let storeReceipt: Bool
    var size: Int64?
    var id: String { location.path }

    var isProtected: Bool {
        let key = identifier.lowercased()
        return !AppDiscovery.accepts(identifier)
            || key.hasPrefix("com.apple.") || key == Bundle.main.bundleIdentifier?.lowercased()
            || location.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    @MainActor var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty ||
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.standardizedFileURL == location.standardizedFileURL ||
            $0.executableURL?.path.hasPrefix(location.path + "/") == true
        }
    }
}

enum AppDiscovery {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let roots = [URL(fileURLWithPath: "/Applications", isDirectory: true), home.appendingPathComponent("Applications")]
    
    static func accepts(_ id: String) -> Bool {
        id.lowercased() != "com.apple" && id.utf8.count <= 255 &&
            id.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+\z"#, options: .regularExpression) != nil
    }

    static func allowed(_ url: URL, excluding paths: [String]) -> Bool {
        let path = url.standardizedFileURL.path.lowercased()
        let descriptor = open(url.path, O_EVTONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, metadata.st_flags & UInt32(SF_DATALESS) == 0,
              [S_IFREG, S_IFDIR].contains(metadata.st_mode & S_IFMT) else { return false }
        return !paths.contains { entry in
            let excluded = URL(fileURLWithPath: entry, isDirectory: false).standardizedFileURL.path.lowercased()
            return excluded == "/" || path == excluded || path.hasPrefix(excluded + "/") || excluded.hasPrefix(path + "/")
        }
    }

    static func discover(in roots: [URL] = roots, excluding paths: [String]) -> [InstalledApp] {
        let manager = FileManager.default
        var found = [InstalledApp]()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        for root in roots {
            guard allowed(root, excluding: []),
                  let directory = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in directory {
                if Task.isCancelled { return [] }
                guard let values = try? url.resourceValues(forKeys: keys), values.isDirectory == true,
                      values.isSymbolicLink != true else { continue }
                guard url.pathExtension.lowercased() == "app" else {
                    if directory.level >= 3 && values.isPackage != true { directory.skipDescendants() }
                    continue
                }
                if values.isPackage != true { directory.skipDescendants() }
                let info = url.appendingPathComponent("Contents/Info.plist")
                guard allowed(url, excluding: paths), allowed(info, excluding: paths),
                      let length = try? info.resourceValues(forKeys: [.fileSizeKey]).fileSize, length < 16 << 20,
                      let data = try? Data(contentsOf: info, options: .mappedIfSafe),
                      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      (dict["CFBundlePackageType"] as? String ?? "APPL") == "APPL" else { continue }
                let identifier = dict["CFBundleIdentifier"] as? String ?? ""
                let version = dict["CFBundleShortVersionString"] as? String ?? dict["CFBundleVersion"] as? String ?? "—"
                let name = url.deletingPathExtension().lastPathComponent
                let hasReceipt = manager.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)
                found.append(InstalledApp(location: url, name: name, version: version, identifier: identifier, storeReceipt: hasReceipt))
            }
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Never dereference a link to count content outside an application or its caches.
    static func allocatedBytes(at url: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey,
                                         .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]
        guard let metadata = try? url.resourceValues(forKeys: keys), metadata.isSymbolicLink != true else { return nil }
        if metadata.isRegularFile == true {
            return Int64(metadata.totalFileAllocatedSize ?? metadata.fileAllocatedSize ?? metadata.fileSize ?? 0)
        }
        var failed = false
        guard metadata.isDirectory == true,
              let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                errorHandler: { _, _ in failed = true; return true }) else { return nil }
        var bytes: Int64 = 0
        for case let child as URL in walk {
            if Task.isCancelled { return nil }
            guard let info = try? child.resourceValues(forKeys: keys) else { failed = true; continue }
            if info.isSymbolicLink == true { continue }
            if info.isRegularFile == true {
                bytes += Int64(info.totalFileAllocatedSize ?? info.fileAllocatedSize ?? info.fileSize ?? 0)
            }
        }
        return failed ? nil : bytes
    }
}
