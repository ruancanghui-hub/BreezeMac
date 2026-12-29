import Foundation

/// Location AND format must match. A matching suffix outside the corresponding
/// cache hierarchy never makes a library, project or source asset eligible.
struct CacheRule: Sendable {
    enum Format: Sendable {
        case media, cameraRaw, afterEffects, chromium, code, homebrew, gradle, simulator
    }

    let base: String
    let owner: String
    let title: String
    let caption: String
    let kind: TargetedCacheKind
    let format: Format
    let custom: Bool

    init(_ base: String, _ owner: String, _ title: String, _ caption: String, _ kind: TargetedCacheKind,
         _ format: Format, custom: Bool = false) {
        self.base = base
        self.owner = owner
        self.title = title
        self.caption = caption
        self.kind = kind
        self.format = format
        self.custom = custom
    }

    static func catalog(custom: URL?, home: URL) -> [CacheRule] {
        let common = "Library/Application Support/Adobe/Common/Media Cache Files"
        func media(_ folder: String, custom: Bool) -> CacheRule {
            CacheRule(folder, "com.adobe.PremierePro", "Adobe 影音", "音频整合与波形文件", .creative, .media, custom: custom)
        }
        var rules = [
            media(common, custom: false),
            CacheRule("Library/Caches/Adobe/After Effects", "com.adobe.AfterEffects", "After Effects",
                      "已缓存的渲染帧", .creative, .afterEffects),
            CacheRule("Library/Caches/Homebrew/downloads", "org.homebrew", "Homebrew",
                      "已下载的安装包，下次安装可能重新下载", .development, .homebrew),
            CacheRule(".gradle/caches/build-cache-1", "org.gradle", "Gradle",
                      "本地任务构建缓存，后续构建可能较慢", .development, .gradle),
            CacheRule("Library/Developer/CoreSimulator/Caches/dyld", "com.apple.iphonesimulator", "模拟器",
                      "动态链接缓存，不含模拟器设备与应用数据", .development, .simulator)
        ]
        if let custom, permitsCustom(custom, home: home) {
            let base = String(custom.path.dropFirst(home.path.count + 1))
            if base != common { rules.insert(media(base, custom: true), at: 0) }
        }
        for folder in ["Adobe Camera Raw", "Adobe Camera Raw 2", "Adobe/CameraRaw/Cache"] {
            rules.append(CacheRule("Library/Caches/" + folder, "com.adobe.Photoshop", "Camera Raw",
                                   "相机原始文件预览缓存", .creative, .cameraRaw))
        }
        let apps: [(String, String, String, TargetedCacheKind)] = [
            ("Figma", "com.figma.Desktop", "Figma", .creative),
            ("Canva", "com.canva.CanvaDesktop", "Canva", .creative),
            ("CapCut", "com.lemon.lvoverseas", "CapCut", .creative),
            ("JianyingPro", "com.lemon.lvpro", "剪映专业版", .creative),
            ("Code", "com.microsoft.VSCode", "Visual Studio Code", .development),
            ("Cursor", "com.todesktop.230313mzl4w4u92", "Cursor", .development)
        ]
        for (folder, id, title, kind) in apps {
            for root in ["Library/Application Support/" + folder, "Library/Caches/" + id] {
                rules.append(CacheRule(root, id, title, "图形与脚本编译缓存", kind, .chromium))
            }
            if kind == .development {
                rules.append(CacheRule("Library/Application Support/" + folder + "/CachedData", id, title,
                                       "按版本保留的字节码缓存", kind, .code))
            }
        }
        return rules
    }

    static func validPath(_ url: URL, home: URL) -> Bool {
        url.isFileURL && url.host?.isEmpty != false && url.path.hasPrefix(home.path + "/")
            && !url.path.contains("//") && !url.path.utf8.contains(0)
            && !url.path.split(separator: "/").contains { $0 == "." || $0 == ".." }
            && url.path.hasSuffix("/" + url.lastPathComponent)
    }

