import AppKit
import BreezeCore
import Combine

/// Keeps the last two completed web checks in RAM. No timer, polling or auto-tuning.
@MainActor
final class NetworkController: ObservableObject {
    @Published private(set) var link: NetworkLinkSnapshot?
    @Published private(set) var current: NetworkAssessment?
    @Published private(set) var previous: NetworkAssessment?
    @Published private(set) var round: Int?
    @Published private(set) var message: String?
    @Published private(set) var updating = false
    @Published private(set) var repairing = false
    @Published var goal = NetworkGoal.browsing
    @Published private(set) var plan: NetworkBoostPlan?
    @Published private(set) var boostStage: String?
    @Published private(set) var actionNotes: [String] = []
    @Published private(set) var quitIDs = Set<UUID>()
    @Published var quickRequested = false
    @Published var quickReview: QuickReview?
    @Published private(set) var quickResult: QuickSummary?
    @Published private(set) var quickGrant: QuickGrant?
    let vpn: VPNRouteController
    private let interfaceProbe: @Sendable () async -> LinkTraffic?
    private(set) var capacity: LinkCapacity?
    typealias TrafficProbe = @MainActor () async throws -> [AppTrafficProbe.Row]
    private let traffic: TrafficProbe
    private let boostLink: () async -> NetworkLinkSnapshot
    private let reviewTraffic: TrafficProbe
    private var work: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    private var generation = UUID()
    private var visible = false
    typealias RoundUpdate = @Sendable (Int) async -> Void
    private let sample: (@escaping RoundUpdate) async throws -> NetworkAssessment

    init(vpn: VPNRouteController? = nil,
         interfaceProbe: @escaping @Sendable () async -> LinkTraffic? = { await LinkTraffic.measure() },
         traffic: @escaping TrafficProbe = { try await AppTrafficProbe.sustained() },
         reviewTraffic: @escaping TrafficProbe = { try await AppTrafficProbe.read() },
         boostLink: @escaping () async -> NetworkLinkSnapshot = { await NetworkLinkProbe.collect() },
         sample: @escaping (@escaping RoundUpdate) async throws -> NetworkAssessment = {
        try await NetworkController.check(progress: $0)
    }) {
        self.vpn = vpn ?? VPNRouteController()
        self.interfaceProbe = interfaceProbe
        self.sample = sample
        self.traffic = traffic
        self.boostLink = boostLink
        self.reviewTraffic = reviewTraffic
    }

    var measuring: Bool { round != nil }
    var busy: Bool { measuring || repairing }
    var difference: Double? {
        guard let previous else { return nil }
        return current?.difference(from: previous)
    }

    func enter() {
        visible = true
        readLink()
    }

    func leave() {
        visible = false
        vpn.stop()
        refresh?.cancel()
        updating = false
        cancel()
    }

    func readLink() {
        guard !busy else { return }
        refresh?.cancel()
        updating = true
        refresh = Task {
            let snapshot = await NetworkLinkProbe.collect()
            guard !Task.isCancelled else { return }
            link = snapshot
            updating = false
        }
    }

    func start(afterRefresh: Bool = false) {
        guard !busy, MaintenanceSession.shared.running == nil else { return }
        refresh?.cancel()
        updating = false
        let id = UUID()
        generation = id
        quickResult = nil
        if !afterRefresh { message = nil }
        plan = nil
        actionNotes = []
        round = 0
        work = Task {
            defer {
                if generation == id {
                    round = nil
                    work = nil
                }
            }
            do {
                let report = try await sample { [weak self] n in
                    await self?.setRound(n, id: id)
                }
                try Task.checkCancellation()
                guard generation == id else { return }
                previous = current
                current = report
                link = report.link
            } catch {
                if !Task.isCancelled { message = "本次检测未完成，保留上次结果。" }
            }
        }
    }

    nonisolated static func check(progress: @Sendable (Int) async -> Void = { _ in }) async throws -> NetworkAssessment {
        let start = await NetworkLinkProbe.collect()
        let check = try await WebProbe.run(progress: progress)
        let end = await NetworkLinkProbe.collect()
        try Task.checkCancellation()
        return NetworkAssessment(check: check, start: start, end: end)
    }

    private func setRound(_ n: Int, id: UUID) {
        if id == generation { round = n }
    }

