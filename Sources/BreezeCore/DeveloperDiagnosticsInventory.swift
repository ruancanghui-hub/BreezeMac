import Foundation
import Darwin

/// Resolve only paths beneath the user's home, on its filesystem, without
/// following links. All directories selected as a unit honor nested exclusions.
struct DiagnosticScope {
    let home: URL
    let exclusions: Set<String>
    let volume: dev_t?

    init(home: URL, excluding: [URL]) {
        // Keep the actual home anchor for O_NOFOLLOW_ANY. Foundation can shorten
        // /private/var to /var, a symlink. Never resolve children during inspection.
        func physical(_ url: URL) -> URL {
            guard let pointer = realpath(url.path, nil) else { return url }
            defer { free(pointer) }
            return URL(fileURLWithPath: String(cString: pointer), isDirectory: url.hasDirectoryPath)
        }
        self.home = physical(home)
        self.exclusions = Set(excluding.flatMap { [$0.path.lowercased(), $0.standardizedFileURL.path.lowercased(),
                                                    $0.resolvingSymlinksInPath().path.lowercased(), physical($0).path.lowercased()] })
        var info = stat()
        volume = lstat(self.home.path, &info) == 0 ? info.st_dev : nil
    }

    func blocked(_ url: URL, unit: Bool) -> Bool {
        guard !exclusions.isEmpty else { return false }
        let path = url.path.lowercased()
        return exclusions.contains { skip in
            skip == "/" || path == skip || path.hasPrefix(skip + "/") || (unit && skip.hasPrefix(path + "/"))
        }
    }

    func locate(_ path: String, file: Bool = false, unit: Bool = true) -> (URL, stat)? {
        guard home.isFileURL, home.path != "/", !path.isEmpty, !path.hasPrefix("/") else { return nil }
        var url = home
        var info = stat()
        let components = path.split(separator: "/")
        for (index, value) in components.enumerated() {
            guard !Task.isCancelled, value != ".", value != ".." else { return nil }
            let end = index + 1 == components.count
            let regular = end && file
            url.appendPathComponent(String(value), isDirectory: !regular)
            guard !blocked(url, unit: end && unit), lstat(url.path, &info) == 0,
                  info.st_dev == volume, info.st_mode & S_IFMT == (regular ? S_IFREG : S_IFDIR),
                  info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0,
                  !regular || info.st_nlink == 1 else { return nil }
        }
        return (url, info)
    }

    func names(_ path: String) -> [String]? {
        guard let (url, _) = locate(path, unit: false) else { return nil }
        return try? FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    func metadata(_ path: String, maximum: Int) -> Data? {
        guard let (url, original) = locate(path, file: true), original.st_size > 0, original.st_size <= maximum else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var current = stat()
        guard fstat(fd, &current) == 0, current.st_dev == original.st_dev, current.st_ino == original.st_ino,
              current.st_size == original.st_size, current.st_nlink == 1 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let bytes = try? handle.read(upToCount: Int(current.st_size)), bytes.count == current.st_size else { return nil }
        return bytes
    }
}

public struct DeveloperInventory: Sendable {
    public struct Space: Identifiable, Sendable {
        public let name: String
        public var bytes: Int64
        public var id: String { name }
    }
    public struct Device: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let runtime: String?
        public let lastBoot: Date?
        public let bytes: Int64?
    }
    public var runtimeCount: Int { Set(devices.compactMap(\.runtime)).count }
    public fileprivate(set) var spaces: [Space] = []
    public fileprivate(set) var devices: [Device] = []
    public fileprivate(set) var skipped = 0
    public fileprivate(set) var date = Date()

    public static func inspect(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                               excluding: [URL] = []) async throws -> Self {
        var scanner = InventoryScanner(scope: DiagnosticScope(home: home, excluding: excluding))
        return try scanner.scan()
    }

