import Darwin
import Foundation

/// Recognition is deliberately separate from age, activity and whole-tree validation.
/// Re-run the same recognizers on the live project when reviewing a scanned target.
enum BuildCacheDiscovery {
    static func discover(locations: BuildCacheLocations, excluded: [URL],
                         progress: @Sendable (String) -> Void, warning: (String) -> Void,
                         found: (BuildCacheTarget) -> Void) throws {
        let reader = try Reader(excluded: excluded)
        if let root = locations.workspace {
            progress("正在核对 Flutter 项目…")
            if DeveloperWorkspace.accepts(root: root, excluding: excluded), reader.directory(root) {
                try reader.walk(root, depth: 0, progress: progress, warning: warning, found: found)
            } else {
                warning("工作区不可访问、已排除或不在主目录所在磁盘，已跳过 Flutter 项目。")
            }
        }
        progress("正在核对 Xcode 与 Dart 缓存…")
        for item in try reader.shared(locations, warning: warning) { found(item) }
    }

    static func targets(for project: URL) throws -> Set<BuildCacheTarget> {
        try Reader(excluded: []).flutter(project)
    }

    static func sharedTargets(locations: BuildCacheLocations) throws -> Set<BuildCacheTarget> {
        try Reader(excluded: []).shared(locations, warning: { _ in })
    }

    private static let skip: Set<String> = [
        "build", "node_modules", "pods", "library", "venv", "vendor", "output", "dist",
        "third_party", "sourcepackages", "deriveddata", "archives", "target", "carthage"
    ]
    private static let bundles = [".app", ".framework", ".xcarchive", ".bundle", ".xcodeproj",
                                  ".xcworkspace", ".photoslibrary", ".dsym", ".sparsebundle", ".backupbundle"]
    private static func skipped(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix(".") || skip.contains(lower) || bundles.contains(where: lower.hasSuffix)
            || ["backup", "备份", ".bak", ".old-"].contains(where: lower.contains)
    }

    private static let debugFiles = DeveloperWorkspace.debugEntries.subtracting(["App.framework/App"]).union([
        "debug_android_application.stamp", "build_hooks.d", "build_hooks.stamp", "build_hooks_result.json",
        "link_hooks.d", "link_hooks.stamp", "link_hooks_result.json", "recorded_uses.json"
    ])

    private struct Reader {
        let device: dev_t
        let exclusions: Set<String>

        init(excluded: [URL]) throws {
            guard let home = FileIdentity(url: FileManager.default.homeDirectoryForCurrentUser) else {
                throw WorkspaceIssue.incomplete
            }
            device = home.device
            exclusions = Set(excluded.flatMap { [$0, $0.standardizedFileURL, $0.resolvingSymlinksInPath()] }
                .map { $0.path.precomposedStringWithCanonicalMapping.lowercased() })
        }

        func blocked(_ url: URL, asUnit: Bool = false) -> Bool {
            guard !exclusions.isEmpty else { return false }
            let path = url.path.precomposedStringWithCanonicalMapping.lowercased()
            return exclusions.contains { $0 == "/" || path == $0 || path.hasPrefix($0 + "/")
                || (asUnit && $0.hasPrefix(path + "/")) }
        }

        /// O_NOFOLLOW_ANY also rejects a link in a multi-component relative anchor.
        func handle(_ url: URL, directory: Bool) -> Int32? {
            guard url.isFileURL, url.host?.isEmpty != false, !url.path.utf8.contains(0),
                  !url.pathComponents.contains(".."), !blocked(url) else { return nil }
            let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY | (directory ? O_DIRECTORY : 0))
            guard fd >= 0 else { return nil }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_dev == device, st.st_uid == geteuid(),
                  st.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0,
                  directory || (st.st_mode & S_IFMT == S_IFREG && st.st_nlink == 1) else {
                close(fd)
                return nil
            }
            return fd
        }