    func cancel() {
        guard measuring else { return }
        // A write may have landed. Let the transaction read back and recover
        // before making another network change available.
        if vpn.busy && VPNRouteController.changeInFlight {
            if vpn.canCancel {
                work?.cancel()
                boostStage = "正在停止并核对线路"
            }
            return
        }
        quickReview = nil
        quickResult = nil
        generation = UUID()
        work?.cancel()
        work = nil
        round = nil
        let wasBoosting = boostStage != nil
        boostStage = nil
        message = (wasBoosting ? "已停止提速。已发出的退出请求仍可能生效。" : "已停止检测。") + (current == nil ? "" : "下方保留上次完成的结果。")
    }

    func resetForRouteChange() {
        guard !busy else { return }
        clear()
        capacity = nil
        refresh?.cancel()
        updating = false
        link = nil
    }

    func clear() {
        guard !busy else { return }
        previous = nil
        plan = nil
        quickReview = nil
        quickResult = nil
        actionNotes = []
        current = nil
        message = nil
    }

    func repair() {
        guard !busy, let current, let link, current.canRefreshDNS(on: link),
              MaintenanceSession.shared.running == nil else {
            message = "状态已变化或结果已过期，请重新检测。"
            return
        }
        refresh?.cancel()
        updating = false
        repairing = true
        message = nil
        // Recheck eligibility before initiating the existing fixed, authorized maintenance command.
        Task {
            let latest = await NetworkLinkProbe.collect()
            self.link = latest
            let session = MaintenanceSession.shared
            guard visible, current.canRefreshDNS(on: latest), session.running == nil else {
                repairing = false
                message = "网络环境已变化或维护任务正忙，未刷新 DNS。请稍后重新检测。"
                return
            }
            session.perform(.dns) { [weak self] result in
                guard let self else { return }
                self.repairing = false
                if result.error {
                    self.message = "DNS 刷新未完成或授权已取消，未发起复测。"
                    return
                }
                self.message = self.visible ? "已刷新本机 DNS 缓存，首次查询可能稍慢。" : "已刷新本机 DNS 缓存，可手动复测。"
                if self.visible { self.start(afterRefresh: true) }
            }
        }
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension"),
           NSWorkspace.shared.open(url) { return }
        message = "请手动打开「系统设置 → 网络」。"
    }

    func openActivityMonitor() {
        if !NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")) {
            message = "请手动打开「应用程序 → 实用工具 → 活动监视器 → 网络」。"
        }
    }

    func wirelessDiagnostics() {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/Applications/Wireless Diagnostics.app")
        if !NSWorkspace.shared.open(url) {
            message = "按住 Option 点按菜单栏 Wi-Fi 图标，再选「打开无线诊断」。"
        }
    }
}

struct NetworkBoostPlan: Identifiable {
    let id = UUID()
    let report: NetworkAssessment
    let baseline: NetworkAssessment?
    let policy: BoostPolicy
    let rows: [AppTrafficProbe.Row]?
    let linkConsistent: Bool
    let closedCount: Int
    let observed: TrafficSample.Rate?
    let priorObserved: TrafficSample.Rate?

    var canAct: Bool { linkConsistent && report.canRelieveTraffic }
    var evidence: BoostEvidence? {
        guard let baseline else { return nil }
        return linkConsistent ? .compare(before: baseline, after: report) : .insufficient
    }
}

extension NetworkController {
    func rememberCapacity(_ reading: LinkCapacity?) { capacity = reading }

