import Foundation
import Darwin

/// Shared by the ordinary scanners and their final move gate. The narrow,
/// separately reviewed Flutter workflow has its own allow-list and revalidation.
public enum DeveloperProtection {
    private static let markers: Set<String> = [
        ".git", ".hg", ".svn", ".bzr", "pubspec.yaml", "package.swift", "package.json",
        "cargo.toml", "go.mod", "podfile", "project.pbxproj", "pyproject.toml", "setup.py",
        "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "pom.xml",
        "cmakelists.txt", "gemfile", "composer.json", "project.godot", "gradlew", "mix.exs"
    ]
    private static let protectedNames: Set<String> = [
        ".ssh", ".aws", ".idea", ".vscode", ".gnupg", ".kube", ".npmrc", ".netrc", ".env", ".gitmodules",
        ".gitignore", ".gitconfig", ".gitattributes", ".git-credentials", ".docker", ".swiftpm",
        ".dart_tool", ".build", ".gradle", ".pub-cache", ".pnpm-store", "node_modules", "pods",
        "sourcepackages", "checkouts", "workspace-state.json", "localhistory", "modulecache.noindex",
        "index.lock", "pubspec.lock", "podfile.lock", "package.resolved", "package-lock.json",
        "pnpm-lock.yaml", "yarn.lock", "cargo.lock", "go.sum", "gradle.properties", "local.properties",
        "id_rsa", "id_ed25519", "id_ecdsa", "credentials.json", "auth.json", "key.properties",
        "login data", "cookies", "cookies-journal", "bookmarks", "bookmarks.bak", "web data",
        "last session", "last tabs", "current session", "current tabs",
        "coresimulator", "mobileprovision", "provisioning profiles"
    ]
    private static let protectedExtensions: Set<String> = [
        "xcarchive", "dsym", "xcresult", "xcworkspace", "xcodeproj", "xcconfig", "xcassets", "entitlements",
        "ipa", "apk", "aab", "keystore", "jks", "p12", "p8", "pfx", "pem", "key", "cer", "csr",
        "mobileprovision", "provisionprofile", "keychain", "keychain-db", "gpg", "kdbx",
        "photoslibrary", "photolibrary", "sparsebundle", "sparseimage", "qcow2", "vmdk", "vdi", "raw",
        "sqlite", "sqlite3", "db", "db3", "sql", "realm", "mdb", "rdb", "localstorage", "storedata",
        "swift", "dart", "kt", "kts", "java", "groovy", "m", "mm", "h", "hpp", "c", "cc", "cpp",
        "go", "rs", "cs", "csproj", "sln", "py", "rb", "php", "pl", "lua", "sh", "bash", "zsh",
        "js", "jsx", "ts", "tsx", "vue", "svelte", "metal", "proto", "gradle", "pbxproj", "podspec",
        "safetensors", "gguf", "mlmodel", "mlpackage", "ckpt"
    ]
    private static let readOnlyCaches: Set<String> = [
        "org.swift.swiftpm", "cocoapods", "swiftpm", "yarn", "pnpm", "npm", "node-gyp",
        "jetbrains", "cloudkit", "com.apple.bird", "com.apple.clouddocs",
        "com.apple.mail", "com.apple.mobilesms", "com.apple.messages", "com.apple.photos",
        "com.tencent.xinwechat", "com.tencent.qq"
    ]

    static func projectMarker(_ name: String) -> Bool {
        markers.contains(name) || name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace")
            || name.hasSuffix(".sln") || name.hasSuffix(".csproj")
    }

    static func protectedName(_ name: String) -> Bool {
        guard !protectedNames.contains(name), !markers.contains(name), !name.hasPrefix(".env."),
              !name.hasSuffix("-wal"), !name.hasSuffix("-shm"), !name.hasSuffix("-journal") else { return true }
        guard let dot = name.lastIndex(of: ".") else { return false }
        return protectedExtensions.contains(String(name[name.index(after: dot)...]))
    }

    static func readOnlyCache(_ name: String) -> Bool {
        let key = name.lowercased()
        return readOnlyCaches.contains(key) || key.hasSuffix(".bundlemigration")
    }

