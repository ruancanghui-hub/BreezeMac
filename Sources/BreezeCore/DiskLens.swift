import Foundation
import Darwin

/// Read-only attribution of local file allocation. Only summaries and the
/// largest paths survive the walk; none can become a removal request.
public enum DiskLens {
    public enum Kind: String, CaseIterable, Sendable {
        case development = "开发工具与项目"
        case virtual = "容器与虚拟机"
        case creative = "创作与媒体库"
        case caches = "缓存与日志"
        case applications = "应用程序"
        case support = "应用数据"
        case documents = "文稿与桌面"
        case downloads = "下载"
        case other = "其他本地文件"
    }

    public struct Item: Identifiable, Sendable {
        public var id: String { url.path }
        public let url: URL
        public let bytes: Int64
        public let children: [Item]
    }

    public struct Group: Identifiable, Sendable {
        public var id: Kind { kind }
        public let kind: Kind
        public let bytes: Int64
        public let items: [Item]
        public let largest: [Item]
    }

    public struct Report: Sendable {
        public let groups: [Group]
        public let warnings: [String]
        public let files: Int
        public let date: Date
        public var bytes: Int64 { groups.reduce(0) { $0 + $1.bytes } }
    }

    public static let shared = ["/Applications", "/Library/Developer", "/Library/Application Support",
                                "/Library/Caches", "/Library/Logs", "/Users/Shared"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    }

    public static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            additionalRoots: [URL] = shared, excluding: [URL] = [],
                            progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> Report {
        try Session(excluded: excluding, progress: progress).run(home: home, roots: additionalRoots)
    }
}

private extension DiskLens {
    enum Scope {
        case home, library, support, containers, cache, documents, work, apps

        /// Split the few large mixed folders into independent, non-overlapping
        /// locations. Their descendants inherit the same category.
        func classify(_ name: String) -> (Kind, Scope?) {
            let lower = name.lowercased()
            switch self {
            case .home:
                switch lower {
                case "library": return (.support, .library)
                case "documents": return (.documents, .documents)
                case "applications": return (.applications, .apps)
                case "downloads": return (.downloads, nil)
                case "desktop": return (.documents, nil)
                case "movies", "pictures", "music": return (.creative, nil)
                case "developer", "projects", "work", "code", "src": return (.development, .work)
                case ".gradle", ".pub-cache", ".dartserver", ".npm", ".cargo", ".rustup", ".android",
                     ".cocoapods", ".m2", ".swiftpm", ".nvm", ".vscode", ".cursor", "homebrew",
                     ".fvm", ".codex", "flutter", "androidstudioprojects": return (.development, nil)
                case ".cache": return (.caches, .cache)
                default: break
                }
            case .library:
                switch lower {
                case "caches": return (.caches, .cache)
                case "logs": return (.caches, nil)
                case "application support": return (.support, .support)
                case "containers", "group containers": return (.support, .containers)
                case "developer", "android": return (.development, nil)
                case "virtualmachines", "virtual machines": return (.virtual, nil)
                default: break
                }
            case .documents:
                if ["work", "code", "projects", "developer", "src"].contains(lower) { return (.development, .work) }
            case .apps: return (.applications, nil)
            case .work: return (.development, nil)
            default: break
            }
            if ["docker", "orbstack", "parallels", "utmapp", "vmware", "virtualbox", ".colima", ".lima",
                "virtual machines"].contains(where: { lower.contains($0) }) ||
                [".qcow2", ".vmdk", ".pvm", ".utm"].contains(where: lower.hasSuffix) {
                return (.virtual, nil)
            }
            if ["adobe", "blackmagic", "davinci", "final cut", "capcut", "jianying", "affinity", "figma",
                "lightroom", "autodesk", "blender", "sketch", "premiere"].contains(where: lower.contains) ||
                [".fcpbundle", ".photoslibrary", ".imovielibrary", ".lrcat"].contains(where: lower.hasSuffix) {
                return (.creative, nil)
            }
            if ["xcode", "androidstudio", "jetbrains", "cocoapods", "swiftpm", "homebrew", "com.apple.dt.",
                "flutter", "gradle"].contains(where: lower.contains) {
                return (.development, nil)
            }
            switch self {
            case .home: return (.other, nil)
            case .documents: return (.documents, nil)
            case .cache: return (.caches, nil)
            default: return (.support, nil)
            }
        }
    }

    struct Ranking {
        var items = [Item]()
        var minimum: Int64 { items.count < 24 ? 1 : (items.last?.bytes ?? 0) + 1 }
        mutating func add(_ value: Item) {
            guard value.bytes >= minimum else { return }
            let index = items.firstIndex { $0.bytes < value.bytes } ?? items.endIndex
            items.insert(value, at: index)
            if items.count > 24 { items.removeLast() }
        }
    }

