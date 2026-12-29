import Foundation

/// A low-priority check while BreezeMac is running. Never starts the application.
public enum CareSchedule {
    public static let interval: TimeInterval = 7 * 86_400

    public static func due(last: Date?, now: Date, idle: TimeInterval, cpu: Double?,
                           pressure: SpeedDiagnosis.Pressure?, constrained: Bool) -> Bool {
        guard !constrained, idle.isFinite, (300...604_800).contains(idle),
              let cpu, (0..<40).contains(cpu), pressure == .normal else { return false }
        return last.map { now.timeIntervalSince($0) >= interval } ?? true
    }
}
