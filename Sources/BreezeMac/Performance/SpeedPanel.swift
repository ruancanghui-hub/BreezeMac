import AppKit
import BreezeCore
import SwiftUI

struct SpeedPanel: View {
    @ObservedObject var speed: SpeedController
    @ObservedObject var session: ReliefSession
    @ObservedObject var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selected = Set<pid_t>()
    @State private var suggested = Set<pid_t>()
    @State private var selectionNote: String?
    @State private var pending = [AppUsage]()
    @State private var pendingSuggestions = Set<pid_t>()
    @State private var confirming = false
    @State private var showAll = false
    @State private var showEffects = false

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
        case .ready: speed.current?.report.headline ?? "诊断 Mac 性能"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                summary
                if !speed.busy {
                    Divider()
                    RecentEvents(monitor: store.monitor)
                }
            }.panelStyle(padding: 0)
            if !session.messages.isEmpty || session.reopenableCount > 0 { history }
            if let result = speed.current, !speed.busy {
                OptimizationPanel(result: result, previous: speed.previous, rows: speed.rows, store: store)
                applications
            }
            if speed.current == nil && !speed.busy { shortcuts }
        }
        .sheet(isPresented: $showEffects) { EffectsSheet().tint(.breeze) }
        .onChange(of: speed.phase) { _, _ in clearSelection() }
        .alert("确认请求退出 \(pending.count) 个应用？", isPresented: $confirming) {
            Button("取消", role: .cancel) { pending = [] }
            Button("退出并复测", role: .destructive) {
                speed.relieve(pending, suggested: pendingSuggestions)
                pending = []
            }
        } message: {
            Text(pending.map(\.name).joined(separator: "、") +
                 "\n\n请先保存工作，确认没有正在运行的任务。应用可拒绝退出。重新打开仅启动应用，不能恢复未保存的内容。")
        }
    }

    private func clearSelection() {
        selected.removeAll()
        suggested.removeAll()
        selectionNote = nil
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 16) {
                statusIcon
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 18, weight: .semibold))
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(Color.subtle)
                        .fixedSize(horizontal: false, vertical: true).lineSpacing(2)
                }
                Spacer(minLength: 2)
                if speed.busy {
                    Button(measuring ? "停止检测" : "停止后续操作") { speed.cancel() }
                        .buttonStyle(SoftButtonStyle()).fixedSize()
                } else {
                    if speed.current != nil {
                        Button("重新检测") { speed.start() }.buttonStyle(.link).fixedSize()
                            .help("开始新一轮采样，不与上次对比")
                    }
                    Button(speed.current == nil ? "开始检测" : "调整后复测") {
                        speed.start(comparing: speed.current != nil)
                    }.buttonStyle(AccentButtonStyle()).fixedSize()
                        .help("只读检测。复测时保留上一轮数据以便对比")
                }
            }
            if measuring {
                ProgressView(value: Double(speed.step), total: 3).tint(Color.breeze)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: speed.step)
                    .accessibilityLabel("检测进度")
            } else if let current = speed.current, !speed.busy {
                metrics(current)
            }
            if let notice = speed.notice { Text(notice).font(.callout).foregroundStyle(Color.coral) }
            if store.busy { Text("文件扫描可能影响检测结果，可在扫描结束后复测。").font(.callout).foregroundStyle(Color.coral) }
        }.padding(.horizontal, 20).padding(.vertical, 21)
    }

    private var statusIcon: some View {
        let report = speed.current?.report
        let incomplete = report?.cpu == nil || report?.used == nil ||
            (report?.pressure == nil && report?.traffic == nil)
        let warning = report?.signals.isEmpty == false && !speed.busy
        let finished = report != nil && !speed.busy && !incomplete && !warning
        let tint = warning ? Color.coral : finished ? Color.mintLeaf : Color.breeze
        let glyph = speed.busy ? "waveform" : warning ? "exclamationmark" : finished ? "checkmark" : "bolt.fill"
        return ZStack {
            Circle().fill(tint.opacity(0.085))
            Circle().strokeBorder(tint.opacity(0.16), lineWidth: 3)
            Circle().trim(from: 0, to: measuring ? CGFloat(speed.step) / 3 : 1)
                .stroke(AngularGradient(colors: [tint.opacity(0.45), tint], center: .center),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .padding(1.5).rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: speed.step)
            Image(systemName: glyph).font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.pulse, options: .repeating, isActive: speed.busy && !reduceMotion)
        }.frame(width: 52, height: 52).accessibilityHidden(true)
    }

    private var subtitle: String {
        if measuring && speed.step == 3 { return "正在核对启动服务和后台进程。" }
        if measuring { return "正在采集第 \(min(3, speed.step + 1)) / 3 段数据，每段约 2 秒。请保持平时的工作负载。" }
        if speed.phase == .quitting { return "请留意保存提示。停止操作无法撤回已经发出的请求。" }
        if speed.phase == .reopening { return "只重新启动已确认退出且安装位置未变的应用。" }
        return speed.current?.report.suggestion ?? "约 6 秒，检查整机负载、应用、后台服务与启动配置。检测不会退出应用或改动设置。"
    }

    private func metrics(_ result: SpeedController.Result) -> some View {
        let old = speed.previous?.report
        let report = result.report
        return VStack(alignment: .leading, spacing: 9) {
            Divider()
            HStack(spacing: 18) {
                metric("整机 CPU 均值", old?.cpu.map { MacReview.cpu($0) }, MacReview.cpu(report.cpu))
                metric("估算内存占用", old?.used.map(memorySize), report.used.map(memorySize))
                metric("换入与换出总量", old?.traffic.map { Units.bytes($0.bytes) }, report.traffic.map { Units.bytes($0.bytes) })
                metric("内存压力", old?.pressure?.rawValue, report.pressure?.rawValue)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(result.date, style: .time).fixedSize()
                if let previous = speed.previous {
                    Text("·  上次 " + previous.date.formatted(date: .omitted, time: .standard) + " → 本次，后台任务也会影响结果")
                } else {
                    Text("·  采样约 6 秒，— 表示读数不可用")
                }
                Spacer(minLength: 5)
                if report.signals.count > 1 {
                    Text(report.signals.dropFirst().map(\.rawValue).joined(separator: " · "))
                        .foregroundStyle(Color.coral).multilineTextAlignment(.trailing)
                }
            }.font(.system(size: 12)).foregroundStyle(Color.subtle)
                .fixedSize(horizontal: false, vertical: true)
            if let prior = speed.previous?.review {
                let free = (prior.diskFree.map(Units.bytes) ?? "—") + " → " + (result.review.diskFree.map(Units.bytes) ?? "—")
                let running = (prior.activity.map { String($0.running) } ?? "—") + " → " +
                    (result.review.activity.map { String($0.running) } ?? "—")
                Text("磁盘可用 " + free + "  ·  启动配置中匹配到的运行服务 " + running)
                    .font(.callout).foregroundStyle(Color.subtle).monospacedDigit()
            }
        }
    }

    private func metric(_ title: String, _ old: String?, _ now: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(Color.subtle).font(.system(size: 12))
            HStack(spacing: 5) {
                if speed.previous != nil {
                    Text(old ?? "—").font(.system(size: 13, design: .rounded)).foregroundStyle(Color.subtle)
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(Color.subtle)
                }
                Text(now ?? "—").font(.system(size: 17, weight: .semibold, design: .rounded))
            }.lineLimit(1).minimumScaleFactor(0.7).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var applications: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("应用占用快照").font(.system(size: 15, weight: .semibold))
                Picker("范围", selection: $showAll) {
                    Text("高占用").tag(false)
                    Text("全部").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 134)
                    .onChange(of: showAll) { _, _ in clearSelection() }
                Spacer()
                Toggle("开发保护", isOn: Binding(get: { speed.protectWork }, set: {
                    clearSelection(); speed.setWork($0)
                })).toggleStyle(.switch).controlSize(.small).font(.callout)
                    .help("保护常见开发工具，例如 VS Code、Android Studio、iTerm 和 Docker。Apple 应用始终只读。")
                Button("退出并复测 · \(chosen.count)") {
                    pending = chosen
                    pendingSuggestions = suggested
                    confirming = !pending.isEmpty
                }.disabled(chosen.isEmpty || session.busy).buttonStyle(SoftButtonStyle())
            }
            HStack(spacing: 12) {
                Button {
                    let choice = speed.smartSelection()
                    if choice.ids.isEmpty { selected.subtract(suggested) }
                    else { selected = choice.ids }
                    suggested = choice.ids
                    selectionNote = choice.note
                } label: {
                    Label("智能选取", systemImage: "wand.and.stars")
                }.buttonStyle(SoftButtonStyle()).fixedSize().disabled(session.busy)
                    .help("按内存占用选取至多 3 个办公、阅读或设计应用。CPU 均值不超过 1%，内存至少 1 GB，内存紧张时降至 512 MB。仅替换勾选，确认后才会请求退出。")
                Text(selectionNote ?? "只选退到后台至少 5 分钟、CPU 很低的高内存应用。点盾牌可长期保护。")
                    .font(.callout).foregroundStyle(Color.subtle).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if visible.isEmpty {
                Divider()
                HStack(spacing: 10) {
                    Image(systemName: speed.rows.isEmpty ? "info.circle" : "checkmark.circle")
                        .font(.title3).foregroundStyle(Color.subtle)
                    Text(speed.rows.isEmpty ? "没有读到可显示的应用数据" : "未发现高占用应用")
                    Spacer()
                    Button("查看实时占用") { store.performanceSection = .apps }.buttonStyle(.link)
                }.font(.callout).padding(.vertical, 4)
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
                selectionNote = nil
                suggested.remove(item.id)
                if value { selected.insert(item.id) } else { selected.remove(item.id) }
            })).labelsHidden().toggleStyle(.checkbox).disabled(blocked != nil)
            if let icon = item.app.icon { Image(nsImage: icon).resizable().frame(width: 28, height: 28) }
            else { Image(systemName: "app").foregroundStyle(Color.subtle).frame(width: 28, height: 28) }
            Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            Text(row.load.sustainedCPU ? "持续繁忙" : row.load.large ? "内存较多" : "")
                .font(.caption).foregroundStyle(row.load.sustainedCPU ? Color.coral : Color.iris)
            Text(item.cpu.map { "CPU " + Units.percent($0) } ?? "—").frame(width: 83, alignment: .trailing)
            Text(item.bytes.map(memorySize) ?? "—").frame(width: 92, alignment: .trailing)
            Text(blocked ?? (suggested.contains(item.id) ? "智能选取" : "可选择")).font(.caption).frame(width: 70)
                .foregroundStyle(blocked == nil ? Color.breeze : Color.subtle)
            if let id = item.app.bundleIdentifier, item.canQuit {
                Button {
                    selectionNote = nil
                    selected.remove(item.id)
                    suggested.remove(item.id)
                    speed.togglePin(id)
                } label: {
                    Image(systemName: pinned ? "checkmark.shield.fill" : "shield")
                        .frame(width: 24, height: 26).foregroundStyle(pinned ? Color.breeze : Color.subtle)
                }.buttonStyle(.plain).help(pinned ? "取消手动保护" : "始终保护此应用")
                    .accessibilityLabel((pinned ? "取消手动保护 " : "始终保护 ") + item.name)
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
        VStack(alignment: .leading, spacing: 10) {
            Text("其他优化方式").font(.system(size: 15, weight: .semibold)).padding(.leading, 3)
            VStack(spacing: 0) {
                action("查看应用占用", "按 CPU 或内存使用量查找高负载应用", "waveform.path.ecg", .iris) {
                    store.performanceSection = .apps
                }
                Divider().padding(.leading, 67)
                action("减少开机负担", "检查登录项与后台启动配置", "power", .ocean) {
                    store.performanceSection = .startup
                }
                Divider().padding(.leading, 67)
                action("界面动效", "精简或恢复程序坞动效，检查辅助功能", "macwindow", .mintLeaf) {
                    showEffects = true
                }
            }.panelStyle(padding: 0)
        }
    }

    private func action(_ title: String, _ caption: String, _ icon: String, _ color: Color,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 13) {
                SymbolTile(symbol: icon, color: color, side: 34)
                Text(title).font(.system(size: 14, weight: .medium)).fixedSize()
                Spacer(minLength: 8)
                Text(caption).font(.system(size: 12)).foregroundStyle(Color.subtle)
                    .lineLimit(1).minimumScaleFactor(0.85)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.subtle)
            }.padding(.horizontal, 20).frame(height: 60).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