    /// Start and recheck share a measurement pipeline. A scan never has permission to quit.
    func boost(_ goal: NetworkGoal, speed: SpeedController,
               reviewing id: UUID? = nil, selected: Set<pid_t> = [], quick: Bool = false) {
        guard !busy, !vpn.busy, !speed.busy, !speed.session.busy, quickReview == nil,
              !quick || (id == nil && selected.isEmpty && visible),
              MaintenanceSession.shared.running == nil else { return }
        let old = id == nil ? nil : plan
        guard id == old?.id, old == nil || old?.policy.goal == goal,
              selected.isEmpty || (old?.canAct == true && selected.count <= 3) else { return }
        let targets = old?.rows?.filter { selected.contains($0.id) } ?? []
        guard targets.count == selected.count else { return }
        quickResult = nil
        refresh?.cancel()
        updating = false
        actionNotes = []
        message = nil
        round = 0
        boostStage = targets.isEmpty ? "正在分析持续传输" : "正在复核所选应用"
        let token = UUID()
        generation = token
        work = Task {
            defer {
                if generation == token {
                    round = nil
                    boostStage = nil
                    work = nil
                }
            }
            do {
                try Task.checkCancellation()
                var closed = 0
                if let old, !targets.isEmpty {
                    closed = try await release(targets, plan: old, speed: speed)
                    try Task.checkCancellation()
                    guard closed > 0 else {
                        message = "没有确认退出的应用。请重新检查占用或在原应用内暂停传输。"
                        return
                    }
                }
                boostStage = old == nil ? "正在分析持续传输" : "正在复测网页和应用流量"
                let (measured, meter) = try await observe(goal, old: old, closed: closed, token: token,
                                                          measureInterface: quick)
                if quick { try await prepareQuick(measured, meter: meter, speed: speed, token: token) }
            } catch {
                if generation == token, !Task.isCancelled {
                    message = "检测未完成，保留上次结果。可重新检测，已退出的应用可从下方重开。"
                }
            }
        }
    }

    private func observe(_ goal: NetworkGoal, old: NetworkBoostPlan?, closed: Int,
                         token: UUID, measureInterface: Bool) async throws -> (NetworkBoostPlan, LinkTraffic?) {
        // Observe the path across the full traffic window, not only the shorter HEAD checks.
        let first = await boostLink()
        try Task.checkCancellation()
        async let observations = optionalTraffic()
        let probe = interfaceProbe
        async let local: LinkTraffic? = measureInterface ? probe() : nil
        let report = try await sample { [weak self] n in
            await self?.setRound(n, id: token)
        }
        let readings = await observations
        let meter = await local
        let last = await boostLink()
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        let consistent = !report.changed && NetworkAssessment.similar(first, report.link) &&
            NetworkAssessment.similar(report.link, last)
        let policy = BoostPolicy(goal, link: report.link, capacity: consistent ? capacity : nil)
        let ranked = readings?.filter { policy.relevant($0.rate) }.sorted {
            let a = policy.priority($0.rate), b = policy.priority($1.rate)
            return a == b ? $0.id < $1.id : a > b
        }
        let baseline = old?.linkConsistent == true ? old?.report : nil
        let total = readings?.reduce(into: TrafficSample.Rate()) { total, row in
            total.received += row.rate.received
            total.sent += row.rate.sent
        }
        let result = NetworkBoostPlan(report: report, baseline: baseline, policy: policy, rows: ranked,
                                linkConsistent: consistent, closedCount: closed,
                                observed: total, priorObserved: old?.observed)
        plan = result
        link = last
        previous = baseline
        current = report
        return (result, meter)
    }

    private func optionalTraffic() async -> [AppTrafficProbe.Row]? {
        do { return try await traffic() }
        catch { return nil }
    }

    private func release(_ targets: [AppTrafficProbe.Row], plan: NetworkBoostPlan,
                         speed: SpeedController) async throws -> Int {
        let start = await boostLink()
        try Task.checkCancellation()
        guard plan.report.permitsAction(on: start) else {
            actionNotes = ["样本已过期或连接有变化，已跳过退出。"]
            return 0
        }
        // Re-read actual byte counters after confirmation. An already completed transfer
        // should never be a reason to quit an idle app.
        var count = 0
        for target in targets {
            try Task.checkCancellation()
            boostStage = "正在复核「\(target.item.name)」的传输"
            let current: [AppTrafficProbe.Row]
            do { current = try await reviewTraffic() }
            catch {
                try Task.checkCancellation()
                actionNotes.append("无法复核实时流量，已停止发送退出请求。")
                break
            }
            let path = await boostLink()
            try Task.checkCancellation()
            guard !speed.busy, !speed.session.busy, MaintenanceSession.shared.running == nil,
                  plan.report.permitsAction(on: path), visible,
                  let live = current.first(where: { $0.id == target.id }),
                  live.item.launch == target.item.launch, live.item.app == target.item.app,
                  live.item.app.bundleIdentifier == target.item.app.bundleIdentifier,
                  plan.policy.relevant(live.rate),
                  AppTrafficProbe.reason(target, speed: speed) == nil,
                  AppTrafficProbe.reason(live, speed: speed) == nil else {
                actionNotes.append("\(target.item.name) · 占用降低、状态有变或受到保护，已跳过")
                continue
            }
            boostStage = "正在请求退出「\(target.item.name)」"
            let bundleID = live.item.app.bundleIdentifier
            let closed = await speed.session.run([live.item], protected: speed.protected)
            if closed.contains(live.id),
               let entry = speed.session.reopenable.last(where: { $0.id == bundleID }) {
                quitIDs.insert(entry.eventID)
                count += 1
            }
            try Task.checkCancellation()
            actionNotes.append(contentsOf: speed.session.messages)
        }
        return count
    }

