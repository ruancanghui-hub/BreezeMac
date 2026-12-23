import SwiftUI
import BreezeCore

private final class PreviewWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
}

/// Local UI smoke test. Capture only this application's own content, never the desktop.
@main @MainActor struct RenderPreview {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // Keep all external requests and repair commands out of the UI test.
        let example = PreviewTraffic()
        let localRoutes = PreviewRoutes()
        let vpn = VPNRouteController(service: localRoutes,
                                     link: { PreviewRoutes.link },
                                     sample: { await localRoutes.report() })
        let network = NetworkController(vpn: vpn,
                                        interfaceProbe: { LinkTraffic(receivedBps: 800_000, sentBps: 330_000,
                                                                      errors: 0, category: "本机测试", tunnelActive: true) },
                                        traffic: { example.rows() }, reviewTraffic: { [] },
                                        boostLink: { example.link }) { progress in
            await progress(1)
            try await Task.sleep(for: .milliseconds(120))
            if let delay = example.delay { return example.report(delay) }
            let link = example.link
            let items = WebTarget.allCases.flatMap { target in
                (0..<WebCheck.rounds).map { _ in WebReading(target: target, failure: .timeout) }
            }
            return NetworkAssessment(check: WebCheck(items), start: link, end: link)
        }
        let store = AppStore(network: network)
        Task { await run(store, example: example) }
        app.run()
    }
    private static func run(_ store: AppStore, example: PreviewTraffic) async {
        let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/preview")
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try await Task.sleep(for: .seconds(1.4))
            let view = NSHostingView(rootView: MainWindow(store: store).tint(.breeze).environment(\.displayScale, 2))
            let bounds = NSRect(x: 0,y: 0,width:1120,height:766)
            let window = PreviewWindow(contentRect: bounds,styleMask: .borderless,backing:.buffered,defer:false)
            view.sizingOptions = []
            window.contentView = view
            view.frame = bounds
            func capture(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(440))
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let retina = ["home", "night", "网络调优", "dark-网络调优"].contains(name)
                let rep = retina ? NSBitmapImageRep(bitmapDataPlanes: nil,
                    pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
                    : view.bitmapImageRepForCachingDisplay(in: view.bounds)
                guard let image = rep else { exit(4) }
                image.size = view.bounds.size
                view.cacheDisplay(in: view.bounds, to: image)
                try image.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
                print("Rendered", name, view.bounds.size)
            }
            window.appearance = NSAppearance(named: .aqua)
            try await capture("home")
            window.appearance = NSAppearance(named: .darkAqua)
            try await capture("night")
            window.appearance = NSAppearance(named: .aqua)
            if CommandLine.arguments.contains("--home") { exit(0) }
            for page in [Page.cleanup, .protection, .performance, .network, .apps, .files, .map, .tools, .history] {
                store.page = page
                try await capture(page.id)
                if page == .network {
                    // Opening the page must not trigger an external request.
                    precondition(!store.network.measuring && store.network.current == nil)
                    let vpn = store.network.vpn
                    precondition(vpn.inventory == nil && !vpn.busy)
                    func settle() async throws {
                        for _ in 0..<200 where vpn.busy { try await Task.sleep(for: .milliseconds(10)) }
                        precondition(!vpn.busy)
                    }
                    vpn.read()
                    try await settle()
                    precondition(vpn.candidates.count == 3)
                    vpn.compare()
                    vpn.stop()
                    try await settle()
                    precondition(vpn.plan == nil && !vpn.canUndo)
                    vpn.compare()
                    try await settle()
                    guard let measured = vpn.plan, measured.canTry else { exit(12) }
                    try await capture("vpn-compare-fixture")
                    vpn.apply(measured)
                    try await settle()
                    precondition(vpn.outcome?.status == .retained && vpn.canUndo)
                    try await capture("vpn-result-fixture")
                    vpn.undo()
                    try await settle()
                    precondition(!vpn.canUndo && vpn.outcome == nil)
                    vpn.read()
                    try await settle()
                    precondition(vpn.selected?.current == "线路 A（模拟）")
                    vpn.measureManually()
                    try await settle()
                    vpn.measureManually()
                    try await settle()
                    precondition(vpn.manual.count == 2)
                    vpn.finish()
                    precondition(vpn.manual.isEmpty && vpn.outcome == nil)
                    func settleQuick() async throws {
                        for _ in 0..<300 where store.network.busy { try await Task.sleep(for: .milliseconds(10)) }
                        precondition(!store.network.busy && !vpn.busy)
                    }
                    // Never invoke the controller for real. Missing web samples are not an improvement.
                    store.network.boost(.browsing, speed: store.speed, quick: true)
                    try await settleQuick()
                    precondition(store.network.quickReview == nil && store.network.quickResult?.applied == false)
                    store.network.clear()
                    example.delay = 640
                    store.network.quickRequested = true
                    try await Task.sleep(for: .milliseconds(160))
                    try await settleQuick()
                    guard let review = store.network.quickReview, let group = review.inventory?.groups.first else { exit(13) }
                    precondition(review.apps.isEmpty && !vpn.canUndo)
                    try await capture("one-click-review-fixture")
                    store.network.approveQuick(review, apps: [], group: group.name,
                                               nodes: Array(group.nodes.dropFirst()), remember: true, speed: store.speed)
                    try await settleQuick()
                    precondition(store.network.quickGrant != nil && vpn.outcome?.status == .retained)
                    try await capture("one-click-result-fixture")
                    // A repeated click compares the approved set without losing the previous undo button.
                    store.network.boost(.browsing, speed: store.speed, quick: true)
                    try await settleQuick()
                    precondition(store.network.quickReview == nil && vpn.canUndo)
                    precondition(store.network.quickResult?.title == "保留当前线路")
                    vpn.undo()
                    try await settle()
                    store.network.boost(.browsing, speed: store.speed, quick: true)
                    try await settleQuick()
                    precondition(store.network.quickReview == nil && vpn.outcome?.status == .retained)
                    vpn.undo()
                    try await settle()
                    store.network.forgetQuickGrant()
                    store.network.boost(.call, speed: store.speed, quick: true)
                    try await settleQuick()
                    precondition(store.network.quickReview == nil && !vpn.canUndo && store.network.quickGrant == nil)
                    store.network.clear()
                    vpn.finish()
                    example.delay = nil
                    store.network.start()
                    store.network.cancel()
                    precondition(store.network.current == nil && !store.network.busy)
                    store.network.start()
                    try await capture("web-timeout-fixture")
                    precondition(store.network.current?.check.finding == .unreachable)
                    store.network.clear()
                    precondition(store.network.current == nil && store.network.previous == nil)
                    example.delay = 640
                    store.network.boost(.browsing, speed: store.speed)
                    store.network.cancel()
                    precondition(!store.network.busy && store.network.plan == nil)
                    store.network.boost(.browsing, speed: store.speed)
                    try await capture("boost-review-fixture")
                    guard let plan = store.network.plan, let row = plan.rows?.first else { exit(7) }
                    precondition(plan.canAct && AppTrafficProbe.reason(row, speed: store.speed) != nil)
                    // Nothing appears in the confirmation re-read. No real app is a target.
                    store.network.boost(.browsing, speed: store.speed, reviewing: plan.id, selected: [row.id])
                    try await Task.sleep(for: .milliseconds(250))
                    precondition(store.network.plan?.id == plan.id && !store.network.actionNotes.isEmpty)
                    precondition(store.network.quitIDs.isEmpty && store.speed.session.reopenable.isEmpty)
                    example.delay = 290
                    store.network.boost(.browsing, speed: store.speed, reviewing: plan.id)
                    try await capture("boost-compare-fixture")
                    precondition(store.network.plan?.evidence == .improved && store.network.plan?.rows?.isEmpty == true)
                    store.network.clear()
                    example.delay = nil
                    precondition(store.network.plan == nil)
                }
                if page == .protection {
                    store.inspector.tab = 1
                    try await capture("privacy")
                    store.inspector.tab = 2
                    try await capture("permissions")
                    store.inspector.tab = 0
                }
            }
            // Exercise the read-only route and cancellation, never quit a real app.
            store.diagnose()
            try await capture("measuring")
            store.speed.cancel()
            for _ in 0..<100 where store.speed.busy { try await Task.sleep(for: .milliseconds(20)) }
            precondition(!store.speed.busy && store.speed.current == nil)
            store.diagnose()
            for _ in 0..<110 where store.speed.busy { try await Task.sleep(for: .milliseconds(100)) }
            precondition(!store.speed.busy && store.speed.current != nil)
            precondition(store.speed.session.reopenable.isEmpty && store.speed.session.messages.isEmpty)
            try await capture("speed")
            store.performanceSection = .apps
            try await capture("usage")
            store.performanceSection = .startup
            try await capture("startup")
            // Synthesize private test data only in this run's temporary directory.
            let box = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let cache = box.appendingPathComponent("Library/Caches/org.example.sample")
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: box) }
            let payload = Data(repeating: 1, count: 16000)
            try payload.write(to: cache.appendingPathComponent("A.txt"))
            try payload.write(to: cache.appendingPathComponent("B.txt"))
            store.cleaning = await CleanupScanner.scan(home: box)
            assert(store.cleaning?.items.count == 1)
            store.page = .cleanup
            try await capture("scan")
            store.storage = await ClutterScanner.scan(roots: [box], kinds: [.space])
            store.mapTrail = [box]
            store.page = .map
            try await capture("chart")
            store.documents = await ClutterScanner.scan(roots: [cache], kinds: [.duplicate])
            store.fileType = .duplicate
            store.roots = [cache]
            store.page = .files
            try await capture("copies")
            store.cleanFilter = .developer
            store.page = .cleanup
            try await capture("dev")
            store.cleanFilter = nil
            // Exercise the same asynchronous route a button uses. The preview's
            // temporary directory is intentionally outside the personal allowlist.
            store.start(.file(.duplicate))
            for _ in 0..<200 where store.busy { try await Task.sleep(for: .milliseconds(10)) }
            precondition(!store.busy && store.documents?.items.count == 2)
            precondition(store.documents?.items.allSatisfy(\.locked) == true)
            store.start(.map)
            store.cancel()
            precondition(!store.busy)
            store.page = .home
            store.checkDate = Date()
            try await capture("results")
            store.checkDate = nil
            window.appearance = NSAppearance(named: .darkAqua)
            window.setContentSize(.init(width: 1000, height: 692))
            try await capture("dark")
            store.page = .performance
            try await capture("speed-dark")
            for page in [Page.cleanup, .protection, .network, .apps, .files, .map, .tools, .history] {
                store.page = page
                try await capture("dark-" + page.id)
            }
            func panel<V: View>(_ root: V, name: String, size: NSSize) async throws {
                let hosted = NSHostingView(rootView: root.tint(.breeze))
                hosted.sizingOptions = []
                let panel = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                     backing: .buffered, defer: false)
                panel.appearance = NSAppearance(named: .aqua)
                panel.contentView = hosted
                hosted.frame = NSRect(origin: .zero, size: size)
                try await Task.sleep(for: .milliseconds(270))
                hosted.layoutSubtreeIfNeeded()
                guard let rep = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds) else { exit(4) }
                hosted.cacheDisplay(in: hosted.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
                print("Rendered", name, hosted.bounds.size)
            }
            let fake = try await PreviewRoutes().inventory()
            let review = QuickReview(id: UUID(), goal: .browsing, apps: [], inventory: fake)
            try await panel(QuickReviewSheet(review: review, model: store.network, speed: store.speed,
                                             session: store.speed.session), name: "approval-fixture",
                            size: .init(width: 555, height: 449))
            try await panel(MonitorMenu(store: store, monitor: store.monitor), name: "menu", size: .init(width: 320, height: 425))
            try await panel(Preferences(store: store), name: "settings", size: .init(width: 540, height: 596))
            try await panel(FeatureSearch(store: store, close: {}), name: "search", size: .init(width: 360, height: 387))
            try await panel(BrowserCareView(), name: "browser", size: .init(width: 700, height: 560))
            print("UI smoke passed")
        } catch { print("UI smoke failed", error); exit(5) }
        exit(0)
    }
}