    /// Read the bounded metadata indexes on explicit request, never .xcactivitylog.
    public static func builds(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                              excluding: [URL] = []) async throws -> [DeveloperBuild] {
        let scope = DiagnosticScope(home: home, excluding: excluding)
        let root = InventoryScanner.derived
        let now = Date()
        var results: [DeveloperBuild] = []
        for name in scope.names(root) ?? [] {
            try Task.checkCancellation()
            let project = root + "/" + name
            guard let (base, _) = scope.locate(project),
                  let data = scope.metadata(project + "/Logs/Build/LogStoreManifest.plist", maximum: 4_194_304) else { continue }
            results += DeveloperBuild.decode(data, project: base, now: now).prefix(64)
        }
        return results.sorted { $0.started > $1.started }
    }
}

private struct InventoryScanner {
    static let derived = "Library/Developer/Xcode/DerivedData"
    let scope: DiagnosticScope
    var result = DeveloperInventory()
    var linked = Set<ino_t>()
    var totals = [String: Int64]()

    mutating func scan() throws -> DeveloperInventory {
        let categories = ["Build": "构建产物", "Index.noindex": "索引", "Logs": "构建与测试日志",
                          "SourcePackages": "Swift 包与检出", "ModuleCache.noindex": "共享模块"]
        if let projects = scope.names(Self.derived) {
            for name in projects {
                try Task.checkCancellation()
                let project = Self.derived + "/" + name
                if name.hasSuffix(".noindex") {
                    try accumulate(project, label: categories[name] ?? "其他派生数据")
                } else if let parts = scope.names(project) {
                    for part in parts {
                        try accumulate(project + "/" + part, label: categories[part] ?? "其他派生数据")
                    }
                } else { result.skipped += 1 }
            }
        } else { result.skipped += 1 }
        for (component, label) in [("Archives","发布归档"), ("iOS DeviceSupport","真机调试支持")] {
            try accumulate("Library/Developer/Xcode/" + component, label: label)
        }
        let deviceRoot = "Library/Developer/CoreSimulator/Devices"
        if let names = scope.names(deviceRoot) {
            for id in names where UUID(uuidString: id) != nil {
                try Task.checkCancellation()
                let base = deviceRoot + "/" + id
                guard scope.locate(base) != nil else { result.skipped += 1; continue }
                let device = scope.metadata(base + "/device.plist", maximum: 256 * 1024).flatMap {
                    try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
                }
                let name = (device?["name"] as? String) ?? "未命名设备"
                let runtime = (device?["runtime"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let boot = (device?["lastBootedAt"] as? Date).flatMap { $0 <= Date() ? $0 : nil }
                let size = try measure(base)
                if size == nil || device == nil { result.skipped += 1 }
                if let size { totals["模拟器设备数据", default: 0] += size }
                result.devices.append(.init(id: id, name: name, runtime: runtime, lastBoot: boot, bytes: size))
            }
        } else { result.skipped += 1 }
        try Task.checkCancellation()
        result.devices.sort { ($0.bytes ?? -1) > ($1.bytes ?? -1) }
        result.spaces = totals.map { .init(name: $0.key, bytes: $0.value) }.sorted { $0.bytes > $1.bytes }
        result.date = Date()
        return result
    }

    private mutating func accumulate(_ path: String, label: String) throws {
        try Task.checkCancellation()
        if let size = try measure(path) {
            totals[label, default: 0] += size
        } else { result.skipped += 1 }
    }

    private mutating func measure(_ path: String) throws -> Int64? {
        guard let (url, _) = scope.locate(path) ?? scope.locate(path, file: true),
              let raw = strdup(url.path) else { return nil }
        defer { free(raw) }
        let paths: [UnsafeMutablePointer<CChar>?] = [raw, nil]
        guard let tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(tree) }
        var bytes: Int64 = 0
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = fts_read(tree) else { return errno == 0 ? bytes : nil }
            switch Int32(entry.pointee.fts_info) {
            case FTS_D, FTS_F:
                let info = entry.pointee.fts_statp.pointee
                guard info.st_dev == scope.volume, info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0 else {
                    if entry.pointee.fts_info == FTS_D { fts_set(tree, entry, FTS_SKIP) }
                    result.skipped += 1
                    continue
                }
                if entry.pointee.fts_info == FTS_F && info.st_nlink > 1 && !linked.insert(info.st_ino).inserted { continue }
                bytes += info.st_blocks * 512
            case FTS_ERR, FTS_DNR, FTS_NS, FTS_DC:
                result.skipped += 1
            default: continue
            }
        }
    }
}
