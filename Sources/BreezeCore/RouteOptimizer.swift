import Foundation

/// A selector change is the only mutation this feature is allowed to request.
public protocol RouteService: Sendable {
    func inventory() async throws -> VergeInventory
    func delay(node: String, target: WebTarget) async throws -> Int
    func select(group: String, node: String) async throws
}
extension VergeClient: RouteService {}

/// Keep the group identity separate from the mutable order of the latency history.
public struct RouteChoice: Sendable {
    public let group: VergeGroup
    public let mode: String
    public let tun: Bool?
    public let candidates: [String]

    public init?(inventory: VergeInventory, group: VergeGroup, candidates: [String]) {
        guard inventory.groups.contains(group), ["global", "rule"].contains(inventory.mode),
              group.nodes.contains(group.current), (1...3).contains(candidates.count),
              Set(candidates).count == candidates.count, !candidates.contains(group.current),
              candidates.allSatisfy(group.nodes.contains) else { return nil }
        self.group = group
        self.mode = inventory.mode
        self.tun = inventory.tun
        self.candidates = candidates
    }

    func matches(_ state: VergeInventory, expected: String) -> Bool {
        guard mode == state.mode, tun == state.tun,
              let live = state.groups.first(where: { $0.name == group.name }) else { return false }
        return live.current == expected && Set(live.nodes) == Set(group.nodes)
    }
}

public struct RoutePlan: Sendable {
    public let choice: RouteChoice
    public let trials: [RouteTrial]
    public let link: NetworkLinkSnapshot
    let completed: Date
    public internal(set) var verification: RouteVerification = .manual

    public var recommended: RouteTrial? {
        guard let baseline = trials.first(where: { $0.name == choice.group.current }) else { return nil }
        if verification == .download {
            return RouteTrial.downloadCandidate(current: baseline, alternatives: trials)
        }
        if verification == .interactive {
            return RouteTrial.quickRecommendation(current: baseline, alternatives: trials)
        }
        return RouteTrial.recommendation(current: baseline, alternatives: trials)
    }

    public var canTry: Bool {
        recommended != nil && verification.allows(link, tunnel: choice.tun)
    }
}

public struct RouteReceipt: Sendable {
    public let choice: RouteChoice
    public let selected: String

    public func stillSelected(in inventory: VergeInventory) -> Bool {
        choice.matches(inventory, expected: selected)
    }
}

public struct RouteOutcome: Sendable {
    public enum Status: Sendable { case retained, restored, unconfirmed }
    public let status: Status
    public let receipt: RouteReceipt
    public let before: NetworkAssessment
    public let after: NetworkAssessment?
    public let verification: RouteVerification
    public let priorMbps: Double?
    public let trialMbps: Double?
}

/// No persistent history. The user chooses the alternatives and separately
/// approves a trial. One short comparison never justifies changing a split rule.
public struct RouteOptimizer: Sendable {
    public enum Failure: LocalizedError {
        case changed, expired, unavailable, unreliable, notConfirmed
        public var errorDescription: String? {
            switch self {
            case .changed: "连接、策略组或当前节点已改变。请重新读取线路。"
            case .expired: "测速结果已超过两分钟，请重新比较。"
            case .unavailable: "未找到符合条件的可用线路，已保留当前选择。"
            case .unreliable: "本机网页检测失败或网络不稳定，未切换节点。"
            case .notConfirmed: "无法确认是否已恢复。请在 Clash Verge 中核对当前节点。"
            }
        }
    }
    public enum Phase: Sendable { case baseline, switching, checking, restoring }

    private let download: @Sendable () async throws -> Double
    private let service: any RouteService
    private let link: @Sendable () async -> NetworkLinkSnapshot
    private let check: @Sendable () async throws -> NetworkAssessment

    public init(service: any RouteService,
                link: @escaping @Sendable () async -> NetworkLinkSnapshot,
                download: @escaping @Sendable () async throws -> Double = { try await LoadedQualityTest.downloadCheck() },
                check: @escaping @Sendable () async throws -> NetworkAssessment) {
        self.download = download
        self.service = service
        self.link = link
        self.check = check
    }

    public func inventory() async throws -> VergeInventory { try await service.inventory() }

