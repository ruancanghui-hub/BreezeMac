import SwiftUI
import BreezeCore

@MainActor final class AppStore: ObservableObject {
    @Published var page: Page = .home {
        didSet { if page != .performance { performanceSection = .speed } }
    }
    @Published var performanceSection: PerformanceSection = .speed
    @Published var active: Operation?
    @Published var status = ""
    @Published var step = 0
    @Published var cleaning: ScanReport?
    @Published var documents: ScanReport?
    @Published var storage: ScanReport?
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
    let monitor: SystemMonitor
    let speed: SpeedController
    let network: NetworkController

    init(network: NetworkController? = nil) {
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
    private let recycler = TrashService()
    private var job: Task<Void, Never>?
    private var taskID = UUID()
    static var downloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first! }
    var busy: Bool { active != nil || moving }
    var latest: Date? { UserDefaults.standard.object(forKey: "lastScan") as? Date }

    func cancel() {
        taskID = UUID()
        job?.cancel()
        active = nil
        status = ""
    }

    func start(_ operation: Operation) {
        guard !busy else { return }
        if operation == .smart && inspector.busy {
            feedback = Feedback(title: "防护检查正在运行", message: "请在安全防护中等待检查结束或停止检查。")
            return
        }
        let token = UUID()
        taskID = token
        page = operation.page
        active = operation
        status = "正在准备扫描"
        step = 0
        let skip = excluded, paths = roots
        let defaults = UserDefaults.standard
        let limit = Int64(defaults.object(forKey: "largeMB") as? Int ?? 100) * 1_000_000
        let days = defaults.object(forKey: "oldDays") as? Int ?? 180
        let onUpdate: @Sendable (String) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                guard let self, self.taskID == token, self.active != nil else { return }
                self.status = value
            }
        }
        job = Task(priority: .utility) {
            defer {
                if self.taskID == token {
                    self.active = nil
                    self.status = ""
                }
            }
            switch operation {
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
        } else if kind == .space { page = .map }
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
        storage = nil
        mapTrail = path
        start(.map)
    }

    func changeExclusions(_ folders: [URL]) {
        guard !busy else { return }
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

    func loadHistory() async { records = await recycler.history() }

    func apply(_ plan: MovePlan) {
        guard !busy else { return }
        moving = true
        reviewPlan = nil
        Task {
            let restoring = !plan.restoring.isEmpty
            let before = await recycler.history()
            let errors: [String]
            if restoring { errors = await recycler.restore(plan.restoring) }
            else { errors = await recycler.move(plan.items, excluding: excluded) }
            await loadHistory()
            let previous = Set(before.filter { restoring ? $0.restored : true }.map(\.id))
            let changed = records.filter { !previous.contains($0.id) && $0.restored == restoring }
            let count = changed.count
            if count > 0 || !errors.isEmpty {
                let lost = Set(changed.map(\.original.path))
                cleaning?.items.removeAll { lost.contains($0.url.path) }
                documents?.items.removeAll { lost.contains($0.url.path) }
                checkDate = nil
                smartFiles = nil
                storage = nil
                if restoring { documents = nil; cleaning = nil }
                inspector.removeMissing()
                if restoring || plan.items.contains(where: { [.application, .leftover].contains($0.kind) }) {
                    await inventory.refresh(excluding: excluded)
                }
            }
            moving = false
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