    func restore(_ speed: SpeedController) {
        guard !busy, !speed.busy, !speed.session.busy, !quitIDs.isEmpty else { return }
        let targets = quitIDs
        Task {
            guard !busy, !speed.session.busy, !speed.busy else { return }
            await speed.session.reopenOnly(targets)
            quitIDs.formIntersection(speed.session.reopenable.map(\.eventID))
            actionNotes = speed.session.messages
            quickResult = nil
            message = "重开操作已结束，之前的检测结果仅供参考。"
            plan = nil
            previous = nil
            current = nil
        }
    }
}

extension NetworkController {
    func forgetQuickGrant() { quickGrant = nil }

    private func prepareQuick(_ measured: NetworkBoostPlan, meter: LinkTraffic?,
                              speed: SpeedController, token: UUID) async throws {
        let goal = measured.policy.goal
        let report = measured.report
        let path = report.link
        let valid = measured.linkConsistent && report.difference(from: report) != nil && !path.weakSignal
        let rows = valid && measured.canAct ? (measured.rows ?? []).filter {
            QuickAppKey($0) != nil && AppTrafficProbe.reason($0, speed: speed) == nil
        } : []
        var available: VergeInventory?
        let repeatTrial = vpn.canRepeat && goal == .browsing && quickGrant?.routes != nil
        if valid, goal != .call, (!vpn.canUndo || repeatTrial), path.isExpensive != true, path.isConstrained != true {
            boostStage = "核对可用的 VPN 策略组"
            let method: RouteVerification = goal == .download ? .download : .interactive
            if let state = await vpn.quickInventory(), method.allows(path, tunnel: state.tun) {
                if !vpn.canUndo || quickGrant?.routes?.resolve(in: state) != nil { available = state }
            }
        }
        try Task.checkCancellation()
        guard generation == token, visible else { return }
        quickResult = .initial(measured, meter: meter, inventory: available, pendingUndo: vpn.canUndo,
                               choices: rows.count)
        guard !rows.isEmpty || available?.groups.isEmpty == false else { return }
        let review = QuickReview(id: measured.id, goal: goal, apps: rows, inventory: available)
        if let allowed = quickGrant?.resolve(review) {
            try await runQuick(review, targets: allowed.apps, route: allowed.route, speed: speed, token: token)
        } else {
            quickReview = review
        }
    }

    func approveQuick(_ review: QuickReview, apps: Set<pid_t>, group: String?, nodes: [String],
                      remember: Bool, speed: SpeedController) {
        guard !busy, !vpn.busy, visible, !speed.busy, !speed.session.busy,
              quickReview?.id == review.id, review.id == plan?.id, apps.count <= 3,
              MaintenanceSession.shared.running == nil else { return }
        let targets = review.apps.filter { apps.contains($0.id) }
        guard targets.count == apps.count else { return }
        var choice: RouteChoice?
        if let group {
            guard let inventory = review.inventory,
                  let selected = inventory.groups.first(where: { $0.name == group }),
                  let route = RouteChoice(inventory: inventory, group: selected, candidates: nodes)
            else { return }
            choice = route
        }
        guard !targets.isEmpty || choice != nil else { return }
        quickGrant = remember && review.goal != .download
            ? QuickGrant(goal: review.goal, apps: Set(targets.compactMap(QuickAppKey.init)),
                         routes: choice.map(QuickRouteGrant.init))
            : nil
        quickReview = nil
        round = 0
        let token = UUID()
        generation = token
        boostStage = "复核已允许的项目"
        work = Task {
            defer {
                if token == generation {
                    round = nil
                    boostStage = nil
                    work = nil
                }
            }
            do {
                try await runQuick(review, targets: targets, route: choice, speed: speed, token: token)
            } catch {
                if token == generation && !Task.isCancelled {
                    quickResult?.title = "复测未完成"
                    quickResult?.detail = "请检查连接。已确认退出的应用可在下方重开。"
                }
            }
        }
    }