        func directory(_ url: URL) -> Bool {
            guard let fd = handle(url, directory: true) else { return false }
            close(fd)
            return true
        }

        func file(_ url: URL) -> Bool {
            guard let fd = handle(url, directory: false) else { return false }
            close(fd)
            return true
        }

        func prefix(_ url: URL, limit: Int) throws -> Data? {
            guard let fd = handle(url, directory: false) else { return nil }
            let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? source.close() }
            return try source.read(upToCount: limit)
        }

        func children(_ url: URL, directoriesOnly: Bool = false) throws -> [String] {
            guard let fd = handle(url, directory: true) else { return [] }
            guard let stream = fdopendir(fd) else { close(fd); throw WorkspaceIssue.incomplete }
            defer { closedir(stream) }
            var result: [String] = []
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { throw WorkspaceIssue.incomplete }
                    return result
                }
                if directoriesOnly && entry.pointee.d_type != DT_DIR && entry.pointee.d_type != DT_UNKNOWN { continue }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    String(validatingUTF8: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
                }
                guard let name else { throw WorkspaceIssue.incomplete }
                if name != "." && name != ".." { result.append(name) }
            }
        }

        func walk(_ url: URL, depth: Int, progress: @Sendable (String) -> Void,
                  warning: (String) -> Void, found: (BuildCacheTarget) -> Void) throws {
            try Task.checkCancellation()
            guard !BuildCacheDiscovery.skipped(url.lastPathComponent), !blocked(url) else { return }
            if file(url.appendingPathComponent("pubspec.yaml", isDirectory: false)) {
                progress("正在核对 " + url.lastPathComponent)
                do {
                    for target in try flutter(url) { found(target) }
                } catch is CancellationError { throw CancellationError() }
                catch { warning("\(url.lastPathComponent) · \(error.localizedDescription)") }
            }
            guard depth < 8 else { return }
            do {
                for name in try children(url, directoriesOnly: true) where !BuildCacheDiscovery.skipped(name) {
                    try walk(url.appendingPathComponent(name, isDirectory: true), depth: depth + 1,
                             progress: progress, warning: warning, found: found)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { warning("无法完整读取 \(url.lastPathComponent)，已跳过。") }
        }

        func flutter(_ project: URL) throws -> Set<BuildCacheTarget> {
            try Task.checkCancellation()
            guard directory(project), !BuildCacheDiscovery.skipped(project.lastPathComponent),
                  file(project.appendingPathComponent("lib/main.dart", isDirectory: false)),
                  let data = try prefix(project.appendingPathComponent("pubspec.yaml", isDirectory: false), limit: 1_048_576),
                  let manifest = String(data: data, encoding: .utf8),
                  manifest.range(of: #"(?m)^[ \t]+sdk:[ \t]*flutter[ \t]*(?:#.*)?$"#, options: .regularExpression) != nil,
                  let git = try GitState.read(project) else { return [] }
            var result = Set<BuildCacheTarget>()
            func add(_ url: URL, _ kind: BuildCacheKind) {
                guard !blocked(url, asUnit: true) else { return }
                result.insert(BuildCacheTarget(url: url, kind: kind, project: project))
            }
            for name in ["build", ".dart_tool/flutter_build"] {
                let root = project.appendingPathComponent(name, isDirectory: true)
                guard directory(root), try git.ignoresBuildRoot(name, in: project) else { continue }
                if name == "build" {
                    try builds(root, add: add)
                } else {
                    for folder in try children(root, directoriesOnly: true) where Self.token(folder) {
                        let group = root.appendingPathComponent(folder, isDirectory: true)
                        if !blocked(group, asUnit: true), try debugGroup(group) { add(group, .flutterDebug) }
                    }
                }
            }
            guard try GitState.read(project) == git else { throw WorkspaceIssue.changed }
            return result
        }

        static func token(_ s: String) -> Bool {
            s.utf8.count == 32 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }

        func kernel(_ url: URL) throws -> Bool {
            try prefix(url, limit: 4) == Data([0x90, 0xab, 0xcd, 0xef])
        }

        func debugGroup(_ group: URL) throws -> Bool {
            let names = Set(try children(group))
            guard names.isSubset(of: BuildCacheDiscovery.debugFiles),
                  names.isSuperset(of: [".filecache", "outputs.json", "kernel_snapshot_program.d", "app.dill"]),
                  !names.isDisjoint(with: ["debug_unpack_ios.stamp", "debug_android_application.stamp"]),
                  try kernel(group.appendingPathComponent("app.dill", isDirectory: false)) else { return false }
            for name in names where name != "App.framework" {
                guard file(group.appendingPathComponent(name, isDirectory: false)) else { return false }
            }
            if names.contains("App.framework") {
                let framework = group.appendingPathComponent("App.framework", isDirectory: true)
                guard try children(framework) == ["App"], file(framework.appendingPathComponent("App", isDirectory: false))
                    else { return false }
            }
            return true
        }

        func builds(_ root: URL, add: (URL, BuildCacheKind) -> Void) throws {
            let suffix = ".cache.dill.track.dill"
            for dir in [root, root.appendingPathComponent("test_cache/build", isDirectory: true)] {
                for name in try children(dir) where name.hasSuffix(suffix) && Self.token(String(name.dropLast(suffix.count))) {
                    let url = dir.appendingPathComponent(name, isDirectory: false)
                    if try kernel(url) { add(url, .flutterKernel) }
                }
            }
            let ios = root.appendingPathComponent("ios", isDirectory: true)
            let anchors = [
                "App.framework": ["App", "flutter_assets/kernel_blob.bin"],
                "Runner.app": ["Runner", "Frameworks/App.framework/flutter_assets/kernel_blob.bin"],
                "Flutter.framework": ["Flutter", "Info.plist", "Headers/Flutter.h"]
            ]
            for name in try children(ios, directoriesOnly: true) {
                guard name.range(of: #"\ADebug(?:-[a-zA-Z0-9_]+)*-iphone(?:simulator|os)\z"#, options: .regularExpression) != nil else { continue }
                let config = ios.appendingPathComponent(name, isDirectory: true)
                guard directory(config), file(config.appendingPathComponent(".last_build_id", isDirectory: false)) else { continue }
                for (product, files) in anchors {
                    let bundle = config.appendingPathComponent(product, isDirectory: true)
                    guard !blocked(bundle, asUnit: true), directory(bundle),
                          files.allSatisfy({ file(bundle.appendingPathComponent($0, isDirectory: false)) }) else { continue }
                    add(bundle, .flutterIOS)
                }
            }
        }

        func shared(_ locations: BuildCacheLocations, warning: (String) -> Void) throws -> Set<BuildCacheTarget> {
            try Task.checkCancellation()
            var result = Set<BuildCacheTarget>()
            let dart = locations.dart
            if dart.lastPathComponent == ".analysis-driver", !blocked(dart, asUnit: true), directory(dart) {
                result.insert(BuildCacheTarget(url: dart, kind: .dart, project: nil))
            }
            let derived = locations.derived
            guard derived.lastPathComponent == "DerivedData", directory(derived) else { return result }
            for name in try children(derived, directoriesOnly: true) {
                let dir = derived.appendingPathComponent(name, isDirectory: true)
                guard directory(dir) else { continue }
                do {
                    if ["ModuleCache.noindex", "SDKExplicitPrecompiledModules"].contains(name) {
                        if !blocked(dir, asUnit: true), try containsModule(dir, depth: 4) {
                            result.insert(BuildCacheTarget(url: dir, kind: .modules, project: nil))
                        }
                    } else if name.range(of: #"\A.+-[a-z]{28}\z"#, options: .regularExpression) != nil {
                        try xcodeProject(dir, result: &result)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { warning("无法核实 Xcode 缓存 \(name)，已保留。") }
            }
            return result
        }

        func containsModule(_ url: URL, depth: Int) throws -> Bool {
            for name in try children(url) {
                if name.hasSuffix(".pcm") || (depth == 0 && name.hasSuffix(".swiftmodule")) {
                    if file(url.appendingPathComponent(name, isDirectory: false)) { return true }
                }
            }
            if depth > 0 {
                for name in try children(url, directoriesOnly: true) {
                    if try containsModule(url.appendingPathComponent(name, isDirectory: true), depth: depth - 1) { return true }
                }
            }
            return false
        }

        func xcodeProject(_ project: URL, result: inout Set<BuildCacheTarget>) throws {
            let index = project.appendingPathComponent("Index.noindex", isDirectory: true)
            if directory(index.appendingPathComponent("DataStore", isDirectory: true)),
               try Set(children(index)).isSubset(of: ["DataStore", "Build", "UniDB", "build-description.json"]) {
                for name in ["DataStore", "UniDB"] {
                    let dir = index.appendingPathComponent(name, isDirectory: true)
                    if directory(dir), !blocked(dir, asUnit: true) {
                        result.insert(BuildCacheTarget(url: dir, kind: .index, project: nil))
                    }
                }
            }
            let base = project.appendingPathComponent("Build/Intermediates.noindex", isDirectory: true)
            for name in ["ExplicitPrecompiledModules", "SwiftExplicitPrecompiledModules", "XCBuildData"] {
                let dir = base.appendingPathComponent(name, isDirectory: true)
                guard directory(dir), !blocked(dir, asUnit: true) else { continue }
                let matches = name == "XCBuildData" ? file(dir.appendingPathComponent("build.db", isDirectory: false))
                    : try containsModule(dir, depth: 0)
                if matches { result.insert(BuildCacheTarget(url: dir, kind: .intermediates, project: nil)) }
            }
        }
    }
}

private extension GitState {
    /// Require an explicit ignore rule, then check even differently cased index
    /// entries. On an ordinary Mac, Build and build refer to the same directory.
    func ignoresBuildRoot(_ name: String, in project: URL) throws -> Bool {
        guard project.path == root.path || project.path.hasPrefix(root.path + "/") else { throw WorkspaceIssue.git }
        let path = String(project.appendingPathComponent(name, isDirectory: true).path.dropFirst(root.path.count + 1))
        guard try matches(["check-ignore", "-q", "--", path + "/"]) else { return false }
        return try matches(["ls-files", "--cached", "-z", "--", ":(icase,literal)" + path], requireEmpty: true)
    }

    private func matches(_ arguments: [String], requireEmpty: Bool = false) throws -> Bool {
        try Task.checkCancellation()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        child.arguments = ["--no-pager", "--no-optional-locks", "-c", "core.fsmonitor=false",
                           "-c", "core.hooksPath=/dev/null", "-c", "core.excludesFile=/dev/null",
                           "-C", root.path] + arguments
        child.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                             "GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": "",
                             "GIT_DIR": root.appendingPathComponent(".git").path, "GIT_WORK_TREE": root.path]
        child.standardInput = FileHandle.nullDevice
        let output = Pipe()
        child.standardOutput = output
        // Treat diagnostic output as unverifiable rather than approving a partial index.
        child.standardError = output
        let done = DispatchSemaphore(value: 0)
        child.terminationHandler = { _ in done.signal() }
        defer { try? output.fileHandleForReading.close() }
        try child.run()
        guard done.wait(timeout: .now() + 3) == .success else {
            if child.isRunning { child.terminate() }
            throw WorkspaceIssue.git
        }
        guard child.terminationReason == .exit else { throw WorkspaceIssue.git }
        if child.terminationStatus == 1 && !requireEmpty { return false }
        guard child.terminationStatus == 0 else { throw WorkspaceIssue.git }
        return try output.fileHandleForReading.read(upToCount: 1) == nil
    }
}
