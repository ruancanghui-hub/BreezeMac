import SwiftUI
import BreezeCore

/// Local UI smoke test. Capture only this application's own content, never the desktop.
@main @MainActor struct RenderPreview {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let store = AppStore()
        Task { await run(store) }
        app.run()
    }
    static func run(_ store: AppStore) async {
        let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/preview")
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try await Task.sleep(for: .seconds(1.4))
            let view = NSHostingView(rootView: MainWindow(store: store).tint(.breeze))
            let bounds = NSRect(x: 0,y: 0,width:1120,height:766)
            let window = NSWindow(contentRect: bounds,styleMask: .borderless,backing:.buffered,defer:false)
            view.sizingOptions = []
            window.contentView = view
            view.frame = bounds
            func capture(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(440))
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(4) }
                view.cacheDisplay(in: view.bounds, to: image)
                try image.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
                print("Rendered", name, view.bounds.size)
            }
            window.appearance = NSAppearance(named: .aqua)
            try await capture("home")
            for page in [Page.cleanup, .protection, .performance, .apps, .files, .map, .tools, .history] {
                store.page = page
                try await capture(page.id)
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
            print("UI smoke passed")
        } catch { print("UI smoke failed", error); exit(5) }
        exit(0)
    }
}
