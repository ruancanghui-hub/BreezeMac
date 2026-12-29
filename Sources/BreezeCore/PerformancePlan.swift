import Foundation

/// Priorities for human review. There is deliberately no quit or delete instruction.
public struct PerformancePlan: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case coolDown, memory, cpu, disk, power, checkReadings
    }

    public let steps: [Step]
    public let focus: BackgroundLoad?

    public init(report: SpeedDiagnosis, background: [BackgroundLoad]?, lowPower: Bool, hasDisk: Bool) {
        let signals = report.signals
        var steps: [Step] = []
        if signals.contains(.heat) { steps.append(.coolDown) }
        let underPressure = signals.contains(.memory) || signals.contains(.swap)
        if underPressure { steps.append(.memory) }
        if signals.contains(.cpu) { steps.append(.cpu) }
        if signals.contains(.disk) { steps.append(.disk) }
        if lowPower && !signals.contains(.heat) { steps.append(.power) }
        if report.cpu == nil || report.used == nil || (report.pressure == nil && report.traffic == nil) || !hasDisk {
            steps.append(.checkReadings)
        }
        self.steps = steps
        let busy = background?.filter(\.active).max { ($0.load.cpu ?? 0) < ($1.load.cpu ?? 0) }
        let large = background?.filter { $0.load.large }.max { ($0.load.memory ?? 0) < ($1.load.memory ?? 0) }
        focus = underPressure && !signals.contains(.heat) ? large ?? busy : busy ?? large
    }

    /// Connections may be essential to the current session, even if the app
    /// looks idle. Protection cannot be removed by toggling developer mode.
    public static func protectsConnection(_ bundle: String) -> Bool {
        let name = bundle.lowercased()
        return ["com.netease.uuremote", "com.teamviewer.teamviewer", "com.anydesk.anydesk",
                "com.microsoft.rdc.macos", "com.todesk.mac", "com.oray.sunlogin.macclient",
                "io.github.clash-verge-rev", "com.tailscale.ipn", "com.wireguard.macos",
                "com.nssurge.surge-mac", "com.openvpn.client"].contains {
            name == $0 || name.hasPrefix($0 + ".")
        }
    }
}
