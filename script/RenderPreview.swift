import SwiftUI
@testable import BreezeCore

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
        let prefs = UserDefaults(suiteName: "BreezePreview-" + UUID().uuidString)!
        guard let temp = realpath(FileManager.default.temporaryDirectory.path, nil) else { exit(40) }
        let sandbox = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("BreezeCarePreview-" + UUID().uuidString, isDirectory: true)
        free(temp)
        let bin = sandbox.appendingPathComponent(".Trash", isDirectory: true)
        let service = TrashService(home: sandbox) { source in
            guard source.path.hasPrefix(sandbox.path + "/Library/Caches/") ||
                  source.path.hasPrefix(sandbox.path + "/Library/Application Support/Adobe/Common/Media Cache Files/")
            else { throw CocoaError(.fileWriteNoPermission) }
            let destination = bin.appendingPathComponent(source.lastPathComponent, isDirectory: source.hasDirectoryPath)
            try FileManager.default.moveItem(at: source, to: destination)
            return destination
        }
        let store = AppStore(network: network, developer: DeveloperController(defaults: prefs, permitsLocation: { _ in true }),
                             careEnvironment: CareEnvironment(home: sandbox, recycler: service, defaults: prefs, liveApps: { [] }),
                             buildService: BuildCacheService(home: sandbox, activity: { _ in
                                 let fixture = sandbox.appendingPathComponent("Projects/晨光笔记")
                                 if FileManager.default.fileExists(atPath: sandbox.appendingPathComponent("running").path) {
                                     throw BuildCacheActivity.Running(tool: "dartvm")
                                 }
                                 if FileManager.default.fileExists(atPath: sandbox.appendingPathComponent("busy").path),
                                    let node = FileIdentity(url: fixture) { return [node.inode] }
                                 return []
                             }), targetedService: TargetedCacheService(home: sandbox))
        Task { await run(store, example: example, sandbox: sandbox) }
        app.run()
    }
    private static func run(_ store: AppStore, example: PreviewTraffic, sandbox: URL) async {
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
            func testSpeed(extended: Bool = false) async throws {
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
                if extended { window.setContentSize(.init(width: 1120, height: 1170)) }
                try await capture("speed")
                if extended {
                    guard let first = store.speed.current else { exit(50) }
                    store.speed.start(comparing: true)
                    precondition(store.speed.phase == .rechecking)
                    store.speed.cancel()
                    for _ in 0..<100 where store.speed.busy { try await Task.sleep(for: .milliseconds(20)) }
                    precondition(!store.speed.busy && store.speed.current?.date == first.date)
                    store.speed.start(comparing: true)
                    // Only stall this offscreen test window. Awaiting the UI
                    // between samples here would push the run beyond 9 seconds.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        Thread.sleep(forTimeInterval: 4.6)
                    }
                    for _ in 0..<120 where store.speed.busy { try await Task.sleep(for: .milliseconds(100)) }
                    guard let second = store.speed.current, second.date > first.date else { exit(51) }
                    precondition(store.speed.previous?.date == first.date && !store.speed.busy)
                    precondition(store.speed.session.reopenable.isEmpty && store.speed.session.messages.isEmpty)
                    window.appearance = NSAppearance(named: .darkAqua)
                    window.setContentSize(.init(width: 1000, height: 936))
                    try await capture("performance-compare")
                    window.appearance = NSAppearance(named: .aqua)
                    try await panel(BackgroundDetails(review: second.review, previous: first.review),
                                    name: "performance-background", size: .init(width: 668, height: 520))
                    try await panel(EffectsSheet().background(Color.panel), name: "performance-effects", size: .init(width: 480, height: 430))
                    let high = SpeedDiagnosis(cpuSamples: [94, 87, 70], used: 14 << 30, pressure: .warning,
                                              hot: false, diskFree: 4 << 30, diskTotal: 500 << 30, intervals: [])
                    let demo = MacReview(startup: second.review.startup, activity: nil, background: nil,
                                         lowPower: true, reducedMotion: true, diskFree: 4 << 30)
                    let sample = SpeedController.Result(date: Date(), report: high, review: demo)
                    try await panel(OptimizationPanel(result: sample, previous: nil, rows: [], store: store),
                                    name: "performance-pressure-fixture", size: .init(width: 660, height: 558))
                } else {
                    store.performanceSection = .apps
                    try await capture("usage")
                }
                store.performanceSection = .startup
                try await capture("startup")
            }
            if CommandLine.arguments.contains("--performance") {
                store.page = .performance
                window.setContentSize(.init(width: 1120, height: 940))
                try await capture("performance-start")
                try await testSpeed(extended: true)
                print("Performance workflow passed")
                exit(0)
            }
            if CommandLine.arguments.contains("--storage") {
                try await testStorage(store, sandbox: sandbox, window: window, capture: capture)
                exit(0)
            }
            if CommandLine.arguments.contains("--build-cache") {
                try await testBuildCache(store, sandbox: sandbox, window: window, capture: capture)
                exit(0)
            }
            try await capture("home")
            window.appearance = NSAppearance(named: .darkAqua)
            try await capture("night")
            window.appearance = NSAppearance(named: .aqua)
            if CommandLine.arguments.contains("--home") { exit(0) }
            try await testCare(store, sandbox: sandbox, window: window, capture: capture)
            if CommandLine.arguments.contains("--care") { print("Care workflow passed"); exit(0) }
            store.page = .developer
            store.developer.section = .workspace
            try await capture("developer-welcome")
            try await testDeveloper(store, capture: capture)
            if CommandLine.arguments.contains("--developer") { exit(0) }
            for page in [Page.cleanup, .developer, .protection, .performance, .network, .apps, .files, .map, .tools, .history] {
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
            try await testSpeed()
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
            for page in [Page.cleanup, .developer, .protection, .network, .apps, .files, .map, .tools, .history] {
                store.page = page
                try await capture("dark-" + page.id)
            }
            let fake = try await PreviewRoutes().inventory()
            let review = QuickReview(id: UUID(), goal: .browsing, apps: [], inventory: fake)
            try await panel(QuickReviewSheet(review: review, model: store.network, speed: store.speed,
                                             session: store.speed.session), name: "approval-fixture",
                            size: .init(width: 555, height: 449))
            try await panel(MonitorMenu(store: store, monitor: store.monitor), name: "menu", size: .init(width: 320, height: 488))
            try await panel(Preferences(store: store), name: "settings", size: .init(width: 540, height: 596))
            try await panel(FeatureSearch(store: store, close: {}), name: "search", size: .init(width: 360, height: 387))
            try await panel(BrowserCareView(), name: "browser", size: .init(width: 700, height: 560))
            print("UI smoke passed")
        } catch { print("UI smoke failed", error); exit(5) }
        exit(0)
    }
}