    private static func key(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Lexical check only. At execution time we also inspect ancestors and descendants.
    public static func isProtectedPath(_ url: URL, workspaces: [URL] = []) -> Bool {
        guard url.isFileURL else { return true }
        let path = key(url)
        if workspaces.contains(where: {
            let root = key($0)
            return root == "/" || path == root || path.hasPrefix(root + "/") || root.hasPrefix(path + "/")
        }) { return true }
        if path.split(separator: "/").contains(where: { protectedName(String($0)) }) { return true }
        let padded = path + "/"
        if ["/library/developer/xcode/archives/", "/library/cloudstorage/",
            "/library/mobile documents/", "/library/application support/mobilesync/backup/",
            "/library/keychains/", "/library/mail/", "/.npm/_cacache/", "/library/pnpm/store/",
            "/library/android/sdk/", "/.android/avd/", "/.ollama/models/"].contains(where: padded.contains) {
            return true
        }
        if let range = padded.range(of: "/library/caches/"),
           let component = padded[range.upperBound...].split(separator: "/").first,
           readOnlyCache(String(component)) { return true }
        return false
    }

    /// Project membership includes ordinary folders above a selected subfolder.
    /// A .git *file* denotes a worktree and is handled identically to a directory.
    static func isProjectDirectory(_ folder: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return true }
        return names.contains { projectMarker($0.lowercased()) }
            || (names.contains("HEAD") && names.contains("objects") && names.contains("refs"))
    }

    static func hasProjectAncestor(_ folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        var current = folder.standardizedFileURL
        let stop = home.standardizedFileURL.path
        while current.path != "/", current.path != stop, !current.path.isEmpty {
            if Task.isCancelled || isProjectDirectory(current) { return true }
            let next = current.deletingLastPathComponent()
            if next.path == current.path { break }
            current = next
        }
        return false
    }

