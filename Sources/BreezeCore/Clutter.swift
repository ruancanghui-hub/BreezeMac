import Foundation
import Darwin
import CryptoKit
import ImageIO
import CoreGraphics

/// Snapshot a file before reading it. Never open a substituted symlink, pipe,
/// cloud placeholder or another hard link to the same file.
private struct LocalFile {
    let url: URL
    let info: stat
    var bytes: Int64 { info.st_size }
    var modified: Date {
        Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }

    private func matches(_ current: stat) -> Bool {
        current.st_mode & S_IFMT == S_IFREG
            && current.st_dev == info.st_dev && current.st_ino == info.st_ino
            && current.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0 && current.st_nlink == 1
            && current.st_size == bytes && current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec
            && current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
            && current.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec
            && current.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec
    }

    var unchanged: Bool {
        var current = stat()
        return lstat(url.path, &current) == 0 && matches(current)
    }

    func read<T>(_ body: (FileHandle) throws -> T?) -> T? {
        guard !Task.isCancelled else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        func unchanged() -> Bool {
            var current = stat()
            return fstat(descriptor, &current) == 0 && matches(current)
        }
        guard unchanged(), let result = try? body(file), unchanged() else { return nil }
        return result
    }

    func digest(limit: Int64 = .max) -> SHA256.Digest? {
        read { file in
            var hash = SHA256()
            var remaining = min(bytes, limit)
            while remaining > 0 {
                guard !Task.isCancelled,
                      let data = try file.read(upToCount: Int(min(remaining, 1 << 20))),
                      !data.isEmpty else { return nil }
                hash.update(data: data)
                remaining -= Int64(data.count)
            }
            return hash.finalize()
        }
    }

    var isPhoto: Bool {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heif", "heic", "webp", "tif", "tiff", "bmp", "avif": return true
        default: return false
        }
    }
}

/// An orientation-corrected luminance gradient and a small RGB grid. Checking
/// both prevents unrelated flat-colour images from matching on gradient alone.
private struct PhotoSignature {
    let hash: UInt64
    let ratio: Double
    let pixels: [UInt8]

    init?(_ data: Data) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              min(image.width, image.height) >= 8,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 9, height: 8, bitsPerComponent: 8,
                                      bytesPerRow: 9 * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let buffer = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
        let rgb = Array(UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt8.self), count: 9 * 8 * 4))
        func luminance(at offset: Int) -> Int {
            3 * Int(rgb[offset]) + 6 * Int(rgb[offset + 1]) + Int(rgb[offset + 2])
        }
        var bits: UInt64 = 0
        for row in 0..<8 {
            for column in 0..<8 {
                let offset = (row * 9 + column) * 4
                bits = (bits << 1) | (luminance(at: offset) > luminance(at: offset + 4) ? 1 : 0)
            }
        }
        hash = bits
        ratio = Double(image.width) / Double(image.height)
        pixels = rgb
    }

    func isClose(to other: PhotoSignature) -> Bool {
        guard abs(ratio / other.ratio - 1) < 0.08 else { return false }
        let tolerance = pixels.count * 21 * 21
        var error = 0
        for index in pixels.indices {
            let delta = Int(pixels[index]) - Int(other.pixels[index])
            error += delta * delta
            if error > tolerance { return false }
        }
        return true
    }
}

/// BK-tree lookup of hashes within a six-bit Hamming distance. Compare each
/// match directly to its keeper so chains of slight edits cannot drift apart.
private struct PhotoIndex {
    private struct Node {
        var representatives: [Int]
        var children = [Int: Int]()
    }
    private var nodes = [Node]()
    private var signatures = [PhotoSignature]()
    private(set) var groups = [[LocalFile]]()

    mutating func insert(_ file: LocalFile, _ signature: PhotoSignature) {
        var queue = nodes.isEmpty ? [] : [0]
        while let index = queue.popLast() {
            let node = nodes[index]
            let distance = (signatures[node.representatives[0]].hash ^ signature.hash).nonzeroBitCount
            if distance <= 6 {
                for group in node.representatives where signatures[group].isClose(to: signature) {
                    groups[group].append(file)
                    return
                }
            }
            for (edge, child) in node.children where abs(edge - distance) <= 6 { queue.append(child) }
        }
        let group = groups.count
        groups.append([file])
        signatures.append(signature)
        if !nodes.isEmpty {
            var index = 0
            while true {
                let existing = signatures[nodes[index].representatives[0]]
                let distance = (existing.hash ^ signature.hash).nonzeroBitCount
                if distance == 0 {
                    nodes[index].representatives.append(group)
                    return
                }
                guard let next = nodes[index].children[distance] else {
                    nodes[index].children[distance] = nodes.count
                    break
                }
                index = next
            }
        }
        nodes.append(Node(representatives: [group]))
    }
}

