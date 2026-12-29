import Darwin
import Foundation

/// Detect both open files and the shell/IDE working directories missed by a
/// descriptor-only sweep. Only device and inode numbers leave this check.
enum BuildCacheActivity {
    struct Running: LocalizedError {
        let tool: String
        var errorDescription: String? {
            "检测到 \(tool) 正在运行。已暂停清理，请等相关任务结束后重新扫描。"
        }
    }

    static func snapshot(on device: dev_t) throws -> Set<ino_t> {
        try Task.checkCancellation()
        let pids = try WorkspaceActivity.checkCompilers()
        return try collect(on: device, processes: pids)
    }

    private static let additionalTools: Set<String> = [
        "dart", "dartvm", "dartaotruntime", "Xcode", "swift", "XCBBuildService", "gradle"
    ]

    static func collect(on device: dev_t, processes: [pid_t]) throws -> Set<ino_t> {
        guard processes.contains(getpid()) else { throw WorkspaceIssue.unknown }
        var nodes = try WorkspaceActivity.openNodes(on: device)
        var name = [CChar](repeating: 0, count: 256)
        var directories = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        for pid in processes where pid > 0 {
            try Task.checkCancellation()
            let length = name.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
            guard length > 0 else {
                if exited(pid) { continue }
                throw WorkspaceIssue.unknown
            }
            let tool = String(cString: name)
            if additionalTools.contains(tool) { throw Running(tool: tool) }
            if tool.hasPrefix("dart:") { throw Running(tool: "Dart") }
            if tool == "java" {
                // A sleeping Gradle daemon alone need not block unrelated projects.
                // Its cwd and all its open vnodes remain protected below.
                var task = proc_taskinfo()
                let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
                guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize else {
                    if exited(pid) { continue }
                    throw WorkspaceIssue.unknown
                }
                if task.pti_numrunning > 0 { throw Running(tool: "Java") }
            }
            guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &directories, size) == size else {
                if exited(pid) { continue }
                throw WorkspaceIssue.unknown
            }
            // Do not decode vip_path. Inodes also cover /tmp and /private/tmp aliases.
            let cwd = directories.pvi_cdir.vip_vi.vi_stat
            if dev_t(bitPattern: cwd.vst_dev) == device, cwd.vst_ino != 0 {
                nodes.insert(ino_t(cwd.vst_ino))
            }
        }
        return nodes
    }

    private static func exited(_ pid: pid_t) -> Bool {
        // Processes often exit between the two sweeps. Permission failures and
        // incomplete responses for live processes are not evidence of idleness.
        kill(pid, 0) == -1 && errno == ESRCH
    }
}