private extension RenderPreview {
    static func testBuildCache(_ store: AppStore, sandbox: URL, window: NSWindow,
                               capture: (String) async throws -> Void) async throws {
        let fm = FileManager.default
        precondition(sandbox.lastPathComponent.hasPrefix("BreezeCarePreview-"))
        defer { try? fm.removeItem(at: sandbox) }
        let workspace = sandbox.appendingPathComponent("Projects", isDirectory: true)
        let app = workspace.appendingPathComponent("晨光笔记", isDirectory: true)
        let derived = sandbox.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        let logs = sandbox.appendingPathComponent("Library/Logs", isDirectory: true)
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        func write(_ url: URL, data: Data) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        try write(app.appendingPathComponent("pubspec.yaml"), data: Data("name: sample\ndependencies:\n  flutter:\n    sdk: flutter\n".utf8))
        try write(app.appendingPathComponent("lib/main.dart"), data: Data("void main() {}".utf8))
        try write(app.appendingPathComponent(".gitignore"), data: Data("/build/\n".utf8))
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["init", "-q", app.path]
        git.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        try git.run()
        git.waitUntilExit()
        precondition(git.terminationStatus == 0)
        let kernel = app.appendingPathComponent("build/" + String(repeating: "a", count: 32) + ".cache.dill.track.dill")
        let archive = app.appendingPathComponent("build/ios/ipa/Notes.ipa")
        try write(kernel, data: Data([0x90, 0xab, 0xcd, 0xef]) + Data(repeating: 1, count: 3_200_000))
        try write(archive, data: Data("keep".utf8))
        let module = derived.appendingPathComponent("ModuleCache.noindex/ABCD/Preview.pcm")
        try write(module, data: Data(repeating: 7, count: 1_920_000))
        let dart = sandbox.appendingPathComponent(".dartServer/.analysis-driver/01/" + String(repeating: "1", count: 32) + ".linked")
        try write(dart, data: Data(repeating: 8, count: 940_000))
        for path in try fm.subpathsOfDirectory(atPath: sandbox.path) {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: sandbox.appendingPathComponent(path).path)
        }
        store.openBuildCache()
        store.setWorkspace(workspace, scan: false)
        let selectedRoot = store.developer.root?.path
        precondition(selectedRoot == workspace.path && !store.busy)
        try await capture("build-cache-start")
        func settle() async throws {
            for _ in 0..<500 where store.busy { try await Task.sleep(for: .milliseconds(20)) }
            precondition(!store.busy && store.feedback == nil)
        }
        store.start(.buildCache)
        try await settle()
        guard let plan = store.buildPlan, plan.items.count == 3 else {
            print("Unexpected plan", store.buildPlan?.warnings ?? [], store.buildPlan?.protected ?? [:]); exit(31)
        }
        precondition(store.buildSelection.count == 3 && fm.fileExists(atPath: kernel.path))
        try await capture("build-cache-review")
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(.init(width: 1000, height: 692))
        try await capture("build-cache-review-dark")
        window.setContentSize(.init(width: 1120, height: 766))
        window.appearance = NSAppearance(named: .aqua)
        let oldSelection = store.buildSelection
        store.buildSelection.remove(plan.items.first { $0.kind == .dart }!.id)
        store.releaseBuild(id: plan.id, selection: oldSelection)
        precondition(!store.busy && store.buildResult == nil)
        store.releaseBuild(id: plan.id, selection: store.buildSelection)
        try await settle()
        precondition(store.buildResult?.removed.count == 2 && store.buildResult?.record != nil)
        precondition(!fm.fileExists(atPath: kernel.path) && !fm.fileExists(atPath: module.path))
        precondition(fm.fileExists(atPath: archive.path) && fm.fileExists(atPath: dart.path))
        try await capture("build-cache-result")
        store.start(.buildCache)
        try await settle()
        precondition(store.buildPlan?.items.count == 1 && store.buildPlan?.items.first?.kind == .dart)
        try write(kernel, data: Data([0x90, 0xab, 0xcd, 0xef]) + Data(repeating: 1, count: 3_200_000))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: kernel.path)
        try write(sandbox.appendingPathComponent("busy"), data: Data())
        try fm.removeItem(at: dart)
        store.start(.buildCache)
        try await settle()
        precondition(store.buildPlan?.busyProjects.count == 1 && store.buildSelection.isEmpty)
        try await capture("build-cache-occupied")
        try write(sandbox.appendingPathComponent("running"), data: Data())
        store.start(.buildCache)
        try await settle()
        precondition(store.buildPlan?.readOnlyUsage?.count == 1 && store.buildSelection.isEmpty)
        try await capture("build-cache-paused")
        print("Build cache workflow passed")
    }

    static func testCare(_ store: AppStore, sandbox: URL, window: NSWindow,
                         capture: (String) async throws -> Void) async throws {
        let fm = FileManager.default
        precondition(sandbox.lastPathComponent.hasPrefix("BreezeCarePreview-"))
        let bin = sandbox.appendingPathComponent(".Trash")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }
        let other = bin.appendingPathComponent("keep.txt")
        try Data("original".utf8).write(to: other)
        let cache = sandbox.appendingPathComponent("Library/Caches/Google/Chrome/Default/Cache/Cache_Data")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let payload = cache.appendingPathComponent("0123456789abcdef_0")
        try Data(repeating: 0x5a, count: 8_000_000).write(to: payload)
        for item in [payload, cache] {
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-5 * 86_400)], ofItemAtPath: item.path)
        }
        func waitForIdle() async throws {
            let deadline = ContinuousClock.now + .seconds(40)
            var last = ""
            while store.busy && ContinuousClock.now < deadline {
                let phase = store.status + (store.moving ? " " + store.moveStatus : "")
                if last != phase { print("Care:", phase); fflush(stdout); last = phase }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard !store.busy && !AppStore.fileOperationInFlight else { throw CocoaError(.userCancelled) }
        }
        store.start(.care)
        store.cancel()
        precondition(store.care == nil && fm.fileExists(atPath: payload.path))
        store.start(.care)
        try await capture("care-working")
        try await waitForIdle()
        guard let batch = store.care, store.showingCare, store.records.count == 1,
              store.records[0].careID == batch.id, !fm.fileExists(atPath: payload.path)
        else { print("Care failed", store.care?.issues ?? [], store.care?.protected ?? []); exit(41) }
        try await capture("care-result")
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(.init(width: 1000, height: 692))
        try await capture("care-result-dark")
        let request = CacheReleaseRequest(id: batch.id, entries: store.records)
        store.release(request)
        try await waitForIdle()
        precondition(store.records[0].releasedAt != nil && fm.fileExists(atPath: other.path))
        try await capture("care-released")
        store.showingCare = false
        store.care = nil
        store.records = []
        window.setContentSize(.init(width: 1120, height: 766))
        window.appearance = NSAppearance(named: .aqua)
    }

    // Exercise the actual picker-to-scan state transitions against one temporary library.
    static func testDeveloper(_ store: AppStore, capture: (String) async throws -> Void) async throws {
        let fm = FileManager.default
        guard let temp = realpath(fm.temporaryDirectory.path, nil) else { exit(21) }
        defer { free(temp) }
        let folder = URL(fileURLWithPath: String(cString: temp), isDirectory: true)
            .appendingPathComponent("BreezePreview-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let paths = """
        .filecache App.framework/App IssueLaunchRootViewControllerAccess.stamp app.dill dart_build.d
        dart_build.stamp dart_build_result.json debug_ios_bundle_flutter_assets.stamp debug_ios_lldb_init.stamp
        debug_universal_framework.stamp debug_unpack_ios.stamp flutter_assets.d gen_dart_plugin_registrant.stamp
        gen_l10n_inputs_and_outputs.json gen_localizations.d gen_localizations.stamp install_code_assets.d
        install_code_assets.stamp kernel_snapshot_program.d kernel_snapshot_program.stamp native_assets.json outputs.json
        """.split(whereSeparator: \.isWhitespace)
        for (name, days) in [("Example Notes", 48), ("Example Studio", 20)] {
            let project = folder.appendingPathComponent(name, isDirectory: true)
            for i in 0..<6 {
                let group = project.appendingPathComponent(".dart_tool/flutter_build/" + String(format: "%032x", i))
                try fm.createDirectory(at: group.appendingPathComponent("App.framework"), withIntermediateDirectories: true)
                for item in paths {
                    try Data(repeating: 1, count: item == "app.dill" ? 120_000 : 3).write(to: group.appendingPathComponent(String(item)))
                }
            }
            try Data("name: example".utf8).write(to: project.appendingPathComponent("pubspec.yaml"))
            for path in try fm.subpathsOfDirectory(atPath: project.path) + [""] {
                try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(-days * 86400))],
                                     ofItemAtPath: project.appendingPathComponent(path).path)
            }
        }
        let dev = store.developer
        store.setWorkspace(folder)
        for _ in 0..<500 where store.busy { try await Task.sleep(for: .milliseconds(20)) }
        guard !store.busy, dev.estimate().count == 4, dev.estimate(14).count == 8,
              let project = dev.report?.projects.first(where: { $0.name == "Example Studio" }) else {
            print("Developer fixture failed", store.busy, dev.estimate(), dev.estimate(14), dev.report?.warnings ?? [])
            exit(22)
        }
        precondition(dev.moves.isEmpty)
        dev.change(14, for: project)
        dev.choose(Array(dev.groups(project).prefix(3)), selected: true)
        precondition(dev.moves.count == 3 && dev.estimate().count == 8)
        try await capture("developer-fixture")
        dev.protect(project.id, enabled: true)
        precondition(dev.moves.isEmpty && dev.estimate(14).count == 4)
        dev.protect(project.id, enabled: false)
        dev.change(7)
        precondition(dev.limit == 30 && dev.moves.isEmpty)
        for section in [DeveloperSection.usage, .xcode, .performance] {
            dev.section = section
            try await capture("developer-" + section.rawValue)
        }
        dev.section = .workspace
        store.setWorkspace(nil)
        precondition(dev.root == nil && dev.report == nil && dev.trend.days.isEmpty)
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

private extension RenderPreview {
    static func testStorage(_ store: AppStore, sandbox: URL, window: NSWindow,
                            capture: (String) async throws -> Void) async throws {
        let fs = FileManager.default
        precondition(sandbox.lastPathComponent.hasPrefix("BreezeCarePreview-"))
        defer { try? fs.removeItem(at: sandbox) }
        try fs.createDirectory(at: sandbox.appendingPathComponent(".Trash"), withIntermediateDirectories: true)
        @discardableResult func write(_ path: String, _ size: Int, age: Int = 40) throws -> URL {
            let url = sandbox.appendingPathComponent(path)
            try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 77, count: size).write(to: url, options: .withoutOverwriting)
            try fs.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -Double(age) * 86400)],
                                 ofItemAtPath: url.path)
            return url
        }
        func settle() async throws {
            for _ in 0..<500 where store.busy { try await Task.sleep(for: .milliseconds(20)) }
            precondition(!store.busy)
        }
        let dir = "Library/Application Support/Adobe/Common/Media Cache Files/"
        let audio = try write(dir + "片段 01.cfa", 3_200_000)
        let peak = try write(dir + "片段 01.pek", 1_200_000)
        let recent = try write(dir + "片段 02.cfa", 1_280_000, age: 1)
        let movie = try write(dir + "保留的原片.mov", 4_200_000)
        let draft = try write("Movies/短片/草稿.prproj", 2_100_000)
        let brew = try write("Library/Caches/Homebrew/downloads/" + String(repeating: "a", count: 64) + "--sample.tar.gz", 3_100_000)
        try write("Library/Caches/Adobe Camera Raw/Cache000001.dat", 1_600_000)
        try write("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", 9_800_000)
        try write("Documents/work/镜头笔记/build/调试缓存.bin", 12_600_000)
        try write("Documents/work/闪记/编译.bin", 6_500_000)
        try write(".gradle/caches/build-cache-1/" + String(repeating: "d", count: 32), 1_100_000)
        try write("Downloads/下载资料.zip", 3_000_000)
        try write("Desktop/本地归档.zip", 3_300_000)
        try await capture("storage-home")
        try await store.inventory.installRemovalPreview(home: sandbox, excluding: store.generalExclusions)
        store.page = .apps
        try await Task.sleep(for: .milliseconds(350))
        precondition(store.inventory.apps.count == 1)
        try await capture("storage-uninstall")
        window.setContentSize(.init(width: 1000, height: 692))
        window.appearance = NSAppearance(named: .darkAqua)
        try await capture("storage-uninstall-dark")
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(.init(width: 1120, height: 766))
        store.openDiskLens()
        try await capture("storage-disk-start")
        let report = try await DiskLens.scan(home: sandbox, additionalRoots: [], excluding: [])
        precondition(report.groups.count >= 6 && report.groups.first?.kind == .development)
        store.diskLens.report = report
        try await capture("storage-disk")
        store.diskLens.kind = .development
        try await capture("storage-disk-development")
        store.diskLens.kind = .applications
        try await capture("storage-disk-apps")
        guard let application = report.groups.first(where: { $0.kind == .applications })?.items.first else { exit(58) }
        store.openUninstaller(for: application.url)
        try await capture("storage-focused-app")
        precondition(store.focusedApp?.path == store.inventory.apps.first?.location.path)
        store.openDiskLens()
        precondition(store.focusedApp == nil)
        store.diskLens.kind = nil
        store.diskLens.showFiles = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(.init(width: 1000, height: 692))
        try await capture("storage-disk-files-dark")
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(.init(width: 1120, height: 766))
        store.openTargetedCaches()
        try await capture("storage-targeted-start")
        store.start(.targeted)
        try await settle()
        guard let scan = store.targetedPlan else { print("No plan", store.feedback?.message ?? ""); exit(53) }
        precondition(scan.items.count == 5 && store.targetedSelection.isEmpty)
        precondition(scan.items.contains { $0.url.path == brew.path })
        store.targetedSelection = Set(scan.items.filter { $0.url.path == audio.path || $0.url.path == peak.path }.map(\.id))
        precondition(store.targetedSelection.count == 2)
        try await capture("storage-targeted")
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(.init(width: 1000, height: 692))
        try await capture("storage-targeted-dark")
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(.init(width: 1120, height: 766))
        store.reviewTargeted()
        guard let invalid = store.reviewPlan else { exit(54) }
        store.targetedSelection.removeAll()
        store.apply(invalid)
        precondition(store.feedback != nil && !store.busy && fs.fileExists(atPath: peak.path))
        store.feedback = nil
        store.targetedSelection = Set(invalid.items.map(\.id))
        store.reviewTargeted()
        guard let approved = store.reviewPlan, approved.items.count == 2 else { exit(55) }
        store.apply(approved)
        try await settle()
        guard store.records.count == 2 && store.records.allSatisfy({ $0.targetedID == approved.id }) else {
            print(store.feedback?.message ?? "No cache history"); exit(56)
        }
        store.feedback = nil
        precondition(!fs.fileExists(atPath: audio.path) && !fs.fileExists(atPath: peak.path))
        precondition(store.diskLens.report == nil && store.targetedPlan == nil)
        precondition([movie, draft, recent, brew].allSatisfy { fs.fileExists(atPath: $0.path) })
        try await capture("storage-targeted-result")
        store.page = .history
        try await capture("storage-history")
        store.restore(store.records)
        guard let restore = store.reviewPlan else { exit(57) }
        store.apply(restore)
        try await settle()
        precondition(store.records.allSatisfy(\.restored) && [audio, peak].allSatisfy { fs.fileExists(atPath: $0.path) })
        print("Storage workflow passed")
    }
}
