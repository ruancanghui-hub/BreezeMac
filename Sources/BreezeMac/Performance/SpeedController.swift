import AppKit
import BreezeCore
import Combine

@MainActor
final class SpeedController: ObservableObject {
    struct Result {
        let date: Date
        let report: SpeedDiagnosis
    }

    struct Row: Identifiable {
        let item: AppUsage
        let load: AppLoad
        var id: pid_t { item.id }
    }

    enum Phase { case ready, measuring, quitting, rechecking, reopening }
    @Published private(set) var phase = Phase.ready
    @Published private(set) var step = 0
    @Published private(set) var current: Result?
    @Published private(set) var previous: Result?
    @Published private(set) var rows: [Row] = []
    @Published private(set) var notice: String?
    @Published private(set) var pins = Set(UserDefaults.standard.stringArray(forKey: "appPins") ?? [])
    @Published private(set) var protectWork = UserDefaults.standard.object(forKey: "protectWork") as? Bool ?? true

    let session = ReliefSession()
    private let monitor: SystemMonitor
    private var job: Task<Void, Never>?
    private static let workApps: Set<String> = [
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.google.android.studio",
        "com.todesktop.230313mzl4w4u92", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable", "com.openai.codex", "com.jetbrains.intellij", "com.jetbrains.intellij.ce",
        "com.jetbrains.WebStorm", "com.jetbrains.pycharm", "com.docker.docker", "org.zed.Zed"
    ]

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        session.extraProtection = { identifier in
            identifier == "com.google.Chrome" && BrowserCareView.hasStashedTabs
        }
    }

    var protected: Set<String> { protectWork ? pins.union(Self.workApps) : pins }
    var busy: Bool { phase != .ready }

    func reason(_ item: AppUsage) -> String? {
        if let id = item.app.bundleIdentifier {
            if session.extraProtection(id) { return "标签暂存中" }
            if pins.contains(id) { return "已保护" }
            if protectWork && Self.workApps.contains(id) { return "开发保护" }
        }
        return session.protectionReason(for: item, protected: protected)
    }

    func togglePin(_ id: String) {
        guard !busy, !session.busy, !id.isEmpty else { return }
        if !pins.insert(id).inserted { pins.remove(id) }
        UserDefaults.standard.set(pins.sorted(), forKey: "appPins")
    }

    func setWork(_ flag: Bool) {
        guard !busy, !session.busy else { return }
        protectWork = flag
        UserDefaults.standard.set(flag, forKey: "protectWork")
    }

    func start() {
        guard !busy, !session.busy else { return }
        phase = .measuring
        step = 0
        notice = nil
        job = Task { await self.measure() }
    }

    func relieveSingle(_ item: AppUsage) {
        guard !busy, !session.busy else { return }
        phase = .quitting
        job = Task {
            await session.run([item], protected: protected)
            finish("「应用占用」的操作已结束，可重新检测。")
        }
    }

    func relieve(_ items: [AppUsage]) {
        guard !busy, !session.busy, !items.isEmpty, let current else { return }
        guard Date().timeIntervalSince(current.date) < 180 else {
            notice = "数据已超过 3 分钟，请重新检测后再选择。"
            return
        }
        phase = .quitting
        notice = nil
        job = Task {
            await session.run(items, protected: protected)
            if Task.isCancelled { finish("操作已停止。已发出的退出请求仍可能生效。"); return }
            phase = .rechecking
            step = 0
            await self.measure(comparing: current)
        }
    }

    func reopen(_ id: String? = nil) {
        guard !busy, !session.busy else { return }
        phase = .reopening
        job = Task {
            if let id { await session.reopen(id) }
            else { await session.reopenAll() }
            finish("重开后可再次检测，刷新应用列表。")
        }
    }

    func cancel() {
        session.cancel()
        job?.cancel()
    }

    private func finish(_ message: String? = nil) {
        notice = message
        phase = .ready
        job = nil
    }

    private func measure(comparing before: Result? = nil) async {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier > 1 && $0.processIdentifier != getpid()
        }
        let pids = apps.map(\.processIdentifier)
        do {
            let probe = try await SpeedProbe.collect(pids) { [weak self] stage in await self?.progress(stage) }
            try Task.checkCancellation()
            let report = probe.diagnosis(fallback: monitor.pressure)
            var list: [Row] = []
            for app in apps where !app.isTerminated {
                guard let load = probe.apps[app.processIdentifier] else { continue }
                let item = AppUsage(app: app, name: app.localizedName ?? app.bundleIdentifier ?? "应用",
                                    cpu: load.cpu, bytes: load.memory, launch: app.launchDate,
                                    canQuit: AppUsage.isUserApplication(app), id: app.processIdentifier)
                list.append(Row(item: item, load: load))
            }
            let sortCPU = report.signals.first == .cpu || report.signals.first == .heat
            rows = list.sorted { a, b in
                if a.load.noteworthy != b.load.noteworthy { return a.load.noteworthy }
                if sortCPU && a.item.cpu != b.item.cpu { return (a.item.cpu ?? -1) > (b.item.cpu ?? -1) }
                return (a.item.bytes ?? 0) > (b.item.bytes ?? 0)
            }
            previous = before
            current = Result(date: probe.date, report: report)
            finish()
        } catch {
            finish(Task.isCancelled ? "已停止采样，保留上次检测结果。" : "采样时间异常，请重新检测。")
        }
    }

    private func progress(_ stage: Int) { step = stage }
}