public enum ClutterScanner {
    public static func scan(
        roots: [URL], kinds: Set<Kind>, largeBytes: Int64 = 100_000_000, oldDays: Int = 180,
        excluding: [URL] = [], progress: @escaping @Sendable (String) -> Void = { _ in }
    ) async -> ScanReport {
        let session = ClutterSession(kinds: kinds, largeBytes: largeBytes, oldDays: oldDays,
                                     excluding: excluding, progress: progress)
        return session.run(roots: roots)
    }
}

private final class ClutterSession {
    let kinds: Set<Kind>
    let largeBytes: Int64
    let oldDays: Int
    let cutoff: Date
    let excluded: [String]
    let progress: @Sendable (String) -> Void

    private var report = ScanReport()
    private var files = [LocalFile]()
    private var sizes = [URL: Int64]()
    private var grouped = Set<URL>()
    private var linked = Set<String>()
    private var inaccessible = 0
    private var unreadableImages = 0
    private var skippedCloud = 0
    private var protectedLocations = 0

    init(kinds: Set<Kind>, largeBytes: Int64, oldDays: Int, excluding: [URL],
         progress: @escaping @Sendable (String) -> Void) {
        self.kinds = kinds
        self.largeBytes = max(0, largeBytes)
        self.oldDays = max(0, oldDays)
        cutoff = Date(timeIntervalSinceNow: -Double(max(0, oldDays)) * 86400)
        excluded = excluding.filter(\.isFileURL).map(Self.canonicalPath)
        self.progress = progress
    }

