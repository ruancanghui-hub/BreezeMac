import SwiftUI
import BreezeCore

@MainActor final class AppStore: ObservableObject {
    @Published var page: Page = .home {
        didSet {
            if page != .performance { performanceSection = .speed }
            if page != .apps { focusedApp = nil }
        }
    }
    @Published var focusedApp: URL?
    @Published private(set) var uninstallRequest = UUID()
    @Published var performanceSection: PerformanceSection = .speed
    @Published var active: Operation?
    @Published var care: CareReceipt?
    @Published var showingCare = false
    @Published var confirmRelease: CacheReleaseRequest?
    @Published var weeklyCare = UserDefaults.standard.bool(forKey: "care.weekly") {
        didSet {
            UserDefaults.standard.set(weeklyCare, forKey: "care.weekly")
            scheduleCare()
        }
    }
    private var weeklyJob: Task<Void, Never>?
    @Published var status = ""
    @Published var step = 0
    @Published var cleaning: ScanReport?
    @Published var documents: ScanReport?
    @Published var storage: ScanReport?
    @Published var showDiskLens = true
    let diskLens = DiskLensController()
    var diskExclusions: [URL] { buildExclusions }
    @Published var showTargeted = false
    @Published private(set) var targetedPlan: TargetedCachePlan?
    @Published private(set) var targetedDays = 7
    @Published private(set) var targetedMedia: URL?
    @Published var targetedSelection = Set<String>()
    @Published private(set) var targetedBatch: UUID?
    @Published private(set) var targetedLastScan: Date?
    let targetedService: TargetedCacheService
    @Published var fullScan = false
    @Published var cleanFilter: Kind?
    @Published var fileType = Kind.duplicate
    @Published var roots = [AppStore.downloads]
    @Published var mapTrail: [URL] = []
    @Published var checkDate: Date?
    @Published var smartCopies: Int?
    @Published var reviewPlan: MovePlan?
    @Published var feedback: Feedback?
    @Published var moving = false
    @Published var records: [TrashRecord] = []
    @Published var browserSheet = false
    @Published var mailSheet = false
    @Published var showScreenCare = false
    @Published var excluded: [URL] = (UserDefaults.standard.stringArray(forKey: "excluded") ?? []).map { URL(fileURLWithPath: $0) } {
        didSet { UserDefaults.standard.set(excluded.map(\.path), forKey: "excluded") }
    }
    let developerDiagnostics = DeveloperDiagnosticsController()
    let developer: DeveloperController
    let buildService: BuildCacheService
    @Published private(set) var buildPlan: BuildCachePlan?
    @Published private(set) var buildResult: BuildCacheResult?
    @Published var buildSelection: Set<String> = []
    @Published private(set) var releasingBuild = false
    static var fileOperationInFlight = false
    @Published var moveStatus = "正在核对并移动…"
    @Published var unresolvedMoves = 0
    private var moveJob: Task<Void, Never>?
    var generalExclusions: [URL] { excluded + developer.generalProtection }
    let monitor: SystemMonitor
    let speed: SpeedController
    let network: NetworkController

    init(network: NetworkController? = nil, developer: DeveloperController? = nil,
         careEnvironment: CareEnvironment = .live, buildService: BuildCacheService = .init(),
         targetedService: TargetedCacheService = .init()) {
        self.buildService = buildService
        self.targetedService = targetedService
        self.targetedLastScan = careEnvironment.defaults.object(forKey: "targeted.last") as? Date
        self.careEnvironment = careEnvironment
        self.developer = developer ?? DeveloperController()
        self.network = network ?? NetworkController()
        let monitor = SystemMonitor()
        self.monitor = monitor
        self.speed = SpeedController(monitor: monitor)
    }