    /// A single matching descriptor suffices to skip a log. No log contents,
    /// arguments, or process environment are read.
    static func logIsClosed(_ url: URL) -> Bool {
        var pid: pid_t = 0
        return proc_listpidspath(UInt32(PROC_UID_ONLY), geteuid(), url.path,
                                 UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY),
                                 &pid, Int32(MemoryLayout<pid_t>.size)) == 0
    }

    /// The same narrow shapes are used for listing and for the live move. In
    /// particular a caller cannot recast an entire DerivedData project as a cache.
    static func isBuildSegment(_ url: URL) -> Bool {
        guard let base = url.path.range(of: "/Library/Developer/Xcode/DerivedData/") else { return false }
        let parts = url.path[base.upperBound...].split(separator: "/")
        guard let project = parts.first, !project.hasSuffix(".noindex"), !project.hasPrefix(".") else { return false }
        return (parts.count == 2 && ["Build", "Index.noindex", "Logs"].contains(parts[1]))
            || (parts.count == 3 && parts[1] == "Build" && parts[2] == "Intermediates.noindex")
    }

    public static func allowsMove(_ item: Candidate, home: URL, workspaces: [URL] = []) -> Bool {
        reviewed(item, home: home, workspaces: workspaces) != nil
    }

    /// App inventory can attach the same metadata stamp used by CleanupScanner
    /// without a second traversal. The move always repeats the actual checks.
    public static func reviewed(_ item: Candidate, home: URL, workspaces: [URL] = []) -> Candidate? {
        let url = item.url
        guard !Task.isCancelled, !item.locked, !isProtectedPath(url, workspaces: workspaces),
              !hasProjectAncestor(url.deletingLastPathComponent(), home: home),
              let identity = item.identity, FileIdentity(url: url) == identity else { return nil }
        if let keeper = item.keeper {
            guard !isProtectedPath(keeper, workspaces: workspaces),
                  !hasProjectAncestor(keeper.deletingLastPathComponent(), home: home) else { return nil }
        }
        guard ![.space, .trash, .cloud, .ai].contains(item.kind) else { return nil }
        // A validated application bundle contains its own code, frameworks and
        // links. Its related documents and caches pass the full checks below.
        if item.kind == .application { return item }
        let path = key(url)
        if path.contains("/library/developer/xcode/deriveddata/") {
            guard item.kind == .developer, item.ownerBundleID == "com.apple.dt.Xcode",
                  isBuildSegment(url), item.isInactiveBuildCache(), (try? WorkspaceActivity.checkCompilers()) != nil else { return nil }
        } else if item.kind == .developer && !path.contains("/library/caches/") {
            return nil
        }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0 else { return nil }
        let logs = path.contains("/library/logs/")
        if info.st_mode & S_IFMT == S_IFREG {
            guard info.st_nlink == 1 else { return nil }
            if item.kind == .log || logs {
                guard logIsOld(info), logIsClosed(url) else { return nil }
            } else if url.pathExtension.lowercased() == "log" && !logIsClosed(url) { return nil }
            return item
        }
        guard item.kind != .log, info.st_mode & S_IFMT == S_IFDIR,
              let result = inventory(url, device: info.st_dev, readOnly: false, checkingLogFiles: logs),
              !result.mustKeep, item.inventoryStamp.map({ $0 == result.stamp }) ?? true,
              FileIdentity(url: url) == identity else { return nil }
        if isBuildSegment(url) && Date().timeIntervalSince(result.modified) < 30 * 86_400 { return nil }
        var checked = item
        checked.inventoryStamp = result.stamp
        return checked
    }

    static func logIsOld(_ info: stat) -> Bool {
        Date().timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) >= 14 * 86_400
    }

    struct Inventory {
        let bytes: Int64
        let modified: Date
        let mustKeep: Bool
        let stamp: Int
    }

    /// Shared physical walk for listing and moving. The stamp is deliberately
    /// in-memory only; it detects changes to deep descendants without opening
    /// their contents. Errors leave the entire unit in place.
    static func inventory(_ url: URL, device: dev_t, readOnly: Bool, checkingLogFiles: Bool = false,
                          accepting: ((String, Int, stat) -> Bool)? = nil,
                          visit: () -> Void = {}) -> Inventory? {
        guard let path = strdup(url.path) else { return nil }
        defer { free(path) }
        let paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let tree = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(tree) }
        var bytes: Int64 = 0
        var latest = 0
        var linked = [ino_t: Int]()
        var mustKeep = readOnly
        var signature = Hasher()
        while !Task.isCancelled {
            errno = 0
            guard let entry = fts_read(tree) else {
                guard errno == 0 else { return nil }
                return Inventory(bytes: bytes, modified: Date(timeIntervalSince1970: TimeInterval(latest)),
                                 mustKeep: mustKeep, stamp: signature.finalize())
            }
            let item = entry.pointee
            switch Int32(item.fts_info) {
            case FTS_D, FTS_F:
                let info = item.fts_statp.pointee
                guard info.st_dev == device, info.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0 else { return nil }
                visit()
                latest = max(latest, info.st_mtimespec.tv_sec)
                if !readOnly {
                    let start = Int(item.fts_pathlen) - Int(item.fts_namelen)
                    guard start >= 0, let original = String(validatingUTF8: item.fts_path.advanced(by: start)) else { return nil }
                    let name = original.lowercased()
                    if protectedName(name) || (item.fts_level > 0 && item.fts_info == FTS_D && name.hasSuffix(".app")) {
                        return nil
                    }
                    if accepting?(original, Int(item.fts_level), info) == false { return nil }
                    if checkingLogFiles && item.fts_info == FTS_F {
                        guard logIsOld(info), logIsClosed(URL(fileURLWithPath: String(cString: item.fts_path))) else { return nil }
                    }
                    signature.combine(original)
                    signature.combine(item.fts_level)
                    signature.combine(info.st_ino)
                    signature.combine(info.st_size)
                    signature.combine(info.st_ctimespec.tv_sec)
                    signature.combine(info.st_ctimespec.tv_nsec)
                    signature.combine(info.st_mtimespec.tv_sec)
                    signature.combine(info.st_mtimespec.tv_nsec)
                }
                if item.fts_info == FTS_D { continue }
                if info.st_nlink > 1 {
                    mustKeep = true
                    linked[info.st_ino, default: 0] += 1
                    guard linked[info.st_ino] == Int(info.st_nlink) else { continue }
                }
                bytes += Int64(info.st_blocks) * 512
            case FTS_DP:
                continue
            case FTS_SL, FTS_SLNONE:
                mustKeep = true
            default:
                return nil
            }
        }
        return nil
    }
}
