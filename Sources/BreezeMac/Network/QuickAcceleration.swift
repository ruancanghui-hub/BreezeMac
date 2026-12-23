import AppKit
import BreezeCore

/// Only in RAM. A change to the installation path or a different running instance
/// needs a new review, even if it reports the same bundle identifier.
struct QuickAppKey: Hashable {
    let identifier: String
    let url: URL
    let launch: Date
    let pid: pid_t

    @MainActor init?(_ row: AppTrafficProbe.Row) {
        guard let identifier = row.item.app.bundleIdentifier, !identifier.isEmpty,
              let url = row.item.app.bundleURL, let launch = row.item.launch else { return nil }
        self.identifier = identifier
        self.url = url
        self.launch = launch
        self.pid = row.id
    }
}

struct QuickReview: Identifiable {
    let id: UUID
    let goal: NetworkGoal
    let apps: [AppTrafficProbe.Row]
    let inventory: VergeInventory?
    var verification: RouteVerification { goal == .download ? .download : .interactive }
}

struct QuickGrant {
    let goal: NetworkGoal
    let apps: Set<QuickAppKey>
    let routes: QuickRouteGrant?

    @MainActor func resolve(_ review: QuickReview) -> (apps: [AppTrafficProbe.Row], route: RouteChoice?)? {
        guard goal == review.goal, goal != .download else { return nil }
        let rows = review.apps.filter { row in QuickAppKey(row).map(apps.contains) ?? false }
        let route = review.inventory.flatMap { routes?.resolve(in: $0) }
        if routes != nil && route == nil { return nil }
        guard !rows.isEmpty || route != nil else { return nil }
        return (rows, route)
    }
}

struct QuickSummary {
    var meter: LinkTraffic?
    var title: String
    var detail: String
    var applied = false

    static func initial(_ plan: NetworkBoostPlan, meter: LinkTraffic?, inventory: VergeInventory?,
                        pendingUndo: Bool, choices: Int) -> QuickSummary {
        let report = plan.report
        let description: (String, String)
        if !plan.linkConsistent {
            description = ("连接条件变化，未调整", "请保持同一网络再试。")
        } else if report.link.weakSignal {
            description = ("Wi-Fi 信号偏弱", "请先靠近路由器或接网线，再点一键智能加速。")
        } else if report.difference(from: report) == nil {
            description = ("网页样本不足，未调整", "两站请求成功 \(report.check.successful)/6。请确认浏览器能访问测试站点，并检查代理或联网权限。")
        } else if choices > 0 || inventory?.groups.isEmpty == false {
            description = ("有可试用的加速选项", "只处理你允许的应用和节点，未选择的项目保持原样。")
        } else if pendingUndo {
            description = ("已保留上次线路选择", "如要重新选线，请在「VPN 线路优选」先恢复原节点或结束上次对比。")
        } else if report.link.isConstrained == true || report.link.isExpensive == true {
            description = ("低数据或计费网络", "已跳过自动选线与大流量测试。可查看下方的本机网络状态。")
        } else if plan.policy.goal == .call {
            description = ("未发现可释放的上传占用", "会议模式不会切换节点，避免中断通话。")
        } else if (meter?.errors ?? 0) > 0 {
            description = ("网卡出现新增错误", "请换近距离 Wi-Fi 或有线连接复测。接口错误不能直接换算成丢包率。")
        } else if plan.rows == nil {
            description = ("未取得应用流量，未调整", "无法核实占网应用。可在活动监视器中查看传输，VPN 可使用「手动对比」。")
        } else if inventory == nil {
            description = ("本轮未调整", "没有可安全退出的持续传输应用。未取得可用的 Clash 手动组，可在下方手动对比。")
        } else {
            description = ("当前没有可自动调整的项目", "未发现可退出的持续传输应用或可选手动组。可在空闲时做满载测速。")
        }
        return QuickSummary(meter: meter, title: description.0, detail: description.1)
    }
}
