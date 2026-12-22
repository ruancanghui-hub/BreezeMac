/// Only local route capabilities and radio telemetry, never an internet speed measurement.
public struct NetworkLinkSnapshot: Equatable, Sendable {
    public enum Status: String, Sendable {
        case unknown = "未知", offline = "路径不可用", needsConnection = "等待连接", connected = "路径可用"
    }
    public enum Interface: String, Sendable {
        case unknown = "未知", wifi = "Wi-Fi", ethernet = "以太网", cellular = "蜂窝网络", other = "其他"
    }

    public let status: Status
    public let interface: Interface
    public let isExpensive, isConstrained, supportsDNS, proxyEnabled: Bool?
    public let requiresVPN: Bool
    public let rssi, noise: Int?
    public let transmitMbps: Double?

    public init(status: Status = .unknown, interface: Interface = .unknown,
                isExpensive: Bool? = nil, isConstrained: Bool? = nil, supportsDNS: Bool? = nil,
                proxyEnabled: Bool? = nil, requiresVPN: Bool = false,
                rssi: Int? = nil, noise: Int? = nil, transmitMbps: Double? = nil) {
        self.status = status
        self.proxyEnabled = proxyEnabled
        self.requiresVPN = status == .offline && requiresVPN
        let connected = status == .connected
        self.interface = connected ? interface : .unknown
        self.isExpensive = connected ? isExpensive : nil
        self.isConstrained = connected ? isConstrained : nil
        self.supportsDNS = connected ? supportsDNS : nil
        // CoreWLAN reports zero for errors and disassociated interfaces.
        let wifi = connected && interface == .wifi
        self.rssi = rssi.flatMap { wifi && (-120 ... -1).contains($0) ? $0 : nil }
        self.noise = noise.flatMap { wifi && (-120 ... -1).contains($0) ? $0 : nil }
        self.transmitMbps = transmitMbps.flatMap { wifi && $0.isFinite && $0 > 0 ? $0 : nil }
    }

    public var signalToNoise: Int? {
        guard let rssi, let noise else { return nil }
        return rssi - noise
    }

    /// Single-sample heuristics used only for suggestions. Missing telemetry stays neutral.
    private var lowRSSI: Bool { rssi.map { $0 <= -75 } ?? false }
    public var weakSignal: Bool { lowRSSI || (signalToNoise.map { $0 < 20 } ?? false) }

    public var title: String { summary.0 }
    public var advice: String { summary.1 }

    private var summary: (String, String) {
        switch status {
        case .unknown:
            return ("暂时无法读取网络状态", "在系统设置中查看网络连接，稍后再测。")
        case .offline where requiresVPN:
            return ("所需的 VPN 未连接", "检查 VPN 连接，受管理的设备请联系管理员。")
        case .offline:
            return ("当前没有可用的网络路径", "检查 Wi-Fi 或网线连接，并确认应用可以访问网络。")
        case .needsConnection:
            return ("网络等待连接", "尝试打开网页以建立连接，按提示完成登录后再测。")
        case .connected:
            if lowRSSI {
                return ("Wi-Fi 信号偏弱", "靠近路由器后再测，对比信号强度和网页响应时间。")
            }
            if weakSignal {
                return ("Wi-Fi 信噪比偏低", "换个位置再测，也可以接入网线对比。")
            }
            if supportsDNS == false {
                return ("当前路径未报告 DNS 支持", "如无法打开网页，请检查网络的 DNS 配置或咨询管理员。")
            }
            if isConstrained == true {
                return ("低数据模式已开启", "后台同步可能受到限制。按流量计费时建议保留此设置。")
            }
            if isExpensive == true {
                return ("当前网络可能按流量计费", "建议暂缓大文件传输，在非计费网络下进行大流量测试。")
            }
            return ("本机网络路径可用", "如打开网页仍慢，可检查网页响应时间和应用的流量占用。")
        }
    }
}
