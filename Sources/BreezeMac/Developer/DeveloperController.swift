import SwiftUI
import BreezeCore
import UniformTypeIdentifiers

enum DeveloperSection: String, CaseIterable {
    case buildCache = "构建清理", workspace = "项目缓存", usage = "空间变化", xcode = "Xcode 与模拟器", performance = "开发时卡顿"
}

struct DeveloperReceipt {
    let id: UUID
    let planned: Int64
    let attempted: Int
    let before: Int64?
    var after: Int64?
    let moved: Int64
    let count: Int
    let warnings: [String]
}

@MainActor final class DeveloperController: ObservableObject {
    @Published var section: DeveloperSection = .buildCache
    @Published private(set) var root: URL?
    @Published private(set) var report: DeveloperReport?
    @Published private(set) var protectedProjects: Set<String>
    @Published private(set) var limit = 30
    @Published private(set) var overrides: [String: Int] = [:]
    @Published private(set) var selected: Set<String> = []
    @Published private(set) var trend: DeveloperTrends
    @Published private(set) var scanned: Date?
    @Published var receipt: DeveloperReceipt?
    @Published var weeklyEnabled: Bool {
        didSet { defaults.set(weeklyEnabled, forKey: "dev.weekly") }
    }
    @Published var snooze: Date? {
        didSet { defaults.set(snooze, forKey: "dev.snooze") }
    }
    private let defaults: UserDefaults

    let permitsLocation: (URL) -> Bool

    init(defaults: UserDefaults = .standard, permitsLocation: @escaping (URL) -> Bool = TrashService.supportsDeveloperProject) {
        self.permitsLocation = permitsLocation
        self.defaults = defaults
        root = defaults.string(forKey: "dev.root").map { URL(fileURLWithPath: $0, isDirectory: true) }
        protectedProjects = Set(defaults.stringArray(forKey: "dev.protected") ?? [])
        weeklyEnabled = defaults.bool(forKey: "dev.weekly")
        snooze = defaults.object(forKey: "dev.snooze") as? Date
        trend = defaults.data(forKey: "dev.trend").flatMap { try? JSONDecoder().decode(DeveloperTrends.self, from: $0) } ?? DeveloperTrends()
    }

    var reminder: Bool {
        guard weeklyEnabled, root != nil, let last = trend.days.last else { return false }
        return last.date.timeIntervalSinceNow < -604800 && (snooze ?? .distantPast) < Date()
    }

    var generalProtection: [URL] {
        protectedProjects.map { URL(fileURLWithPath: $0) } + [root].compactMap { $0 }
    }

    func switchRoot(_ url: URL?) {
        // Preserve the physical path. Foundation rewrites /private/var to a symlink.
        let path = url
        if path?.path != root?.path {
            clearTrend()
            overrides = [:]
            limit = 30
            receipt = nil
        }
        root = path
        defaults.set(path?.path, forKey: "dev.root")
        invalidate()
    }

    func clearTrend() {
        trend = DeveloperTrends()
        defaults.removeObject(forKey: "dev.trend")
        snooze = nil
    }

    func invalidate() {
        report = nil
        selected.removeAll()
        scanned = nil
    }

    func finish(_ result: DeveloperReport, at date: Date = Date()) {
        guard result.root.path == root?.path else { return }
        selected = []
        scanned = date
        report = result
        guard result.complete || !result.projects.isEmpty else { return }
        trend.record(.init(date: date, totals: result.totals, partial: !result.complete))
        defaults.set(try? JSONEncoder().encode(trend), forKey: "dev.trend")
        snooze = nil
    }

    func protect(_ path: String, enabled: Bool) {
        if enabled { protectedProjects.insert(path) } else { protectedProjects.remove(path) }
        overrides[path] = nil
        selected = selected.filter { !$0.hasPrefix(path + "/") }
        defaults.set(protectedProjects.sorted(), forKey: "dev.protected")
    }

    func change(_ days: Int, for project: DeveloperProject? = nil) {
        guard [14, 30].contains(days) else { return }
        if let project {
            overrides[project.id] = days == limit ? nil : days
            selected = selected.filter { !$0.hasPrefix(project.id + "/") }
        } else {
            limit = days
            overrides = [:]
            selected = []
        }
    }

    func days(_ project: DeveloperProject) -> Int { overrides[project.id] ?? limit }

    func groups(_ project: DeveloperProject, trial: Int? = nil) -> [DeveloperGroup] {
        guard permitsLocation(project.url), !protectedProjects.contains(where: { project.id == $0 || project.id.hasPrefix($0 + "/") }) else { return [] }
        return project.groups(days: trial ?? days(project))
    }

    func estimate(_ trial: Int? = nil) -> (projects: Int, count: Int, bytes: Int64) {
        var projects = 0, count = 0, bytes: Int64 = 0
        for project in report?.projects ?? [] {
            let picks = groups(project, trial: trial)
            if !picks.isEmpty { projects += 1 }
            count += picks.count
            bytes += picks.reduce(0) { $0 + $1.bytes }
        }
        return (projects, count, bytes)
    }

    func choose(_ groups: [DeveloperGroup], selected enabled: Bool) {
        if enabled { selected.formUnion(groups.map(\.id)) }
        else { selected.subtract(groups.map(\.id)) }
    }

    var moves: [DeveloperMove] {
        (report?.projects ?? []).flatMap { project in
            groups(project).filter { selected.contains($0.id) }.map { DeveloperMove(group: $0, days: days(project)) }
        }
    }

    func review(in store: AppStore) {
        let pending = moves
        guard let root, report?.activityWarning == nil, !store.busy, !pending.isEmpty else { return }
        store.reviewPlan = MovePlan(items: pending.map { $0.group.candidate }, restoring: [],
                                    developer: pending, workspace: root)
    }

    func stillApproved(_ plan: MovePlan) -> Bool {
        let approved = moves
        guard let root, plan.workspace?.path == root.path, plan.developer.count == approved.count else { return false }
        return zip(plan.developer, approved).allSatisfy { $0.group == $1.group && $0.days == $1.days }
    }

    func exportSummary() throws {
        guard let report else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "BreezeMac-空间报告.txt"
        panel.allowedContentTypes = [.plainText]
        panel.message = "只导出分类汇总，略去项目名、目录路径和文件名。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var lines = ["BreezeMac · 本机只读估算", (scanned ?? .now).formatted(), "统计占用仅作为复核依据。", ""]
        for days in [30, 14, 7] {
            let e = estimate(days)
            lines.append("\(days) 天 · \(e.projects) 个项目 · \(e.count) 组 · \(Units.bytes(e.bytes))")
        }
        lines.append("当前选择的保留策略 · \(Units.bytes(estimate().bytes)) 可复核")
        lines += report.totals.sorted { $0.value > $1.value }.map { "\($0.key)    \(Units.bytes($0.value))" }
        lines.append("未完整扫描的提示数 · \(report.warnings.count)")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
