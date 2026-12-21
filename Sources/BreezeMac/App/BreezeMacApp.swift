import SwiftUI
import BreezeCore

@main
enum BreezeEntry {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--audit" {
            let done = DispatchSemaphore(value: 0)
            let skip = (UserDefaults.standard.stringArray(forKey: "excluded") ?? []).map { URL(fileURLWithPath: $0) }
            Task.detached(priority: .utility) {
                let start = Date()
                let report = await CleanupScanner.scan(excluding: skip)
                print("BreezeMac · 本地只读报告")
                print("检查了 \(report.visited) 项，用时 \(Int(Date().timeIntervalSince(start))) 秒")
                for category in Kind.cleaning {
                    let items = report.items.filter { $0.kind == category }
                    if !items.isEmpty { print("\(category.title)  \(items.count) 项  \(Units.bytes(items.total))") }
                }
                let older = report.items.filter { $0.isInactiveBuildCache() }
                print("其中 30 天未更新的 Xcode 构建缓存  \(older.count) 项  \(Units.bytes(older.total))")
                let suggested = report.items.filter(\.suggested)
                print("建议复核  \(suggested.count) 项  \(Units.bytes(suggested.total))")
                for warning in report.warnings { print(warning) }
                print("以上为扫描时的占用估算，未移动文件。")
                done.signal()
            }
            done.wait()
            return
        }
        BreezeMacApp.main()
    }
}

struct BreezeMacApp: App {
    @StateObject private var store = AppStore()
    @AppStorage("showMenu") var showMenu = true

    var body: some Scene {
        Window("BreezeMac", id: "main") {
            MainWindow(store: store)
                .frame(minWidth: 1000, minHeight: 692)
                .tint(.breeze)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 1120, height: 766)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("工具") {
                Button("智能体检") { store.start(.smart) }
                    .keyboardShortcut("r").disabled(store.busy)
                Button("停止扫描") { store.cancel() }
                    .keyboardShortcut(".").disabled(store.active == nil)
                Divider()
                ForEach(Array(Page.allCases.enumerated()), id: \.offset) { i, page in
                    Button(page.rawValue) { store.page = page }
                        .keyboardShortcut(KeyEquivalent(Character(String(i + 1))))
                }
            }
        }
        Settings { Preferences(store: store).tint(.breeze) }
        MenuBarExtra("BreezeMac", systemImage: "wind", isInserted: $showMenu) {
            MonitorMenu(store: store, monitor: store.monitor)
        }.menuBarExtraStyle(.window)
    }
}

private struct MonitorMenu: View {
    @ObservedObject var store: AppStore
    @ObservedObject var monitor: SystemMonitor
    @Environment(\.openWindow) var open
    func navigate(_ page: Page) {
        store.page = page
        open(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "wind").foregroundStyle(Color.breeze)
                Text("BreezeMac").font(.headline)
                Spacer()
                Button("退出") { NSApp.terminate(nil) }.buttonStyle(.plain).disabled(store.moving)
            }
            Divider()
            metric("CPU", monitor.cpuReady ? Units.percent(monitor.cpu) : "—", monitor.cpu, .breeze)
            metric("内存", monitor.memoryReady ? memorySize(monitor.memoryUsed) : "—", monitor.memoryPercent, .iris)
            metric("磁盘", monitor.diskTotal > 0 ? "剩余 " + Units.bytes(monitor.diskFree) : "—", monitor.diskPercent, .ocean)
            Text(monitor.advice).foregroundStyle(Color.subtle).font(.callout)
            HStack {
                Button("查看性能") { navigate(.performance) }.buttonStyle(SoftButtonStyle())
                Spacer()
                Button(store.active == nil ? "智能体检" : "查看进度") {
                    navigate(store.active?.page ?? .home)
                    if !store.busy { store.start(.smart) }
                }.buttonStyle(AccentButtonStyle())
            }
        }.padding(18).frame(width: 290)
    }
    func metric(_ title: String, _ value: String, _ ratio: Double, _ color: Color) -> some View {
        VStack(spacing: 6) {
            HStack { Text(title); Spacer(); Text(value).monospacedDigit() }
            ProgressView(value: min(100, max(0, ratio)), total: 100).tint(color)
        }
    }
}
