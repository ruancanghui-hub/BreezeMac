import AppKit
import BreezeCore
import ServiceManagement
import SwiftUI

struct OptimizationPanel: View {
    let result: SpeedController.Result
    let previous: SpeedController.Result?
    let rows: [SpeedController.Row]
    @ObservedObject var store: AppStore
    @State private var expanded = false
    @State private var effects = false
    @State private var error: String?

    private var review: MacReview { result.review }
    private var plan: PerformancePlan { result.plan }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("本机优化建议").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("调整一项后，在相同负载下复测").font(.callout).foregroundStyle(Color.subtle)
            }.padding(.top, 16).padding(.bottom, 3)
            ForEach(plan.steps, id: \.self) { step in
                priority(step)
                Divider().padding(.leading, 46)
            }
            backgroundRow
            if expanded {
                BackgroundDetails(review: review, previous: previous?.review)
                    .padding(.bottom, 12)
            }
            Divider().padding(.leading, 46)
            action("power", color: .ocean, title: "登录与后台", detail: review.startupSummary, button: "查看配置") {
                store.performanceSection = .startup
            }
            Divider().padding(.leading, 46)
            action("macwindow", color: .iris, title: "界面动效", detail: review.settingsSummary, button: "调整动效…") {
                effects = true
            }
            if let error {
                Text(error).font(.callout).foregroundStyle(Color.coral).padding(.bottom, 10)
            }
        }
        .padding(.horizontal, 18).padding(.bottom, 4).panelStyle(padding: 0)
        .sheet(isPresented: $effects) { EffectsSheet().tint(.breeze) }
    }

    @ViewBuilder private func priority(_ step: PerformancePlan.Step) -> some View {
        switch step {
        case .coolDown:
            action("thermometer.high", color: .coral, title: "先降低温度",
                   detail: "暂停不急用的渲染、编译或同步任务，等温度回落再测。", button: "查看占用") {
                store.performanceSection = .apps
            }
        case .memory:
            let largest = rows.filter { $0.load.large }.max { ($0.load.memory ?? 0) < ($1.load.memory ?? 0) }
            let hint = largest.map { "\($0.item.name) 占用 \($0.load.memory.map(memorySize) ?? "—")。" } ?? ""
            action("memorychip", color: .iris, title: "减轻内存压力",
                   detail: hint + "先暂存闲置网页，或在下方核对可退出的应用。", button: "整理标签") {
                store.browserSheet = true
            }
        case .cpu:
            let app = rows.filter { $0.load.sustainedCPU }.max { ($0.load.cpu ?? 0) < ($1.load.cpu ?? 0) }
            let hint = app.map { "\($0.item.name) 平均占用 \(MacReview.cpu($0.load.cpu)) CPU（单核）。" } ?? ""
            action("cpu", color: .coral, title: "检查持续繁忙的任务",
                   detail: hint + "先确认是否仍在工作。", button: "活动监视器", perform: openMonitor)
        case .disk:
            let free = review.diskFree.map(Units.bytes) ?? "—"
            action("internaldrive", color: .coral, title: "磁盘只剩 \(free)",
                   detail: "按占用查找大文件，先核对用途和备份。", button: "空间透视") { store.openDiskLens() }
        case .power:
            action("battery.50percent", color: .ocean, title: "低电量模式已开启",
                   detail: "接通电源并需要持续高性能时，可检查能源模式。", button: "能源设置") {
                if !NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!) {
                    error = "请在系统设置中搜索「低电量模式」。"
                }
            }
        case .checkReadings:
            action("waveform.path.ecg", color: .ocean, title: "部分系统指标未读到",
                   detail: "请复测，或在活动监视器中核对 CPU、内存与磁盘。", button: "活动监视器", perform: openMonitor)
        }
    }

    private var backgroundRow: some View {
        let focus = plan.focus
        let title = focus.map { $0.active ? "持续活跃 · " + $0.name : "内存较多 · " + $0.name } ?? "后台进程"
        let detail: String
        if let focus {
            let source = review.activity?.sources[focus.id].map { " · " + $0 } ?? ""
            detail = "单核 CPU \(MacReview.cpu(focus.load.cpu)) · \(focus.load.memory.map(memorySize) ?? "—")" + source
        } else if review.background == nil {
            detail = "未能取得完整的进程读数，可打开活动监视器核对。"
        } else {
            detail = "本次未发现持续活跃或高内存的独立后台进程。"
        }
        let hasList = review.background?.isEmpty == false
        return action("waveform.path.ecg", color: .breeze, title: title, detail: detail,
                      button: hasList ? (expanded ? "收起明细" : "后台明细") : "活动监视器") {
            if hasList { expanded.toggle() } else { openMonitor() }
        }
    }

    private func openMonitor() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor"),
              NSWorkspace.shared.open(url) else {
            error = "请在「应用程序 → 实用工具」中打开活动监视器。"
            return
        }
    }

    private func action(_ symbol: String, color: Color, title: String, detail: String, button: String,
                        perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            SymbolTile(symbol: symbol, color: color, side: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.system(size: 12)).foregroundStyle(Color.subtle)
                    .fixedSize(horizontal: false, vertical: true)
            }.accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button(button, action: perform).fixedSize().buttonStyle(SoftButtonStyle())
        }.padding(.vertical, 12)
    }
}

struct BackgroundDetails: View {
    let review: MacReview
    let previous: MacReview?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("独立后台进程").font(.headline)
                Spacer()
                Button("管理登录项与扩展", systemImage: "arrow.up.right.square") {
                    SMAppService.openSystemSettingsLoginItems()
                }.buttonStyle(.link)
            }
            Text("仅列当前用户的部分进程。三段中至少两段占用单核 10% 才标记活跃。远控、输入法和 VPN 可能需要常驻，先核实用途。")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(Color.subtle)
            if review.activity == nil {
                Text("无法核实启动服务，进程仅显示采样值。").foregroundStyle(Color.subtle)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("进程 / 关联的启动服务").frame(maxWidth: .infinity, alignment: .leading)
                    Text("状态")
                    if previous != nil { Text("上次 CPU") }
                    Text("单核 CPU")
                    Text("内存")
                }.foregroundStyle(Color.subtle)
                ForEach(review.background ?? []) { row in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name).fontWeight(.medium).textSelection(.enabled)
                            if let label = review.activity?.sources[row.id] {
                                Text(label).foregroundStyle(Color.subtle).textSelection(.enabled)
                            }
                        }.lineLimit(1).truncationMode(.middle).help("PID \(row.id)")
                        Text(row.active ? "活跃" : row.load.large ? "内存较多" : "观察")
                            .foregroundStyle(row.active ? Color.breeze : Color.subtle)
                        if let previous {
                            Text(MacReview.cpu(previous.previousLoad(for: row)?.cpu))
                                .foregroundStyle(Color.subtle).gridColumnAlignment(.trailing)
                        }
                        Text(MacReview.cpu(row.load.cpu)).gridColumnAlignment(.trailing)
                        Text(row.load.memory.map(memorySize) ?? "—").gridColumnAlignment(.trailing)
                    }
                }
            }.monospacedDigit()
            if previous != nil {
                Text("仅对照同一进程。未匹配或读数缺失时显示 —。").foregroundStyle(Color.subtle)
            }
        }
        .font(.system(size: 12)).padding(14)
        .background(Color.canvas, in: RoundedRectangle(cornerRadius: 12))
    }
}
