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
    private var work: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    private var generation = UUID()
    private var visible = false
    typealias RoundUpdate = @Sendable (Int) async -> Void
    private let sample: (@escaping RoundUpdate) async throws -> NetworkAssessment

    init(sample: @escaping (@escaping RoundUpdate) async throws -> NetworkAssessment = {
        try await NetworkController.check(progress: $0)
    }) {
        self.sample = sample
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
        if !afterRefresh { message = nil }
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
        generation = UUID()
        work?.cancel()
        work = nil
        round = nil
        message = "已停止检测。" + (current == nil ? "" : "下方保留上次完成的结果。")
    }

    func clear() {
        guard !busy else { return }
        previous = nil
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

    func wirelessDiagnostics() {
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/Applications/Wireless Diagnostics.app")
        if !NSWorkspace.shared.open(url) {
            message = "按住 Option 点按菜单栏 Wi-Fi 图标，再选「打开无线诊断」。"
        }
    }
}
