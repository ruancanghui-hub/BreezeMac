import Foundation

/// Session-only observations. The link is sampled before and after, without keeping
/// any network identifier. Matching interface types cannot prove it is the same router.
public struct NetworkAssessment: Sendable {
    public let check: WebCheck
    public let link: NetworkLinkSnapshot
    public let changed: Bool

    public init(check: WebCheck, start: NetworkLinkSnapshot, end: NetworkLinkSnapshot) {
        self.check = check
        self.link = end
        self.changed = !Self.similar(start, end)
    }

    private static func similar(_ a: NetworkLinkSnapshot, _ b: NetworkLinkSnapshot) -> Bool {
        a.status == b.status && a.interface == b.interface && a.proxyEnabled == b.proxyEnabled &&
        a.isConstrained == b.isConstrained && a.isExpensive == b.isExpensive && a.supportsDNS == b.supportsDNS
    }

    public func canRefreshDNS(on current: NetworkLinkSnapshot, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(check.date)
        return !changed && Self.similar(link, current) && link.status == .connected &&
            link.supportsDNS == true && link.proxyEnabled == false && !check.hasProxy &&
            !link.weakSignal && !current.weakSignal && check.finding == .resolution && (0...180).contains(age)
    }

    public func difference(from other: Self) -> Double? {
        guard !changed, !other.changed, link.status == .connected, link.interface != .unknown,
              Self.similar(link, other.link), (0...900).contains(check.date.timeIntervalSince(other.check.date))
        else { return nil }
        return check.difference(from: other.check)
    }

    public var title: String { decision.0 }
    public var advice: String { decision.1 }

    private var decision: (String, String) {
        if changed { return ("检测时网络状态发生变化", "等连接稳定后再测，这次结果不参与比较。") }
        if check.finding == .trust {
            return ("安全连接未建立", "检查系统日期和网络登录状态。请保留证书校验，受管理的网络可联系管理员。")
        }
        if link.weakSignal || link.requiresVPN { return (link.title, link.advice) }
        if (link.status == .unknown || (link.status == .connected && link.proxyEnabled == nil)) && check.successful == 0 {
            return ("无法确认网络状态", "当前环境可能限制访问。请在正常登录的 Mac 上打开浏览器确认连接后复测。")
        }
        if check.successful == 0 && (link.status == .offline || link.supportsDNS == false) {
            return (link.title, link.advice)
        }
        if (link.proxyEnabled == true || check.hasProxy) && check.successful < check.readings.count {
            return ("请核对代理与网络连接", "部分请求失败。确认代理服务可用，保留工作网络要求的配置，再换一个网络对比。")
        }
        switch check.finding {
        case .resolution:
            if !canRefreshDNS(on: link, now: check.date) {
                return ("两站都反复解析失败", "先在浏览器确认网络登录，并检查当前网络的访问限制与代理设置。")
            }
            return ("两站都反复解析失败", "先确认已完成网络登录。如其他网站也打不开，可尝试刷新本机 DNS 缓存并复测。")
        case .offline:
            return ("暂时无法联网", "打开网络设置，检查连接与当前应用的联网权限。")
        case .unreachable, .insufficient:
            return ("未取得有效响应", "先在浏览器访问其他网站，检查网络登录、代理与访问限制，再复测。")
        case .partial:
            return ("部分请求未成功", "站点可能限制测试请求。先查看各站结果，再换网络复测，不建议直接修改 DNS。")
        case .slowLookup:
            return ("域名解析耗时偏长", "检查代理、VPN 与当前网络的 DNS 配置，换个网络复测。刷新缓存可能让首次访问更慢。")
        case .waiting:
            return ("网页响应较慢", "先查看占网应用，暂停大文件同步或下载后复测。单个站点慢也可能与服务器有关。")
        case .variable:
            return ("同一网站响应波动较大", "暂停并行传输，换到靠近路由器的位置后复测。仍有卡顿时，可检查满载响应。")
        case .responsive:
            return ("两站响应较稳定", "如果只在下载或开会时卡顿，可查看占网应用，空闲时再做满载测速。")
        case .trust:
            return ("安全连接异常", "检查系统日期和网络设置。")
        }
    }
}