    func diagnose() {
        performanceSection = .speed
        page = .performance
        speed.start()
    }
    let inventory = AppInventory()
    let inspector = ThreatInspector()
    private let careEnvironment: CareEnvironment
    private var recycler: TrashService { careEnvironment.recycler }
    private var job: Task<Void, Never>?
    private var taskID = UUID()
    static var downloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first! }
    var busy: Bool { active != nil || moving }
    var latest: Date? { UserDefaults.standard.object(forKey: "lastScan") as? Date }

    func cancel() {
        if moving { stopMoving(); return }
        taskID = UUID()
        job?.cancel()
        active = nil
        status = ""
    }

    func start(_ operation: Operation, automatic: Bool = false) {
        guard !busy, reviewPlan == nil, confirmRelease == nil else { return }
        if operation == .smart { showingCare = false }
        if operation.page == .cleanup { showTargeted = operation == .targeted }
        if operation == .smart && inspector.busy {
            feedback = Feedback(title: "防护检查正在运行", message: "请在安全防护中等待检查结束或停止检查。")
            return
        }
        let token = UUID()
        taskID = token
        if !automatic { page = operation.page }
        active = operation
        status = "正在准备扫描"
        step = 0
        let skip = generalExclusions, paths = roots
        let defaults = UserDefaults.standard
        let limit = Int64(defaults.object(forKey: "largeMB") as? Int ?? 100) * 1_000_000
        let days = defaults.object(forKey: "oldDays") as? Int ?? 180
        let onUpdate: @Sendable (String) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.taskID == token, self.active != nil else { return }
                self.status = value
            }
        }
        job = Task(priority: operation == .care && !automatic ? .userInitiated : .utility) {
            guard !Task.isCancelled, self.taskID == token else { return }
            defer {
                if self.taskID == token {
                    self.active = nil
                    self.status = ""
                }
            }
            switch operation {
            case .targeted:
                clearTargeted()
                do {
                    let plan = try await targetedService.scan(excluding: skip, days: targetedDays,
                                                              mediaFolder: targetedMedia, progress: onUpdate)
                    guard !Task.isCancelled, token == taskID else { return }
                    targetedPlan = plan
                    targetedLastScan = Date()
                    careEnvironment.defaults.set(targetedLastScan, forKey: "targeted.last")
                } catch {
                    guard !Task.isCancelled, taskID == token else { return }
                    feedback = Feedback(title: "无法完成定向扫描", message: error.localizedDescription)
                }
            case .care:
                await performCare(id: token, automatic: automatic, progress: onUpdate)
            case .buildCache:
                developer.section = .buildCache
                buildPlan = nil
                buildSelection = []
                buildResult = nil
                do {
                    let result = try await buildService.scan(workspace: buildWorkspace, excluding: buildExclusions, progress: onUpdate)
                    guard !Task.isCancelled, taskID == token else { return }
                    buildPlan = result
                    buildSelection = Set(result.items.map(\.id))
                } catch {
                    guard !Task.isCancelled, taskID == token else { return }
                    feedback = Feedback(title: "无法完成构建扫描", message: error.localizedDescription)
                }
            case .developer:
                guard let root = developer.root else { return }
                developer.invalidate()
                let result = await DeveloperWorkspace.scan(root: root, excluding: excluded, progress: onUpdate)
                guard !Task.isCancelled, token == taskID else { return }
                developer.finish(result)
            case .smart:
                let scanDownloads = defaults.object(forKey: "smartDownloads") as? Bool ?? true
                let results = await CleanupScanner.scan(excluding: skip, progress: onUpdate)
                guard !Task.isCancelled else { return }
                step = 1
                status = "正在核对应用签名与启动配置"
                await inspector.quickScan(excluded: skip)
                guard !Task.isCancelled else { return }
                step = 2
                status = "正在分析系统负载与应用"
                await inventory.refresh(excluding: skip)
                guard !Task.isCancelled else { return }
                step = 3
                var copies: ScanReport?
                if scanDownloads {
                    status = "正在比对下载目录"
                    copies = await ClutterScanner.scan(roots: [Self.downloads], kinds: [.duplicate], excluding: skip, progress: onUpdate)
                }
                guard !Task.isCancelled else { return }
                checkDate = Date()
                defaults.set(checkDate, forKey: "lastScan")
                cleaning = results
                cleanFilter = nil
                fullScan = false
                smartCopies = copies?.items.actionable.count
                smartFiles = copies
            case .cleanup(let full):
                let results = await CleanupScanner.scan(includeProtected: full, excluding: skip, progress: onUpdate)
                guard !Task.isCancelled else { return }
                fullScan = full
                cleaning = results
            case .file(let kind):
                let results = await ClutterScanner.scan(roots: paths, kinds: [kind], largeBytes: limit, oldDays: days,
                                                        excluding: skip, progress: onUpdate)
                guard !Task.isCancelled else { return }
                let protected = await Self.restrictResults(results)
                guard !Task.isCancelled else { return }
                documents = protected
                fileType = kind
            case .map:
                guard let dir = mapTrail.last else { return }
                let results = await ClutterScanner.scan(roots: [dir], kinds: [.space], excluding: skip, progress: onUpdate)
                guard !Task.isCancelled else { return }
                storage = results
            }
        }
    }
    private var smartFiles: ScanReport?

    private nonisolated static func restrictResults(_ result: ScanReport) async -> ScanReport {
        var copy = result
        for i in copy.items.indices {
            if Task.isCancelled { return ScanReport() }
            let item = copy.items[i]
            guard !item.locked else { continue }
            if !TrashService.supportsPersonalFile(item.url)
                || item.keeper.map({ !TrashService.supportsPersonalFile($0) }) == true {
                copy.items[i] = Candidate(url: item.url, kind: item.kind, bytes: item.bytes,
                    detail: "受保护的位置 · 仅查看", group: item.group, keeper: item.keeper,
                    locked: true, modified: item.modified)
            }
        }
        return copy
    }

    func showCopies() {
        roots = [Self.downloads]
        fileType = .duplicate
        documents = smartFiles
        page = .files
    }

    func open(_ kind: Kind) {
        guard !busy else { return }
        if Kind.cleaning.contains(kind) {
            showTargeted = false
            cleanFilter = kind
            page = .cleanup
            let full = kind == .attachment || kind == .trash
            if cleaning == nil || (full && !fullScan) { start(.cleanup(full)) }
        } else if Kind.files.contains(kind) {
            page = .files
            fileType = kind
            documents = nil
            if kind == .download { roots = [Self.downloads] }
            if kind == .cloud { roots = [] }
            else if roots.isEmpty { roots = [Self.downloads] }
        } else if kind == .space { openDiskLens() }
        else if kind == .application || kind == .leftover { page = .apps }
        else {
            inspector.tab = kind == .privacy ? 1 : 0
            page = .protection
        }
    }

    func pickFolders(multiple: Bool = true, files: Bool = false) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = files
        panel.allowsMultipleSelection = multiple
        panel.prompt = "选择"
        return panel.runModal() == .OK ? panel.urls : []
    }

    func measure(_ path: [URL]) {
        guard !busy, !path.isEmpty else { return }
        showDiskLens = false
        storage = nil
        mapTrail = path
        start(.map)
    }

    func setWorkspace(_ root: URL?, scan: Bool = true) {
        guard !busy, reviewPlan == nil else { return }
        if let root, !DeveloperWorkspace.accepts(root: root, excluding: excluded) {
            feedback = Feedback(title: "无法使用此工作区", message: "请选择可读取的本机项目目录，避开整个主目录、系统目录、链接和已排除的位置。原来的工作区保持不变。")
            return
        }
        buildPlan = nil
        buildSelection = []
        buildResult = nil
        developer.switchRoot(root)
        clearTargeted()
        diskLens.reset()
        cleaning = nil
        documents = nil
        storage = nil
        checkDate = nil
        smartFiles = nil
        inspector.reset()
        if root != nil && scan { developer.section = .workspace; start(.developer) }
    }

    var buildWorkspace: URL? {
        if let root = developer.root { return root }
        let usual = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/work", isDirectory: true)
        return FileManager.default.fileExists(atPath: usual.path) ? usual : nil
    }

    private var buildExclusions: [URL] {
        excluded + developer.protectedProjects.map { URL(fileURLWithPath: $0) }
    }

    func openDiskLens() {
        guard active != .map else { page = .map; return }
        showDiskLens = true
        page = .map
    }

    func openUninstaller(for application: URL? = nil) {
        focusedApp = application
        uninstallRequest = UUID()
        page = .apps
    }

    func openTargetedCaches() {
        guard !busy else { return }
        showTargeted = true
        page = .cleanup
    }

    private func clearTargeted() {
        targetedPlan = nil
        targetedSelection.removeAll()
        targetedBatch = nil
    }

    func configureTargeted(days: Int, media: URL?) {
        guard !busy, reviewPlan == nil, [7, 14, 30, 90].contains(days) else { return }
        clearTargeted()
        targetedDays = days
        targetedMedia = media
    }

    func reviewTargeted() {
        guard !busy, let scan = targetedPlan, reviewPlan == nil, !targetedSelection.isEmpty else { return }
        let chosen = scan.items.filter { targetedSelection.contains($0.id) }
        guard chosen.count == targetedSelection.count else { return }
        reviewPlan = MovePlan(items: chosen.map(\.candidate), restoring: [], targetedScan: scan.id)
    }

    func openBuildCache() {
        guard !busy else { return }
        developer.section = .buildCache
        page = .developer
    }

    func releaseBuild(id: UUID, selection: Set<String>) {
        guard !busy, reviewPlan == nil, confirmRelease == nil, !selection.isEmpty,
              let plan = buildPlan, plan.id == id, plan.workspace?.path == buildWorkspace?.path,
              selection == buildSelection else { return }
        let blocked = buildExclusions
        beginCareWrite("正在复核构建缓存…")
        releasingBuild = true
        moveJob = Task {
            defer {
                buildSelection = []
                buildPlan = nil
                releasingBuild = false
                endCareWrite()
            }
            do {
                let result = try await buildService.release(plan, selected: selection, excluding: blocked) { [weak self] text in
                    Task { @MainActor [weak self] in
                        guard let self, self.releasingBuild, self.buildPlan?.id == id,
                              self.moveJob?.isCancelled == false else { return }
                        self.moveStatus = text
                    }
                }
                buildResult = result
                clearTargeted()
                diskLens.reset()
                developer.invalidate()
                cleaning = nil
                documents = nil
                storage = nil
                checkDate = nil
                smartFiles = nil
                refreshCapacity()
            } catch is CancellationError {
                feedback = Feedback(title: "已取消清理", message: "未开始删除。")
            } catch {
                feedback = Feedback(title: "请重新扫描", message: error.localizedDescription)
            }
        }
    }

    func changeExclusions(_ folders: [URL]) {
        guard !busy else { return }
        diskLens.reset()
        clearTargeted()
        developer.invalidate()
        developer.clearTrend()
        buildPlan = nil
        buildSelection = []
        excluded = folders.map(\.standardizedFileURL).reduce(into: [URL]()) { result, url in
            if !result.contains(where: { $0.path == url.path }) { result.append(url) }
        }
        func allowed(_ file: Candidate) -> Bool {
            !excluded.contains { path in
                let p = path.path.lowercased()
                return [file.url, file.keeper].compactMap { $0 }.contains { url in
                    let f = url.path.lowercased()
                    return p == "/" || f == p || f.hasPrefix(p + "/") || p.hasPrefix(f + "/")
                }
            }
        }
        cleaning?.items.removeAll { !allowed($0) }
        documents?.items.removeAll { !allowed($0) }
        storage = nil
        checkDate = nil
        smartFiles = nil
        inspector.reset()
    }

    func review(_ items: [Candidate]) {
        guard !busy, !items.actionable.isEmpty else {
            feedback = Feedback(title: "暂时无法移动", message: busy ? "请等待当前操作完成。" : "请先勾选可处理的项目。")
            return
        }
        reviewPlan = MovePlan(items: items.actionable, restoring: [])
    }

    func restore(_ entries: [TrashRecord]) {
        guard !busy, !entries.isEmpty else { return }
        reviewPlan = MovePlan(items: [], restoring: entries)
    }

    func loadHistory() async {
        records = await recycler.history()
        unresolvedMoves = await recycler.unresolvedMoves
    }

    func stopMoving() {
        guard moving else { return }
        moveStatus = "正在停止…"
        moveJob?.cancel()
    }

    func apply(_ plan: MovePlan) {
        guard !busy, reviewPlan?.id == plan.id else { return }
        var targeted: [TargetedCacheItem] = []
        if let scanID = plan.targetedScan {
            if let scan = targetedPlan, scan.id == scanID {
                targeted = scan.items.filter { targetedSelection.contains($0.id) }
            }
            guard !targeted.isEmpty, targeted.map(\.candidate) == plan.items else {
                reviewPlan = nil
                feedback = Feedback(title: "缓存清单已变化", message: "请重新选择要移动的项目。")
                return
            }
        }
        guard plan.developer.isEmpty || developer.stillApproved(plan) else {
            reviewPlan = nil
            feedback = Feedback(title: "选择已改变", message: "请重新核对工作区和缓存清单。")
            return
        }
        moving = true
        moveStatus = "正在核对并移动…"
        Self.fileOperationInFlight = true
        reviewPlan = nil
        moveJob = Task {
            defer {
                moving = false
                moveJob = nil
                Self.fileOperationInFlight = false
            }
            let restoring = !plan.restoring.isEmpty
            let before = await recycler.history()
            let errors: [String]
            if restoring { errors = await recycler.restore(plan.restoring) }
            else if !targeted.isEmpty {
                let total = targeted.count
                errors = await recycler.moveTargeted(targeted, excluding: generalExclusions, batchID: plan.id) { [weak self] step in
                    guard step == total || step.isMultiple(of: 20) else { return }
                    Task { @MainActor in
                        guard let self, self.moving, self.moveJob?.isCancelled == false else { return }
                        self.moveStatus = "已核对 \(step) / \(total) 项"
                    }
                }
            }
            else if let root = plan.workspace, !plan.developer.isEmpty {
                let beforeFree = DeveloperCapacity.available(root)
                let blocked = excluded + developer.protectedProjects.map { URL(fileURLWithPath: $0) }
                errors = await recycler.moveDeveloper(plan.developer, root: root, excluding: blocked, batchID: plan.id) { [weak self] step in
                    Task { @MainActor in
                        guard let self, self.moving, self.moveJob?.isCancelled == false else { return }
                        self.moveStatus = "已核对 \(step) / \(plan.items.count) 组"
                    }
                }
                let success = await recycler.history().filter { $0.batchID == plan.id }
                developer.receipt = DeveloperReceipt(id: plan.id, planned: plan.items.total, attempted: plan.items.count,
                    before: beforeFree, after: DeveloperCapacity.available(root),
                    moved: success.reduce(0) { $0 + $1.bytes }, count: success.count, warnings: errors)
                developer.invalidate()
                developer.section = .workspace
            }
            else { errors = await recycler.move(plan.items, excluding: generalExclusions) }
            await loadHistory()
            if restoring { refreshCapacity() }
            let previous = Set(before.filter { restoring ? $0.restored : true }.map(\.id))
            let changed = records.filter { !previous.contains($0.id) && $0.restored == restoring }
            let count = changed.count
            if count > 0 || !errors.isEmpty {
                diskLens.reset()
                clearTargeted()
                if plan.targetedScan != nil {
                    targetedBatch = plan.id
                    cleaning = nil
                }
                let lost = Set(changed.map(\.original.path))
                cleaning?.items.removeAll { lost.contains($0.url.path) }
                documents?.items.removeAll { lost.contains($0.url.path) }
                checkDate = nil
                smartFiles = nil
                storage = nil
                if restoring {
                    documents = nil
                    cleaning = nil
                    developer.invalidate()
                }
                inspector.removeMissing()
                if restoring || plan.items.contains(where: { [.application, .leftover].contains($0.kind) }) {
                    focusedApp = nil
                    await inventory.refresh(excluding: generalExclusions)
                }
            }
            if plan.workspace != nil && page == .developer { return }
            let title = restoring ? "已放回 \(count) 项" : "已移入废纸篓 \(count) 项"
            var text = restoring ? "你可以在原位置查看文件。" : "可在清理记录中尝试放回原位。清倒废纸篓后才会释放空间。"
            if !errors.isEmpty {
                text = errors.prefix(6).joined(separator: "\n")
                if errors.count > 6 { text += "\n另有 \(errors.count - 6) 条提示，请重新扫描并核对。" }
            }
            feedback = Feedback(title: title, message: text)
        }
    }
}

