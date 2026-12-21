import AppKit
import BreezeCore
import SwiftUI

struct SpeedPanel: View {
    @ObservedObject var speed: SpeedController
    @ObservedObject var session: ReliefSession
    @ObservedObject var store: AppStore
    @State private var selected = Set<pid_t>()
    @State private var pending = [AppUsage]()
    @State private var confirming = false
    @State private var showAll = false

    private var visible: [SpeedController.Row] {
        speed.rows.filter { showAll || $0.load.noteworthy }
    }
    private var chosen: [AppUsage] {
        visible.compactMap { selected.contains($0.id) && speed.reason($0.item) == nil ? $0.item : nil }
    }
    private var measuring: Bool { speed.phase == .measuring || speed.phase == .rechecking }
    private var title: String {
        switch speed.phase {
        case .measuring: "正在检测系统负载"
        case .rechecking: "正在复测系统负载"
        case .quitting: "正在请求退出"
        case .reopening: "正在重新打开应用"
        case .ready: speed.current?.report.headline ?? "找出让 Mac 变慢的原因"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            summary
            if !session.messages.isEmpty || session.reopenableCount > 0 { history }
            if !speed.busy { RecentEvents(monitor: store.monitor) }
            if speed.current != nil && !speed.busy { applications }
            if speed.current == nil && !speed.busy { shortcuts }
        }
        .onChange(of: speed.phase) { _, _ in selected.removeAll() }
        .alert("确认请求退出 \(pending.count) 个应用？", isPresented: $confirming) {
            Button("取消", role: .cancel) { pending = [] }
            Button("退出并复测", role: .destructive) { speed.relieve(pending); pending = [] }
        } message: {
            Text(pending.map(\.name).joined(separator: "、") +
                 "\n\n请先保存工作，确认没有正在运行的任务。应用可拒绝退出。重新打开仅启动应用，不能恢复未保存的内容。")
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 13) {
                SymbolTile(symbol: speed.busy ? "waveform" : "bolt.fill", color: .breeze, side: 45)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 18, weight: .semibold))
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                if speed.busy {
                    Button(measuring ? "停止检测" : "停止后续操作") { speed.cancel() }.buttonStyle(SoftButtonStyle())
                } else {
                    Button(speed.current == nil ? "开始检测" : "重新检测") { speed.start() }
                        .buttonStyle(AccentButtonStyle())
                }
            }
            if measuring {
                ProgressView(value: Double(speed.step), total: 3).tint(Color.breeze)
            } else if let current = speed.current, !speed.busy {
                metrics(current)
            }
            if let notice = speed.notice { Text(notice).font(.callout).foregroundStyle(Color.coral) }
            if store.busy { Text("文件扫描可能影响检测结果，可在扫描结束后复测。").font(.callout).foregroundStyle(Color.coral) }
        }.panelStyle()
    }

    private var subtitle: String {
        if measuring { return "正在采集第 \(min(3, speed.step + 1)) / 3 段数据，每段约 2 秒。请保持平时的工作负载。" }
        if speed.phase == .quitting { return "请留意保存提示。停止操作无法撤回已经发出的请求。" }
        if speed.phase == .reopening { return "只重新启动已确认退出且安装位置未变的应用。" }
        return speed.current?.report.suggestion ?? "用约 6 秒检查 CPU、内存交换和应用占用。检测不会关闭应用。"
    }

    private func metrics(_ result: SpeedController.Result) -> some View {
        let old = speed.previous?.report
        let report = result.report
        return VStack(alignment: .leading, spacing: 9) {
            Divider()
            HStack(spacing: 14) {
                metric("整机 CPU 均值", old?.cpu.map(Units.percent), report.cpu.map(Units.percent))
                metric("估算内存占用", old?.used.map(memorySize), report.used.map(memorySize))
                metric("换入与换出总量", old?.traffic.map { Units.bytes($0.bytes) }, report.traffic.map { Units.bytes($0.bytes) })
                metric("内存压力", old?.pressure?.rawValue, report.pressure?.rawValue)
            }
            HStack {
                Text(result.date, style: .time)
                Text(old == nil ? "·  本次采样约 6 秒，— 表示读数不可用" : "·  操作前 → 复测值，后台任务也会影响结果")
                Spacer()
                if report.signals.count > 1 { Text(report.signals.dropFirst().map(\.rawValue).joined(separator: " · ")) }
            }.font(.system(size: 11)).foregroundStyle(Color.subtle)
        }
    }

    private func metric(_ title: String, _ old: String?, _ now: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(Color.subtle).font(.system(size: 12))
            Text((speed.previous == nil ? "" : (old ?? "—") + " → ") + (now ?? "—"))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.7).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var applications: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                Text("应用占用快照").font(.system(size: 15, weight: .semibold))
                Picker("范围", selection: $showAll) {
                    Text("高占用").tag(false)
                    Text("全部").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 134)
                    .onChange(of: showAll) { _, _ in selected.removeAll() }
                Spacer()
                Toggle("开发保护", isOn: Binding(get: { speed.protectWork }, set: {
                    selected.removeAll(); speed.setWork($0)
                })).toggleStyle(.switch).controlSize(.small).font(.callout)
                    .help("保护常见开发工具，例如 VS Code、Android Studio、iTerm 和 Docker。Apple 应用始终只读。")
                Button("退出并复测 · \(chosen.count)") {
                    pending = chosen
                    confirming = !pending.isEmpty
                }.disabled(chosen.isEmpty).buttonStyle(SoftButtonStyle())
            }
            Text("单核 CPU 至少两段达到 25% 或内存达到 512 MB 即列为高占用。仅勾选闲置应用，点盾牌可长期保护。")
                .font(.system(size: 12)).foregroundStyle(Color.subtle)
            if visible.isEmpty {
                HStack {
                    Text(speed.rows.isEmpty ? "没有读到可显示的应用数据。" : "本次未发现达到阈值的应用。")
                    Spacer()
                    Button("查看实时占用") { store.performanceSection = .apps }.buttonStyle(SoftButtonStyle())
                }.font(.callout).padding(.vertical, 6)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { row in
                        Divider()
                        appRow(row)
                    }
                }
            }
        }.panelStyle()
    }

    private func appRow(_ row: SpeedController.Row) -> some View {
        let item = row.item
        let blocked = speed.reason(item)
        let pinned = speed.pins.contains(item.app.bundleIdentifier ?? "")
        return HStack(spacing: 10) {
            Toggle(item.name, isOn: Binding(get: { selected.contains(item.id) && blocked == nil }, set: { value in
                if value { selected.insert(item.id) } else { selected.remove(item.id) }
            })).labelsHidden().toggleStyle(.checkbox).disabled(blocked != nil)
            if let icon = item.app.icon { Image(nsImage: icon).resizable().frame(width: 28, height: 28) }
            Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(row.load.sustainedCPU ? "持续繁忙" : row.load.large ? "内存较多" : "")
                .font(.caption).foregroundStyle(row.load.sustainedCPU ? Color.coral : Color.iris)
            Text(item.cpu.map { "CPU " + Units.percent($0) } ?? "—").frame(width: 83, alignment: .trailing)
            Text(item.bytes.map(memorySize) ?? "—").frame(width: 92, alignment: .trailing)
            Text(blocked ?? "可选择").font(.caption).frame(width: 70)
                .foregroundStyle(blocked == nil ? Color.breeze : Color.subtle)
            if let id = item.app.bundleIdentifier, item.canQuit {
                Button { selected.remove(item.id); speed.togglePin(id) } label: {
                    Image(systemName: pinned ? "checkmark.shield.fill" : "shield")
                        .frame(width: 24, height: 26).foregroundStyle(pinned ? Color.breeze : Color.subtle)
                }.buttonStyle(.plain).help(pinned ? "取消手动保护" : "始终保护此应用")
            } else { Color.clear.frame(width: 24, height: 1) }
        }.font(.system(size: 13)).monospacedDigit().frame(height: 46)
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("本次运行的操作", systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                if session.reopenableCount > 0 {
                    Menu("选择重开") {
                        ForEach(session.reopenable) { entry in
                            Button(entry.name) { speed.reopen(entry.id) }
                        }
                    }.fixedSize()
                    Button("全部重开 · \(session.reopenableCount)") { speed.reopen() }.buttonStyle(SoftButtonStyle())
                }
            }.disabled(speed.busy)
            ForEach(Array(session.messages.enumerated()), id: \.offset) { _, line in
                Text(line).font(.callout).foregroundStyle(Color.subtle)
            }
        }.panelStyle()
    }

    private var shortcuts: some View {
        HStack(spacing: 16) {
            action("整理浏览器标签", "暂存不用的 Chrome 网页，按需重开", "square.on.square", .ocean) {
                store.browserSheet = true
            }
            action("减少开机负担", "检查登录项与后台启动配置", "power", .iris) {
                store.performanceSection = .startup
            }
        }
    }

    private func action(_ title: String, _ caption: String, _ icon: String, _ color: Color,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 12) {
                SymbolTile(symbol: icon, color: color)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    Text(caption).font(.system(size: 12)).foregroundStyle(Color.subtle).lineLimit(1).minimumScaleFactor(0.83)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.subtle)
            }.panelStyle().contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
