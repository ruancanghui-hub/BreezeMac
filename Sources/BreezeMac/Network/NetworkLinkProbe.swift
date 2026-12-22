import BreezeCore
import CoreWLAN
import Foundation
import Network
import SystemConfiguration

enum NetworkLinkProbe {
    /// One observation, no requests. Bound the entire wait, including slow CoreWLAN IPC.
    static func collect() async -> NetworkLinkSnapshot {
        guard !Task.isCancelled else { return .init() }
        let monitor = NWPathMonitor()
        let (stream, output) = AsyncStream<NetworkLinkSnapshot>.makeStream(bufferingPolicy: .bufferingOldest(1))
        monitor.pathUpdateHandler = { path in
            output.yield(snapshot(path))
            output.finish()
        }
        monitor.start(queue: DispatchQueue(label: "app.breezemac.link", qos: .utility))
        defer { monitor.cancel(); output.finish() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) { output.finish() }
        for await value in stream where !Task.isCancelled { return value }
        return .init()
    }

    private static func snapshot(_ path: NWPath) -> NetworkLinkSnapshot {
        let proxy = defaultProxyEnabled()
        switch path.status {
        case .requiresConnection:
            return .init(status: .needsConnection, proxyEnabled: proxy)
        case .unsatisfied:
            // In restricted environments, absence of both the dynamic store and
            // a usable path is insufficient evidence to report an offline Mac.
            if path.unsatisfiedReason == .notAvailable && proxy == nil {
                return .init()
            }
            return .init(status: .offline, proxyEnabled: proxy, requiresVPN: path.unsatisfiedReason == .vpnInactive)
        case .satisfied:
            let interface = interfaceType(path)
            let radio = interface == .wifi ? wirelessInterface(path) : nil
            return .init(status: .connected, interface: interface, isExpensive: path.isExpensive,
                         isConstrained: path.isConstrained, supportsDNS: path.supportsDNS, proxyEnabled: proxy,
                         rssi: radio?.rssiValue(), noise: radio?.noiseMeasurement(), transmitMbps: radio?.transmitRate())
        @unknown default:
            return .init(proxyEnabled: proxy)
        }
    }

    private static func interfaceType(_ path: NWPath) -> NetworkLinkSnapshot.Interface {
        // A tunnel can use an underlying physical interface. Never infer VPN from .other.
        let types: [(NWInterface.InterfaceType, NetworkLinkSnapshot.Interface)] = [
            (.wifi, .wifi), (.wiredEthernet, .ethernet), (.cellular, .cellular)
        ]
        let physical = types.filter { path.usesInterfaceType($0.0) }
        return physical.count == 1 ? physical[0].1 : .other
    }

    private static func wirelessInterface(_ path: NWPath) -> CWInterface? {
        let radios = path.availableInterfaces.filter { $0.type == .wifi }
        guard radios.count == 1 else { return nil }
        return CWWiFiClient.shared().interface(withName: radios[0].name)
    }

    /// Global web-proxy switches only. No PAC evaluation, server or exception details.
    private static func defaultProxyEnabled() -> Bool? {
        guard let settings = SCDynamicStoreCopyProxies(nil) as NSDictionary?, settings.count > 0 else { return nil }
        let switches = [kSCPropNetProxiesHTTPEnable, kSCPropNetProxiesHTTPSEnable, kSCPropNetProxiesSOCKSEnable,
                        kSCPropNetProxiesProxyAutoConfigEnable, kSCPropNetProxiesProxyAutoDiscoveryEnable]
        return switches.contains { (settings[$0] as? NSNumber)?.boolValue == true }
    }
}