extension AppStore {
    private var careHome: URL { careEnvironment.home }

    // Start only from the real app scene, never from previews, tests or CLI commands.
    func scheduleCare() {
        weeklyJob?.cancel()
        weeklyJob = nil
        guard weeklyCare else { return }
        weeklyJob = Task(priority: .background) { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(300), tolerance: .seconds(30)) }
                catch { return }
                guard let self else { return }
                if self.idleCareDue() { self.start(.care, automatic: true) }
            }
        }
    }

    private func idleCareDue() -> Bool {
        let system = ProcessInfo.processInfo
        guard weeklyCare, !NSApp.isActive, NSApp.modalWindow == nil,
              reviewPlan == nil, confirmRelease == nil, feedback == nil, !browserSheet, !mailSheet,
              !inspector.busy, !speed.busy, !speed.session.busy, !network.busy, !network.vpn.busy,
              MaintenanceSession.shared.running == nil, system.thermalState == .nominal,
              let anyInput = CGEventType(rawValue: UInt32.max) else { return false }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        return CareSchedule.due(last: careEnvironment.defaults.object(forKey: "care.last") as? Date,
                                now: Date(), idle: idle, cpu: monitor.recentCPU, pressure: monitor.pressure,
                                constrained: system.isLowPowerModeEnabled)
    }

    private func performCare(id: UUID, automatic: Bool, progress: @escaping @Sendable (String) -> Void) async {
        let before = DeveloperCapacity.available(careHome)
        let skip = generalExclusions
        let running = careEnvironment.liveApps()
        guard !automatic || running != nil else { return }
        status = "正在核对应用状态与缓存格式"
        let capacity = network.capacity
        async let observations = CareProbe.sample(capacity: capacity)
        let scan: SafeCacheReport?
        if let running {
            scan = await SafeCache.scan(home: careHome, excluding: skip, running: running, progress: progress)
        } else { scan = nil }
        guard !Task.isCancelled, taskID == id else { return }
        status = "正在检查内存交换与网络状态"
        let readings = await observations
        guard !Task.isCancelled, taskID == id, !automatic || idleCareDue() else { return }
        var issues = scan == nil ? ["无法核对桌面应用状态，已跳过缓存清理。"] : []
        if let scan, !scan.items.isEmpty {
            beginCareWrite("正在复核缓存…")
            moveJob = job
            issues = await recycler.moveCaches(scan.items, excluding: generalExclusions, careID: id,
                                               progress: careProgress(id, total: scan.items.count, action: "核对"))
            await loadHistory()
            endCareWrite()
            clearTargeted()
            diskLens.reset()
            // A previously scanned parent can now have a different size and stamp.
            cleaning = nil
            documents = nil
            storage = nil
            smartFiles = nil
            checkDate = nil
        }
        if !Task.isCancelled, scan != nil {
            careEnvironment.defaults.set(Date(), forKey: "care.last")
        } else if issues.isEmpty {
            issues.append("已停止。完成的移动仍可在清理记录中查看。")
        }
        care = CareReceipt(id: id, date: .now, automatic: automatic, readings: readings, visited: scan?.visited ?? 0,
                           protected: scan?.skipped ?? [], before: before, after: DeveloperCapacity.available(careHome),
                           issues: issues)
        if !automatic {
            checkDate = nil
            showingCare = true
        }
    }

    private func beginCareWrite(_ message: String) {
        moving = true
        moveStatus = message
        Self.fileOperationInFlight = true
    }

    private func endCareWrite() {
        moving = false
        moveJob = nil
        Self.fileOperationInFlight = false
    }

    private func careProgress(_ id: UUID, total: Int, action: String) -> @Sendable (Int) -> Void {
        { [weak self] step in
            Task { @MainActor [weak self] in
                guard let self, self.taskID == id, self.moving, self.moveJob?.isCancelled == false else { return }
                self.moveStatus = "已\(action) \(step) / \(total) 组"
            }
        }
    }

    func refreshCapacity() {
        care?.after = DeveloperCapacity.available(careHome)
    }

    func release(_ request: CacheReleaseRequest) {
        guard !busy, reviewPlan == nil, !request.entries.isEmpty, request.id == care?.id else { return }
        let ids = Set(request.entries.map(\.id))
        guard ids == Set(records.filter { $0.careID == request.id && $0.canRestore }.map(\.id)) else { return }
        let token = UUID()
        taskID = token
        beginCareWrite("正在核对废纸篓中的缓存…")
        moveJob = Task(priority: .userInitiated) {
            defer { endCareWrite() }
            let issues = await recycler.releaseCaches(careID: request.id, ids: ids, excluding: generalExclusions,
                                                      progress: careProgress(token, total: ids.count, action: "处理"))
            await loadHistory()
            care?.issues = issues
            refreshCapacity()
            if fullScan { cleaning = nil }
            diskLens.reset()
            storage = nil
            if let first = issues.first {
                feedback = Feedback(title: "部分缓存未能处理", message: first + "\n请在「清理记录」核对本批，勿清倒其他文件。")
            }
        }
    }
}
