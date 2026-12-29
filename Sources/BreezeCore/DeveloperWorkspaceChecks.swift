import Darwin
import Foundation

/// Git is never launched by the read-only scan. The identities captured there
/// invalidate the action after an index update, branch switch or repository move.
struct GitState: Equatable, Sendable {
    let root: URL
    let files: [String: FileIdentity]

    static func read(_ project: URL) throws -> GitState? {
        var folder = project
        while folder.path != "/" {
            let git = folder.appendingPathComponent(".git", isDirectory: true)
            var st = stat()
            if lstat(git.path, &st) == 0 {
                // Worktrees, submodules and linked metadata need separate authorization.
                guard st.st_mode & S_IFMT == S_IFDIR, st.st_uid == geteuid(),
                      st.st_flags & UInt32(SF_DATALESS | UF_DATAVAULT) == 0 else { throw WorkspaceIssue.git }
                var keys = [String: FileIdentity]()
                for name in ["", "HEAD", "index", "config", "packed-refs", "refs", "refs/heads", "logs",
                             "logs/HEAD", "index.lock", "HEAD.lock", "commondir"] {
                    let child = name.isEmpty ? git : git.appendingPathComponent(name)
                    if lstat(child.path, &st) == 0 {
                        guard !name.hasSuffix(".lock"), name != "commondir", st.st_uid == geteuid(),
                              let key = FileIdentity(url: child) else { throw WorkspaceIssue.git }
                        keys[name] = key
                    } else if errno != ENOENT { throw WorkspaceIssue.git }
                }
                guard keys["HEAD"] != nil else { throw WorkspaceIssue.git }
                return Self(root: folder, files: keys)
            } else if errno != ENOENT { throw WorkspaceIssue.git }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    func ensureUntracked(_ url: URL) throws {
        guard url.path.hasPrefix(root.path + "/") else { throw WorkspaceIssue.git }
        let relative = String(url.path.dropFirst(root.path.count + 1))
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        check.arguments = ["--no-pager", "--no-optional-locks", "-c", "core.fsmonitor=false",
                           "-c", "core.hooksPath=/dev/null", "-c", "core.ignoreCase=true",
                           "-C", root.path, "ls-files", "--cached", "-z", "--", relative]
        check.environment = [
            "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_NO_LAZY_FETCH": "1", "GIT_LITERAL_PATHSPECS": "1", "GIT_TERMINAL_PROMPT": "0",
            "GIT_ALLOW_PROTOCOL": "", "GIT_DIR": root.appendingPathComponent(".git").path, "GIT_WORK_TREE": root.path
        ]
        let output = Pipe()
        check.standardInput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        check.standardOutput = output
        let finished = DispatchSemaphore(value: 0)
        check.terminationHandler = { _ in finished.signal() }
        defer { try? output.fileHandleForReading.close() }
        do { try check.run() } catch { throw WorkspaceIssue.git }
        // This group has exactly 23 expected children. An outsize or malformed
        // index filling the pipe also times out safely.
        guard finished.wait(timeout: .now() + 3) == .success else {
            if check.isRunning { check.terminate() }
            throw WorkspaceIssue.git
        }
        guard check.terminationStatus == 0, try output.fileHandleForReading.read(upToCount: 1) == nil else {
            throw WorkspaceIssue.git
        }
    }
}

enum WorkspaceActivity {
    private static let tools: Set<String> = [
        "xcodebuild", "flutter", "swiftc", "swift-driver", "swift-frontend", "swift-build",
        "clang", "clang++", "gcc", "g++", "rustc", "cargo", "cmake", "make", "ninja", "javac",
        "frontend_server", "gen_snapshot", "dart2js", "dartdevc", "dart:frontend_s", "dart:flutter_to",
        "ld", "ibtool", "actool", "metal"
    ]

    /// Only local process names and vnode numbers are examined. No command
    /// lines, file contents or paths of unrelated applications are read.
    private static func userProcesses() throws -> [pid_t] {
        let capacity = 16384
        var processes = [pid_t](repeating: 0, count: capacity)
        let count = processes.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), geteuid(), $0.baseAddress, Int32($0.count))
        }
        guard count > 0, count < capacity * MemoryLayout<pid_t>.stride else { throw WorkspaceIssue.unknown }
        let pids = processes.prefix(Int(count) / MemoryLayout<pid_t>.stride)
        guard pids.contains(getpid()) else { throw WorkspaceIssue.unknown }
        return Array(pids)
    }

    static func checkCompilers() throws -> [pid_t] {
        let pids = try userProcesses()
        var names = [CChar](repeating: 0, count: 256)
        for pid in pids {
            let n = names.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
            if n > 0, tools.contains(String(cString: names)) { throw WorkspaceIssue.active }
        }
        return pids
    }

    static func requireIdle(_ folder: URL) throws {
        try requireNoWriter(folder, pids: checkCompilers())
    }

    static func requireNoWriter(_ folder: URL, pids: [pid_t]) throws {
        var target: Set<ino_t> = []
        var device: dev_t = 0
        for name in [""] + DeveloperWorkspace.debugEntries {
            let item = name.isEmpty ? folder : folder.appendingPathComponent(name)
            var info = stat()
            guard lstat(item.path, &info) == 0 else { throw WorkspaceIssue.changed }
            target.insert(info.st_ino)
            device = info.st_dev
        }
        try visitOpenNodes(pids) { volume, inode, writing in
            if volume == device, target.contains(inode), writing { throw WorkspaceIssue.active }
        }
    }

    /// A single snapshot for all cache entries on the home volume. Include
    /// readers as well as writers, without collecting paths or arguments.
    static func openNodes(on device: dev_t) throws -> Set<ino_t> {
        var result = Set<ino_t>()
        try visitOpenNodes(userProcesses()) { volume, inode, _ in
            if volume == device { result.insert(inode) }
        }
        return result
    }

    private static func visitOpenNodes(_ pids: [pid_t], visit: (dev_t, ino_t, Bool) throws -> Void) throws {
        // Inspect open descriptors in a single sweep, rather than starting
        // lsof once per file. macOS may hide protected system processes.
        var handles = [proc_fdinfo](repeating: proc_fdinfo(), count: 2048)
        let stride = MemoryLayout<proc_fdinfo>.stride
        var ownProcessVisible = false
        for pid in pids where pid > 0 {
            try Task.checkCancellation()
            var used = handles.withUnsafeMutableBytes {
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
            }
            if used <= 0 { continue }
            if pid == getpid() { ownProcessVisible = true }
            while used >= (handles.count - 1) * stride {
                guard handles.count < 131072 else { throw WorkspaceIssue.unknown }
                handles = Array(repeating: proc_fdinfo(), count: handles.count * 2)
                used = handles.withUnsafeMutableBytes {
                    proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
                }
                if used <= 0 { break }
            }
            if used <= 0 { continue }
            for descriptor in handles.prefix(Int(used) / stride) where descriptor.proc_fdtype == PROX_FDTYPE_VNODE {
                var vnode = vnode_fdinfo()
                let size = Int32(MemoryLayout<vnode_fdinfo>.size)
                guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEINFO, &vnode, size) == size else { continue }
                let info = vnode.pvi.vi_stat
                try visit(dev_t(bitPattern: info.vst_dev), ino_t(info.vst_ino), vnode.pfi.fi_openflags & UInt32(FWRITE) != 0)
            }
        }
        guard ownProcessVisible else { throw WorkspaceIssue.unknown }
    }
}

