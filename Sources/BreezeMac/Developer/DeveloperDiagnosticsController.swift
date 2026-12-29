import Foundation
import SwiftUI
import BreezeCore

@MainActor
final class DeveloperDiagnosticsController: ObservableObject {
    enum Activity { case inventory, builds, mark }
    struct Mark: Identifiable {
        let id = UUID()
        let date: Date
        let report: SpeedDiagnosis
        let heat: ProcessInfo.ThermalState
        let logChange: Int64?
        let cpu: [Double?]
        let swap: [SpeedDiagnosis.Traffic?]
    }
    struct Series: Hashable {
        let project: URL
        let scheme: String
        init(_ item: DeveloperBuild) { project = item.project; scheme = item.scheme }
    }

    @Published private(set) var inventory: DeveloperInventory?
    @Published private(set) var activity: Activity?
    @Published private(set) var lastLog: SimulatorLogSample?
    @Published private(set) var trend = SimulatorLogTrend()
    @Published private(set) var observing = false
    @Published private(set) var writers: [String] = []
    @Published private(set) var warning = false
    @Published private(set) var missingLog = false
    @Published private(set) var marks: [Mark] = []
    @Published private(set) var markFailed = false
    @Published private(set) var series: [Series] = []
    @Published private(set) var groups: [Series: [DeveloperBuild]]?
    @Published var chosen: Series?
    @Published var choices: [String: BuildComparison.Phase] = [:]
    @Published var comparable = false
    @Published var alerts = UserDefaults.standard.object(forKey: "developerLogAlerts") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(alerts, forKey: "developerLogAlerts")
            if !alerts { warning = false }
        }
    }

    private var observation: Task<Void, Never>?
    private var current: Task<Void, Never>?
    private var exclusions = [URL]()
    private let lastReminder = "developerLogAlertDate"

    func updateExclusions(_ urls: [URL]) {
        guard urls != exclusions else { return }
        stop()
        exclusions = urls
        inventory = nil
        lastLog = nil
        trend = SimulatorLogTrend()
        writers = []
        warning = false
        missingLog = false
        resetBuilds()
        marks = []
        markFailed = false
    }

    func cancel() {
        current?.cancel()
        current = nil
        activity = nil
    }

    func stop() {
        cancel()
        pause()
    }

    func pause() {
        observation?.cancel()
        observation = nil
        observing = false
    }

    func dismissWarning() { warning = false }

    func startLog() {
        guard !observing else { return }
        let excluded = exclusions
        trend = SimulatorLogTrend(lastAlert: UserDefaults.standard.object(forKey: lastReminder) as? Date)
        warning = false
        observing = true
        missingLog = false
        writers = []
        lastLog = nil
        observation = Task { [weak self] in
            while !Task.isCancelled {
                let (sample, previous) = await Task.detached(priority: .utility) {
                    (SimulatorLogSample.read(excluding: excluded), SimulatorLogSample.read(previous: true, excluding: excluded))
                }.value
                guard let self, !Task.isCancelled else { return }
                self.lastLog = previous
                if self.trend.append(sample, alerts: self.alerts) {
                    self.warning = true
                    UserDefaults.standard.set(self.trend.lastAlert, forKey: self.lastReminder)
                }
                guard let sample else {
                    self.warning = false
                    self.missingLog = true
                    self.pause()
                    return
                }
                let writers = await sample.activeWriters()
                guard !Task.isCancelled else { return }
                self.writers = writers
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
    }

    func measure() {
        run(.inventory) { [self] in
            let snapshot = try await DeveloperInventory.inspect(excluding: exclusions)
            try Task.checkCancellation()
            inventory = snapshot
        }
    }

    func mark(_ pressure: MemoryPressure?) {
        run(.mark) { [self] in
            markFailed = false
            let date = Date()
            let excluded = exclusions
            let start = await Task.detached(priority: .utility) { SimulatorLogSample.read(excluding: excluded) }.value
            let probe = try await SpeedProbe.collect()
            let end = await Task.detached(priority: .utility) { SimulatorLogSample.read(excluding: excluded) }.value
            try Task.checkCancellation()
            marks.insert(Mark(date: date, report: probe.diagnosis(fallback: pressure),
                              heat: probe.last.heat, logChange: end?.growth(since: start),
                              cpu: probe.cpuSamples, swap: probe.intervals), at: 0)
            marks = Array(marks.prefix(8))
        }
    }

    func loadBuilds() {
        run(.builds) { [self] in
            let entries = try await DeveloperInventory.builds(excluding: exclusions)
            try Task.checkCancellation()
            let grouped = Dictionary(grouping: entries, by: Series.init)
            series = grouped.keys.sorted {
                (grouped[$0]?.first?.started ?? .distantPast) > (grouped[$1]?.first?.started ?? .distantPast)
            }
            groups = grouped
            if let chosen, grouped[chosen] == nil { self.chosen = nil }
            chosen = chosen ?? series.first
            choices = [:]
            comparable = false
        }
    }

    func resetBuilds() {
        choices = [:]
        comparable = false
        series = []
        chosen = nil
        groups = nil
    }

    private func run(_ kind: Activity, operation: @escaping @MainActor () async throws -> Void) {
        guard activity == nil else { return }
        activity = kind
        current = Task(priority: .utility) { [self] in
            do { try await operation() }
            catch { if !Task.isCancelled && kind == .mark { markFailed = true } }
            guard !Task.isCancelled else { return }
            activity = nil
            current = nil
        }
    }
}
