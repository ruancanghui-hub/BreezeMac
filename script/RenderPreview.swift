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
        let network = NetworkController { progress in
            await progress(1)
            try await Task.sleep(for: .milliseconds(120))
            let link = NetworkLinkSnapshot(status: .connected, interface: .wifi, supportsDNS: true, proxyEnabled: false)
            let items = WebTarget.allCases.flatMap { target in
                (0..<WebCheck.rounds).map { _ in WebReading(target: target, failure: .timeout) }
            }
            return NetworkAssessment(check: WebCheck(items), start: link, end: link)
        }
        let store = AppStore(network: network)
        Task { await run(store) }
        app.run()
    }
    static func run(_ store: AppStore) async {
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
                    store.network.start()
                    store.network.cancel()
                    precondition(store.network.current == nil && !store.network.busy)
                    store.network.start()
                    try await capture("web-timeout-fixture")
                    precondition(store.network.current?.check.finding == .unreachable)
                    store.network.clear()
                    precondition(store.network.current == nil && store.network.previous == nil)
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
            try await panel(MonitorMenu(store: store, monitor: store.monitor), name: "menu", size: .init(width: 320, height: 375))
            try await panel(Preferences(store: store), name: "settings", size: .init(width: 540, height: 596))
            try await panel(FeatureSearch(store: store, close: {}), name: "search", size: .init(width: 360, height: 387))
            try await panel(BrowserCareView(), name: "browser", size: .init(width: 700, height: 560))
            print("UI smoke passed")
        } catch { print("UI smoke failed", error); exit(5) }
        exit(0)
    }
}