/// Offline, non-actionable examples used only by the smoke-test executable.
@MainActor private final class PreviewTraffic {
    var delay: Double?
    let link = NetworkLinkSnapshot(status: .connected, interface: .wifi, supportsDNS: true, proxyEnabled: false)
    func rows() -> [AppTrafficProbe.Row] {
        let app = NSRunningApplication.current
        let item = AppUsage(app: app, name: "测试任务（模拟）", cpu: nil, bytes: nil, launch: app.launchDate,
                            canQuit: false, id: app.processIdentifier)
        var rate = TrafficSample.Rate()
        rate.sent = delay == 640 ? 980_000 : 400
        return [.init(item: item, rate: rate, measured: .now)]
    }
    func report(_ delay: Double) -> NetworkAssessment {
        let items = WebTarget.allCases.flatMap { target in
            (0..<WebCheck.rounds).map { _ in WebReading(target: target, responseMS: delay) }
        }
        return NetworkAssessment(check: WebCheck(items), start: link, end: link)
    }
}

/// Synthetic only. This actor has no transport or access to user configuration.
private actor PreviewRoutes: RouteService {
    static let link = NetworkLinkSnapshot(status: .connected, interface: .wifi, supportsDNS: true, proxyEnabled: false)
    private let names = ["线路 A（模拟）", "线路 B（模拟）", "线路 C（模拟）", "线路 D（模拟）"]
    private var selection = 0
    func inventory() throws -> VergeInventory {
        VergeInventory(mode: "global", tun: true, groups: [
            VergeGroup(name: "GLOBAL", current: names[selection], nodes: names)
        ])
    }
    func delay(node: String, target: WebTarget) async throws -> Int {
        try await Task.sleep(for: .milliseconds(8))
        return [350, 95, 188, 325][names.firstIndex(of: node)!] + (target == .apple ? 10 : 0)
    }
    func select(group: String, node: String) {
        precondition(group == "GLOBAL")
        selection = names.firstIndex(of: node)!
    }
    func report() -> NetworkAssessment {
        let duration: Double = selection == 0 ? 490 : 220
        let rows = WebTarget.allCases.flatMap { site in
            (0..<WebCheck.rounds).map { _ in WebReading(target: site, responseMS: duration) }
        }
        return NetworkAssessment(check: WebCheck(rows), start: Self.link, end: Self.link)
    }
}