    func declineQuick() {
        quickReview = nil
        quickResult?.title = "本轮仅检测"
        quickResult?.detail = "没有退出应用或更换线路。可用下方工具手动调整。"
    }

    private func runQuick(_ review: QuickReview, targets: [AppTrafficProbe.Row], route: RouteChoice?,
                          speed: SpeedController, token: UUID) async throws {
        try Task.checkCancellation()
        guard generation == token, visible, let initial = plan, initial.id == review.id,
              !speed.busy, !speed.session.busy, !vpn.busy, MaintenanceSession.shared.running == nil,
              (0...90).contains(Date().timeIntervalSince(initial.report.check.date)) else {
            quickResult?.title = "检测结果已失效"
            quickResult?.detail = "当前任务繁忙或采样已超过 90 秒，请重新加速。"
            return
        }
        var closed = 0
        if !targets.isEmpty {
            closed = try await release(targets, plan: initial, speed: speed)
            try Task.checkCancellation()
            if closed > 0 {
                boostStage = "复测释放带宽后的网络"
                let (_, meter) = try await observe(review.goal, old: initial, closed: closed, token: token,
                                                   measureInterface: true)
                quickResult?.meter = meter
            }
        }
        let prefix = closed > 0 ? "已退出 \(closed) 个应用。" : ""
        quickResult?.applied = closed > 0
        quickResult?.title = closed > 0 ? "已退出 \(closed) 个持续占网的应用" : "已保留当前应用"
        quickResult?.detail = closed > 0 ? "网页复测结果见下方。可重新打开本次退出的应用。" : "应用占用已下降、受到保护或暂时无法核实。"
        guard let route else { return }
        let active = await boostLink()
        try Task.checkCancellation()
        guard generation == token, visible, (!vpn.canUndo || vpn.canRepeat), !vpn.busy, !speed.busy, !speed.session.busy,
              MaintenanceSession.shared.running == nil,
              NetworkAssessment.similar(initial.report.link, active), active.isExpensive != true,
              active.isConstrained != true, review.verification.allows(active, tunnel: route.tun),
              let valid = plan, valid.linkConsistent, valid.report.difference(from: valid.report) != nil else {
            quickResult?.title = "已跳过自动选线"
            quickResult?.detail = prefix + "网络状态或任务发生变化，请确认连接稳定后再试。"
            return
        }
        do {
            let result = try await vpn.optimize(route, verification: review.verification) { [weak self] text in
                guard let self, self.generation == token else { return }
                self.boostStage = text
            }
            guard generation == token else { return }
            guard let result else {
                quickResult?.title = "保留当前线路"
                quickResult?.detail = prefix + "候选节点没有稳定优势或样本不足，未尝试切换。"
                return
            }
            // All pre-change capacity and app rankings refer to the old route.
            capacity = nil
            plan = nil
            current = nil
            previous = nil
            link = nil
            quickResult?.meter = nil
            switch result.status {
            case .retained:
                quickResult?.applied = true
                quickResult?.title = review.goal == .download ? "已保留下载更快的线路" : "已保留网页响应更快的线路"
                quickResult?.detail = prefix + "已通过本机复测。可在「VPN 线路优选」恢复原节点。"
            case .restored:
                quickResult?.title = "已恢复原线路"
                quickResult?.detail = prefix + "未验证到稳定改善。下方列出试用时的结果。"
            case .unconfirmed:
                quickResult?.title = "请在 Clash Verge 核对线路"
                quickResult?.detail = prefix + "无法确认当前节点。请检查原组和原节点。"
            }
            if visible {
                link = await boostLink()
            }
        } catch {
            guard generation == token else { return }
            if Task.isCancelled {
                quickResult?.title = "已停止选线"
                quickResult?.detail = prefix + "没有继续请求切换节点。"
                return
            }
            quickResult?.title = "本次未切换线路"
            quickResult?.detail = prefix + ((error as? LocalizedError)?.errorDescription ?? "未能取得可用的测速结果，请稍后再试。")
        }
    }
}