    /// Test the same site at the same time on at most four nodes. Alternate target order.
    public func measure(_ choice: RouteChoice, verification: RouteVerification = .manual,
                        progress: @Sendable (Int) async -> Void = { _ in }) async throws -> RoutePlan {
        try Task.checkCancellation()
        let start = await link()
        let current = choice.group.current
        guard choice.matches(try await inventory(), expected: current) else { throw Failure.changed }
        let names = [current] + choice.candidates
        var samples = Array(repeating: [WebTarget: [Int?]](), count: names.count)
        for round in 0..<RouteTrial.rounds {
            let sites: [WebTarget] = round.isMultiple(of: 2) ? [.apple, .microsoft] : [.microsoft, .apple]
            for (index, site) in sites.enumerated() {
                try Task.checkCancellation()
                await progress(round * 2 + index + 1)
                try Task.checkCancellation()
                try await withThrowingTaskGroup(of: (Int, Int?).self) { tasks in
                    for (slot, name) in names.enumerated() {
                        tasks.addTask {
                            try Task.checkCancellation()
                            let elapsed = try? await service.delay(node: name, target: site)
                            try Task.checkCancellation()
                            return (slot, elapsed)
                        }
                    }
                    for try await (slot, elapsed) in tasks {
                        samples[slot][site, default: []].append(elapsed)
                    }
                }
            }
        }
        try Task.checkCancellation()
        let end = await link()
        guard NetworkAssessment.similar(start, end), start.weakSignal == end.weakSignal,
              choice.matches(try await inventory(), expected: current) else { throw Failure.changed }
        try Task.checkCancellation()
        let trials = names.indices.map {
            RouteTrial(name: names[$0], apple: samples[$0][.apple] ?? [], microsoft: samples[$0][.microsoft] ?? [])
        }
        return RoutePlan(choice: choice, trials: RouteTrial.ranked(trials), link: end, completed: Date(), verification: verification)
    }

    private func requireFresh(_ plan: RoutePlan) throws {
        guard (0...120).contains(Date().timeIntervalSince(plan.completed)) else { throw Failure.expired }
    }

    /// Require a complete baseline over the Mac's actual route, independent of the node probe.
    /// After a write, any failure to establish an improvement triggers guarded recovery.
    public func tryRecommended(_ plan: RoutePlan,
                               phase: @Sendable (Phase) async -> Void = { _ in }) async throws -> RouteOutcome {
        try Task.checkCancellation()
        try requireFresh(plan)
        let choice = plan.choice
        guard plan.canTry, let candidate = plan.recommended,
              choice.candidates.contains(candidate.name) else { throw Failure.unavailable }
        await phase(.baseline)
        var priorMbps: Double?
        var trialMbps: Double?
        if plan.verification == .download {
            let active = await link()
            guard NetworkAssessment.similar(active, plan.link),
                  plan.verification.allows(active, tunnel: choice.tun),
                  choice.matches(try await inventory(), expected: choice.group.current)
            else { throw Failure.changed }
            priorMbps = try await download()
            guard let priorMbps, priorMbps.isFinite, priorMbps > 0 else { throw Failure.unreliable }
            try Task.checkCancellation()
        }
        let before = try await check()
        guard !before.changed, NetworkAssessment.similar(plan.link, before.link), !before.link.weakSignal,
              before.difference(from: before) != nil else { throw Failure.unreliable }
        await phase(.switching)
        try Task.checkCancellation()
        let latest = await link()
        guard NetworkAssessment.similar(plan.link, latest), !latest.weakSignal,
              choice.matches(try await inventory(), expected: choice.group.current) else { throw Failure.changed }
        try requireFresh(plan)
        let receipt = RouteReceipt(choice: choice, selected: candidate.name)
        try Task.checkCancellation()
        var after: NetworkAssessment?
        do {
            try await service.select(group: choice.group.name, node: receipt.selected)
            guard choice.matches(try await inventory(), expected: receipt.selected) else { throw Failure.changed }
            await phase(.checking)
            let sample = try await check()
            after = sample
            try Task.checkCancellation()
            if plan.verification == .download {
                guard sample.difference(from: before) != nil,
                      plan.verification.allows(sample.link, tunnel: choice.tun),
                      choice.matches(try await inventory(), expected: receipt.selected)
                else { throw Failure.changed }
                let active = await link()
                guard NetworkAssessment.similar(sample.link, active),
                      plan.verification.allows(active, tunnel: choice.tun) else { throw Failure.changed }
                try Task.checkCancellation()
                trialMbps = try await download()
                let end = await link()
                guard NetworkAssessment.similar(sample.link, end),
                      plan.verification.allows(end, tunnel: choice.tun) else { throw Failure.changed }
            }
            if plan.verification.accepts(before, sample, tunnel: choice.tun, oldMbps: priorMbps, newMbps: trialMbps),
               choice.matches(try await inventory(), expected: receipt.selected) {
                try Task.checkCancellation()
                return .init(status: .retained, receipt: receipt, before: before, after: sample,
                             verification: plan.verification, priorMbps: priorMbps, trialMbps: trialMbps)
            }
        } catch {
            // A lost response does not tell us whether a selector write reached the service.
        }
        await phase(.restoring)
        // Cancellation of the measurement must not cancel the cleanup read-back.
        let restored = await Task { (try? await restore(receipt)) != nil }.value
        return .init(status: restored ? .restored : .unconfirmed, receipt: receipt, before: before, after: after,
                     verification: plan.verification, priorMbps: priorMbps, trialMbps: trialMbps)
    }

    /// Never overwrite an intervening manual change, even during auto-recovery.
    public func restore(_ receipt: RouteReceipt) async throws {
        let state = try await inventory()
        let choice = receipt.choice
        if choice.matches(state, expected: choice.group.current) { return }
        guard choice.matches(state, expected: receipt.selected) else { throw Failure.changed }
        try Task.checkCancellation()
        try await service.select(group: choice.group.name, node: choice.group.current)
        guard choice.matches(try await inventory(), expected: choice.group.current) else { throw Failure.notConfirmed }
    }
}