    /// This method is synchronous by design. Thread-local I/O policies must be
    /// restored before any suspension point, including early cancellation.
    func run(roots: [URL]) -> ScanReport {
        let materialization = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let accessTime = IOPOL_TYPE_VFS_ATIME_UPDATES
        let thread = IOPOL_SCOPE_THREAD
        let previousCloud = getiopolicy_np(materialization, thread)
        let previousAccess = getiopolicy_np(accessTime, thread)
        let protectCloud = previousCloud >= 0 && setiopolicy_np(materialization, thread, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0
        let preserveAccess = previousAccess >= 0 && setiopolicy_np(accessTime, thread, IOPOL_ATIME_UPDATES_OFF) == 0
        defer {
            if protectCloud { _ = setiopolicy_np(materialization, thread, previousCloud & IOPOL_MATERIALIZE_DATALESS_FILES_BASIC_MASK) }
            if preserveAccess { _ = setiopolicy_np(accessTime, thread, previousAccess) }
        }

        var scanned = [String]()
        for root in roots.filter(\.isFileURL).sorted(by: { $0.path.count < $1.path.count }) {
            guard !Task.isCancelled else { return ScanReport() }
            var info = stat()
            guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0,
                  (try? root.resourceValues(forKeys: [.isPackageKey]).isPackage) != true else {
                report.warnings.append("未扫描「\(root.lastPathComponent)」，请检查位置和读取权限")
                continue
            }
            let canonical = URL(fileURLWithPath: Self.canonicalPath(root), isDirectory: true)
            guard !isExcluded(canonical.path), !scanned.contains(where: { Self.contains($0, canonical.path) }) else { continue }
            scanned.append(canonical.path)
            progress("正在整理「\(root.lastPathComponent)」")
            enumerate(canonical, device: info.st_dev)
        }

        if kinds.contains(.duplicate) { findDuplicates() }
        if kinds.contains(.similar) { findSimilar() }
        guard !Task.isCancelled else { return ScanReport() }
        classifyRemainder()
        for (url, size) in sizes.sorted(by: { $0.value > $1.value }) {
            report.items.append(Candidate(url: url, kind: .space, bytes: size,
                                          detail: "本地占用估算 · 仅供查看", locked: true))
        }
        if inaccessible > 0 { report.warnings.append("有 \(inaccessible) 个位置无法读取或扫描时发生变化") }
        if unreadableImages > 0 { report.warnings.append("跳过 \(unreadableImages) 张无法解析或超过 128 MiB 的图片") }
        if protectedLocations > 0 { report.warnings.append("已保护 \(protectedLocations) 个开发目录或重要文件，没有加入清理或内容比对") }
        if skippedCloud > 0 { report.warnings.append("已跳过 \(skippedCloud) 个云端文件，可在云盘中查看") }
        return Task.isCancelled ? ScanReport() : report
    }

    // Foundation may return /var/... from resolvingSymlinksInPath() even
    // though DirectoryEnumerator reports the same files as /private/var/....
    private static func canonicalPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func contains(_ folder: String, _ path: String) -> Bool {
        folder == "/" || path == folder || path.hasPrefix(folder + "/")
    }

    private func isExcluded(_ path: String) -> Bool {
        excluded.contains { Self.contains($0, path) }
    }

    private func enumerate(_ root: URL, device: dev_t) {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .isPackageKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { [weak self] _, _ in self?.inaccessible += 1; return !Task.isCancelled }
        ) else { inaccessible += 1; return }
        let cloudOnly = kinds.contains(.cloud) && kinds.isSubset(of: [.cloud, .space])
        let localKinds: Set<Kind> = [.download, .large, .old, .duplicate, .similar]
        let needsFiles = !kinds.isDisjoint(with: localKinds)
        // Always account for project bytes on the space map. Never compare or
        // suggest removing the files inside, even if the root is a subfolder.
        let showUsage = kinds.contains(.space) || kinds.contains(.cloud)
        var protectedLevel: Int?
        if needsFiles && (DeveloperProtection.isProtectedPath(root) || DeveloperProtection.hasProjectAncestor(root)) {
            protectedLocations += 1
            guard showUsage else { return }
            protectedLevel = 0
        }
        let prefix = root.path == "/" ? "/" : root.path + "/"
        for case let url as URL in enumerator {
            if Task.isCancelled { return }
            autoreleasepool {
                let path = url.path
                let depth = enumerator.level
                if let level = protectedLevel, depth <= level { protectedLevel = nil }
                var info = stat()
                guard lstat(path, &info) == 0 else { inaccessible += 1; return }
                let type = info.st_mode & S_IFMT
                if isExcluded(path) || type == S_IFLNK || info.st_dev != device {
                    if type == S_IFDIR { enumerator.skipDescendants() }
                    return
                }
                let values = try? url.resourceValues(forKeys: keys)
                let dataless = info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) != 0
                if type == S_IFDIR {
                    if values?.isPackage == true || dataless { enumerator.skipDescendants(); return }
                    if needsFiles && protectedLevel == nil &&
                        (DeveloperProtection.protectedName(url.lastPathComponent.lowercased())
                         || DeveloperProtection.isProjectDirectory(url)) {
                        protectedLocations += 1
                        if showUsage { protectedLevel = depth }
                        else { enumerator.skipDescendants() }
                    }
                    return
                }
                guard type == S_IFREG else { return }
                report.visited += 1
                if report.visited.isMultiple(of: 1000) { progress("已检查 \(report.visited) 个文件") }

                if info.st_nlink > 1, !linked.insert("\(info.st_dev):\(info.st_ino)").inserted { return }
                if kinds.contains(.space), !dataless, path.hasPrefix(prefix),
                   let first = path.dropFirst(prefix.count).split(separator: "/", maxSplits: 1).first {
                    let child = root.appendingPathComponent(String(first), isDirectory: enumerator.level > 1)
                    sizes[child, default: 0] += info.st_blocks * 512
                }
                guard needsFiles || kinds.contains(.cloud) else { return }
                let file = LocalFile(url: url, info: info)
                if cloudOnly || dataless || values?.isUbiquitousItem == true
                    || path.contains("/Library/CloudStorage/") || path.contains("/Library/Mobile Documents/") {
                    if kinds.contains(.cloud) {
                        let detail = dataless ? "仅云端 · 未下载" : "同步目录 · 本地占用约 " +
                            ByteCountFormatter.string(fromByteCount: info.st_blocks * 512, countStyle: .file)
                        report.items.append(Candidate(url: url, kind: .cloud, bytes: file.bytes,
                                                      detail: detail, locked: true, modified: file.modified))
                    } else { skippedCloud += 1 }
                    return
                }
                guard needsFiles, info.st_nlink == 1, !["part", "crdownload", "download"].contains(url.pathExtension.lowercased()) else { return }
                guard protectedLevel == nil else { return }
                guard !DeveloperProtection.isProtectedPath(url) else { protectedLocations += 1; return }
                if kinds.contains(.duplicate) || kinds.contains(.download)
                    || (kinds.contains(.similar) && file.isPhoto) || kindForSingle(file) != nil {
                    files.append(file)
                }
            }
        }
    }

    private func findDuplicates() {
        guard !Task.isCancelled else { return }
        progress("正在比对相同大小的文件")
        let bySize = Dictionary(grouping: files.filter { $0.bytes > 0 }, by: \.bytes)
        var checked = 0
        for (bytes, batch) in bySize where batch.count > 1 {
            guard !Task.isCancelled else { return }
            // A cheap prefix pass avoids reading multi-GB files that differ immediately.
            var candidates = batch
            if bytes > 1 << 20 {
                var prefixes = [SHA256.Digest: [LocalFile]]()
                for file in batch {
                    guard !Task.isCancelled else { return }
                    if let digest = file.digest(limit: 65_536) {
                        prefixes[digest, default: []].append(file)
                    } else { inaccessible += 1 }
                }
                candidates = prefixes.values.filter { $0.count > 1 }.flatMap { $0 }
            }
            var exact = [SHA256.Digest: [LocalFile]]()
            for file in candidates {
                guard !Task.isCancelled else { return }
                checked += 1
                if checked.isMultiple(of: 100) || bytes >= 100_000_000 { progress("已比对 \(checked) 个候选文件") }
                if let digest = file.digest() {
                    exact[digest, default: []].append(file)
                } else { inaccessible += 1 }
            }
            for group in exact.values where group.count > 1 {
                addGroup(group.sorted { lhs, rhs in
                    if lhs.modified != rhs.modified { return lhs.modified < rhs.modified }
                    if lhs.url.lastPathComponent.count != rhs.url.lastPathComponent.count {
                        return lhs.url.lastPathComponent.count < rhs.url.lastPathComponent.count
                    }
                    return lhs.url.path < rhs.url.path
                }, kind: .duplicate)
            }
        }
    }

    private func findSimilar() {
        guard !Task.isCancelled else { return }
        let photos = files.filter { !grouped.contains($0.url) && $0.isPhoto }
            .sorted { $0.bytes == $1.bytes ? $0.url.path < $1.url.path : $0.bytes > $1.bytes }
        var index = PhotoIndex()
        for (position, photo) in photos.enumerated() {
            guard !Task.isCancelled else { return }
            if position.isMultiple(of: 25) { progress("正在比对图片 \(position + 1) / \(photos.count)") }
            let signature: PhotoSignature? = autoreleasepool {
                guard photo.bytes > 0, photo.bytes <= 128 << 20 else { return nil }
                return photo.read { file in
                    guard let data = try file.read(upToCount: Int(photo.bytes)), data.count == photo.bytes else { return nil }
                    return PhotoSignature(data)
                }
            }
            if let signature { index.insert(photo, signature) }
            else { unreadableImages += 1 }
        }
        for group in index.groups where group.count > 1 { addGroup(group, kind: .similar) }
    }

    private func addGroup(_ candidates: [LocalFile], kind: Kind) {
        // A comparison can take a while. Drop stale groups if the representative
        // changed instead of silently promoting a different keeper.
        guard let first = candidates.first, first.unchanged else { inaccessible += 1; return }
        let group = [first] + candidates.dropFirst().filter(\.unchanged)
        inaccessible += candidates.count - group.count
        guard group.count > 1 else { return }
        let id = "\(kind.rawValue)-\(first.info.st_dev)-\(first.info.st_ino)"
        let title = kind == .duplicate ? "内容相同" : "画面相似，请预览"
        for (position, file) in group.enumerated() {
            if Task.isCancelled { return }
            let keep = position == 0
            grouped.insert(file.url)
            report.items.append(Candidate(url: file.url, kind: kind, bytes: file.bytes,
                                          detail: keep ? "保留原件 · 共 \(group.count) 份" : "\(title) · 保留 \(first.url.lastPathComponent)",
                                          group: id, keeper: keep ? nil : first.url, locked: keep, modified: file.modified))
        }
    }

    private func kindForSingle(_ file: LocalFile) -> Kind? {
        if kinds.contains(.large) && file.bytes >= largeBytes { return .large }
        if kinds.contains(.old) && file.modified < cutoff { return .old }
        if kinds.contains(.download) { return .download }
        return nil
    }

    private func classifyRemainder() {
        guard !kinds.isDisjoint(with: [.large, .old, .download]) else { return }
        for file in files where !grouped.contains(file.url) {
            if Task.isCancelled { return }
            guard let kind = kindForSingle(file) else { continue }
            guard file.unchanged else { inaccessible += 1; continue }
            let detail: String
            if kind == .old {
                detail = "超过 \(oldDays) 天未修改"
            } else if kind == .large {
                detail = "大文件 · \(file.url.deletingLastPathComponent().lastPathComponent)"
            } else {
                switch file.url.pathExtension.lowercased() {
                case "dmg", "pkg", "iso": detail = "安装包与镜像"
                case "zip", "rar", "7z", "tar", "gz": detail = "压缩包"
                case "mp4", "mov", "m4v", "mkv", "webm": detail = "视频"
                default: detail = file.isPhoto ? "图片" : "下载文件"
                }
            }
            report.items.append(Candidate(url: file.url, kind: kind, bytes: file.bytes, detail: detail, modified: file.modified))
        }
    }
}
