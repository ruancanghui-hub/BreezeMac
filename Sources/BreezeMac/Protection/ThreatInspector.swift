import SwiftUI
import BreezeCore

@MainActor final class ThreatInspector: ObservableObject {
    @Published private(set) var statuses: [ProtectionStatus] = []
    @Published private(set) var refreshing = false
    @Published private(set) var report: ProtectionReport?
    @Published private(set) var privacy: PrivacyTrace?
    @Published var sources = Set(PrivacyTrace.Source.allCases) {
        didSet { privacy = nil }
    }
    @Published private(set) var summary = "尚未检查"
    @Published private(set) var progress = ""
    @Published private(set) var interrupted = false
    @Published var tab = 0
    private var worker: Task<ProtectionReport, Never>?
    private var revision = UUID()
    var busy: Bool { !progress.isEmpty }

    func refresh() async {
        guard !refreshing, !Task.isCancelled else { return }
        refreshing = true
        let task = Task.detached(priority: .utility) { ProtectionStatus.read() }
        let result = await withTaskCancellationHandler(operation: { await task.value },
                                                        onCancel: { task.cancel() })
        if !task.isCancelled { statuses = result }
        refreshing = false
    }

    func quickScan(excluded: [URL] = []) async {
        await check(location: nil, antivirus: false, excluded: excluded)
    }

    func check(location: URL?, antivirus: Bool, excluded: [URL]) async {
        guard !busy, !Task.isCancelled else { return }
        let request = revision
        interrupted = false
        tab = 0
        progress = location == nil ? "正在检查应用与启动项…" : "正在检查所选位置…"
        report = nil
        if location == nil { summary = "正在检查…" }
        let scan = ProtectionScan(excluded: excluded)
        let update: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in
                if self?.worker != nil { self?.progress = text }
            }
        }
        let task = Task.detached(priority: .utility) {
            if let location { return scan.inspect(location, antivirus: antivirus, progress: update) }
            return scan.quick()
        }
        worker = task
        let result = await withTaskCancellationHandler(operation: {
            await task.value
        }, onCancel: { task.cancel() })
        worker = nil
        progress = ""
        guard revision == request else { return }
        guard !task.isCancelled else {
            interrupted = true
            if location == nil { summary = "检查已取消" }
            return
        }
        report = result
        if location == nil {
            if result.checked == 0 { summary = "无可检查项" }
            else if !result.findings.isEmpty { summary = "\(result.findings.count) 项待复核" }
            else if !result.unresolved.isEmpty { summary = "\(result.unresolved.count) 项待验证" }
            else if result.skipped > 0 { summary = "跳过 \(result.skipped) 项" }
            else { summary = "已检查 \(result.checked) 项" }
            await refresh()
        }
    }

    func cancel() { worker?.cancel() }

    func reset() {
        revision = UUID()
        cancel()
        report = nil
        privacy = nil
        summary = "尚未检查"
        interrupted = false
    }

    func inspectPrivacy(excluded: [URL]) async {
        let request = revision
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let home = FileManager.default.homeDirectoryForCurrentUser
        let selection = sources
        let result = await Task.detached(priority: .utility) {
            PrivacyTrace.collect(home: home, excluded: excluded, running: running, sources: selection)
        }.value
        if request == revision && selection == sources { privacy = result }
    }

    func removeMissing() {
        privacy?.entries.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) }
        report?.findings.removeAll { !FileManager.default.fileExists(atPath: $0.url.path) }
    }
}
