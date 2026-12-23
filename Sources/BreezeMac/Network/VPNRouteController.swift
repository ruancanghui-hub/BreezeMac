import BreezeCore
import Combine
import Foundation

/// Owns a single comparison and, while the app remains open, its undo receipt.
@MainActor final class VPNRouteController: ObservableObject {
    @Published private(set) var inventory: VergeInventory?
    @Published private(set) var selected: VergeGroup?
    @Published private(set) var candidates: [String] = []
    @Published private(set) var plan: RoutePlan?
    @Published private(set) var outcome: RouteOutcome?
    @Published private(set) var message: String?
    @Published private(set) var progress: String?
    @Published private(set) var manual: [NetworkAssessment] = []
    private var task: Task<Void, Never>?
    private var cancellable = false
    private let optimizer: RouteOptimizer
    private let sample: @Sendable () async throws -> NetworkAssessment
    static private(set) var changeInFlight = false

    init(service: any RouteService = VergeClient(),
         link: @escaping @Sendable () async -> NetworkLinkSnapshot = { await NetworkLinkProbe.collect() },
         sample: @escaping @Sendable () async throws -> NetworkAssessment = { try await NetworkController.check() }) {
        optimizer = RouteOptimizer(service: service, link: link, check: sample)
        self.sample = sample
    }

    var busy: Bool { progress != nil }
    var canCancel: Bool { busy && cancellable }
    var canUndo: Bool { outcome.map { $0.status != .restored } ?? false }

    private func perform(_ activity: String, changing: Bool = false,
                         work: @escaping @MainActor () async throws -> Void) {
        guard !busy, MaintenanceSession.shared.running == nil else { return }
        message = nil
        if changing { Self.changeInFlight = true }
        progress = activity
        cancellable = !changing
        task = Task {
            defer {
                progress = nil
                if changing { Self.changeInFlight = false }
                cancellable = false
                task = nil
            }
            do {
                try Task.checkCancellation()
                try await work()
            } catch {
                if Task.isCancelled {
                    message = "已停止检测。"
                } else {
                    message = (error as? LocalizedError)?.errorDescription ?? "暂时无法完成检测，请稍后再试。"
                }
                if changing { plan = nil }
            }
        }
    }

    func stop() {
        guard canCancel else { return }
        task?.cancel()
    }

    func reset() {
        guard !busy else { return }
        inventory = nil
        selected = nil
        candidates = []
        plan = nil
        message = nil
        manual = []
        if !canUndo { outcome = nil }
    }

    func read() {
        guard !busy, !canUndo else { return }
        reset()
        perform("正在读取 Clash Verge 的策略组") { [self] in
            let list = try await optimizer.inventory()
            try Task.checkCancellation()
            inventory = list
            if let group = list.groups.first { choose(group) }
            else {
                message = list.mode == "direct" ? "当前为直连模式，未更改分流。"
                    : "没有可比较的手动策略组。自动选择、直连和中继组保持原样，可使用手动对比。"
            }
        }
    }

    func pickGroup(_ name: String) {
        guard !busy, let group = inventory?.groups.first(where: { $0.name == name }) else { return }
        choose(group)
    }

    private func choose(_ group: VergeGroup) {
        selected = group
        candidates = Array(group.nodes.filter { $0 != group.current }.prefix(3))
        plan = nil
        message = nil
    }

    func toggle(_ node: String) {
        guard !busy, let selected, selected.nodes.contains(node), selected.current != node else { return }
        if candidates.contains(node) { candidates.removeAll { $0 == node } }
        else if candidates.count < 3 { candidates.append(node) }
        plan = nil
        message = nil
    }

    func compare() {
        guard !busy, !canUndo, let inventory, let selected,
              let choice = RouteChoice(inventory: inventory, group: selected, candidates: candidates) else { return }
        plan = nil
        perform("正在核对当前线路") { [self] in
            let result = try await optimizer.measure(choice) { [weak self] step in
                await self?.update("正在比较 \(choice.candidates.count + 1) 条线路 · \(step)/6")
            }
            try Task.checkCancellation()
            plan = result
        }
    }

    private func update(_ text: String) { progress = text }

    /// This function is called only by the confirmation button for the displayed choice.
    func apply(_ approved: RoutePlan) {
        guard !busy, !canUndo, let plan, plan.choice.group == approved.choice.group,
              plan.choice.candidates == approved.choice.candidates, plan.trials == approved.trials,
              plan.canTry else { return }
        perform("测量切换前的网页响应", changing: true) { [self] in
            let result = try await optimizer.tryRecommended(plan) { [weak self] stage in
                await self?.setPhase(stage)
            }
            inventory = nil
            selected = nil
            candidates = []
            self.plan = nil
            outcome = result
        }
    }

    private func setPhase(_ stage: RouteOptimizer.Phase) {
        switch stage {
        case .baseline:
            cancellable = true
            progress = "正在测量切换前的网页响应"
        case .switching:
            cancellable = false
            progress = "复核当前线路并切换节点"
        case .checking: progress = "正在用 Mac 实际连接复测"
        case .restoring: progress = "正在核对并恢复原节点"
        }
    }

    func undo() {
        guard !busy, canUndo, let outcome else { return }
        perform("正在核对并恢复原节点", changing: true) { [self] in
            try await optimizer.restore(outcome.receipt)
            self.outcome = nil
            message = "已确认恢复到「\(outcome.receipt.choice.group.current)」。"
        }
    }

    /// Drop only the in-memory undo receipt. Never change nodes on dismissal.
    func finish() {
        guard !busy else { return }
        outcome = nil
        reset()
    }

    func measureManually() {
        guard !busy, !canUndo else { return }
        if manual.count != 1 { reset() }
        perform(manual.isEmpty ? "记录当前线路网页响应" : "正在复测手动调整后的线路") { [self] in
            let result = try await sample()
            try Task.checkCancellation()
            if manual.isEmpty, result.difference(from: result) == nil {
                message = "首次检测缺少可比样本。请确认网络连接后重试。"
                return
            }
            manual.append(result)
        }
    }
}