    static func safeName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.utf8.contains { $0 < 32 || $0 == 47 || $0 == 127 }
    }

    static func permitsCustom(_ folder: URL, home: URL) -> Bool {
        guard validPath(folder, home: home), folder.lastPathComponent == "Media Cache Files",
              !DeveloperProtection.isProtectedPath(folder) else { return false }
        let parts = folder.pathComponents.dropFirst(home.pathComponents.count)
        if parts.joined(separator: "/") == "Library/Application Support/Adobe/Common/Media Cache Files" {
            return true
        }
        guard parts.count <= 12 else { return false }
        for name in parts {
            let key = name.lowercased()
            guard safeName(name), !["library", "applications", "icloud drive", "icloud", "cloudstorage"].contains(key),
                  !["dropbox", "onedrive", "google drive", "googledrive", "icloud"].contains(where: key.hasPrefix),
                  ![".app", ".bundle", ".fcpbundle", ".fcplibrary", ".imovielibrary", ".photoslibrary",
                    ".framework", ".plugin", ".pkg", ".sparsebundle", ".pages", ".key", ".numbers"]
                    .contains(where: key.hasSuffix) else { return false }
        }
        return true
    }

    func running(in apps: Set<String>) -> Bool {
        if SafeCache.isRunning(owner, in: apps) { return true }
        switch format {
        case .media, .afterEffects, .cameraRaw:
            return apps.contains {
                let id = $0.lowercased()
                return ["com.adobe.premiere", "com.adobe.aftereffects", "com.adobe.photoshop", "com.adobe.lightroom",
                        "com.adobe.bridge", "com.adobe.audition", "com.adobe.ame", "com.adobe.mediaencoder",
                        "com.adobe.adobe-media-encoder", "com.adobe.adobe media encoder"].contains(where: id.hasPrefix)
            }
        case .simulator: return SafeCache.isRunning("com.apple.dt.Xcode", in: apps)
        case .gradle: return SafeCache.isRunning("com.google.android.studio", in: apps)
        default: return false
        }
    }

    var directory: Bool { format == .chromium || format == .code || format == .simulator }

    func matches(_ url: URL, isDirectory: Bool, home: URL) -> Bool {
        guard directory == isDirectory, Self.validPath(url, home: home) else { return false }
        let prefix = home.path + "/" + base + "/"
        guard url.path.hasPrefix(prefix) else { return false }
        let parts = url.path.dropFirst(prefix.count).split(separator: "/").map(String.init)
        guard let name = parts.last, parts.allSatisfy(Self.safeName),
              acceptsLeaf(name, depth: parts.count - 1, parent: url.deletingLastPathComponent().lastPathComponent)
        else { return false }
        return parts.dropLast().enumerated().allSatisfy { descend($0.element, depth: $0.offset) }
    }

    private func match(_ text: String, _ expression: String) -> Bool {
        text.range(of: expression, options: .regularExpression) == text.startIndex..<text.endIndex
    }

    private func hex(_ name: String, _ length: Int) -> Bool {
        name.utf8.count == length && name.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }

    func descend(_ name: String, depth: Int) -> Bool {
        switch format {
        case .afterEffects:
            if depth == 0 { return match(name, #"[0-9]{1,3}(?:\.[0-9]+){1,3}"#) }
            if depth == 1 { return name.hasPrefix("Adobe After Effects ") && name.contains("Disk Cache") }
            return depth < 6 && (hex(name, 2) || hex(name, 1))
        case .chromium: return depth == 0 && ["Code Cache", "Cache"].contains(name)
        case .simulator: return depth == 0 && (hex(name, 8) || match(name, #"[0-9]{2}[A-Z][0-9]{1,6}[a-z]?"#))
        default: return false
        }
    }

    func acceptsLeaf(_ name: String, depth: Int, parent: String) -> Bool {
        let lower = name.lowercased()
        switch format {
        case .media: return depth == 0 && (lower.hasSuffix(".cfa") || lower.hasSuffix(".pek"))
        case .cameraRaw: return depth == 0 && match(lower, #"cache[0-9]{6,12}\.dat"#)
        case .afterEffects: return depth >= 2 && lower.hasSuffix(".aecache")
        case .homebrew:
            return depth == 0 && name.utf8.count > 67 && hex(String(name.prefix(64)), 64)
                && name.dropFirst(64).hasPrefix("--")
                && [".tar.gz", ".tgz", ".tar.xz", ".tar.bz2", ".tar.zst", ".dmg", ".pkg", ".zip", ".bottle.json"]
                    .contains(where: lower.hasSuffix)
        case .gradle: return depth == 0 && hex(name, 32)
        case .chromium:
            if depth == 0 { return ["GPUCache", "GrShaderCache", "DawnCache"].contains(name) }
            return depth == 1 && ((parent == "Code Cache" && ["js", "wasm"].contains(name))
                || (parent == "Cache" && name == "Cache_Data"))
        case .code: return depth == 0 && hex(name, 40)
        case .simulator:
            return depth == 1 && match(name, #"com\.apple\.CoreSimulator\.SimRuntime\.(?:iOS|tvOS|watchOS|xrOS)-[0-9]+(?:-[0-9]+){1,2}(?:\.[A-Fa-f0-9-]{36})?"#)
        }
    }

    func acceptsChild(_ name: String, level: Int, folder: Bool, payload: inout Bool) -> Bool {
        guard level != 0 else { return folder }
        guard Self.safeName(name) else { return false }
        switch format {
        case .chromium:
            if folder { return level == 1 && name == "index-dir" }
            if level == 2 { return name == "the-real-index" }
            guard level == 1 else { return false }
            if name == "index" { return true }
            guard match(name, #"(?:data_[0-3]|f_[0-9a-f]{6}|[0-9a-f]{16}_[01s])"#) else { return false }
        case .code:
            guard level == 1, !folder, match(name, #"[0-9a-fA-F]{16,128}\.code"#) else { return false }
        case .simulator:
            guard level == 1, !folder,
                  match(name, #"dyld_sim_shared_cache_(?:arm64e?|x86_64)(?:\.(?:[0-9]{1,3}|map|symbols))?"#)
            else { return false }
            if !name.contains(".") { payload = true }
            return true
        default: return false
        }
        payload = true
        return true
    }
}
