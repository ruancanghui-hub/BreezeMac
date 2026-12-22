import AppKit
import BreezeCore
import Combine
import Darwin

/// Kept in memory for this launch of BreezeMac. No timers or observers initiate quits.
@MainActor
final class ReliefSession: ObservableObject {
    struct Entry: Identifiable, Sendable {
        let id: String
        let eventID = UUID()
        let name: String
        fileprivate let installation: Installation
    }

    @Published private(set) var busy = false
    @Published private(set) var messages: [String] = []
    @Published private(set) var reopenable: [Entry] = []
    var reopenableCount: Int { reopenable.count }
    var extraProtection: (String) -> Bool = { _ in false }

    private var cancelled = false
    private var stopped: Bool { cancelled || Task.isCancelled }
    private var recent: [pid_t: TimeInterval] = [:]
    private var focusChanges: AnyCancellable?

    init() {
        let workspace = NSWorkspace.shared
        remember(workspace.frontmostApplication)
        let center = workspace.notificationCenter
        focusChanges = center.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .merge(with: center.publisher(for: NSWorkspace.didDeactivateApplicationNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.remember(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            }
    }

    private func remember(_ app: NSRunningApplication?) {
        guard let app else { return }
        let now = ProcessInfo.processInfo.systemUptime
        recent = recent.filter { $0.value > now }
        recent[app.processIdentifier] = now + 15
    }

    /// Stops future requests. An application may still finish handling a request already sent.
    func cancel() { cancelled = true }

    @discardableResult
    func run(_ items: [AppUsage], protected: Set<String>) async -> Set<pid_t> {
        guard !busy, !items.isEmpty else { return [] }
        busy = true
        defer { busy = false }
        messages = []
        cancelled = false
        var confirmed = Set<pid_t>()
        var seen = Set<pid_t>()
        for item in items {
            let result: String
            if stopped {
                result = "已跳过，操作已取消"
            } else if !seen.insert(item.id).inserted {
                result = "已跳过，重复选择"
            } else {
                result = await quit(item, protected: protected) { confirmed.insert(item.id) }
            }
            messages.append("\(item.name) · \(result)")
        }
        return confirmed
    }

    /// Fast checks for visible rows. Process ownership, files and builds are checked at action time.
    func protectionReason(for item: AppUsage, protected: Set<String>) -> String? {
        guard let id = item.app.bundleIdentifier, !id.isEmpty else { return "仅查看" }
        if protected.contains(id) || extraProtection(id) { return "已保护" }
        guard item.canQuit, item.app.processIdentifier == item.id,
              item.id > 1, item.id != getpid(), !item.app.isTerminated,
              item.launch != nil, item.launch == item.app.launchDate,
              id != Bundle.main.bundleIdentifier, !id.lowercased().hasPrefix("com.apple."),
              let front = NSWorkspace.shared.frontmostApplication else { return "仅查看" }
        if item.app.isActive || front.processIdentifier == item.id { return "前台使用" }
        if (recent[item.id] ?? 0) > ProcessInfo.processInfo.systemUptime { return "最近使用" }
        return nil
    }

    private func skipReason(_ item: AppUsage, id: String, protected: Set<String>) -> String? {
        if stopped { return "操作已取消" }
        if let reason = protectionReason(for: item, protected: protected) { return reason }
        guard AppUsage.isUserApplication(item.app),
              NSRunningApplication.runningApplications(withBundleIdentifier: id) == [item.app]
        else { return "应用已变化、存在多个实例或不支持退出" }
        return nil
    }

    private func quit(_ item: AppUsage, protected: Set<String>, confirmed: () -> Void) async -> String {
        guard let id = item.app.bundleIdentifier, !id.isEmpty, let url = item.app.bundleURL,
              let executable = item.app.executableURL else { return "已跳过，无法确认应用身份" }
        if let reason = skipReason(item, id: id, protected: protected) { return "已跳过，\(reason)" }
        guard let installation = await Installation.read(url, id: id),
              installation.executable.path == executable.path else { return "已跳过，无法核实应用文件" }
        guard !(await Self.hasBuildProcess(item.id)) else { return "已跳过，检测到构建任务" }

        // Focus and process identity may have changed while inspecting files and descendants.
        if let reason = skipReason(item, id: id, protected: protected) { return "已跳过，\(reason)" }
        guard item.app.bundleURL == url, item.app.bundleIdentifier == id,
              item.requestQuit() else { return "未退出，应用已变化或拒绝请求" }

        // terminate() only acknowledges a request. Allow the target to ask about unsaved work.
        let deadline = ContinuousClock.now + .seconds(5)
        while !item.app.isTerminated && !stopped && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard item.app.isTerminated else {
            return stopped ? "已停止等待，退出请求已发送" : "未确认退出，请检查应用的保存提示"
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
        else { return "原实例已退出，应用已重新运行" }
        reopenable.removeAll { $0.id == id }
        reopenable.append(Entry(id: id, name: item.name, installation: installation))
        confirmed()
        return "已退出"
    }

    /// Best effort for visible descendants only. Never read command lines or project paths.
    private nonisolated static func hasBuildProcess(_ pid: pid_t) async -> Bool {
        let compilers: Set<String> = [
            "swiftc", "swift-frontend", "swift-driver", "swift-build", "xcodebuild", "XCBBuildService",
            "clang", "clang++", "gcc", "g++", "rustc", "cargo", "ninja", "cmake", "make", "javac"
        ]
        let family = UsageSnapshot.collect([pid]).family[pid] ?? []
        var buffer = [CChar](repeating: 0, count: 256)
        return family.contains { child in
            let size = buffer.withUnsafeMutableBytes { proc_name(child, $0.baseAddress, UInt32($0.count)) }
            return size > 0 && compilers.contains(String(cString: buffer))
        }
    }

    func reopenAll() async { await reopenEntries(reopenable) }

    func reopenOnly(_ ids: Set<UUID>) async {
        await reopenEntries(reopenable.filter { ids.contains($0.eventID) })
    }

    func reopen(_ id: String) async {
        await reopenEntries(reopenable.filter { $0.id == id })
    }

    private func reopenEntries(_ entries: [Entry]) async {
        guard !busy, !entries.isEmpty else { return }
        busy = true
        defer { busy = false }
        cancelled = false
        messages = []
        for entry in entries {
            let url = entry.installation.url
            guard !stopped, await Installation.read(url, id: entry.id) == entry.installation, !stopped else {
                messages.append("\(entry.name) · 已跳过，" + (stopped ? "操作已取消" : "应用文件已变化或不可用"))
                continue
            }
            guard NSRunningApplication.runningApplications(withBundleIdentifier: entry.id).isEmpty else {
                messages.append("\(entry.name) · 已在运行")
                reopenable.removeAll { $0.id == entry.id }
                continue
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.createsNewApplicationInstance = false
            config.promptsUserIfNeeded = false
            do {
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                guard app.bundleIdentifier == entry.id, app.bundleURL?.path == url.path,
                      !app.isTerminated else {
                    messages.append("\(entry.name) · 未能确认重新打开")
                    continue
                }
                reopenable.removeAll { $0.id == entry.id }
                messages.append("\(entry.name) · 已重新打开")
            } catch {
                messages.append("\(entry.name) · 无法重新打开，请在访达中检查")
            }
        }
    }
}

/// Read the on-disk plist directly. Bundle can return cached metadata after an update.
fileprivate struct Installation: Equatable, Sendable {
    let url: URL
    let executable: URL
    let bundleFile, infoFile, executableFile: FileIdentity

    static func read(_ url: URL, id: String) async -> Self? {
        let info = url.appendingPathComponent("Contents/Info.plist")
        guard let bundleFile = FileIdentity(url: url), let infoFile = FileIdentity(url: info),
              info.resolvingSymlinksInPath().path == info.path,
              let attributes = try? info.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              attributes.isRegularFile == true, let size = attributes.fileSize, size <= 4 * 1024 * 1024,
              let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == id,
              let name = plist["CFBundleExecutable"] as? String, !name.isEmpty,
              !name.contains("/"), name != ".", name != ".." else { return nil }
        let executable = url.appendingPathComponent("Contents/MacOS").appendingPathComponent(name)
        guard executable.resolvingSymlinksInPath().path == executable.path,
              let executableFile = FileIdentity(url: executable),
              (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isExecutableFile(atPath: executable.path),
              infoFile == FileIdentity(url: info), bundleFile == FileIdentity(url: url) else { return nil }
        return Self(url: url, executable: executable, bundleFile: bundleFile,
                    infoFile: infoFile, executableFile: executableFile)
    }
}