    final class Session {
        let excluded: [String]
        let progress: @Sendable (String) -> Void
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 65_536, alignment: 8)
        var device: dev_t = 0
        var directories = Set<ino_t>()
        var linked = Set<ino_t>()
        var stats = [Kind: Int64]()
        var locations = [Kind: Ranking]()
        var largeFiles = [Kind: Ranking]()
        var skipped = 0, inaccessible = 0, files = 0, duplicates = 0
        var ticks = 0
        var lastUpdate: TimeInterval = 0
        let blockedFlags = UInt32(SF_DATALESS | UF_DATAVAULT | SF_FIRMLINK)
        let flags = O_DIRECTORY | O_NOFOLLOW_ANY | O_RDONLY | O_CLOEXEC | O_NONBLOCK

        init(excluded: [URL], progress: @escaping @Sendable (String) -> Void) {
            self.excluded = excluded.filter(\.isFileURL).flatMap { [$0, $0.standardizedFileURL, $0.resolvingSymlinksInPath()] }
                .map { $0.path.lowercased() }
            self.progress = progress
        }
        deinit { buffer.deallocate() }

        func run(home: URL, roots: [URL]) throws -> Report {
            let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
            let scope = IOPOL_SCOPE_THREAD
            let previous = getiopolicy_np(policy, scope)
            guard previous >= 0, setiopolicy_np(policy, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
                throw CocoaError(.fileReadNoPermission)
            }
            defer { _ = setiopolicy_np(policy, scope, previous & IOPOL_MATERIALIZE_DATALESS_FILES_BASIC_MASK) }

            for (i, url) in ([home] + roots).enumerated() {
                try Task.checkCancellation()
                guard url.isFileURL, url.host?.isEmpty != false, !url.path.utf8.contains(0),
                      !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                      !blocked(url.path) else { skipped += 1; continue }
                let fd = open(url.path, flags)
                guard fd >= 0 else { if errno != ENOENT { inaccessible += 1 }; continue }
                defer { close(fd) }
                var meta = stat(), volume = statfs()
                guard fstat(fd, &meta) == 0, fstatfs(fd, &volume) == 0,
                      volume.f_flags & UInt32(MNT_LOCAL) != 0, meta.st_flags & blockedFlags == 0 else {
                    skipped += 1; continue
                }
                if i == 0 { device = meta.st_dev }
                guard meta.st_dev == device, directories.insert(meta.st_ino).inserted else { skipped += 1; continue }
                let kind: Kind
                let split: Scope?
                if i == 0 { (kind, split) = (.other, .home) }
                else { (kind, split) = Scope.library.classify(url.lastPathComponent) }
                let scope = url.lastPathComponent == "Applications" && i != 0 ? Scope.apps : split
                progress("正在分析 " + url.lastPathComponent)
                let item = try walk(fd, path: url.path, scope: scope, kind: kind, level: 0, depth: 0)
                if scope == nil { record(item, kind) }
            }
            try Task.checkCancellation()
            var warnings = [String]()
            if inaccessible > 0 { warnings.append("\(inaccessible) 项无权读取或已变化，统计可能偏低。") }
            if skipped > 0 { warnings.append("跳过 \(skipped) 项链接、占位文件、排除项或其他卷等。") }
            if duplicates > 0 { warnings.append("已排除 \(duplicates) 个重复硬链接。") }
            var groups: [Group] = stats.map { kind, bytes in
                Group(kind: kind, bytes: bytes, items: locations[kind]?.items ?? [], largest: largeFiles[kind]?.items ?? [])
            }
            groups.sort { $0.bytes == $1.bytes ? $0.kind.rawValue < $1.kind.rawValue : $0.bytes > $1.bytes }
            return Report(groups: groups, warnings: warnings, files: files, date: Date())
        }

        func blocked(_ path: String) -> Bool {
            let key = path.lowercased()
            return excluded.contains { $0 == "/" || key == $0 || key.hasPrefix($0 + "/") }
        }

        func record(_ item: Item, _ kind: Kind) {
            guard item.bytes > 0 else { return }
            stats[kind, default: 0] += item.bytes
            locations[kind, default: Ranking()].add(item)
        }

