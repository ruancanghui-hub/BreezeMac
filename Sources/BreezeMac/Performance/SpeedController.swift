import AppKit
import BreezeCore
import Combine

@MainActor
final class SpeedController: ObservableObject {
    struct Result {
        let date: Date
        let report: SpeedDiagnosis
        let review: MacReview
        var plan: PerformancePlan {
            PerformancePlan(report: report, background: review.background, lowPower: review.lowPower,
                            hasDisk: review.diskFree != nil)
        }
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
    private var measurementID: UUID?
    private var idle = IdleAppSelection()
    private var observedSince = ProcessInfo.processInfo.systemUptime
    private var observers = Set<AnyCancellable>()
    private var confirmedPicks = [AppUsage]()
    private static let workApps: Set<String> = [
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.google.android.studio",
        "com.todesktop.230313mzl4w4u92", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable", "com.openai.codex", "com.jetbrains.intellij", "com.jetbrains.intellij.ce",
        "com.jetbrains.WebStorm", "com.jetbrains.pycharm", "com.docker.docker", "org.zed.Zed"
    ]

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        observeFocus()
        session.extraProtection = { [weak self] identifier in
            if PerformancePlan.protectsConnection(identifier) { return true }
            if identifier == "com.google.Chrome" && BrowserCareView.hasStashedTabs { return true }
            guard let self else { return true }
            // ReliefSession repeats this check after file and build inspection,
            // including when the user switches apps during the confirmation sheet.
            guard let item = self.confirmedPicks.first(where: { $0.app.bundleIdentifier == identifier })
            else { return false }
            guard let row = self.rows.first(where: { $0.id == item.id && $0.item.launch == item.launch })
            else { return true }
            return !self.permitsPick(row)
        }
    }

    private func observeFocus() {
        let center = NSWorkspace.shared.notificationCenter
        let focus = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification]
        Publishers.MergeMany(focus.map { center.publisher(for: $0) })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self.idle.forget(app.processIdentifier)
                if note.name == NSWorkspace.didDeactivateApplicationNotification || note.name == NSWorkspace.didLaunchApplicationNotification {
                    self.observeBackground(app)
                }
            }.store(in: &observers)
        center.publisher(for: NSWorkspace.didWakeNotification)
            .merge(with: center.publisher(for: NSWorkspace.sessionDidBecomeActiveNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.resetObservations() }
            .store(in: &observers)
        resetObservations()
    }

    private func resetObservations() {
        idle = IdleAppSelection()
        observedSince = ProcessInfo.processInfo.systemUptime
        NSWorkspace.shared.runningApplications.forEach(observeBackground)
    }

    private func observeBackground(_ app: NSRunningApplication) {
        guard app.activationPolicy == .regular, !app.isTerminated, !app.isActive else { return }
        idle.background(app.processIdentifier, bundle: app.bundleIdentifier, launch: app.launchDate,
                        uptime: ProcessInfo.processInfo.systemUptime)
    }

    private var memoryPressure: Bool {
        current?.report.signals.contains(where: { $0 == .memory || $0 == .swap }) == true
    }

    private func permitsPick(_ row: Row) -> Bool {
        guard let current, let id = row.item.app.bundleIdentifier, !pins.contains(id), !Self.workApps.contains(id),
              NSRunningApplication.runningApplications(withBundleIdentifier: id) == [row.item.app] else { return false }
        return idle.permits(row.id, bundle: id, launch: row.item.launch, load: row.load,
                            uptime: ProcessInfo.processInfo.systemUptime,
                            sampleAge: Date().timeIntervalSince(current.date), pressure: memoryPressure)
    }

    func smartSelection() -> (ids: Set<pid_t>, note: String) {
        guard !busy, !session.busy, let current,
              (0..<90).contains(Date().timeIntervalSince(current.date)) else {
            return ([], "请先重新检测，智能选取只使用 90 秒内的数据。")
        }
        guard current.report.used != nil, current.report.pressure != nil || current.report.traffic != nil else {
            return ([], "内存读数不完整，已跳过智能选取。")
        }
        guard ProcessInfo.processInfo.systemUptime - observedSince >= 300 else {
            return ([], "需要连续观察 5 分钟。请保持轻风运行，稍后重新检测。")
        }
        let picks = rows.filter { $0.load.large && reason($0.item) == nil && permitsPick($0) }
            .sorted { ($0.item.bytes ?? 0) > ($1.item.bytes ?? 0) }.prefix(3)
        guard !picks.isEmpty else {
            return ([], "没有符合条件的闲置应用。可在上方整理浏览器标签。")
        }
        let bytes = picks.reduce(Int64(0)) { $0 + ($1.item.bytes ?? 0) }
        let advice = memoryPressure ? "请先核对后台任务。" : "暂未发现内存瓶颈，可以保持运行。"
        return (Set(picks.map(\.id)), "选中 \(picks.count) 个应用，采样时共占用 \(memorySize(bytes))。\(advice)")
    }

    var protected: Set<String> { protectWork ? pins.union(Self.workApps) : pins }
    var busy: Bool { phase != .ready }

    func reason(_ item: AppUsage) -> String? {
        if let id = item.app.bundleIdentifier {
            if PerformancePlan.protectsConnection(id) { return "连接保护" }
            if session.extraProtection(id) { return id == "com.google.Chrome" ? "标签暂存中" : "已保护" }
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

    func start(comparing: Bool = false) {
        guard !busy, !session.busy else { return }
        let before = comparing ? current : nil
        phase = before == nil ? .measuring : .rechecking
        step = 0
        notice = nil
        job = Task { await self.measure(comparing: before) }
    }

    func relieveSingle(_ item: AppUsage) {
        guard !busy, !session.busy else { return }
        phase = .quitting
        job = Task {
            await session.run([item], protected: protected)
            finish("「应用占用」的操作已结束，可重新检测。")
        }
    }

    func relieve(_ items: [AppUsage], suggested: Set<pid_t> = []) {
        guard !busy, !session.busy, !items.isEmpty, let current else { return }
        guard (0..<180).contains(Date().timeIntervalSince(current.date)) else {
            notice = "数据已超过 3 分钟，请重新检测后再选择。"
            return
        }
        phase = .quitting
        notice = nil
        job = Task {
            confirmedPicks = items.filter { suggested.contains($0.id) }
            await session.run(items, protected: protected)
            confirmedPicks = []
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

    static func runningApplications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier > 1 && $0.processIdentifier != getpid()
        }
    }

    private func measure(comparing before: Result?) async {
        let run = UUID()
        measurementID = run
        defer { measurementID = nil }
        let apps = Self.runningApplications()
        let pids = apps.map(\.processIdentifier)
        do {
            let (probe, review) = try await MacReview.collect(pids: pids) { [weak self] stage in
                // Window rendering can stall for seconds on a busy Mac. It
                // must never stretch the sample window or update a later run.
                Task { @MainActor [weak self] in
                    guard let self, self.measurementID == run, self.step < stage else { return }
                    self.step = stage
                }
            }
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
            current = Result(date: probe.date, report: report, review: review)
            finish()
        } catch {
            finish(Task.isCancelled ? "已停止采样，保留上次检测结果。" : "采样时间异常，请重新检测。")
        }
    }
}
