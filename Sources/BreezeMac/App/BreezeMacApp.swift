import SwiftUI
import BreezeCore

@main
enum BreezeEntry {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--link-traffic" {
            Task {
                guard let usage = await LinkTraffic.measure() else {
                    print("未能读取稳定的本机网卡计数。")
                    exit(2)
                }
                print(String(format: "本机网卡用量 · 接收 %.3f Mbps · 发送 %.3f Mbps · 新增错误 %d",
                             usage.receivedBps * 8 / 1e6, usage.sentBps * 8 / 1e6, usage.errors))
                exit(0)
            }
            dispatchMain()
        }
        if CommandLine.arguments.dropFirst().first == "--vpn-check" {
            Task {
                do {
                    let info = try await VergeClient().inventory()
                    print("Clash Verge · \(info.mode) · TUN \(info.tun.map { $0 ? "已开启" : "未开启" } ?? "未知") · 可比较的手动组 \(info.groups.count)")
                    exit(0)
                } catch {
                    print("本地接口不可用或暂不支持。未查询外网，未调整任何节点。")
                    exit(2)
                }
            }
            dispatchMain()
        }
        if CommandLine.arguments.dropFirst().first == "--network-check" {
            Task.detached(priority: .utility) {
                do {
                    let report = try await NetworkController.check()
                    func ms(_ number: Double?) -> String { number.map { String(format: "%.1f ms", $0) } ?? "—" }
                    print("BreezeMac · 网页响应检测 · 仅请求 HTTPS 响应头")
                    print(report.link.interface.rawValue, report.link.title)
                    for target in WebTarget.allCases {
                        let site = report.check.site(target)
                        print(target.rawValue, "成功 \(site.successful)/\(site.readings.count)",
                              "· 响应", ms(site.response), "· 解析", ms(site.lookup), "· 连接", ms(site.connection))
                    }
                    print(report.title, report.advice)
                    exit(report.check.successful == report.check.readings.count ? 0 : 2)
                } catch { fputs("网页检测已中断。\n", stderr); exit(1) }
            }
            dispatchMain()
        }
        if CommandLine.arguments.dropFirst().first == "--diagnose" {
            let done = DispatchSemaphore(value: 0)
            Task.detached(priority: .utility) {
                do { try await SpeedProbe.collect().printSummary() }
                catch { fputs("采样中断，请重试。\n", stderr); exit(1) }
                done.signal()
            }
            done.wait()
            return
        }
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

@MainActor
private final class QuitGuard: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if VPNRouteController.changeInFlight {
            let alert = NSAlert()
            alert.messageText = "正在验证 VPN 线路"
            alert.informativeText = "现在退出可能中断验证或恢复。请等待本次操作完成。"
            alert.addButton(withTitle: "继续等待")
            alert.addButton(withTitle: "仍然退出")
            if alert.runModal() != .alertSecondButtonReturn { return .terminateCancel }
        }
        guard BrowserCareView.hasStashedTabs else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "还有暂存的 Chrome 网页"
        if BrowserCareView.isStashing {
            alert.informativeText = "网页正在暂存，请等待操作结束后再退出。"
            alert.addButton(withTitle: "继续等待")
            alert.runModal()
            return .terminateCancel
        }
        alert.informativeText = "退出后，这次暂存的网址会清空。可先到「浏览器标签整理 → 已暂存」重开网页或另存网址。"
        alert.addButton(withTitle: "取消退出")
        alert.addButton(withTitle: "清空暂存并退出")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

struct BreezeMacApp: App {
    @NSApplicationDelegateAdaptor(QuitGuard.self) private var quitGuard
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
                Button("智能提速") { store.diagnose() }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                Button("一键网络加速") {
                    store.page = .network
                    store.network.quickRequested = true
                    NSApp.activate(ignoringOtherApps: true)
                }.keyboardShortcut("0", modifiers: [.command, .shift])
                Button("停止扫描") { store.cancel() }
                    .keyboardShortcut(".").disabled(store.active == nil)
                Divider()
                ForEach(Array(Page.allCases.enumerated()), id: \.offset) { i, page in
                    Button(page.rawValue) { store.page = page }
                        .keyboardShortcut(KeyEquivalent(Character(String((i + 1) % 10))))
                }
            }
        }
        Settings { Preferences(store: store).tint(.breeze) }
        MenuBarExtra(isInserted: $showMenu) {
            MonitorMenu(store: store, monitor: store.monitor)
        } label: {
            StatusIcon(monitor: store.monitor)
        }.menuBarExtraStyle(.window)
    }
}

private struct StatusIcon: View {
    @ObservedObject var monitor: SystemMonitor
    @AppStorage("pressureIcon") private var alerts = true
    var body: some View {
        Label("BreezeMac", systemImage: alerts ? (monitor.alertSymbol ?? "wind") : "wind")
    }
}
