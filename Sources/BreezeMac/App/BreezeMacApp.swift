import SwiftUI
import BreezeCore

@main
enum BreezeEntry {
    @MainActor static func main() {
        if let mode = CommandLine.arguments.dropFirst().first,
           ["--disk-audit", "--targeted-audit"].contains(mode) {
            let defaults = UserDefaults.standard
            let paths = ["excluded", "dev.protected"].flatMap { defaults.stringArray(forKey: $0) ?? [] }
                .map { URL(fileURLWithPath: $0) }
            Task {
                do {
                    print("本机只读扫描 · 不移动文件")
                    if mode == "--disk-audit" {
                        let report = try await DiskLens.scan(excluding: paths)
                        print("已统计", report.files, "个文件", Units.bytes(report.bytes))
                        for group in report.groups { print(group.kind.rawValue, Units.bytes(group.bytes)) }
                        report.warnings.forEach { print($0) }
                    } else {
                        let workspace = defaults.string(forKey: "dev.root").map { URL(fileURLWithPath: $0) }
                        let report = try await TargetedCacheService().scan(excluding: paths + [workspace].compactMap { $0 })
                        print("定向缓存", report.items.count, "项", Units.bytes(report.items.reduce(0) { $0 + $1.bytes }))
                        for (title, items) in Dictionary(grouping: report.items, by: \.title).sorted(by: { $0.key < $1.key }) {
                            print(title, items.count, "项", Units.bytes(items.reduce(0) { $0 + $1.bytes }))
                        }
                        for (reason, count) in report.protected { print("已保护", count, reason) }
                        report.warnings.forEach { print($0) }
                    }
                    exit(0)
                } catch { print(error.localizedDescription); exit(2) }
            }
            dispatchMain()
        }
        if CommandLine.arguments.dropFirst().first == "--build-cache-audit" {
            guard CommandLine.arguments.count == 3, CommandLine.arguments[2].hasPrefix("/") else {
                fputs("请指定一个本地工作区绝对路径。\n", stderr); exit(1)
            }
            let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            let paths = ["excluded", "dev.protected"].flatMap { UserDefaults.standard.stringArray(forKey: $0) ?? [] }
            Task {
                do {
                    let plan = try await BuildCacheService().scan(workspace: root, excluding: paths.map { URL(fileURLWithPath: $0) })
                    print("构建缓存 · 仅扫描，未删除文件")
                    for kind in BuildCacheKind.allCases {
                        let items = plan.items.filter { $0.kind == kind }
                        if !items.isEmpty { print(kind.rawValue, items.count, "项", Units.bytes(items.reduce(0) { $0 + $1.bytes })) }
                    }
                    print("可清理", plan.items.count, "项，保护", plan.protected.values.reduce(0, +), "项，提示", plan.warnings.count, "条")
                    if let usage = plan.readOnlyUsage {
                        print(plan.warnings.first ?? "清理已暂停")
                        print("只读估算", usage.count, "处", Units.bytes(usage.values.reduce(0, +)))
                    } else {
                        print("使用中的项目", plan.busyProjects.count, "个", Units.bytes(plan.busyProjects.values.reduce(0, +)))
                    }
                    for (reason, count) in plan.protected { print(count, reason) }
                    exit(0)
                } catch { print(error.localizedDescription); exit(2) }
            }
            dispatchMain()
        }
        if CommandLine.arguments.dropFirst().first == "--developer-audit" {
            guard CommandLine.arguments.count == 3, CommandLine.arguments[2].hasPrefix("/") else {
                fputs("请指定一个本地工作区绝对路径。\n", stderr); exit(1)
            }
            let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            let defaults = UserDefaults.standard
            let excluded = (defaults.stringArray(forKey: "excluded") ?? []).map { URL(fileURLWithPath: $0) }
            let pinned = defaults.stringArray(forKey: "dev.protected") ?? []
            Task.detached(priority: .utility) {
                let report = await DeveloperWorkspace.scan(root: root, excluding: excluded)
                print("开发者只读报告 · \(report.projects.count) 个项目")
                for (name, bytes) in report.totals.sorted(by: { $0.value > $1.value }) {
                    print(name, Units.bytes(bytes))
                }
                for days in [30, 14, 7] {
                    let groups = report.projects.filter { project in
                        TrashService.supportsDeveloperProject(project.url) && !pinned.contains { project.id == $0 || project.id.hasPrefix($0 + "/") }
                    }.flatMap { $0.groups(days: days) }
                    let bytes = groups.reduce(Int64(0)) { $0 + $1.bytes }
                    print("\(days) 天 · \(Set(groups.map(\.project)).count) 个项目 · \(groups.count) 组 · \(bytes) B")
                }
                for warning in report.warnings { print(warning) }
                if let reason = report.activityWarning { print(reason + " 当前仅可查看。") }
                print("不同保留期仅供对比。未移动文件，未执行构建。")
                exit(report.complete ? 0 : 2)
            }
            dispatchMain()
        }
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
        if CommandLine.arguments.dropFirst().first == "--performance-audit" {
            Task {
                do { try await MacReview.audit(); exit(0) }
                catch { fputs("采样中断，请重试。\n", stderr); exit(1) }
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
        if AppStore.fileOperationInFlight {
            let alert = NSAlert()
            alert.messageText = "正在处理并记录文件操作"
            alert.informativeText = "请等待当前批次结束，或在窗口上方点「停止」，再退出 BreezeMac。"
            alert.runModal()
            return .terminateCancel
        }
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
                    if CommandLine.arguments.contains("--show-build-cache") { store.openBuildCache() }
                    if CommandLine.arguments.contains("--show-disk") { store.openDiskLens() }
                    if CommandLine.arguments.contains("--show-targeted") { store.openTargetedCaches() }
                    store.scheduleCare()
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
                Button("一键省心清理 · 移入废纸篓") { store.start(.care) }
                    .keyboardShortcut("k", modifiers: [.command, .shift]).disabled(store.busy)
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
                Button("深度卸载") { store.openUninstaller() }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                Button("磁盘总览") { store.openDiskLens() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Button("创作与开发缓存") { store.openTargetedCaches() }.disabled(store.busy)
                    .keyboardShortcut("j", modifiers: [.command, .shift])
                Button("开发者深度清理") { store.openBuildCache() }.disabled(store.busy)
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                ForEach(Array(Page.allCases.prefix(10).enumerated()), id: \.offset) { i, page in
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
