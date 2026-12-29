import Foundation

/// Only a recommendation for explicit review. No application handles or persistent history.
public struct IdleAppSelection: Sendable {
    // A short list is intentional. Don't infer the absence of a call, transfer or
    // development task from low CPU or the absence of keywords in an unknown name.
    private static let supported: Set<String> = [
        "com.microsoft.word", "com.microsoft.excel", "com.microsoft.powerpoint",
        "com.kingsoft.wpsoffice.mac", "org.libreoffice.script", "org.openoffice.script",
        "com.adobe.reader", "com.adobe.acrobat.pro", "com.readdle.pdfexpert-mac",
        "com.sketchbook.mac", "com.bohemiancoding.sketch3", "com.pixelmatorteam.pixelmator.x",
        "com.seriflabs.affinityphoto2", "com.seriflabs.affinitydesigner2", "com.seriflabs.affinitypublisher2",
        "com.adobe.photoshop", "com.adobe.illustrator", "com.adobe.indesign",
        "md.obsidian", "abnerworks.typora", "com.bear-writer.bear", "net.shinyfrog.bear"
    ]

    private struct Observation: Sendable {
        let bundle: String
        let launch: Date
        let since: TimeInterval
    }
    private var observed = [Int32: Observation]()

    public init() {}

    public mutating func forget(_ pid: Int32) { observed[pid] = nil }

    /// Called on initial observation and deactivation. Time before observation
    /// is never credited, even if the process has been running for several days.
    public mutating func background(_ pid: Int32, bundle: String?, launch: Date?, uptime: TimeInterval) {
        forget(pid)
        guard pid > 1, let bundle, let launch, uptime.isFinite, uptime >= 0,
              Self.supported.contains(bundle.lowercased()) else { return }
        observed[pid] = Observation(bundle: bundle, launch: launch, since: uptime)
    }

    /// Require a fresh, complete CPU estimate for exactly the instance observed.
    /// This is also run immediately before sending a confirmed quit request.
    public func permits(_ pid: Int32, bundle: String?, launch: Date?, load: AppLoad,
                        uptime: TimeInterval, sampleAge: TimeInterval, pressure: Bool) -> Bool {
        guard let app = observed[pid], app.bundle == bundle, app.launch == launch,
              uptime.isFinite, uptime - app.since >= 300, (0..<90).contains(sampleAge),
              let cpu = load.cpu, (0...1).contains(cpu), let memory = load.memory else { return false }
        return memory >= (pressure ? 512 : 1024) * 1024 * 1024
    }
}
