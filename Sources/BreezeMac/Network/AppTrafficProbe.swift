import AppKit
import BreezeCore

@MainActor
enum AppTrafficProbe {
    struct Row: Identifiable {
        let item: AppUsage
        let rate: TrafficSample.Rate
        let measured: ContinuousClock.Instant
        var id: pid_t { item.id }
    }

    private enum SampleError: Error { case unavailable }

    // Conservative exclusions supplement the user's pins and foreground check.
    private static let protectedNames = [
        "vpn", "proxy", "clash", "surge", "firewall", "wireguard", "tailscale", "zerotier",
        "anyconnect", "globalprotect", "zscaler", "forticlient", "cloudflare", "tunnelblick",
        "shadowrocket", "shadowsocks", "v2ray", "sing-box", "hiddify", "adguard", "littlesnitch",
        "little snitch", "obdev.", "objective-see.lulu", "antivirus", "malwarebytes", "defender",
        "sophos", "bitdefender", "crowdstrike", "sentinelone", "eset.", "kaspersky", "norton",
        "网络扩展", "代理", "防火墙", "杀毒", "安全卫士", "zoom.us", "us.zoom", "microsoft.teams",
        "webex", "meeting", "tencent.wemeet", "会议", "feishu", "飞书", "larksuite", "dingtalk",
        "discord", "slack", "wechat", "weixin", "teamspeak", "skype", "teamviewer", "anydesk"
    ]

    static func reason(_ row: Row, speed: SpeedController) -> String? {
        let age = row.measured.duration(to: .now)
        guard age >= .zero, age < .seconds(90) else { return "需重新采样" }
        let identity = (row.item.name + " " + (row.item.app.bundleIdentifier ?? "")).lowercased()
        if protectedNames.contains(where: identity.contains) { return "仅查看" }
        return speed.reason(row.item)
    }

    static func read() async throws -> [Row] {
        try await collect(sustained: false)
    }

    static func sustained() async throws -> [Row] {
        try await collect(sustained: true)
    }

    private static func snapshot(_ pids: [pid_t], since start: ContinuousClock.Instant) async throws -> TrafficSample {
        try Task.checkCancellation()
        let usage = await Task.detached(priority: .utility) { UsageSnapshot.collect(pids) }.value
        try Task.checkCancellation()
        let csv = try await TrafficSample.readCounters()
        let elapsed = start.duration(to: .now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        guard let sample = TrafficSample(csv: csv, timestamp: seconds, starts: usage.measurements.mapValues(\.born),
                                         family: usage.family) else { throw SampleError.unavailable }
        return sample
    }

    private static func collect(sustained: Bool) async throws -> [Row] {
        try Task.checkCancellation()
        let start = ContinuousClock.now
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> (NSRunningApplication, Date)? in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier > 1,
                  app.processIdentifier != getpid(), let launch = app.launchDate else { return nil }
            return (app, launch)
        }
        let pids = apps.map { $0.0.processIdentifier }
        guard !pids.isEmpty else { throw SampleError.unavailable }
        let first = try await snapshot(pids, since: start)
        try await Task.sleep(for: .seconds(3))
        let next = try await snapshot(pids, since: start)
        let samples: [pid_t: TrafficSample.Rate]?
        if sustained {
            try await Task.sleep(for: .seconds(3))
            let last = try await snapshot(pids, since: start)
            samples = last.sustainedRates(since: first, via: next)
        } else {
            samples = next.rates(since: first)
        }
        try Task.checkCancellation()
        guard let rates = samples, !rates.isEmpty else { throw SampleError.unavailable }
        let measured = ContinuousClock.now
        return apps.compactMap { app, launch -> Row? in
            let pid = app.processIdentifier
            guard !app.isTerminated, let live = NSRunningApplication(processIdentifier: pid),
                  app == live, launch == live.launchDate,
                  let rate = rates[pid], rate.total > 0 else { return nil }
            let item = AppUsage(app: app, name: app.localizedName ?? app.bundleIdentifier ?? "应用",
                                cpu: nil, bytes: nil, launch: launch,
                                canQuit: AppUsage.isUserApplication(app), id: pid)
            return Row(item: item, rate: rate, measured: measured)
        }.sorted { $0.rate.total == $1.rate.total ? $0.id < $1.id : $0.rate.total > $1.rate.total }
    }
}