        /// Only read metadata. Reuse one bulk buffer for the entire scan and
        /// descend through checked descriptors after the parent batch completes.
        func walk(_ fd: Int32, path: String, scope: Scope?, kind: Kind, level: Int, depth: Int) throws -> Item {
            try Task.checkCancellation()
            var dirs = [(String, ino_t)]()
            var children = Ranking()
            var bytes: Int64 = 0
            let needsExclusions = !excluded.isEmpty && excluded.contains { $0.hasPrefix(path.lowercased() + "/") }
            var fields = attrlist()
            fields.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            let common = UInt32(ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_FLAGS | ATTR_CMN_FILEID)
            fields.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_ERROR) | common
            fields.fileattr = UInt32(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
            while true {
                try Task.checkCancellation()
                let count = getattrlistbulk(fd, &fields, buffer.baseAddress!, buffer.count, UInt64(FSOPT_PACK_INVAL_ATTRS))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { if count < 0 { inaccessible += 1 }; break }
                var offset = 0
                // Darwin packs requested fields with 4-byte alignment. The fixed
                // header contains length, returned attributes and per-entry errno.
                for _ in 0..<count {
                    guard offset + 4 <= buffer.count else { inaccessible += 1; break }
                    let start = offset
                    let size = Int(buffer.loadUnaligned(fromByteOffset: start, as: UInt32.self))
                    guard size >= 28, size <= buffer.count - start else { inaccessible += 1; break }
                    offset += size
                    let returned = buffer.loadUnaligned(fromByteOffset: start + 4, as: attribute_set_t.self)
                    guard size >= 52, returned.commonattr & common == common,
                          buffer.loadUnaligned(fromByteOffset: start + 24, as: UInt32.self) == 0 else {
                        inaccessible += 1; continue
                    }
                    let type = buffer.loadUnaligned(fromByteOffset: start + 36, as: UInt32.self)
                    let flags = buffer.loadUnaligned(fromByteOffset: start + 40, as: UInt32.self)
                    guard flags & blockedFlags == 0, type == VREG.rawValue || type == VDIR.rawValue else { skipped += 1; continue }
                    let inode = buffer.loadUnaligned(fromByteOffset: start + 44, as: ino_t.self)
                    let ref = buffer.loadUnaligned(fromByteOffset: start + 28, as: attrreference_t.self)
                    let first = start + 28 + Int(ref.attr_dataoffset)
                    let end = first + Int(ref.attr_length) - 1
                    guard first >= start + 52, first < end, end < offset, buffer[end] == 0,
                          let name = String(bytes: buffer[first..<end], encoding: .utf8),
                          name != ".", name != "..", !name.utf8.contains(47), !name.utf8.contains(0)
                    else { inaccessible += 1; continue }
                    if needsExclusions && blocked(path + "/" + name) { skipped += 1; continue }
                    if type == VDIR.rawValue { dirs.append((name, inode)); continue }
                    guard size >= 64, first >= start + 64, returned.fileattr & fields.fileattr == fields.fileattr else {
                        inaccessible += 1; continue
                    }
                    if buffer.loadUnaligned(fromByteOffset: start + 52, as: UInt32.self) > 1,
                       !linked.insert(inode).inserted { duplicates += 1; continue }
                    files += 1
                    let allocation = buffer.loadUnaligned(fromByteOffset: start + 56, as: Int64.self)
                    guard allocation > 0 else { continue }
                    let owner = scope?.classify(name).0 ?? kind
                    if scope == nil { bytes += allocation }
                    let keepFile = allocation >= 1_000_000 && allocation >= (largeFiles[owner]?.minimum ?? 1)
                    let keepChild = level < 3 && allocation >= children.minimum
                    guard scope != nil || keepFile || keepChild else { continue }
                    let item = Item(url: URL(fileURLWithPath: path + "/" + name, isDirectory: false), bytes: allocation, children: [])
                    if keepFile { largeFiles[owner, default: Ranking()].add(item) }
                    if scope != nil { record(item, owner) }
                    else if keepChild { children.add(item) }
                }
                ticks += Int(count)
                if ticks > 4096 {
                    ticks = 0
                    let now = Date.timeIntervalSinceReferenceDate
                    if now - lastUpdate > 0.22 {
                        lastUpdate = now
                        progress("已核对 \(files) 个文件 · " + (path as NSString).lastPathComponent)
                    }
                }
            }
            for (name, inode) in dirs {
                try Task.checkCancellation()
                guard depth < 96 else { skipped += 1; continue }
                let child = openat(fd, name, self.flags)
                guard child >= 0 else { inaccessible += 1; continue }
                defer { close(child) }
                var meta = stat()
                guard fstat(child, &meta) == 0, meta.st_dev == device, meta.st_ino == inode,
                      meta.st_flags & blockedFlags == 0, directories.insert(inode).inserted else {
                    skipped += 1; continue
                }
                let (owner, split) = scope?.classify(name) ?? (kind, nil)
                let item = try walk(child, path: path + "/" + name, scope: split, kind: owner,
                                    level: scope == nil ? level + 1 : 0, depth: depth + 1)
                if scope != nil {
                    if split == nil { record(item, owner) }
                } else {
                    bytes += item.bytes
                    if level < 3 { children.add(item) }
                }
            }
            return Item(url: URL(fileURLWithPath: path, isDirectory: true), bytes: bytes, children: children.items)
        }
    }
}
